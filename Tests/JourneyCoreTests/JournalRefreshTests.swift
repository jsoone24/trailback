import Foundation
import Testing
@testable import JourneyCore

struct JournalRefreshTests {
    @Test func explicitRefreshKeepsHumanWordsAndSelectedHistoricalSourcesWhileAddingNewChoices() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, item, photo, _, day) = try await JournalTests().setup(fixture)
        let initial = try await session.startJournalDay(tripID: trip, day: day)
        let originalSource = try #require(initial.revision.sources.knowledge.first)
        let written = try await session.saveJournalDay(journalID: initial.day.id, expectedRevisionID: initial.revision.id, title: "내 글", narrative: "고유한 직접 작성 문장\n  ", photoIDs: [photo], knowledgeIDs: [item], visitIDs: [])
        let entry = try #require(try await session.knowledgeSnapshot().items().first)
        _ = try await session.reviseKnowledge(itemID: item, expectedRevisionID: entry.revision.id, title: "새 조사 제목", notes: "후속 조사", classification: .researched, tripID: trip, day: day, place: "바뀐 장소", reason: "New source fixture")
        let added = try await session.captureKnowledge(title: "추가한 자료", text: "추가 원문", sourceURL: nil)
        let addedEntry = try #require(try await session.knowledgeSnapshot().items().first { $0.id == added.id })
        _ = try await session.reviseKnowledge(itemID: added.id, expectedRevisionID: addedEntry.revision.id, title: "추가한 자료", notes: "", classification: .planned, tripID: trip, day: day, place: "합성 장소", reason: "Additional journal choice")
        _ = try await session.correctClock(photoIDs: [photo], parameters: ClockParameters(offsetSeconds: 3 * 86400), reason: "Move selected photo outside day")
        let preview = try await session.previewJournalSourceRefresh(journalID: initial.day.id)
        #expect(preview.expectedRevisionID == written.id && preview.retainedReferenceCount == 2 && preview.currentSources.photos.isEmpty)
        let refreshed = try await session.refreshJournalSources(journalID: initial.day.id, expectedRevisionID: preview.expectedRevisionID, expectedSourceSignature: preview.sourceSignature)
        #expect(refreshed.narrative == written.narrative && refreshed.title == written.title && refreshed.photoIDs == written.photoIDs)
        #expect(refreshed.knowledgeIDs == [item] && refreshed.sources.knowledge.first(where: { $0.id == item }) == originalSource)
        #expect(refreshed.sources.knowledge.contains { $0.id == added.id } && refreshed.origin == .sourceRefresh)
        let reopened = try LibrarySession.open(at: fixture.library)
        let workspace = try await reopened.journalWorkspace(journalID: initial.day.id)
        #expect(!workspace.isSourceStale && workspace.retainedReferenceCount == 2 && workspace.history.count == 3)
        let picked = try await reopened.saveJournalDay(journalID: initial.day.id, expectedRevisionID: refreshed.id, title: refreshed.title, narrative: refreshed.narrative, photoIDs: [photo], knowledgeIDs: [item, added.id], visitIDs: [])
        #expect(try await reopened.journalWorkspace(journalID: initial.day.id).isSourceStale == false)
        _ = try await reopened.restoreJournalRevision(revisionID: written.id, expectedRevisionID: picked.id)
        #expect(try await reopened.journalWorkspace(journalID: initial.day.id).isSourceStale)
    }
    @Test func refreshRejectsSourceRaceStaleEditorAndFailedWriteWithoutPartialRevision() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, item, _, _, day) = try await JournalTests().setup(fixture)
        let initial = try await session.startJournalDay(tripID: trip, day: day)
        let preview = try await session.previewJournalSourceRefresh(journalID: initial.day.id)
        let entry = try #require(try await session.knowledgeSnapshot().items().first)
        _ = try await session.reviseKnowledge(itemID: item, expectedRevisionID: entry.revision.id, title: "변경된 자료", notes: "", classification: .researched, tripID: trip, day: day, reason: "Race fixture")
        await #expect(throws: (any Error).self) { try await session.refreshJournalSources(journalID: initial.day.id, expectedRevisionID: initial.revision.id, expectedSourceSignature: preview.sourceSignature) }
        let current = try await session.previewJournalSourceRefresh(journalID: initial.day.id)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER refresh_fail BEFORE INSERT ON entities WHEN NEW.kind='journalRevision' BEGIN SELECT RAISE(ABORT,'authored failure'); END")
        await #expect(throws: (any Error).self) { try await session.refreshJournalSources(journalID: initial.day.id, expectedRevisionID: current.expectedRevisionID, expectedSourceSignature: current.sourceSignature) }
        try db.execute("DROP TRIGGER refresh_fail")
        #expect(try await session.journalWorkspace(journalID: initial.day.id).history.count == 1)
        _ = try await session.saveJournalDay(journalID: initial.day.id, expectedRevisionID: initial.revision.id, title: "Another edit", narrative: "최신 글", photoIDs: [], knowledgeIDs: [], visitIDs: [])
        await #expect(throws: (any Error).self) { try await session.refreshJournalSources(journalID: initial.day.id, expectedRevisionID: current.expectedRevisionID, expectedSourceSignature: current.sourceSignature) }
        #expect(try await session.journalWorkspace(journalID: initial.day.id).history.count == 2)
    }
}
