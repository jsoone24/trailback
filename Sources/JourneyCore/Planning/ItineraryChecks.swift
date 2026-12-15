import Foundation

public struct ItineraryOverlap: Identifiable, Equatable, Sendable {
    public var id: String { itemIDs.map(\.uuidString).sorted().joined(separator: "|") }
    public let itemIDs: [UUID]
    public let involvesOptionalItem: Bool
}

public struct ItineraryAssessment: Sendable {
    public let overlaps: [ItineraryOverlap]
    public let unscheduledItemIDs: [UUID]
    public let invalidWindowItemIDs: [UUID]
    public let unverifiedAvailabilityItemIDs: [UUID]
    public let unknownTravelTimeItemIDs: [UUID]
    public let hasMoreOverlaps: Bool
    public let inputWasTruncated: Bool
}

public enum ItineraryChecks {
    /// Compares authored absolute intervals only. Never asserts real-world feasibility,
    /// opening hours, operational reservations or travel duration from these windows.
    public static func assess(_ items: [ItineraryItemDraft], maximumOverlaps: Int = 100) -> ItineraryAssessment {
        let input = Array(items.prefix(2000)), limit = min(500, max(0, maximumOverlaps))
        var windows: [(item: ItineraryItemDraft, start: Date, end: Date)] = []
        var unscheduled: [UUID] = [], invalid: [UUID] = []
        for item in input {
            switch (item.start, item.end) {
            case (nil, nil): unscheduled.append(item.id)
            case let (.some(start), .some(end)) where start.timeIntervalSince1970.isFinite && end.timeIntervalSince1970.isFinite && start < end:
                windows.append((item, start, end))
            default: invalid.append(item.id)
            }
        }
        windows.sort { $0.start == $1.start ? $0.item.id.uuidString < $1.item.id.uuidString : $0.start < $1.start }
        var overlaps: [ItineraryOverlap] = [], hasMore = false
        outer: for index in windows.indices {
            let current = windows[index]
            for nextIndex in (index + 1)..<windows.count {
                let next = windows[nextIndex]
                if next.start >= current.end { break }
                guard current.item.id != next.item.id else { continue }
                if overlaps.count == limit { hasMore = true; break outer }
                overlaps.append(ItineraryOverlap(itemIDs: [current.item.id, next.item.id],
                    involvesOptionalItem: current.item.isOptional || next.item.isOptional))
            }
        }
        return ItineraryAssessment(overlaps: overlaps, unscheduledItemIDs: unscheduled, invalidWindowItemIDs: invalid,
            unverifiedAvailabilityItemIDs: input.filter { $0.kind == .place || $0.kind == .reservation }.map(\.id),
            unknownTravelTimeItemIDs: input.filter { $0.kind == .transport }.map(\.id),
            hasMoreOverlaps: hasMore, inputWasTruncated: input.count != items.count)
    }
}
