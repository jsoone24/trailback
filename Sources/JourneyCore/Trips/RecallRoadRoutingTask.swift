import Foundation

public struct RecallRoadRoutingTask: Identifiable, Sendable {
    public var id: String { "\(movementID):\(mode.rawValue)" }
    public let movementID: UUID
    public let mode: RoadMode
}
