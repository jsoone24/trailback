import Foundation
import Testing
@testable import JourneyCore

@Suite struct BookCompositionTests {
    @Test func orderedSubsetSurvivesReopenAndNewJournalDoesNotRewriteComposition() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Synthetic book order")
        let date = ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z")!
        let trip = try await session.saveTrip(title: "Synthetic three days", start: date, end: date.addingTimeInterval(3 * 86400 - 1), timeZoneID: "Etc/UTC", photoIDs: [], evidenceSourceIDs: [])
        let first = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let second = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-15")
        let settings = try BookComposition(title: "순서 검증", layout: .journal, includesMap: true,
            orderedJournalIDs: [second.day.id, first.day.id], selectedJournalIDs: [first.day.id])
        let saved = try await session.saveBookComposition(tripID: trip.trip.id, expectedRevisionID: nil, composition: settings)
        _ = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-16")
        let reopened = try LibrarySession.open(at: fixture.library)
        let loaded = try #require(try await reopened.bookCompositionHistory(tripID: trip.trip.id).last)
        #expect(loaded == saved && loaded.composition.orderedJournalIDs == [second.day.id, first.day.id])
        #expect(loaded.composition.chapterIDs == [first.day.id])
        let book = try await reopened.prepareBook(tripID: trip.trip.id, journalIDs: loaded.composition.chapterIDs,
            title: loaded.composition.title, layout: loaded.composition.layout, includesMap: loaded.composition.includesMap)
        #expect(book.chapters.map(\.id) == [first.day.id])
        let other = try await session.saveTrip(title: "Other trip", start: date, end: date.addingTimeInterval(86400), timeZoneID: "Etc/UTC", photoIDs: [], evidenceSourceIDs: [])
        await #expect(throws: (any Error).self) { try await session.saveBookComposition(tripID: other.trip.id, expectedRevisionID: nil, composition: settings) }
    }
    @Test func compositionPersistsWithoutChangingSavedJournalAndRejectsStaleWriter() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        let original = try await session.originalURL(for: photo)
        let digest = try FileDigest.sha256(of: original)
        let before = try await session.journalSnapshot()
        let settings = try BookComposition(title: "내 여행 & © 책  ", layout: .photobook, includesMap: false,
            orderedJournalIDs: [journal.day.id], selectedJournalIDs: [journal.day.id])
        let saved = try await session.saveBookComposition(tripID: trip, expectedRevisionID: nil, composition: settings)
        #expect(try await session.saveBookComposition(tripID: trip, expectedRevisionID: saved.id, composition: settings).id == saved.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.bookCompositionHistory(tripID: trip).last?.composition == settings)
        let unfinished = try BookComposition(title: "", layout: .journal, includesMap: true, orderedJournalIDs: [journal.day.id], selectedJournalIDs: [])
        let next = try await reopened.saveBookComposition(tripID: trip, expectedRevisionID: saved.id, composition: unfinished)
        #expect(next.supersedesID == saved.id)
        await #expect(throws: (any Error).self) { try await session.saveBookComposition(tripID: trip, expectedRevisionID: saved.id, composition: settings) }
        let history = try await reopened.bookCompositionHistory(tripID: trip)
        #expect(history.count == 2 && history.first?.composition == settings && history.last?.composition == unfinished)
        let after = try await reopened.journalSnapshot()
        #expect(after.revisions.map(\.id) == before.revisions.map(\.id))
        #expect(after.revisions.map(\.narrative) == before.revisions.map(\.narrative))
        #expect(after.revisions.map(\.photoIDs) == before.revisions.map(\.photoIDs))
        #expect(after.revisions.map(\.sources) == before.revisions.map(\.sources))
        #expect(try FileDigest.sha256(of: original) == digest)
        let foreign = try BookComposition(title: "Wrong day", layout: .journal, includesMap: false, orderedJournalIDs: [UUID()], selectedJournalIDs: [])
        await #expect(throws: (any Error).self) { try await reopened.saveBookComposition(tripID: trip, expectedRevisionID: next.id, composition: foreign) }
        #expect(try await reopened.bookCompositionHistory(tripID: trip).count == 2)
        let backupURL = fixture.root.appendingPathComponent("BookBackup.journeylibrary")
        try await reopened.backup(to: backupURL)
        let backup = try LibrarySession.open(at: backupURL)
        #expect(try await backup.bookCompositionHistory(tripID: trip) == history)
    }

    @Test func rejectsDuplicateForeignSelectionsAndOversizedDrafts() throws {
        let id = UUID()
        #expect(throws: (any Error).self) { try BookComposition(title: "", layout: .journal, includesMap: false, orderedJournalIDs: [id, id], selectedJournalIDs: []) }
        #expect(throws: (any Error).self) { try BookComposition(title: "", layout: .journal, includesMap: false, orderedJournalIDs: [id], selectedJournalIDs: [UUID()]) }
        #expect(throws: (any Error).self) { try BookComposition(title: String(repeating: "가", count: 534), layout: .journal, includesMap: false, orderedJournalIDs: [], selectedJournalIDs: []) }
        let valid = try BookComposition(title: "", layout: .journal, includesMap: false, orderedJournalIDs: [id], selectedJournalIDs: [])
        var encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
        encoded["orderedJournalIDs"] = [id.uuidString, id.uuidString]
        let invalid = try JSONSerialization.data(withJSONObject: encoded)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(BookComposition.self, from: invalid) }
    }
}
