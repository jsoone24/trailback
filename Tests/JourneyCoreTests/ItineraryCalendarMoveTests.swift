import Foundation
import Testing
@testable import JourneyCore

struct ItineraryCalendarMoveTests {
    private func date(_ value: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: value)) }
    @Test func previewAndAtomicMoveRetainCivilTimesIDsOrderFrozenSourcesAndHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Calendar move")
        let trip = try await session.saveTrip(title: "Old", start: date("2026-06-14T00:00:00+09:00"), end: date("2026-06-16T23:59:59+09:00"), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
        let capture = try await session.captureKnowledge(title: "Frozen source", text: "Authored research", sourceURL: "https://example.org/fixture")
        let first = try #require(try await session.knowledgeSnapshot().items().first)
        let research = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: first.revision.id, title: "Frozen source", notes: "", classification: .researched, tripID: trip.trip.id, reason: "Fixture")
        let untimed = ItineraryItemDraft(day: "2026-06-14", kind: .note, title: "Untimed", notes: "Exact notes & ©\n  ", knowledgeIDs: [capture.id])
        let overnight = try ItineraryItemDraft(day: "2026-06-15", kind: .transport, title: "Overnight", place: "Authored place", coordinate: GeoCoordinate(latitude: 10, longitude: 20), start: date("2026-06-15T23:00:00+09:00"), end: date("2026-06-16T01:00:00+09:00"), isOptional: true)
        let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [overnight, untimed])
        _ = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: research.id, title: "Archived later", notes: "Changed", classification: .researched, tripID: trip.trip.id, archived: true, reason: "Fixture source change")
        let target = try await session.saveTrip(id: trip.trip.id, title: "New", start: date("2026-09-01T00:00:00-04:00"), end: date("2026-09-03T23:59:59-04:00"), timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        let proposal = try ItineraryCalendarMove(workspace: await session.itineraryWorkspace(tripID: trip.trip.id))
        #expect(proposal.canApply && proposal.entries.map(\.id) == saved.items.map(\.id))
        #expect(proposal.entries[0].after?.start == (try date("2026-09-02T23:00:00-04:00")))
        #expect(proposal.entries[0].after?.end == (try date("2026-09-03T01:00:00-04:00")))
        #expect(proposal.entries[1].after?.day == "2026-09-01" && proposal.entries[1].after?.start == nil)
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).history.count == 1)
        let moved = try await session.moveItineraryCalendar(tripID: trip.trip.id, expectedRevisionID: saved.id, expectedTripRevisionID: target.id)
        #expect(moved.origin == .calendarMove && moved.supersedesID == saved.id && moved.tripRevisionID == target.id)
        #expect(moved.items.map(\.id) == saved.items.map(\.id))
        #expect(moved.items[0].draft.coordinate == overnight.coordinate && moved.items[0].draft.isOptional)
        #expect(moved.items[1].draft.notes == untimed.notes && moved.items[1].knowledgeSources == saved.items[1].knowledgeSources)
        let reopened = try LibrarySession.open(at: fixture.library)
        let workspace = try await reopened.itineraryWorkspace(tripID: trip.trip.id)
        #expect(workspace.history.count == 2 && !workspace.isTripStale && workspace.staleResearchIDs == [capture.id])
        #expect(workspace.history[0] == saved && workspace.revision == moved)
        let backup = fixture.root.appendingPathComponent("Calendar backup.journeylibrary")
        try await reopened.backup(to: backup)
        let copy = try LibrarySession.open(at: backup)
        #expect(try await copy.itineraryWorkspace(tripID: trip.trip.id).revision == moved)
        #expect(try await reopened.temporalSnapshot().points.isEmpty)
        #expect(try await reopened.journalSnapshot().days.isEmpty)
        #expect(try await reopened.snapshot().photos.isEmpty)
        let restored = try await reopened.restoreItineraryRevision(revisionID: saved.id, expectedRevisionID: moved.id)
        #expect(restored.items == saved.items && restored.timeZoneID == saved.timeZoneID)
        #expect(try await reopened.itineraryWorkspace(tripID: trip.trip.id).isTripStale)
    }
    @Test func gapsRepeatedClocksShorterTripsAndPartialDayBoundsBlockTheEntireMove() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Unsafe moves")
        for (targetStart, targetEnd, zone, day, start, end, reason) in [
            ("2026-03-08T00:00:00-05:00", "2026-03-10T23:59:59-04:00", "America/New_York", "2026-01-04", "2026-01-04T02:30:00Z", "2026-01-04T03:30:00Z", "존재하지"),
            ("2026-11-01T00:00:00-04:00", "2026-11-03T23:59:59-05:00", "America/New_York", "2026-01-04", "2026-01-04T01:30:00Z", "2026-01-04T03:30:00Z", "두 번"),
            ("2026-09-01T00:00:00Z", "2026-09-01T23:59:59Z", "UTC", "2026-01-06", "2026-01-06T10:00:00Z", "2026-01-06T11:00:00Z", "일차가 없"),
            ("2026-09-01T12:00:00Z", "2026-09-03T23:59:59Z", "UTC", "2026-01-04", "2026-01-04T10:00:00Z", "2026-01-04T11:00:00Z", "범위를 벗어")
        ] {
            let trip = try await session.saveTrip(title: reason, start: date("2026-01-04T00:00:00Z"), end: date("2026-01-06T23:59:59Z"), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
            let item = try ItineraryItemDraft(day: day, kind: .reservation, title: "Must not be guessed", start: date(start), end: date(end))
            let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [ItineraryItemDraft(day: "2026-01-04", kind: .note, title: "Valid companion"), item])
            let target = try await session.saveTrip(id: trip.trip.id, title: reason, start: date(targetStart), end: date(targetEnd), timeZoneID: zone, photoIDs: [], evidenceSourceIDs: [])
            let preview = try ItineraryCalendarMove(workspace: await session.itineraryWorkspace(tripID: trip.trip.id))
            #expect(!preview.canApply && preview.entries[0].after != nil && preview.entries[1].after == nil)
            #expect(preview.entries[1].issue?.contains(reason) == true)
            await #expect(throws: (any Error).self) { try await session.moveItineraryCalendar(tripID: trip.trip.id, expectedRevisionID: saved.id, expectedTripRevisionID: target.id) }
            #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).history == [saved])
        }
    }
    @Test func knownRepeatedTimesFractionalSecondsCompetingWritesAndDatabaseFailure() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Concurrent moves")
        let trip = try await session.saveTrip(title: "Repeated day", start: date("2026-11-01T00:00:00-04:00"), end: date("2026-11-02T23:59:59-05:00"), timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        let start = try date("2026-11-01T01:30:00-04:00").addingTimeInterval(0.5)
        let end = try date("2026-11-01T01:30:00-05:00").addingTimeInterval(0.125)
        let item = ItineraryItemDraft(day: "2026-11-01", kind: .transport, title: "Known exact occurrences", start: start, end: end)
        let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item])
        let titleChange = try await session.saveTrip(id: trip.trip.id, title: "Only title changed", start: trip.trip.start, end: trip.trip.end, timeZoneID: trip.trip.timeZoneID, photoIDs: [], evidenceSourceIDs: [])
        let kept = try ItineraryCalendarMove(workspace: await session.itineraryWorkspace(tripID: trip.trip.id))
        #expect(kept.canApply && kept.entries[0].after?.start == start && kept.entries[0].after?.end == end)
        let target = try await session.saveTrip(id: trip.trip.id, title: "Moved", start: date("2026-12-01T00:00:00-05:00"), end: date("2026-12-02T23:59:59-05:00"), timeZoneID: trip.trip.timeZoneID, photoIDs: [], evidenceSourceIDs: [])
        // Repeated source times collapse at the destination; reversing/collapsing the interval is forbidden.
        #expect(!(try ItineraryCalendarMove(workspace: await session.itineraryWorkspace(tripID: trip.trip.id))).canApply)
        await #expect(throws: (any Error).self) { try await session.moveItineraryCalendar(tripID: trip.trip.id, expectedRevisionID: saved.id, expectedTripRevisionID: titleChange.id) }
        let ownEdit = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: saved.id, items: [ItineraryItemDraft(day: "2026-12-01", kind: .note, title: "Competing edit")])
        await #expect(throws: (any Error).self) { try await session.moveItineraryCalendar(tripID: trip.trip.id, expectedRevisionID: saved.id, expectedTripRevisionID: target.id) }
        _ = try await session.saveTrip(id: trip.trip.id, title: "Yet another title", start: target.trip.start, end: target.trip.end, timeZoneID: target.trip.timeZoneID, photoIDs: [], evidenceSourceIDs: [])
        let latest = try await session.itineraryWorkspace(tripID: trip.trip.id)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER calendar_move_fail BEFORE INSERT ON entities WHEN NEW.kind='itineraryRevision' BEGIN SELECT RAISE(ABORT,'authored move failure'); END")
        await #expect(throws: (any Error).self) { try await session.moveItineraryCalendar(tripID: trip.trip.id, expectedRevisionID: ownEdit.id, expectedTripRevisionID: latest.tripRevision.id) }
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).history.map(\.id) == [saved.id, ownEdit.id])
    }
    @Test func editOldCalendarToResolveGapThenMoveWithoutAdoptingNewBasisEarly() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Recover a blocked move")
        let trip = try await session.saveTrip(title: "Original", start: date("2026-01-04T00:00:00Z"), end: date("2026-01-05T23:59:59Z"), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        var item = try ItineraryItemDraft(day: "2026-01-04", kind: .place, title: "Gap candidate", start: date("2026-01-04T02:30:00Z"), end: date("2026-01-04T04:00:00Z"))
        let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item])
        let target = try await session.saveTrip(id: trip.trip.id, title: "Destination", start: date("2026-03-08T00:00:00-05:00"), end: date("2026-03-09T23:59:59-04:00"), timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        #expect(!(try await session.previewItineraryCalendarMove(tripID: trip.trip.id)).canApply)
        item.start = try date("2026-01-04T03:30:00Z").addingTimeInterval(0.125)
        let edited = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: saved.id, items: [item], preservingCalendarOf: saved.id, expectedTripRevisionID: target.id)
        #expect(edited.tripRevisionID == trip.id && edited.tripStart == trip.trip.start && edited.timeZoneID == "UTC")
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).isTripStale)
        let preview = try await session.previewItineraryCalendarMove(tripID: trip.trip.id)
        let expectedStart = try date("2026-03-08T03:30:00-04:00").addingTimeInterval(0.125)
        #expect(preview.canApply && preview.entries[0].after?.start == expectedStart)
        await #expect(throws: (any Error).self) { try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: edited.id, items: [item], preservingCalendarOf: saved.id, expectedTripRevisionID: target.id) }
        let moved = try await session.moveItineraryCalendar(tripID: trip.trip.id, expectedRevisionID: edited.id, expectedTripRevisionID: target.id)
        #expect(moved.items[0].draft.start == preview.entries[0].after?.start)
        #expect(try await session.itineraryWorkspace(tripID: trip.trip.id).history.count == 3)
    }
}
