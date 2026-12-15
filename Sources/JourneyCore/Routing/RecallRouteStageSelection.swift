import Foundation

public struct RecallRouteStageSelection: Codable, Equatable, Sendable {
    public let stage: RecallRouteStage
    public let proposalID: UUID?
    public let pathID: UUID?
    public let reviewID: UUID?
    public let unknownReason: String?
    public var transportPath: TransportNetworkPath? = nil
    public var flightProposalID: UUID? = nil
    public var flightReviewID: UUID? = nil
    public var stageDatasetID: UUID? = nil
    public var transitProposalID: UUID? = nil
    public var transitOptionID: UUID? = nil
    public var transitReviewID: UUID? = nil
}
