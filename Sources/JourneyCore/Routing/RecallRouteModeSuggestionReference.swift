import Foundation

/// The suggestions a human consulted. Selected route stages may differ after edits;
/// this context remains an inferred input, not an observed transport record.
public struct RecallRouteModeSuggestionReference: Codable, Equatable, Sendable {
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let method: String
    public let requiresHumanReview: Bool
    public let stages: [RecallRouteModeSuggestion]
    public let warnings: [String]
    public let sourceDigests: [String: String]
    public let movementReviewID: UUID?
    public let intervalReviewIDs: [UUID]
}
