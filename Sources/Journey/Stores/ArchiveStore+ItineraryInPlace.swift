import Foundation
import JourneyCore

/// What the itinerary does in place: hiding a photo taken somewhere unreachable, suggesting where and
/// when it may belong, and going back to an earlier saved record of the day being written.
extension ArchiveStore {
    /// Photos left off the route that the owner chose not to see. They stay in the trip; a photo that is
    /// no longer off the route shows again by itself.
    var hiddenOffRoutePhotoIDs: Set<UUID> {
        impossiblePhotoIDs.filter { photoPlacementChoices[$0] == .hidden }
    }

    /// Hides off-route photos from the itinerary (the map already leaves them out), or shows them again.
    /// Nothing leaves the trip and the route is the same either way, so no day is recalculated.
    func setOffRoutePhotos(_ ids: Set<UUID>, hidden: Bool, undoManager: UndoManager?) {
        guard let session, let tripID = tripWorkspace?.revision.trip.id, !ids.isEmpty else { return }
        Task { [weak self] in
            do {
                for id in ids { try await session.choosePhotoPlacement(tripID: tripID, photoID: id, choice: hidden ? .hidden : nil) }
                guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
                for id in ids { self.photoPlacementChoices[id] = hidden ? .hidden : .estimate }
                if hidden, let selected = self.selectedPhotoID, ids.contains(selected) { self.selectedPhotoID = nil }
                self.status = hidden ? String(localized: "\(String(describing: AppLanguage.photos(ids.count, prefixed: true)))을 일정과 지도에서 숨겼습니다. 여행과 원본에는 그대로 있습니다.")
                    : String(localized: "숨긴 \(String(describing: AppLanguage.photos(ids.count, prefixed: true)))을 일정에 다시 보입니다.")
                undoManager?.registerUndo(withTarget: self) { $0.setOffRoutePhotos(ids, hidden: !hidden, undoManager: undoManager) }
                undoManager?.setActionName(hidden ? String(localized: "사진 숨김") : String(localized: "숨긴 사진 다시 보이기"))
            } catch { self?.reportOnStatusLine(hidden ? "사진을 숨기지 못했습니다" : "숨긴 사진을 다시 보이지 못했습니다", error) }
        }
    }

    /// Where the traveller was when a photo the route leaves out was taken, and when the traveller was
    /// near the place it records, by the trip's other photos the map draws (never by other rough guesses).
    func offRouteSuggestion(for moment: TripPhotoMoment) -> OffRoutePhotoSuggestion? {
        guard let time = moment.time, let coordinate = moment.coordinate else { return nil }
        let others = offRouteWitnesses().compactMap { $0.id == moment.id ? nil : $0.fix }
        return .suggest(for: .init(time: time, coordinate: coordinate), among: others)
    }

    /// Earlier saved records of the day being written, newest first, without the current one: always
    /// the day's first record and the one this writing began from, with the saves between thinned.
    var journalRestorePoints: [(revision: JournalRevision, role: JournalRestorePoints.Role)] {
        guard let draft = journalEditorDraft, let workspace = journalWorkspace, workspace.day.id == draft.day.id else { return [] }
        let revisions = Dictionary(workspace.history.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return JournalRestorePoints.select(
            history: workspace.history.map { .init(id: $0.id, createdAt: $0.createdAt, isEdit: $0.origin == .humanEdit) },
            currentID: workspace.revision.id, sessionStartID: draft.sessionStartRevisionID
        ).compactMap { point in revisions[point.id].map { ($0, point.role) } }
    }

    /// Makes a photo of the open trip the selected one from anywhere in the itinerary: its own groups,
    /// the owner's saved blocks and the blocks being written. A photo of another day makes that day the
    /// selected one first (`selectDay`), so the map moves to it.
    func selectItineraryPhoto(_ id: UUID, selectDay: (() -> Void)?) {
        selectDay?()
        selectedPhotoID = id; selectedTripCandidateID = nil
        selectedObservationID = tripWorkspace?.photoNeighborIDs[id]?.first
    }

    /// Puts an earlier saved record back as the day's newest record and goes on writing from it. The
    /// records saved since stay in the history, so this can itself be taken back from the same menu.
    /// The edits made since the record was saved go from ⌘Z only once the restore is in: one that does not
    /// happen leaves them.
    func restoreJournalInItinerary(_ revision: JournalRevision, undoManager: UndoManager?) {
        guard let session, let draft = journalEditorDraft, let current = journalWorkspace, current.day.id == draft.day.id,
              !draft.isDirty, !journalSaving else { return }
        // Work that may change day records runs (photos leaving the trip are taken out of them): the restore is
        // taken now and goes in once that step ends, on the record as it left it. It counts as a save under
        // way meanwhile, so the menu does not take a second one.
        if journalSavesWait {
            journalSaving = true
            status = String(localized: "진행 중인 작업이 끝나면 이전 저장본으로 되돌립니다…")
            Task { @MainActor [weak self] in
                guard let self else { return }
                let writable = await self.journalsWritable()
                self.journalSaving = false
                guard writable else { return }
                guard self.journalEditorDraft === draft, !draft.isDirty else {
                    self.status = String(localized: "그사이 기록이 바뀌어 이전 저장본으로 되돌리지 않았습니다."); return
                }
                self.restoreJournalInItinerary(revision, undoManager: undoManager)
            }
            return
        }
        // Route work leaves day records alone: the restore goes in beside it, as a save does, without its task line.
        let locks = !isBusy
        let restore: (@escaping @MainActor () async throws -> Void) -> Void = locks ? { self.perform($0) } : { work in
            self.journalSaving = true
            Task { @MainActor in defer { self.journalSaving = false }; try? await work() }
        }
        restore {
            self.journalError = ""
            if locks { self.activity = String(localized: "이전 저장본으로 되돌리는 중…") }
            do {
                _ = try await session.restoreJournalRevision(revisionID: revision.id, expectedRevisionID: current.revision.id)
                let workspace = try await session.journalWorkspace(journalID: current.day.id)
                self.journalWorkspace = workspace; self.journalState = try await session.journalSnapshot()
                let restored = try JournalEditorDraft(workspace)
                if restored.notebook == nil {
                    try restored.enableNotebook(timeline: await self.journalTimeline(photoIDs: restored.photoIDs, zoneID: restored.day.timeZoneID))
                }
                // Still the same spell of writing: the record it began from stays on offer.
                restored.sessionStartRevisionID = draft.sessionStartRevisionID
                self.journalEditorDraft = restored; self.journalRecoveryDraft = restored
                undoManager?.removeAllActions()
                self.status = String(localized: "이전 저장본으로 되돌렸습니다. 그 뒤에 저장한 기록도 이력에 남아 있습니다.")
            } catch { self.journalError = error.localizedDescription }
        }
    }
}
