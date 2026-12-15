import Foundation

/// Read-only civil-day index. A stale plan retains its saved calendar basis.
public struct ItineraryCalendar: Sendable {
    public let days: [TripRecallDay]
    public let timeZoneID: String
    public let periodStart: Date
    public let periodEnd: Date
    public let usesSavedTripBasis: Bool
    public let itemCounts: [String: Int]
    public let outsidePeriodDayKeys: [String]
    private let items: [ItineraryItem]
    private let primary: [String: [ItineraryItem]]

    public init(workspace: ItineraryWorkspace) throws {
        let current = workspace.tripRevision.trip, saved = workspace.revision
        let basis = TravelTrip(id: current.id, title: saved?.tripTitle ?? current.title,
            start: saved?.tripStart ?? current.start, end: saved?.tripEnd ?? current.end,
            timeZoneID: saved?.timeZoneID ?? current.timeZoneID, photoIDs: [], evidenceSourceIDs: [])
        let days = try TripRecallDay.days(for: basis)
        let items = saved?.items ?? []
        guard items.count <= 2000, Set(items.map(\.id)).count == items.count else {
            throw ItineraryError.invalid(String(localized: "중복된 일정이나 표시할 수 있는 분량을 넘는 계획입니다."))
        }
        self.days = days; self.items = items; timeZoneID = basis.timeZoneID
        periodStart = basis.start; periodEnd = basis.end
        usesSavedTripBasis = saved.map { $0.tripRevisionID != workspace.tripRevision.id } ?? false
        primary = Dictionary(grouping: items, by: { $0.draft.day })
        let dayIndices = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($0.element.id, $0.offset) })
        outsidePeriodDayKeys = primary.keys.filter { dayIndices[$0] == nil }.sorted()
        // Difference counts avoid duplicating long-running items into thousands of day arrays.
        var changes = Array(repeating: 0, count: days.count + 1)
        func boundary(_ target: Date, includesEqual: Bool) -> Int {
            var low = 0, high = days.count
            while low < high {
                let middle = (low + high) / 2, value = days[middle].interval.start
                if value < target || (!includesEqual && value == target) { low = middle + 1 } else { high = middle }
            }
            return low
        }
        for item in items {
            guard let start = item.draft.start, let end = item.draft.end,
                  start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, end > start else { continue }
            let first = boundary(start, includesEqual: false), last = boundary(end, includesEqual: true)
            guard first < last else { continue }
            changes[first] += 1; changes[last] -= 1
            if let own = dayIndices[item.draft.day], own >= first, own < last {
                changes[own] -= 1; changes[own + 1] += 1
            }
        }
        var counts = primary.mapValues(\.count), continuing = 0
        for (index, day) in days.enumerated() { continuing += changes[index]; counts[day.id] = (primary[day.id]?.count ?? 0) + continuing }
        itemCounts = counts
    }

    public func primaryItems(on day: String) -> [ItineraryItem] { primary[day] ?? [] }
    public func continuingItems(on key: String) -> [ItineraryItem] {
        guard let day = days.first(where: { $0.id == key }) else { return [] }
        return items.filter { item in
            guard item.draft.day != key, let start = item.draft.start, let end = item.draft.end,
                  start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, end > start else { return false }
            return start < day.interval.start && end > day.interval.start
        }
    }
}
