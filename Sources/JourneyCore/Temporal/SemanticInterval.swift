import Foundation

/// A provider's interpretation of an interval, never a raw GPS observation or proven visit.
public struct SemanticInterval: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case visit, activity }
    public let id: UUID
    public let sourceID: UUID
    public let sourcePath: String
    public let kind: Kind
    public let start: Date
    public let end: Date
    public let startCoordinate: GeoCoordinate?
    public let endCoordinate: GeoCoordinate?
    public let label: String?
    public let providerType: String?
    public let providerProbabilityRaw: String?
    public var provenance: String { "Google Timeline provider interpretation · not raw GPS or confirmed presence" }
}
