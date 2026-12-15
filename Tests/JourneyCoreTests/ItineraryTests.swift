import Foundation
import Testing
@testable import JourneyCore

struct ItineraryTests {
    static func date(_ value: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: value)) }
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, TripRevision, KnowledgeEntry) {
        let session = try LibrarySession.create(at: fixture.library, title: "Future plan")
        let trip = try await session.saveTrip(title: "다가오는 합성 여행", start: Self.date("2027-05-01T00:00:00Z"), end: Self.date("2027-05-03T23:59:00Z"), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let capture = try await session.captureKnowledge(title: "합성 박물관 조사", text: "예약 전 조사 원문", sourceURL: "https://example.org/museum")
        let first = try #require(try await session.knowledgeSnapshot().items().first)
        _ = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: first.revision.id, title: first.revision.title, notes: "", classification: .researched, tripID: trip.trip.id, day: "2027-05-01", place: "합성 박물관", reason: "Planning fixture")
        let entry = try #require(try await session.knowledgeSnapshot().items().first)
        return (session, trip, entry)
    }
    @Test func multiDayPlanResearchTransportAndReservationPersistWithoutCreatingObservedHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, entry) = try await setup(fixture)
        let notes = "직접 작성한 예약 메모\n확인번호는 합성입니다.  "
        let place = ItineraryItemDraft(day: "2027-05-01", kind: .place, title: "박물관 후보", place: "합성 박물관", start: try Self.date("2027-05-01T10:00:00Z"), end: try Self.date("2027-05-01T11:30:00Z"), knowledgeIDs: [entry.id])
        let transport = ItineraryItemDraft(day: "2027-05-01", kind: .transport, title: "밤 기차 후보", start: try Self.date("2027-05-01T23:00:00Z"), end: try Self.date("2027-05-02T01:00:00Z"), notes: "시간표 확인 전")
        let reservation = ItineraryItemDraft(day: "2027-05-02", kind: .reservation, title: "합성 숙소 예약 메모", notes: notes)
        let optional = ItineraryItemDraft(day: "2027-05-02", kind: .place, title: "시간이 남으면 산책", isOptional: true)
        let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [place, transport, reservation, optional])
        let reopened = try LibrarySession.open(at: fixture.library)
        let workspace = try await reopened.itineraryWorkspace(tripID: trip.trip.id)
        let current = try #require(workspace.revision)
        #expect(current.id == saved.id && current.items.map(\.id) == [place.id, transport.id, reservation.id, optional.id])
        #expect(current.items[2].draft.notes == notes && current.items[3].draft.isOptional)
        #expect(current.items[0].knowledgeSources.first?.revisionID == entry.revision.id && current.items[0].knowledgeSources.first?.classification == .researched)
        #expect(!workspace.isTripStale && workspace.staleResearchIDs.isEmpty)
        let libraryState = try await reopened.snapshot(), temporal = try await reopened.temporalSnapshot()
        let tripState = try await reopened.tripSnapshot(), journals = try await reopened.journalSnapshot()
        #expect(libraryState.photos.isEmpty && temporal.points.isEmpty)
        #expect(tripState.analyses.isEmpty && tripState.reviews.isEmpty && journals.days.isEmpty)
    }
    @Test func competingEditsSourceChangesAndHistoricalRestoreKeepSeparatePlanHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, entry) = try await setup(fixture)
        let item = ItineraryItemDraft(day: "2027-05-01", kind: .place, title: "最初の候補", knowledgeIDs: [entry.id])
        let initial = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item])
        let other = try LibrarySession.open(at: fixture.library)
        _ = try await session.reviseKnowledge(itemID: entry.id, expectedRevisionID: entry.revision.id, title: "변경된 조사", notes: "", classification: .planned, tripID: trip.trip.id, reason: "Changed planning source")
        let stale = try await other.itineraryWorkspace(tripID: trip.trip.id)
        #expect(stale.staleResearchIDs == [entry.id] && stale.revision?.items.first?.knowledgeSources.first?.title == entry.revision.title)
        _ = try await session.saveTrip(id: trip.trip.id, title: "바뀐 여행 제목", start: trip.trip.start, end: trip.trip.end, timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).isTripStale)
        let changed = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: initial.id, items: [item])
        await #expect(throws: (any Error).self) { try await other.saveItinerary(tripID: trip.trip.id, expectedRevisionID: initial.id, items: []) }
        let restored = try await other.restoreItineraryRevision(revisionID: initial.id, expectedRevisionID: changed.id)
        #expect(restored.supersedesID == changed.id && restored.restoredFromID == initial.id && restored.items == initial.items)
        let workspace = try await session.itineraryWorkspace(tripID: trip.trip.id)
        #expect(workspace.history.count == 3 && workspace.isTripStale && workspace.staleResearchIDs == [entry.id])
    }
    @Test func invalidInputForeignResearchAndForcedFailureCreateNoPartialPlan() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, entry) = try await setup(fixture)
        let invalidCoordinate = try JSONDecoder().decode(GeoCoordinate.self, from: Data("{\"latitude\":100,\"longitude\":0}".utf8))
        let invalid: [ItineraryItemDraft] = [
            .init(day: "2027-02-30", kind: .place, title: "bad day"), .init(day: "2027-04-30", kind: .note, title: "outside"),
            .init(day: "2027-05-01", kind: .place, title: " "), .init(day: "2027-05-01", kind: .place, title: "bad coordinate", coordinate: invalidCoordinate),
            .init(day: "2027-05-01", kind: .place, title: "half window", start: try Self.date("2027-05-01T10:00:00Z")),
            .init(day: "2027-05-01", kind: .place, title: "wrong start day", start: try Self.date("2027-05-02T10:00:00Z"), end: try Self.date("2027-05-02T11:00:00Z")),
            .init(day: "2027-05-01", kind: .place, title: "reverse time", start: try Self.date("2027-05-01T12:00:00Z"), end: try Self.date("2027-05-01T11:00:00Z")),
            .init(day: "2027-05-03", kind: .transport, title: "outside trip end", start: try Self.date("2027-05-03T23:00:00Z"), end: try Self.date("2027-05-04T01:00:00Z")),
            .init(day: "2027-05-01", kind: .note, title: "too long", notes: String(repeating: "a", count: 1_048_577)),
            .init(day: "2027-05-01", kind: .note, title: "foreign research", knowledgeIDs: [UUID()]),
            .init(day: "2027-05-01", kind: .note, title: "duplicate research", knowledgeIDs: [entry.id, entry.id])
        ]
        for item in invalid { await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item]) } }
        let valid = ItineraryItemDraft(day: "2027-05-01", kind: .place, title: "Valid", knowledgeIDs: [entry.id])
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [valid, valid]) }
        let oversized = (0..<4).map { _ in ItineraryItemDraft(day: "2027-05-01", kind: .note, title: "bounded item, excessive total", notes: String(repeating: "a", count: 1_048_576)) }
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: oversized) }
        _ = try await session.reviseKnowledge(itemID: entry.id, expectedRevisionID: entry.revision.id, title: entry.revision.title, notes: "", classification: .researched, tripID: trip.trip.id, archived: true, reason: "Archived source")
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [valid]) }
        let otherTrip = try await session.saveTrip(title: "Other plan", start: trip.trip.start, end: trip.trip.end, timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let archived = try #require(try await session.knowledgeSnapshot().items(includeArchived: true).first)
        _ = try await session.reviseKnowledge(itemID: entry.id, expectedRevisionID: archived.revision.id, title: entry.revision.title, notes: "", classification: .researched, tripID: otherTrip.trip.id, archived: false, reason: "Different trip source")
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [valid]) }
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).history.isEmpty)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER itinerary_fail BEFORE INSERT ON entities WHEN NEW.kind='itineraryRevision' BEGIN SELECT RAISE(ABORT,'authored failure'); END")
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: []) }
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).history.isEmpty)
    }
    @Test func scheduledInstantsRespectDSTDayLengthAndSkippedCivilDays() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Plan calendar")
        for (day, start, end, a, b, length) in [
            ("2026-03-08", "2026-03-08T05:00:00Z", "2026-03-09T04:00:00Z", "2026-03-08T06:30:00Z", "2026-03-08T07:30:00Z", 23),
            ("2026-11-01", "2026-11-01T04:00:00Z", "2026-11-02T05:00:00Z", "2026-11-01T05:30:00Z", "2026-11-01T06:30:00Z", 25)
        ] {
            let trip = try await session.saveTrip(title: "DST fixture", start: Self.date(start), end: Self.date(end), timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
            let item = ItineraryItemDraft(day: day, kind: .transport, title: "Unambiguous absolute instants", start: try Self.date(a), end: try Self.date(b))
            let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item])
            #expect(try CivilDay.interval(day, zoneID: trip.trip.timeZoneID).duration == Double(length * 3600))
            let savedStart = try #require(saved.items.first?.draft.start), savedEnd = try #require(saved.items.first?.draft.end)
            #expect(savedEnd.timeIntervalSince(savedStart) == 3600)
        }
        let apia = try await session.saveTrip(title: "Skipped day", start: Self.date("2011-12-29T10:00:00Z"), end: Self.date("2011-12-31T10:00:00Z"), timeZoneID: "Pacific/Apia", photoIDs: [], evidenceSourceIDs: [])
        let skipped = ItineraryItemDraft(day: "2011-12-30", kind: .note, title: "Never existed locally")
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: apia.trip.id, expectedRevisionID: nil, items: [skipped]) }
    }
}
