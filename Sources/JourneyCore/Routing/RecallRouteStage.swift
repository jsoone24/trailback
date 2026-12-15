import Foundation

/// An editable mode hypothesis over a consecutive source range. No geometry is invented here.
public struct RecallRouteStage: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let mode: TravelMode
    public let observationIDs: [UUID]
}
