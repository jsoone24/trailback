import Foundation

public enum PlannedTravelStatus: String, Codable, Sendable {
    case insufficientTime, rangeDependent, fitsAssumptions, unknown
}

public enum PlannedTravelUnknownReason: String, Codable, Sendable {
    case staleTrip, missingCoordinate, noSelectedRoute, markedUnknown, missingTimeWindow, unverifiedSource, unsupportedRoute
}

/// A conditional comparison of authored intentions, never an observed arrival or traffic ETA.
public struct PlannedTravelLeg: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(fromItemID)-\(toItemID)" }
    public let day: String
    public let fromItemID: UUID
    public let toItemID: UUID
    public let fromTitle: String
    public let toTitle: String
    public let involvesOptionalItem: Bool
    public let proposalID: UUID?
    public let reviewID: UUID?
    public let pathID: UUID?
    public let availableSeconds: Double?
    public let duration: PlannedRouteDuration?
    public let status: PlannedTravelStatus
    public let unknownReason: PlannedTravelUnknownReason?
}

public struct PlannedTravelAssessment: Codable, Equatable, Sendable {
    public static let methodVersion = "planned-travel-gap-v1"
    public let method: String
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let itineraryRevisionID: UUID?
    public let computedAt: Date
    public let legs: [PlannedTravelLeg]
}

/// Selections, comparison and dataset metadata from the same SQLite read snapshot.
public struct PlannedTravelWorkspace: Sendable {
    public let routing: PlannedRoutingSnapshot
    public let datasets: [NetworkDataset]
    public let assessment: PlannedTravelAssessment
}
