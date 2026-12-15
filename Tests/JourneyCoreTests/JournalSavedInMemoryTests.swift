import Foundation
import Testing
@testable import JourneyCore

/// After a save the app follows the saved revision in memory; that must be what reading the library gives.
struct JournalSavedInMemoryTests {
    @Test func theSnapshotAndWorkspaceFollowASaveAsAReadWould() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-journal-memory-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(2 * 86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let first = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let other = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-15")
        _ = try await session.saveJournalDay(journalID: other.day.id, expectedRevisionID: other.revision.id, title: "둘째 날",
            narrative: "", photoIDs: [], knowledgeIDs: [], visitIDs: [])
        let state = try await session.journalSnapshot()
        let workspace = try await session.journalWorkspace(journalID: first.day.id)

        var held = (state: state, workspace: workspace)
        for text in ["아침", "아침 산책"] {
            let saved = try await session.saveJournalDay(journalID: first.day.id, expectedRevisionID: held.workspace.revision.id, title: "첫날",
                narrative: text, photoIDs: [], knowledgeIDs: [], visitIDs: [])
            #expect(held.state.revision(for: first.day.id)?.id == saved.supersedesID)
            held = (held.state.saving(saved), try #require(held.workspace.saving(saved)))
        }

        let reread = try await session.journalSnapshot(), rereadWorkspace = try await session.journalWorkspace(journalID: first.day.id)
        #expect(held.state.revisions.map(\.id) == reread.revisions.map(\.id))
        for day in reread.days { #expect(held.state.revision(for: day.id)?.id == reread.revision(for: day.id)?.id) }
        #expect(held.workspace.revision.id == rereadWorkspace.revision.id)
        #expect(held.workspace.history.map(\.id) == rereadWorkspace.history.map(\.id))
        #expect(held.workspace.isSourceStale == rereadWorkspace.isSourceStale)
        #expect(held.workspace.retainedReferenceCount == rereadWorkspace.retainedReferenceCount)
    }
    /// A saved record opens from the snapshot the itinerary already holds, as reading the library gives it.
    @Test func aSavedRecordOpensFromTheSnapshotAsAReadWould() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, _, _, day) = try await JournalTests().setup(fixture)
        let state0 = try await session.journalSnapshot()
        #expect(state0.savedWorkspace(tripID: trip, day: day) == nil)
        let written = try await session.startJournalDay(tripID: trip, day: day)
        // A record of photos only, not yet laid out in blocks, still opens through the library.
        #expect(try await session.journalSnapshot().savedWorkspace(tripID: trip, day: day) == nil)
        let notebook = try JournalNotebook(cells: [.init(kind: .note, text: "메모")])
        _ = try await session.saveJournalNotebook(journalID: written.day.id, expectedRevisionID: written.revision.id, title: "하루", notebook: notebook)
        let state = try await session.journalSnapshot()
        let read = try await session.journalWorkspace(journalID: written.day.id)
        let held = state.savedWorkspace(tripID: trip, day: day)
        #expect(read.revision.cells != nil)
        let opened = try #require(held)
        #expect(opened.day.id == read.day.id)
        #expect(opened.revision.id == read.revision.id)
        #expect(opened.history.map(\.id) == read.history.map(\.id))
        #expect(state.savedWorkspace(tripID: UUID(), day: day) == nil)
    }
}
