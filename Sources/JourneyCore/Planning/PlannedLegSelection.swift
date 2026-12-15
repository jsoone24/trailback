import Foundation

/// Latest human decision for an endpoint pair, including an explicit Unknown decision.
public struct PlannedLegSelection: Sendable {
    public let proposal: PlannedRouteProposal
    public let review: PlannedRouteReview
    public var option: PlannedRouteOption? { proposal.options.first { $0.id == review.pathID } }
}
