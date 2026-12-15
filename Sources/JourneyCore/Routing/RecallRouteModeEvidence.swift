import Foundation

public struct RecallRouteModeEvidence: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case providerInterpretation, reviewedInterpretation, speedHypothesis, conflictOrGap }
    public let kind: Kind
    public let observationIDs: [UUID]
    public let intervalIDs: [UUID]
    public let reviewIDs: [UUID]
    public let lowerBoundMetersPerSecond: Double
    public let reason: String
}
