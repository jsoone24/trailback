import SwiftUI
import AppKit
import JourneyCore

extension ArchiveStore {
    var hasUnsavedJournalEdits: Bool { journalRecoveryDraft?.isDirty == true }
    func resetJournal() {
        aiJournalState = nil; aiJournalSelectedJobID = nil; aiJournalNotice = ""; aiJournalError = ""
        aiJournalConsentDraft = nil; aiJournalReviewDraft = nil; aiJournalReferenceDraft = nil
        journalState = nil; journalWorkspace = nil; journalChapterRequestDayID = nil; journalDate = Date(); journalEditorDraft = nil; journalRecoveryDraft = nil
        journalNotice = ""; journalError = ""; journalWantsToQuit = false; showsJournalCloseConfirmation = false
        journalQuery = ""
    }
    func loadJournals() {
        guard let session else { return }
        if selectedTripID == nil { selectedTripID = trips.first?.trip.id }
        if let trip = trips.first(where: { $0.trip.id == selectedTripID }) { journalDate = trip.trip.start }
        perform {
            self.journalState = try await session.journalSnapshot()
            if let id = self.selectedTripID {
                let workspace = try await session.tripWorkspace(tripID: id)
                self.tripWorkspace = workspace
                await self.prepareRecallChronology(workspace)
            }
            self.aiJournalState = try await session.aiJournalSnapshot()
            if let record = self.journalState?.days.last(where: { $0.tripID == self.selectedTripID }) {
                let currentID = self.journalWorkspace.flatMap { $0.day.tripID == self.selectedTripID ? $0.day.id : nil } ?? record.id
                self.journalWorkspace = try await session.journalWorkspace(journalID: currentID)
                if let current = self.journalWorkspace { self.journalDate = JournalText.date(current.day.displayDate, zoneID: current.day.timeZoneID) ?? self.journalDate }
            }
        }
    }
    func journalTripChanged() {
        journalWorkspace = nil; journalNotice = ""; journalQuery = ""; journalError = ""
        if let trip = trips.first(where: { $0.trip.id == selectedTripID }) { journalDate = trip.trip.start }
    }
    func editJournal() {
        if let recovery = journalRecoveryDraft, recovery.isDirty { journalEditorDraft = recovery; return }
        guard let workspace = journalWorkspace else { return }
        do {let draft = try JournalEditorDraft(workspace); journalEditorDraft = draft; journalRecoveryDraft = draft; journalError = ""}
        catch {journalError=error.localizedDescription}
    }
    /// Unsaved writing is kept and shown where it is written: the trip's itinerary, on its day.
    func protectJournalEdits() -> Bool {
        guard hasUnsavedJournalEdits, let draft = journalRecoveryDraft else { return false }
        journalEditorDraft = draft; journalError = String(localized: "다른 보관함을 열거나 닫기 전에 작성 중인 하루 기록을 저장하거나 변경 내용을 버리고 닫으세요.")
        navigation = "trips"
        return true
    }
    /// Quitting saves unsaved writing without asking and then quits. Only writing that cannot be saved
    /// (a rejected field, a failed save) asks in the itinerary itself, in the day's pinned header; so does
    /// closing without quitting.
    func requestJournalClose(quit: Bool = false) {
        journalWantsToQuit = quit
        guard let draft = journalRecoveryDraft, draft.isDirty else {
            finishJournalClose(quit: quit); return
        }
        journalEditorDraft = draft
        navigation = "trips"
        // Longer work under way asks now instead of quitting by itself whenever that work ends.
        guard quit, !draft.hasInvalidNotebookEdits, !journalSavesWait else { showsJournalCloseConfirmation = true; return }
        closeWhenSaved(draft, quit: true)
    }
    /// Saves what is still unsaved in `draft` once the autosave under way has finished, then closes.
    /// Writing typed during that autosave is saved too. Another day opened meanwhile cancels the close.
    private func closeWhenSaved(_ draft: JournalEditorDraft, quit: Bool) {
        status = quit ? String(localized: "기록을 저장하고 종료합니다…") : String(localized: "기록을 저장하는 중…")
        Task { @MainActor [weak self] in
            while let self, self.journalSaving { try? await Task.sleep(for: .milliseconds(50)) }
            guard let self else { return }
            guard self.journalRecoveryDraft === draft, !quit || self.journalWantsToQuit else {
                self.journalWantsToQuit = false; return
            }
            if self.journalSavesWait { self.showsJournalCloseConfirmation = true; return }
            if draft.isDirty { self.saveJournalEditor(close: true) } else { self.finishJournalClose(quit: quit) }
        }
    }
    func discardJournalEdits() {
        let quit = journalWantsToQuit
        finishJournalClose(quit: quit)
    }
    private func finishJournalClose(quit: Bool) {
        journalWantsToQuit = false; showsJournalCloseConfirmation = false
        journalEditorDraft = nil; journalRecoveryDraft = nil; journalError = ""
        if quit { NSApp.terminate(nil) }
    }
    /// Returns once a day record can be written: work that may change day records (photos leaving the
    /// trip are taken out of them) has ended. Route work, which leaves day records alone, does not hold it.
    /// False when the library was closed or another opened meanwhile.
    func journalsWritable() async -> Bool {
        let session = self.session
        while journalSavesWait { try? await Task.sleep(for: .milliseconds(50)) }
        return session != nil && self.session === session
    }
    func saveJournalEditor(close: Bool = false) {
        guard let session, let draft = journalRecoveryDraft else { return }
        guard !draft.hasInvalidNotebookEdits else {
            journalError=String(localized: "빨간 테두리의 글을 고치면 저장합니다. 입력은 그대로 남아 있습니다.")
            return
        }
        // Work that may rewrite this record runs (photos leaving the trip are taken out of it): ⌘S, the
        // autosave and a close are taken now and saved once that work ends, on the record it left. The save
        // counts as under way meanwhile, so asking again does not queue a second one and whatever waits on
        // a save (another day opening, a close) waits for this one.
        if journalSavesWait {
            guard !journalSaving else { return }
            journalSaving = true
            status = String(localized: "진행 중인 작업이 끝나면 하루 기록을 저장합니다…")
            Task { @MainActor [weak self] in
                guard let self else { return }
                let writable = await self.journalsWritable()
                self.journalSaving = false
                guard writable, self.journalRecoveryDraft === draft else { return }
                if draft.isDirty { self.saveJournalEditor(close: close) }
                else if close || self.journalWantsToQuit { self.finishJournalClose(quit: self.journalWantsToQuit) }
            }
            return
        }
        // Each photo block of the owner's is saved as one run of the day's photos in capture order.
        if let times = runTimes(for: draft.day) { draft.normalizeRuns(times: times) }
        // A day record always has a title: one left empty takes the day's own.
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(tripWorkspace?.revision.trip.title ?? String(localized: "여행")) · \(draft.day.displayDate)" : draft.title
        // Writing in the itinerary saves as you go; that must not lock the window each time. Nor does a
        // save while a route is worked out, which leaves day records alone: it goes in after that step.
        let locks = (close || navigation != "trips") && !(isBusy && busyWorkSparesJournals)
        let save: (@escaping @MainActor () async throws -> Void) -> Void = locks ? { self.perform($0) } : { work in
            guard !self.journalSaving else { return }
            self.journalSaving = true
            Task { @MainActor in defer { self.journalSaving = false }; try? await work() }
        }
        let sent = draft.sentFields
        // The owner's photo blocks are stays on the map (`recallPhotoStays`): a block made, cut, merged,
        // moved, undone or placed otherwise moves its photos and the routes in and out of it, so the day
        // is worked out again once the record is saved.
        let blocks = { (cells: [JournalCell]) in
            cells.filter(JournalPhotoRuns.isRun).map { (photos: $0.photoIDs.sorted { $0.uuidString < $1.uuidString }, placement: $0.mapPlacement) }
        }
        let replaced: UUID? = draft.notebook.flatMap { notebook in
            let old = blocks(draft.baseline.cells ?? []), new = blocks(notebook.cells)
            return new.first { block in !old.contains { $0 == block } }?.photos.first ?? old.first { block in !new.contains { $0 == block } }?.photos.first
        }
        save {
            self.journalError = ""; self.activity = String(localized: "직접 쓴 하루 기록 저장 중…")
            do {
                let send = { () async throws -> JournalRevision in
                    if let notebook=draft.notebook {
                        return try await session.saveJournalNotebook(journalID:draft.day.id,expectedRevisionID:draft.baseline.id,title:title,notebook:notebook)
                    }
                    return try await session.saveJournalDay(journalID: draft.day.id, expectedRevisionID: draft.baseline.id, title: title,
                        narrative: draft.narrative, photoIDs: draft.photoIDs, knowledgeIDs: draft.knowledgeIDs, visitIDs: draft.visitIDs, routeIDs: draft.routeIDs, addingAIReviewIDs: draft.pendingAIReviewIDs)
                }
                let saved: JournalRevision, fields: JournalEditorDraft.SentFields
                do { saved = try await send(); fields = sent }
                catch JournalError.changed {
                    // Photos leaving the trip (or given back) rewrote this record while the save was on its
                    // way: the writing follows that revision and goes in on it, once.
                    guard try await self.followRewrittenRecord(draft, session: session) else { throw JournalError.changed }
                    fields = draft.sentFields
                    saved = try await send()
                }
                draft.didSave(saved, sent: fields)
                if let replaced { self.recalculateRoutes(of: [replaced]) }
                let quit = self.journalWantsToQuit
                self.journalNotice = String(localized: "직접 쓴 문장과 사진 순서를 저장했습니다."); self.status = String(localized: "하루 기록 저장 완료")
                // Only this record changed: what is shown follows the saved revision in memory, unless what
                // is held was not the revision this one follows.
                if let state = self.journalState, state.revision(for: draft.day.id)?.id == saved.supersedesID,
                   let workspace = self.journalWorkspace?.saving(saved) {
                    self.journalState = state.saving(saved); self.journalWorkspace = workspace
                } else {
                    do {
                        self.journalWorkspace = try await session.journalWorkspace(journalID: draft.day.id)
                        self.journalState = try await session.journalSnapshot()
                    } catch { self.journalNotice = String(localized: "기록은 저장됐지만 화면을 다시 불러오지 못했습니다. 보관함을 다시 열어 확인하세요.") }
                }
                if close || quit {
                    // Writing typed while this save ran is saved before closing.
                    if draft.isDirty { self.closeWhenSaved(draft, quit: quit) } else { self.finishJournalClose(quit: quit) }
                }
            } catch {
                // A save that failed on the way out asks what to do instead of quitting.
                if self.journalWantsToQuit { self.showsJournalCloseConfirmation = true }
                self.journalError = error.localizedDescription
            }
        }
    }
    /// After a save was refused because the record changed: when every revision written since the draft's
    /// own was written outside the editor (photos taken out of the record or given back to it), the draft
    /// follows the newest one, as `journalRecordsChanged` does, and true is returned. A record changed by
    /// other writing gives false, so that writing is never overwritten.
    private func followRewrittenRecord(_ draft: JournalEditorDraft, session: LibrarySession) async throws -> Bool {
        let state = try await session.journalSnapshot()
        guard journalRecoveryDraft === draft, let latest = state.revision(for: draft.day.id) else { return false }
        journalState = state
        guard latest.id != draft.baseline.id else { return true }
        let byID = Dictionary(state.revisions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var revision: JournalRevision? = latest
        while let current = revision, current.id != draft.baseline.id {
            guard current.origin != .humanEdit else { return false }
            revision = current.supersedesID.flatMap { byID[$0] }
        }
        guard revision != nil else { return false }
        let before = Set(draft.baseline.photoIDs), now = Set(latest.photoIDs)
        draft.rebase(on: latest, removing: before.subtracting(now), adding: now.subtracting(before))
        if journalWorkspace?.day.id == draft.day.id { journalWorkspace = try await session.journalWorkspace(journalID: draft.day.id) }
        return true
    }
}
