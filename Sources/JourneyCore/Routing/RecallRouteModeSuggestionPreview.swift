import Foundation

/// Read-only suggestions bound to verified retained sources. This is not a route
/// review and cannot replace the active paths without explicit stage acceptance.
public struct RecallRouteModeSuggestionPreview: Sendable {
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let input: RecallRouteStageInput
    public let sourceDigests: [String: String]
    public let movementReview: TripReviewRevision?
    public let intervalReviews: [TripReviewRevision]
    public let suggestions: RecallRouteModeSuggestions

    public var reference: RecallRouteModeSuggestionReference {
        .init(tripID: tripID, tripRevisionID: tripRevisionID, analysisID: analysisID,
            analysisSignature: analysisSignature, movementID: movementID, method: suggestions.method,
            requiresHumanReview: suggestions.requiresHumanReview, stages: suggestions.stages,
            warnings: suggestions.warnings, sourceDigests: sourceDigests, movementReviewID: movementReview?.id,
            intervalReviewIDs: intervalReviews.map(\.id).sorted { $0.uuidString < $1.uuidString })
    }
}
