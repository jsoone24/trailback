import Foundation
import Testing
@testable import JourneyCore

struct JournalTests {
    @Test func civilDayUsesTimezoneCalendarAcrossBothDSTBoundaries() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Day bounds")
        let spring = try await session.journalDayInterval("2026-03-08", zoneID: "America/New_York")
        let autumn = try await session.journalDayInterval("2026-11-01", zoneID: "America/New_York")
        #expect(spring.duration == 23 * 3600 && autumn.duration == 25 * 3600)
        await #expect(throws: (any Error).self) { try await session.journalDayInterval("2011-12-30", zoneID: "Pacific/Apia") }
    }
    @Test func curatedPhotoOrderSurvivesReopenAndDuplicateReferencesReject() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("First.jpg"); _ = try fixture.photo("Second.jpg")
        let session = try LibrarySession.create(at: fixture.library, title: "Photo order")
        _ = try await session.reference(folder: fixture.source)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "Photo day", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let day = String(ISO8601DateFormatter().string(from: TripTests.start).prefix(10))
        let first = try await session.startJournalDay(tripID: trip.trip.id, day: day)
        let order = Array(first.revision.sources.photos.map(\.photoID).reversed())
        #expect(order.count == 2)
        let saved = try await session.saveJournalDay(journalID: first.day.id, expectedRevisionID: first.revision.id, title: "Curated", narrative: "직접 고른 순서", photoIDs: order, knowledgeIDs: [], visitIDs: [])
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.journalWorkspace(journalID: first.day.id).revision.photoIDs == order)
        await #expect(throws: (any Error).self) { try await reopened.saveJournalDay(journalID: first.day.id, expectedRevisionID: saved.id, title: "Duplicate", narrative: "", photoIDs: [order[0], order[0]], knowledgeIDs: [], visitIDs: []) }
    }
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID, UUID, UUID, UUID, String) {
        let (session, item, trip, photo, analysis) = try await KnowledgeEvidenceTests().setup(fixture)
        let visit = try #require(analysis.visits.first)
        let review = try await session.reviewTripCandidate(tripID: trip, analysisID: analysis.id, candidateID: visit.id,
            decision: .accepted, title: "합성 머문 곳", reason: "Authored journal fixture")
        let entry = try #require(try await session.knowledgeSnapshot().items().first)
        let day = String(ISO8601DateFormatter().string(from: TripTests.start).prefix(10))
        _ = try await session.reviseKnowledge(itemID: item, expectedRevisionID: entry.revision.id, title: entry.revision.title, notes: "관련 조사", classification: .planned,
            tripID: trip, day: day, place: "합성 장소", reason: "Journal day source")
        return (session, trip, item, photo, review.id, day)
    }
    @Test func explicitDayStarterAndHumanDraftPersistWithOrderedSourceReferences() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, item, photo, visitReview, day) = try await setup(fixture)
        let initial = try await session.startJournalDay(tripID: trip, day: day)
        #expect(initial.revision.narrative.isEmpty)
        #expect(initial.revision.sources.photos.map(\.photoID) == [photo])
        #expect(initial.revision.sources.knowledge.first?.classification == .planned)
        #expect(initial.revision.sources.visits.first?.id == visitReview)
        #expect(try await session.startJournalDay(tripID: trip, day: day).day.id == initial.day.id)
        let text = "직접 쓴 합성 기억입니다.\n이 감정은 사용자가 작성했습니다.  "
        let saved = try await session.saveJournalDay(journalID: initial.day.id, expectedRevisionID: initial.revision.id,
            title: "내 하루", narrative: text, photoIDs: [photo], knowledgeIDs: [item], visitIDs: [visitReview])
        let reopened = try LibrarySession.open(at: fixture.library)
        let result = try await reopened.journalWorkspace(journalID: initial.day.id)
        #expect(result.revision.id == saved.id && result.revision.narrative == text)
        #expect(result.revision.photoIDs == [photo] && result.revision.knowledgeIDs == [item] && result.revision.visitIDs == [visitReview])
        #expect(!result.isSourceStale && result.history.count == 2)
        #expect(try await reopened.journalSnapshot().days.count == 1)
        await #expect(throws: (any Error).self) { try await reopened.saveJournalDay(journalID: initial.day.id, expectedRevisionID: initial.revision.id, title: "Stale edit", narrative: "", photoIDs: [], knowledgeIDs: [], visitIDs: []) }
    }
    @Test func changedEventsDoNotRewriteDraftOrBreakFrozenAssociationsAndRestoreAppends() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, item, photo, visitReview, day) = try await setup(fixture)
        let first = try await session.startJournalDay(tripID: trip, day: day)
        let written = try await session.saveJournalDay(journalID: first.day.id, expectedRevisionID: first.revision.id, title: "Saved day", narrative: "보존할 문장", photoIDs: [photo], knowledgeIDs: [item], visitIDs: [visitReview])
        let entry = try #require(try await session.knowledgeSnapshot().items().first)
        _ = try await session.reviseKnowledge(itemID: item, expectedRevisionID: entry.revision.id, title: "나중에 바뀐 자료 이름", notes: "수정", classification: .researched, tripID: trip, reason: "Changed source")
        _ = try await session.correctClock(photoIDs: [photo], parameters: ClockParameters(offsetSeconds: 120), reason: "Changed time fixture")
        let stale = try await session.journalWorkspace(journalID: first.day.id)
        #expect(stale.isSourceStale && stale.revision.id == written.id)
        #expect(stale.revision.sources == written.sources && stale.revision.narrative == "보존할 문장")
        let edited = try await session.saveJournalDay(journalID: first.day.id, expectedRevisionID: written.id, title: "Still editable", narrative: "원래 근거를 유지한 직접 편집", photoIDs: [photo], knowledgeIDs: [item], visitIDs: [visitReview])
        let restored = try await session.restoreJournalRevision(revisionID: written.id, expectedRevisionID: edited.id)
        #expect(restored.supersedesID == edited.id && restored.sources == written.sources && restored.photoIDs == [photo])
        #expect(try await session.journalWorkspace(journalID: first.day.id).history.count == 4)
    }
    @Test func invalidDaysForeignReferencesAndFailedCreationLeaveNoPartialJournal() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, _, _, day) = try await setup(fixture)
        for invalid in ["2026-04-31", "2026-3-08", "1900-01-01"] {
            await #expect(throws: (any Error).self) { try await session.startJournalDay(tripID: trip, day: invalid) }
        }
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER journal_fail BEFORE INSERT ON entities WHEN NEW.kind='journalRevision' BEGIN SELECT RAISE(ABORT,'authored failure'); END")
        await #expect(throws: (any Error).self) { try await session.startJournalDay(tripID: trip, day: day) }
        #expect(try await session.journalSnapshot().days.isEmpty)
        try db.execute("DROP TRIGGER journal_fail")
        let entry = try await session.startJournalDay(tripID: trip, day: day)
        await #expect(throws: (any Error).self) { try await session.saveJournalDay(journalID: entry.day.id, expectedRevisionID: entry.revision.id, title: "Foreign", narrative: "", photoIDs: [UUID()], knowledgeIDs: [], visitIDs: []) }
        #expect(try await session.journalWorkspace(journalID: entry.day.id).history.count == 1)
    }
}
