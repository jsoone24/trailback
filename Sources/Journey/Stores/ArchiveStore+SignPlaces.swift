import AppKit
import Foundation
import JourneyCore

/// After the scenes, while the app is idle, the text in the open trip's photos without a trusted
/// position is read on this Mac (Apple Vision), and the local model picks a place name out of noisy
/// text. A name the offline place store holds within reach of the photos around it becomes a 제안 행
/// under the photo, "간판 글자로 추정: …"; nothing is placed until the owner takes it. Runs only while 사진 장면 읽기 is on, the same switch as the scenes.
extension ArchiveStore {
    func startBackgroundSignReading() {
        signReading?.cancel()
        guard readsWhenIdle, !sceneReadingPaused, let session, let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let tripID = workspace.revision.trip.id
        let scenes = sceneReading
        let readPlaces = readPlaceStore
        signReading = Task { [weak self] in
            // One local model at a time: the scenes go first.
            await scenes?.value
            guard !Task.isCancelled else { return }
            let access = await readPlaces()
            self?.noteIdleStoreBlock(access.block)
            guard let store = access.store else { return }
            // The owner's pick or gemma4:12b; without Ollama the text is still read and matched by itself.
            let model = try? await LocalPhotoPlaceJudge.visionModel()
            let found = await self?.readSigns(session: session, tripID: tripID, store: store, pick: model.map { Self.askModelIfStillOn($0) }) ?? 0
            if found > 0, let self, self.tripWorkspace?.revision.trip.id == tripID {
                self.status = String(localized: "사진 속 글자로 장소 \(String(describing: found))곳을 찾았습니다 · 사진 아래 제안에서 쓸지 정하세요")
            }
        }
    }
    /// Through the one opener every place question shares, and for a moment only: a drive macOS has not
    /// answered about is never waited on; the reader tries again at the next idle.
    nonisolated static func placeAccess() async -> OfflineStoreAccess.Resolution<OfflinePlaceStore> {
        await OfflinePlaceStoreOpener.shared.access(within: OfflineStoreAccess.patience)
    }
    nonisolated static func placeStore() async -> OfflinePlaceStore? { await placeAccess().store }
    /// Where a calculation's place names, landmarks and airports come from now: the place store, else
    /// the hosted place pack when one is fetched from (`PlaceStoreSource`). Nothing is asked of any host here.
    nonisolated static func placeSource(within limit: Duration = OfflineStoreAccess.patience) async -> PlaceStoreSource {
        await PlaceStoreSource.currentWithin(limit)
    }
    /// For an idle reader that asks about places only (names, landmarks): the store `access` found, else
    /// the hosted place pack's chunks kept on this Mac by earlier calculations. Nothing is fetched: a
    /// spot whose chunk is not kept is left as it is until the next calculation. The readers of stops,
    /// lines and scenes take `placeAccess` itself, which never gives a pack. Reads the pack's kept
    /// directory, so it is awaited off the main thread.
    nonisolated static func keptPlaces(_ access: OfflineStoreAccess.Resolution<OfflinePlaceStore>) async -> OfflinePlaceStore? {
        PlaceStoreSource.current(access).kept
    }
    nonisolated static func signText(_ id: UUID, _ data: Data) async -> (engine: String, lines: [SignPlaceReading.Line])? {
        guard LocalAIFeature.sceneReading.isOn() else { return nil }
        return await SignPlaceReading.recognize(data)
    }
    /// A dozen photos at a time, yielding to the owner's work; how many suggestions were found. The
    /// photos to read are found once for the job; each run goes on where the one before stopped.
    private func readSigns(session: LibrarySession, tripID: UUID, store: OfflinePlaceStore, pick: LocalAIAsker?) async -> Int {
        let lookup = SignPlaceStoreLookup(store)
        let candidates: @Sendable (E7Box) throws -> [SignPlaceCandidate] = { try lookup.candidates(in: $0) }
        var found = 0, plan: SignPlacePlan?, previous: SignPlaceRun?
        while !Task.isCancelled {
            guard await ownerWork.idle(of: OwnerWork.taskOrMatching, background: true),
                  tripWorkspace?.revision.trip.id == tripID, readsScenesInBackground else { return found }
            if !memoryAllowsAutomaticAI { try? await Task.sleep(for: .seconds(30)); continue }
            if plan == nil { plan = try? await session.signPlacePlan(tripID: tripID) }
            guard let plan, tripWorkspace?.revision.trip.id == tripID else { return found }
            sceneActivity = String(localized: "로컬 모델로 사진 속 글자를 읽어 장소를 찾는 중")
            let run = try? await session.readSignPlaces(plan: plan, ocr: Self.signText, pick: pick, days: recallChronology?.days ?? [], places: store,
                candidates: candidates, batch: 12, after: previous)
            guard tripWorkspace?.revision.trip.id == tripID else { return found }
            sceneActivity = ""
            guard let run else { return found }
            // The model stopped answering: the rest of the text is read and matched without it.
            if run.stalled, previous?.stalled != true { status = String(localized: "로컬 모델이 응답하지 않아 사진 속 글자는 모델 없이 맞춰 봅니다") }
            previous = run
            found += run.suggested
            if run.suggested > 0 { reloadSignPlaceSuggestions() }
            // Done, or nothing could be read this time (switched off, recognition unavailable).
            if !run.continues { return found }
        }
        return found
    }
    func stopBackgroundSignReading() { signReading?.cancel(); signReading = nil }

    func reloadSignPlaceSuggestions() {
        guard let session, let workspace = tripWorkspace, !workspace.isHistorical else { signPlaceSuggestions = [:]; return }
        let tripID = workspace.revision.trip.id
        Task { [weak self] in
            let suggestions = (try? await session.signPlaceSuggestions(tripID: tripID)) ?? [:]
            guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
            self.signPlaceSuggestions = suggestions
        }
    }

    /// The owner takes the place the sign names, for the photo or for its whole block: it becomes the
    /// photos' own place (as 위치 고치기 saves it) in one ⌘Z step, and the route of their day is
    /// recalculated. Undone, the photos are unplaced again and the suggestion comes back.
    func acceptSignPlace(_ suggestion: SignPlaceSuggestion, wholeBlock: Bool = false, undoManager: UndoManager?) {
        guard let session else { return }
        let ids = wholeBlock ? suggestion.block : [suggestion.photoID]
        Task { [weak self] in
            do {
                let places = try await session.signPlaceSettings(suggestion, photoIDs: ids)
                guard let self else { return }
                self.signPlaceSuggestions[suggestion.photoID] = nil
                self.setPhotoPlaces(places, name: "간판 장소 쓰기", undoManager: undoManager) { [weak self] in
                    self?.status = ids.count > 1 ? String(localized: "사진 \(String(describing: ids.count))장에 ‘\(String(describing: suggestion.match.name))’ 저장 · 원본 GPS와 사진은 그대로 유지")
                        : String(localized: "‘\(String(describing: suggestion.match.name))’ 저장 · 원본 GPS와 사진은 그대로 유지")
                }
            } catch { self?.reportOnStatusLine("간판 글자로 찾은 장소를 저장하지 못했습니다", error) }
        }
    }

    /// [×]: the sign's place is not offered for this photo again; ⌘Z offers it again.
    func dismissSignPlace(_ suggestion: SignPlaceSuggestion, undoManager: UndoManager?) {
        answerSignPlace(suggestion, dismissed: true, undoManager: undoManager ?? NSApp.keyWindow?.undoManager)
    }
    private func answerSignPlace(_ suggestion: SignPlaceSuggestion, dismissed: Bool, undoManager undo: UndoManager?) {
        guard let session else { return }
        if dismissed { signPlaceSuggestions[suggestion.photoID] = nil }
        undo?.registerUndo(withTarget: self) { store in
            guard store.session === session else { return }
            store.answerSignPlace(suggestion, dismissed: !dismissed, undoManager: undo)
        }
        undo?.setActionName(String(localized: "제안 지우기"))
        enqueueEdit(failure: "간판 추정을 거두지 못했습니다", outcome: EditWriteOutcome(), unless: nil) { [weak self] in
            // The photo the sign placed stands where the photos around it say again (or back at the sign).
            defer { if self?.signPlacedPhotos[suggestion.photoID] != nil || !dismissed { self?.reloadPhotoPlacements() } else { self?.reloadSignPlaceSuggestions() } }
            if dismissed { try await session.dismissSignPlace(suggestion) } else { try await session.reopenSignPlace(suggestion) }
        }
    }
}
