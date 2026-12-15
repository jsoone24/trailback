import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

struct JournalDraftSaveTests {
    @Test @MainActor func writingTypedWhileASaveRunsStaysUnsaved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-draft-save-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let workspace = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let draft = try JournalEditorDraft(workspace)

        draft.narrative = "첫 문장"
        let sent = draft.sentFields
        let saved = try await session.saveJournalDay(journalID: workspace.day.id, expectedRevisionID: draft.baseline.id, title: "하루",
            narrative: sent.narrative, photoIDs: sent.photoIDs, knowledgeIDs: sent.knowledgeIDs, visitIDs: sent.visitIDs)
        // The owner keeps typing before the save answers.
        draft.narrative = "첫 문장 그리고 둘째"
        draft.didSave(saved, sent: sent)

        #expect(draft.narrative == "첫 문장 그리고 둘째")
        #expect(draft.baseline.id == saved.id)
        #expect(draft.isDirty)
    }

    @Test @MainActor func aSaveWithNothingTypedMeanwhileLeavesTheDraftClean() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-draft-save-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let workspace = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let draft = try JournalEditorDraft(workspace)

        draft.title = "하루"
        draft.narrative = "한 문장"
        let sent = draft.sentFields
        let saved = try await session.saveJournalDay(journalID: workspace.day.id, expectedRevisionID: draft.baseline.id, title: sent.title,
            narrative: sent.narrative, photoIDs: sent.photoIDs, knowledgeIDs: sent.knowledgeIDs, visitIDs: sent.visitIDs)
        draft.didSave(saved, sent: sent)

        #expect(draft.narrative == "한 문장")
        #expect(!draft.isDirty)
    }
}
