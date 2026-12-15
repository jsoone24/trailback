import Foundation

public struct ItineraryRevision: Identifiable, Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable { case humanEdit, restore, calendarMove }
    public let id: UUID
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let tripTitle: String
    public let tripStart: Date
    public let tripEnd: Date
    public let timeZoneID: String
    public let items: [ItineraryItem]
    public let origin: Origin
    public let createdAt: Date
    public let supersedesID: UUID?
    public let restoredFromID: UUID?
}

public struct ItineraryWorkspace: Sendable {
    public let tripRevision: TripRevision
    public let revision: ItineraryRevision?
    public let history: [ItineraryRevision]
    public let isTripStale: Bool
    public let staleResearchIDs: [UUID]
    /// Photo/name-only revisions change provenance without requiring a calendar move.
    public var requiresCalendarReview: Bool {
        guard let revision else { return false }
        let trip = tripRevision.trip
        return revision.tripStart != trip.start || revision.tripEnd != trip.end || revision.timeZoneID != trip.timeZoneID
    }
    /// Editing a stale plan preserves its own civil calendar until an explicit reviewed move.
    public var editingTrip: TravelTrip {
        let current = tripRevision.trip, basis = isTripStale ? revision : nil
        return TravelTrip(id: current.id, title: basis?.tripTitle ?? current.title,
            start: basis?.tripStart ?? current.start, end: basis?.tripEnd ?? current.end,
            timeZoneID: basis?.timeZoneID ?? current.timeZoneID, photoIDs: current.photoIDs, evidenceSourceIDs: current.evidenceSourceIDs)
    }
}

public enum ItineraryError: LocalizedError {
    case invalid(String), changed
    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .changed: String(localized: "여행 계획이 다른 편집에서 바뀌었습니다. 최신 계획을 열고 다시 저장하세요.")
        }
    }
}
