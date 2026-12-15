import Foundation
import Testing
@testable import JourneyCore

struct KnowledgeTests {
    @Test func capturesRemainExactWhileTripDayAndPlaceOrganizationPersists() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Research")
        let start = try #require(ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z"))
        let trip = try await session.saveTrip(title: "합성 여행", start: start, end: start.addingTimeInterval(172800), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
        let original = "  영업시간은 방문 전에 다시 확인\n출처에 적힌 원문  "
        let capture = try await session.captureKnowledge(title: "  여행 자료  ", text: original, sourceURL: "https://example.org/museum?q=1#hours")
        let entry = try #require(try await session.knowledgeSnapshot().items().first)
        let edit = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: entry.revision.id, title: "박물관 후보", notes: "둘째 날 검토", classification: .planned,
            tripID: trip.trip.id, day: "2026-06-15", place: "도심 박물관", coordinate: GeoCoordinate(latitude: 10, longitude: 20), reason: "직접 정리")
        let reopened = try LibrarySession.open(at: fixture.library)
        let state = try await reopened.knowledgeSnapshot()
        let found = try #require(state.items(tripID: trip.trip.id, day: "2026-06-15", place: "박물관", search: "영업시간", classification: .planned).first)
        #expect(found.capture.originalText == original && found.capture.originalTitle == "  여행 자료  ")
        #expect(found.capture.sourceURL == "https://example.org/museum?q=1#hours")
        #expect(found.revision.id == edit.id && found.revision.place == "도심 박물관")
        #expect(state.items(day: "2026-06-16").isEmpty)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).analysis == nil)
        #expect(try await reopened.temporalSnapshot().points.isEmpty)
    }

    @Test func archiveRestoreAndCompetingEditsAppendWithoutLosingOriginals() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Notes")
        let capture = try await session.captureKnowledge(title: "기억", text: "원래 메모")
        let initial = try #require(try await session.knowledgeSnapshot().items().first?.revision)
        let second = try LibrarySession.open(at: fixture.library)
        let edit = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: initial.id, title: "내가 남긴 기억", notes: "직접 경험했다고 적은 내용", classification: .experienced, reason: "사용자 직접 기록")
        await #expect(throws: (any Error).self) {
            try await second.reviseKnowledge(itemID: capture.id, expectedRevisionID: initial.id, title: "오래된 편집", notes: "", classification: .researched, reason: "stale")
        }
        let archived = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: edit.id, title: edit.title, notes: edit.notes, classification: edit.classification, archived: true, reason: "보관")
        #expect(try await second.knowledgeSnapshot().items().isEmpty)
        #expect(try await second.knowledgeSnapshot().items(includeArchived: true).count == 1)
        let restored = try await second.restoreKnowledge(revisionID: initial.id, expectedRevisionID: archived.id, reason: "첫 기록으로 복원")
        let state = try await session.knowledgeSnapshot()
        #expect(state.revisions.count == 4 && restored.supersedesID == archived.id)
        #expect(state.items().first?.capture.originalText == "원래 메모")
        #expect(state.items().first?.revision.classification == .researched)
    }

    @Test func unsafeLinksInvalidDaysAndUnboundReferencesAreRejected() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Validation")
        for url in ["javascript:alert(1)", "file:///private/tmp/note", "https://user:secret@example.org", "https://example.org/\nnext", "https://"] {
            await #expect(throws: (any Error).self) { try await session.captureKnowledge(title: "bad", text: "", sourceURL: url) }
        }
        await #expect(throws: (any Error).self) { try await session.captureKnowledge(title: "empty", text: " ") }
        let capture = try await session.captureKnowledge(title: "안전한 메모", text: "원문")
        let revision = try #require(try await session.knowledgeSnapshot().items().first?.revision)
        let start = try #require(ISO8601DateFormatter().date(from: "2026-03-08T05:00:00Z"))
        let trip = try await session.saveTrip(title: "DST fixture", start: start, end: start.addingTimeInterval(86400), timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        for day in ["2026-04-31", "2026-03-07", "2026-03-10", "2026-3-08"] {
            await #expect(throws: (any Error).self) {
                try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: revision.id, title: "invalid", notes: "", classification: .visited, tripID: trip.trip.id, day: day, reason: "manual")
            }
        }
        await #expect(throws: (any Error).self) {
            try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: revision.id, title: "invalid", notes: "", classification: .planned, tripID: UUID(), reason: "manual")
        }
        #expect(try await session.knowledgeSnapshot().revisions.count == 1)
        let valid = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: revision.id, title: "DST day", notes: "", classification: .researched, tripID: trip.trip.id, day: "2026-03-08", reason: "Synthetic DST boundary")
        #expect(valid.day == "2026-03-08")
    }

    @Test func failedInitialRevisionLeavesNoPartialCapture() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Atomic")
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER knowledge_fail BEFORE INSERT ON entities WHEN NEW.kind='knowledgeRevision' BEGIN SELECT RAISE(ABORT, 'authored failure'); END")
        await #expect(throws: (any Error).self) { try await session.captureKnowledge(title: "rollback", text: "원문") }
        #expect(try await session.knowledgeSnapshot().captures.isEmpty)
        #expect(try db.rows("SELECT payload FROM entities WHERE kind LIKE 'knowledge%'").isEmpty)
    }
}
