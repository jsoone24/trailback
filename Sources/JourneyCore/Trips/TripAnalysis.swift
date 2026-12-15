import Foundation

public enum TravelMode: String, CaseIterable, Codable, Sendable {
    case unknown = "Unknown", walking = "Walking", cycling = "Cycling", road = "Road vehicle", rail = "Rail / transit", flight = "Flight", ferry = "Ferry"
}

public struct VisitCandidate: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let sourceID: UUID
    public let start: Date
    public let end: Date
    public let coordinate: GeoCoordinate
    public let radiusMeters: Double
    public let pointIDs: [UUID]
    public let method: String
}

public struct MovementCandidate: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case movement = "Movement candidate", gap = "Unknown interval" }
    public let id: UUID
    public let sourceID: UUID
    public let start: Date
    public let end: Date
    public let pointIDs: [UUID]
    public let kind: Kind
    public let minimumDistanceMeters: Double?
    public let modeAlternatives: [TravelMode]
    public let method: String
}

public struct TripAnalysis: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let tripRevisionID: UUID
    public let inputSignature: String
    public let generatedAt: Date
    public let algorithm: String
    public let visits: [VisitCandidate]
    public let movements: [MovementCandidate]
    public let photos: [TripPhotoMoment]
    public let warnings: [String]
    public let observationIDs: [UUID]?
    public let providerIntervals: [SemanticInterval]?
    public internal(set) var coincidentPhotoWaypoints: [CoincidentPhotoWaypoint]? = nil
    public internal(set) var reviewedShutterPairs: [ReviewedShutterPair]? = nil
    /// `TripAnalyzer.ruleVersion` when this analysis was made; nil for one made before it was kept.
    public internal(set) var ruleVersion: Int? = nil
}

public struct TripReviewRevision: Identifiable, Codable, Equatable, Sendable {
    public enum Decision: String, Codable, CaseIterable, Sendable { case unreviewed = "Unreviewed", accepted = "Accepted", dismissed = "Dismissed" }
    public let id: UUID
    public let analysisID: UUID
    public let candidateID: UUID
    public let decision: Decision
    public let title: String
    public let mode: TravelMode
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
