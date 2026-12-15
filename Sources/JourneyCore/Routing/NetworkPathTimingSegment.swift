import Foundation

/// Timing under declared speeds capped by the existing network profile, not traffic observations.
public struct NetworkPathTimingSegment: Codable, Equatable, Sendable {
    public let fromNodeID: Int64
    public let toNodeID: Int64
    public let wayID: Int64
    public let distanceMeters: Double
    public let maximumSpeedUnderProfile: Double
    public let minimumSeconds: Double
    public let maximumSeconds: Double
}
