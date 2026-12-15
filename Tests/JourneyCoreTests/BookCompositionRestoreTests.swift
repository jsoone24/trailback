import Foundation
import Testing
@testable import JourneyCore

struct BookCompositionRestoreTests {
    private func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID, UUID, BookCompositionRevision, BookCompositionRevision) {
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let first = try await session.startJournalDay(tripID: trip, day: day)
        let second = try await session.startJournalDay(tripID: trip, day: "2026-06-15")
        let caption = try BookPhotoCaption(journalID: first.day.id, photoID: photo, text: "처음 쓴 사진 설명")
        let old = try BookComposition(title: "처음 만든 사진 책", layout: .photobook, includesMap: false,
            orderedJournalIDs: [second.day.id, first.day.id], selectedJournalIDs: [first.day.id], captions: [caption])
        let saved = try await session.saveBookComposition(tripID: trip, expectedRevisionID: nil, composition: old)
        let changed = try BookComposition(title: "글 중심 새 구성", layout: .journal, includesMap: true,
            orderedJournalIDs: [first.day.id, second.day.id], selectedJournalIDs: [first.day.id, second.day.id])
        let latest = try await session.saveBookComposition(tripID: trip, expectedRevisionID: saved.id, composition: changed)
        return (session, trip, photo, saved, latest)
    }

    @Test func restoringEarlierCompositionAppendsExactValuesAndPreservesJournalOriginalAndBackup() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, photo, old, latest) = try await setup(fixture)
        let journals = try await session.journalSnapshot()
        let original = try await session.originalURL(for: photo), hash = try FileDigest.sha256(of: original)
        let restored = try await session.restoreBookComposition(tripID: trip, expectedRevisionID: latest.id, revisionID: old.id)
        #expect(restored.composition == old.composition && restored.supersedesID == latest.id)
        #expect(restored.id != old.id && restored.id != latest.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.bookCompositionHistory(tripID: trip) == [old, latest, restored])
        let after = try await reopened.journalSnapshot()
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        for (before, retained) in zip(journals.revisions, after.revisions) { #expect(try encoder.encode(before) == encoder.encode(retained)) }
        #expect(after.revisions.count == journals.revisions.count)
        #expect(try FileDigest.sha256(of: original) == hash)
        let backupURL = fixture.root.appendingPathComponent("RestoredBook.journeylibrary")
        try await reopened.backup(to: backupURL)
        #expect(try await LibrarySession.open(at: backupURL).bookCompositionHistory(tripID: trip) == [old, latest, restored])
        #expect(try await reopened.restoreBookComposition(tripID: trip, expectedRevisionID: restored.id, revisionID: old.id) == restored)
        #expect(try await reopened.bookCompositionHistory(tripID: trip).count == 3)
    }

    @Test func staleMissingForeignAndCancelledRestoresLeaveCurrentDraftHistoryIntact() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, old, latest) = try await setup(fixture)
        let other = try await session.saveTrip(title: "Other generated trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let foreign = try await session.saveBookComposition(tripID: other.trip.id, expectedRevisionID: nil, composition: BookComposition(title: "Other book", layout: .journal, includesMap: false, orderedJournalIDs: [], selectedJournalIDs: []))
        await #expect(throws: (any Error).self) { try await session.restoreBookComposition(tripID: trip, expectedRevisionID: old.id, revisionID: old.id) }
        for target in [UUID(), foreign.id] {
            await #expect(throws: (any Error).self) { try await session.restoreBookComposition(tripID: trip, expectedRevisionID: latest.id, revisionID: target) }
        }
        let cancelled = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await session.restoreBookComposition(tripID: trip, expectedRevisionID: latest.id, revisionID: old.id) }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await session.bookCompositionHistory(tripID: trip) == [old, latest])
    }

    @Test func failedRestoreRollsBackAndCanRetryWithoutLosingTheCurrentComposition() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, old, latest) = try await setup(fixture)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("CREATE TRIGGER reject_book_restore BEFORE INSERT ON entities WHEN NEW.kind='bookCompositionRevision' BEGIN SELECT RAISE(ABORT,'generated failure'); END")
        await #expect(throws: (any Error).self) { try await session.restoreBookComposition(tripID: trip, expectedRevisionID: latest.id, revisionID: old.id) }
        #expect(try await session.bookCompositionHistory(tripID: trip) == [old, latest])
        try database.execute("DROP TRIGGER reject_book_restore")
        #expect(try await session.restoreBookComposition(tripID: trip, expectedRevisionID: latest.id, revisionID: old.id).composition == old.composition)
    }
    @Test func competingConnectionsRestoreOnlyOneChosenVersionAtTheExpectedBase() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, old, middle) = try await setup(fixture)
        let current = try await session.saveBookComposition(tripID: trip, expectedRevisionID: middle.id,
            composition: BookComposition(title: "Third composition", layout: .journal, includesMap: false, orderedJournalIDs: [], selectedJournalIDs: []))
        let other = try LibrarySession.open(at: fixture.library)
        let a = Task { do { _ = try await session.restoreBookComposition(tripID: trip, expectedRevisionID: current.id, revisionID: old.id); return true } catch { return false } }
        let b = Task { do { _ = try await other.restoreBookComposition(tripID: trip, expectedRevisionID: current.id, revisionID: middle.id); return true } catch { return false } }
        let wins = await [a.value, b.value]
        #expect(wins.filter { $0 }.count == 1)
        let history = try await session.bookCompositionHistory(tripID: trip)
        #expect(history.count == 4 && Array(history.prefix(3)) == [old, middle, current])
        #expect(history.last?.supersedesID == current.id)
    }

    @Test func preservedDraftCanAppendAtExplicitlyReviewedLatestBaseWithoutDiscardingOtherWriter() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, old, base) = try await setup(fixture)
        let other = try LibrarySession.open(at: fixture.library)
        let concurrent = try await other.saveBookComposition(tripID: trip, expectedRevisionID: base.id,
            composition: BookComposition(title: "Other writer", layout: .journal, includesMap: false, orderedJournalIDs: [], selectedJournalIDs: []))
        let humanDraft = try BookComposition(title: "Preserved draft", layout: .photobook, includesMap: true,
            orderedJournalIDs: old.composition.orderedJournalIDs, selectedJournalIDs: old.composition.selectedJournalIDs, captions: old.composition.captions)
        await #expect(throws: (any Error).self) { try await session.saveBookComposition(tripID: trip, expectedRevisionID: base.id, composition: humanDraft) }
        let reviewedLatest = try #require(try await session.bookCompositionHistory(tripID: trip).last)
        let savedDraft = try await session.saveBookComposition(tripID: trip, expectedRevisionID: reviewedLatest.id, composition: humanDraft)
        #expect(savedDraft.composition == humanDraft && savedDraft.supersedesID == concurrent.id)
        #expect(try await session.bookCompositionHistory(tripID: trip) == [old, base, concurrent, savedDraft])
        await #expect(throws: (any Error).self) { try await other.saveBookComposition(tripID: trip, expectedRevisionID: reviewedLatest.id, composition: humanDraft) }
    }

    @Test func aCompositionKeepsAsManyCaptionsAsOneBookPrints() throws {
        let day = UUID()
        func captions(_ count: Int) throws -> [BookPhotoCaption] {
            try (0..<count).map { _ in try BookPhotoCaption(journalID: day, photoID: UUID(), text: "설명") }
        }
        func compose(_ count: Int) throws -> BookComposition {
            try BookComposition(title: "긴 여행", layout: .journal, includesMap: false, orderedJournalIDs: [day],
                selectedJournalIDs: [day], captions: captions(count))
        }
        #expect(try compose(BookSnapshot.photoLimit).captions.count == BookSnapshot.photoLimit)
        #expect(throws: BookExportError.self) { try compose(BookSnapshot.photoLimit + 1) }
    }
}
