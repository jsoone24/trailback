import Foundation
import Testing
@testable import JourneyCore

@Suite struct ItineraryCalendarTests {
    @Test func savedCalendarRetainsDSTAndOlderDatesAfterTripChanges() throws {
        let iso = ISO8601DateFormatter(), tripID = UUID(), oldRevisionID = UUID()
        let start = iso.date(from: "2026-11-01T00:00:00-04:00")!, end = iso.date(from: "2026-11-02T23:59:59-05:00")!
        let current = TravelTrip(id: tripID, title: "Changed synthetic trip", start: start.addingTimeInterval(40 * 86400), end: end.addingTimeInterval(40 * 86400),
            timeZoneID: "America/Los_Angeles", photoIDs: [], evidenceSourceIDs: [])
        let currentRevision = TripRevision(id: UUID(), trip: current, createdAt: start, supersedesID: oldRevisionID)
        let legacy = ItineraryItem(draft: ItineraryItemDraft(day: "2026-11-04", kind: .note, title: "Retained older day"), knowledgeSources: [])
        let saved = ItineraryRevision(id: UUID(), tripID: tripID, tripRevisionID: oldRevisionID, tripTitle: "Old synthetic trip", tripStart: start, tripEnd: end,
            timeZoneID: "America/New_York", items: [legacy], origin: .humanEdit, createdAt: start, supersedesID: nil, restoredFromID: nil)
        let calendar = try ItineraryCalendar(workspace: ItineraryWorkspace(tripRevision: currentRevision, revision: saved, history: [saved], isTripStale: true, staleResearchIDs: []))
        #expect(calendar.usesSavedTripBasis && calendar.timeZoneID == "America/New_York")
        #expect(calendar.days.map(\.id) == ["2026-11-01", "2026-11-02"])
        #expect(calendar.days[0].interval.duration == 25 * 3600 && calendar.days[1].interval.duration == 24 * 3600)
        #expect(calendar.outsidePeriodDayKeys == ["2026-11-04"] && calendar.primaryItems(on: "2026-11-04").map(\.id) == [legacy.id])
    }

    @Test func boundedCountIndexMatchesIntervalMembershipAcrossLongItems() throws {
        let start = ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!
        let trip = TravelTrip(id: UUID(), title: "Count fixture", start: start, end: start.addingTimeInterval(34 * 86400 - 1), timeZoneID: "Etc/UTC", photoIDs: [], evidenceSourceIDs: [])
        let tripRevision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        let days = try TripRecallDay.days(for: trip)
        let items = (0..<96).map { index in
            let day = index % 30
            let time = start.addingTimeInterval(Double(day * 86400 + (index % 3) * 1800))
            return ItineraryItem(draft: ItineraryItemDraft(day: days[day].id, kind: .transport, title: "Synthetic \(index)",
                start: time, end: time.addingTimeInterval(Double((index % 4 + 1) * 86400))), knowledgeSources: [])
        }
        let saved = ItineraryRevision(id: UUID(), tripID: trip.id, tripRevisionID: tripRevision.id, tripTitle: trip.title, tripStart: trip.start, tripEnd: trip.end,
            timeZoneID: trip.timeZoneID, items: items, origin: .humanEdit, createdAt: start, supersedesID: nil, restoredFromID: nil)
        let calendar = try ItineraryCalendar(workspace: ItineraryWorkspace(tripRevision: tripRevision, revision: saved, history: [saved], isTripStale: false, staleResearchIDs: []))
        for day in days {
            let primary = items.filter { $0.draft.day == day.id }
            let carried = items.filter { $0.draft.day != day.id && $0.draft.start! < day.interval.start && $0.draft.end! > day.interval.start }
            #expect(calendar.itemCounts[day.id] == primary.count + carried.count)
            #expect(calendar.continuingItems(on: day.id).map(\.id) == carried.map(\.id))
        }
    }
    @Test func calendarIncludesEmptyDaysAndOvernightButExcludesExactMidnightEnd() throws {
        let iso = ISO8601DateFormatter()
        let start = iso.date(from: "2026-06-14T00:00:00+09:00")!
        let trip = TravelTrip(id: UUID(), title: "Synthetic three days", start: start, end: start.addingTimeInterval(3 * 86400 - 1), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        let overnight = ItineraryItem(draft: ItineraryItemDraft(day: "2026-06-14", kind: .transport, title: "Synthetic overnight",
            start: start.addingTimeInterval(23 * 3600), end: start.addingTimeInterval(26 * 3600)), knowledgeSources: [])
        let midnight = ItineraryItem(draft: ItineraryItemDraft(day: "2026-06-14", kind: .reservation, title: "Ends at midnight",
            start: start.addingTimeInterval(22 * 3600), end: start.addingTimeInterval(86400)), knowledgeSources: [])
        let untimed = ItineraryItem(draft: ItineraryItemDraft(day: "2026-06-15", kind: .note, title: "Untimed intent"), knowledgeSources: [])
        let plan = ItineraryRevision(id: UUID(), tripID: trip.id, tripRevisionID: revision.id, tripTitle: trip.title, tripStart: trip.start, tripEnd: trip.end,
            timeZoneID: trip.timeZoneID, items: [overnight, midnight, untimed], origin: .humanEdit, createdAt: start, supersedesID: nil, restoredFromID: nil)
        let calendar = try ItineraryCalendar(workspace: ItineraryWorkspace(tripRevision: revision, revision: plan, history: [plan], isTripStale: false, staleResearchIDs: []))
        #expect(calendar.days.map(\.id) == ["2026-06-14", "2026-06-15", "2026-06-16"])
        #expect(calendar.itemCounts == ["2026-06-14": 2, "2026-06-15": 2, "2026-06-16": 0])
        #expect(calendar.primaryItems(on: "2026-06-14").map(\.id) == [overnight.id, midnight.id])
        #expect(calendar.continuingItems(on: "2026-06-15").map(\.id) == [overnight.id])
        #expect(calendar.continuingItems(on: "2026-06-16").isEmpty)
        #expect(plan.items.map(\.id) == [overnight.id, midnight.id, untimed.id])
    }
}
