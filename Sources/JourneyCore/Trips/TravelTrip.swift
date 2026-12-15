import Foundation

public struct TravelTrip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let start: Date
    public let end: Date
    public let timeZoneID: String
    public let photoIDs: [UUID]
    public let evidenceSourceIDs: [UUID]
}

public struct TripRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let trip: TravelTrip
    public let createdAt: Date
    public let supersedesID: UUID?
    /// Set on the revision that deletes the trip. It keeps the trip as it was, so its day records,
    /// routes and choices stay in the library behind it; the trip itself is no longer listed.
    public var removedAt: Date? = nil
}
