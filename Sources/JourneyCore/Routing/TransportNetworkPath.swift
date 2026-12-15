import Foundation

/// A physical track/waterway hypothesis. No timetable, boarding, service identity
/// or historical operation is established by an OSM network path.
public struct TransportNetworkPath: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let mode: TravelMode
    public let maximumSnapDistance: Double
    public let geometry: [GeoCoordinate]
    public let wayIDs: [Int64]
    public let snaps: [NetworkSnap]
    public let distanceMeters: Double
    public let minimumDurationUnderProfile: TimeInterval
    public let feasibleUnderProfile: Bool
    public let assumptions: [String]
    /// Positions this match moved from a neighbouring line onto the line it follows, because the
    /// recorded ones sent it to a far junction and back (`RoadSideCorrection`). Inferred: the
    /// observations keep what was recorded.
    public var positionAdjustments: [RoadPositionAdjustment]? = nil
    public var maximumObservationOffsetMeters: Double? { snaps.map(\.distanceMeters).max() }
    /// An attachment farther from the observation than the whole represented
    /// journey can describe a nearby line rather than evidence of a ride.
    public var weakObservationFit: Bool {
        maximumObservationOffsetMeters.map { $0 > distanceMeters } ?? true
    }
    public func matchesComputation(_ other: Self) -> Bool {
        mode == other.mode && maximumSnapDistance == other.maximumSnapDistance && geometry == other.geometry && wayIDs == other.wayIDs && snaps == other.snaps &&
            distanceMeters == other.distanceMeters && minimumDurationUnderProfile == other.minimumDurationUnderProfile &&
            feasibleUnderProfile == other.feasibleUnderProfile && assumptions == other.assumptions
    }
}
