import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Typing in one field is one undo step: a sentence goes in one ⌘Z, not one per keystroke.
@Suite(.serialized) @MainActor struct JournalTypingUndoTests {
    @MainActor private func draftWithNote() async throws -> (JournalEditorDraft, UUID, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-typing-undo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let workspace = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let draft = try JournalEditorDraft(workspace)
        try draft.enableNotebook()
        let note = JournalCell(kind: .note)
        try draft.editNotebook(undoManager: nil, name: "글 추가") { try $0.insert(note, at: $0.cells.count) }
        return (draft, note.id, root)
    }
    /// One keystroke as the app sends it: its own pass of the run loop, whose undo group (opened by a
    /// registration only) closes when the pass ends.
    private func type(_ value: String, in id: UUID, title: Bool = false, draft: JournalEditorDraft, undo: UndoManager) throws {
        var cell = try #require(draft.notebookEditingCells.first { $0.id == id })
        if title { cell.title = value } else { cell.text = value }
        var failure: Error?
        event(undo) { do { try draft.updateNotebookCell(cell, undoManager: undo) } catch { failure = error } }
        if let failure { throw failure }
    }
    /// Runs `work` in a pass of the main run loop, which closes the undo group it opened as the pass ends.
    private func event(_ undo: UndoManager, _ work: @escaping @MainActor () -> Void) {
        var done = false
        RunLoop.main.perform { MainActor.assumeIsolated { work(); done = true } }
        for _ in 0..<20 where !done || undo.groupingLevel > 0 { RunLoop.main.run(mode: .default, before: .now + 0.01) }
    }
    private func manager() -> UndoManager { UndoManager() }
    private func text(_ draft: JournalEditorDraft, _ id: UUID) -> String? { draft.notebookEditingCells.first { $0.id == id }?.text }

    @Test @MainActor func aSentenceTypedGoesInOneUndo() async throws {
        let (draft, id, root) = try await draftWithNote()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = manager()
        // Hangul composition sends every intermediate syllable as a change of the text.
        for value in ["ㅂ", "바", "바ㄷ", "바다", "바다 ", "바다 ㅂ", "바다 보", "바다 봄"] { try type(value, in: id, draft: draft, undo: undo) }
        #expect(text(draft, id) == "바다 봄")
        undo.undo()
        #expect(text(draft, id) == "")
        #expect(!undo.canUndo)
        undo.redo()
        #expect(text(draft, id) == "바다 봄")
    }

    @Test @MainActor func leavingTheFieldStartsANewStep() async throws {
        let (draft, id, root) = try await draftWithNote()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = manager()
        for value in ["아", "아침"] { try type(value, in: id, draft: draft, undo: undo) }
        draft.endTyping()
        for value in ["아침 산책"] { try type(value, in: id, draft: draft, undo: undo) }
        undo.undo()
        #expect(text(draft, id) == "아침")
        undo.undo()
        #expect(text(draft, id) == "")
    }

    @Test @MainActor func theTitleAndTheTextAreSeparateSteps() async throws {
        let (draft, id, root) = try await draftWithNote()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = manager()
        try type("항구", in: id, title: true, draft: draft, undo: undo)
        try type("배", in: id, draft: draft, undo: undo)
        try type("배를 탔다", in: id, draft: draft, undo: undo)
        undo.undo()
        #expect(text(draft, id) == "")
        #expect(draft.notebookEditingCells.first { $0.id == id }?.title == "항구")
        undo.undo()
        #expect(draft.notebookEditingCells.first { $0.id == id }?.title == "")
    }

    @Test @MainActor func typingAfterAnUndoIsANewStep() async throws {
        let (draft, id, root) = try await draftWithNote()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = manager()
        try type("비", in: id, draft: draft, undo: undo)
        try type("비가", in: id, draft: draft, undo: undo)
        undo.undo()
        try type("눈", in: id, draft: draft, undo: undo)
        try type("눈이", in: id, draft: draft, undo: undo)
        #expect(!undo.canRedo)
        undo.undo()
        #expect(text(draft, id) == "")
    }

    @Test @MainActor func anotherActionBetweenKeystrokesStartsANewStep() async throws {
        let (draft, id, root) = try await draftWithNote()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = manager()
        try type("가", in: id, draft: draft, undo: undo)
        try type("가나", in: id, draft: draft, undo: undo)
        var otherUndone = false
        event(undo) {
            undo.registerUndo(withTarget: root as NSURL) { _ in otherUndone = true }
            undo.setActionName("사진 이동")
        }
        try type("가나다", in: id, draft: draft, undo: undo)
        undo.undo()
        #expect(text(draft, id) == "가나")
        undo.undo()
        #expect(otherUndone)
        undo.undo()
        #expect(text(draft, id) == "")
    }

    /// 한 곳으로 모으기 / 나눠 보기 and 앱 판단으로 되돌리기 on the opened group are one ⌘Z each, and the
    /// first ⌘Z after gathering the app's own group dissolves the block made for it. Synthetic photos.
    @Test @MainActor func howTheMapShowsABundleIsOneUndoStep() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-placement-undo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let base = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let ids = (0..<4).map { _ in UUID() }
        let times = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, start.addingTimeInterval(36_000 + Double($0.offset) * 60)) })
        let moments = ids.map { TripPhotoMoment(photoID: $0, time: times[$0], coordinate: nil, locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil) }
        let old = base.revision
        let sources = JournalSources(version: old.sources.version, tripRevisionID: old.sources.tripRevisionID, tripTitle: old.sources.tripTitle,
            photos: moments, knowledge: [], visits: [], routes: [])
        let group = JournalCell(kind: .photoGroup, title: "10:00", photoIDs: ids, coverPhotoID: ids[0], origin: .sourceDraft)
        let revision = JournalRevision(id: old.id, journalID: old.journalID, title: old.title, narrative: "", photoIDs: ids, knowledgeIDs: [],
            visitIDs: [], routeIDs: [], sources: sources, sourceSignature: old.sourceSignature, aiReferences: nil, cells: [group],
            origin: old.origin, createdAt: old.createdAt, supersedesID: nil, restoredFromID: nil)
        let draft = try JournalEditorDraft(JournalWorkspace(day: base.day, revision: revision, history: [revision], isSourceStale: false, retainedReferenceCount: 0))
        let photoDay = JournalPhotoDay(photoIDs: ids, groups: [ids], times: times)
        let undo = manager()
        func place(_ placement: JournalCell.MapPlacement?, _ name: String) throws {
            var failure: Error?
            event(undo) {
                do { try draft.editNotebook(undoManager: undo, name: name) { try $0.setMapPlacement(placement, forRunHolding: ids[1], in: photoDay) } }
                catch { failure = error }
            }
            if let failure { throw failure }
        }
        func placement() -> JournalCell.MapPlacement?? {
            draft.notebookEditingCells.first { JournalPhotoRuns.isRun($0) && $0.origin == .human }.map(\.mapPlacement)
        }
        let before = draft.notebookEditingCells
        try place(.at(photoID: ids[2]), "한 곳으로 모으기")
        #expect(placement() == .some(.at(photoID: ids[2])))
        try place(nil, "앱 판단으로 되돌리기")
        #expect(placement() == .some(nil))
        // One ⌘Z each: the reset, then the gathering together with the block made for it.
        undo.undo()
        #expect(placement() == .some(.at(photoID: ids[2])))
        undo.undo()
        #expect(draft.notebookEditingCells == before && placement() == nil)
        #expect(!undo.canUndo)
        undo.redo()
        #expect(placement() == .some(.at(photoID: ids[2])))
    }
}
