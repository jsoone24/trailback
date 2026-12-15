import Foundation

public struct PlannedRouteEndpoint: Codable, Equatable, Sendable {
    public let itemID: UUID
    public let title: String
    public let day: String
    public let coordinate: GeoCoordinate
    public let plannedStart: Date?
    public let plannedEnd: Date?
}

public struct PlannedRouteOption: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { path.id }
    public let path: NetworkPath
    public let snaps: [NetworkSnap]
    public let timingSegments: [NetworkPathTimingSegment]
    public let duration: PlannedRouteDuration
}

/// A hypothesis about a future intention. Never an observed movement or completed visit.
public struct PlannedRouteProposal: Identifiable, Codable, Equatable, Sendable {
    public static let methodVersion = "planned-road-leg-v1"
    public let id: UUID
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let itineraryRevisionID: UUID
    public let from: PlannedRouteEndpoint
    public let to: PlannedRouteEndpoint
    public var fromItemID: UUID { from.itemID }
    public var toItemID: UUID { to.itemID }
    public let dataset: NetworkDataset
    public var datasetID: UUID { dataset.id }
    public var datasetDigest: String { dataset.contentDigest }
    public let mode: RoadMode
    public let timeAssumptions: PlannedRouteTimeAssumptions
    public let maximumSnapDistance: Double
    public let requestSignature: String
    public let method: String
    public let options: [PlannedRouteOption]
    public let unknownReason: String?
    public let createdAt: Date
}
