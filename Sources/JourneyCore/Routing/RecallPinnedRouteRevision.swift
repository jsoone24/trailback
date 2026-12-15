import Foundation

public struct RecallPinnedRoutePreview: Sendable {
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let input: RecallRouteStageInput
    public let spec: RecallPinnedRouteSpec
    public let sourceFingerprint: String
    public let sourceDigests: [String: String]
    public let dataset: NetworkDataset?
    public let paths: [RecallPinnedNetworkPath]
    public let previousID: UUID?
    public let partitionID: UUID?
}

public struct RecallPinnedRouteRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let sourceFingerprint: String
    public let sourceDigests: [String: String]
    public let spec: RecallPinnedRouteSpec
    public let path: RecallPinnedNetworkPath?
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
    public let partitionID: UUID?
    public let method: String
    public let isRetracted: Bool
    public static let methodVersion = "human-route-pins-v1"
}
