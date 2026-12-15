import Foundation

public struct RecallTransitStageOption: Identifiable, Sendable {
    public var id: UUID { option.id }
    public let label: String
    public let proposal: TransitRouteProposal
    public let option: TransitRouteOption
    public let latestReviewID: UUID?
    public var unrepresentedConnections: [TransitRouteOption.UnrepresentedConnection] {
        option.unrepresentedConnections(observations: proposal.observations)
    }
    public func matchesComputation(_ other: Self) throws -> Bool {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let legs = try encoder.encode(option.legs), otherLegs = try encoder.encode(other.option.legs)
        return proposal.requestSignature == other.proposal.requestSignature &&
            proposal.datasetDigest == other.proposal.datasetDigest && proposal.observations == other.proposal.observations &&
            option.fitsEndpointConstraints == other.option.fitsEndpointConstraints &&
            option.startDistanceMeters == other.option.startDistanceMeters && option.endDistanceMeters == other.option.endDistanceMeters &&
            option.startTimeErrorSeconds == other.option.startTimeErrorSeconds && option.endTimeErrorSeconds == other.option.endTimeErrorSeconds &&
            option.transferMinimumSeconds == other.option.transferMinimumSeconds &&
            legs == otherLegs && option.assumptions == other.option.assumptions
    }
}
