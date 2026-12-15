import Foundation

public struct RecallRouteStagePreviewItem: Identifiable, Sendable {
    public var id: UUID { stage.id }
    public let stage: RecallRouteStage
    public let proposal: RoadRouteProposal?
    public internal(set) var unknownReason: String?
    public var transportPaths: [TransportNetworkPath] = []
    public var flightOptions: [RecallFlightStageOption] = []
    public var transitOptions: [RecallTransitStageOption] = []
    public var sourceDataset: NetworkDataset? = nil
    var transportFailure: TransportNetworkRouter.FailureKind? = nil
    var timetableWithoutShape = false
    var timetableCheckedWithoutMatch = false
    var originalSnapNodeIDs: Set<Int64> = []
    func validatingSourceNodes(in graph: RoadNetwork) -> Self {
        var value = self
        let snaps = (proposal?.options.flatMap(\.snaps) ?? []) + transportPaths.flatMap(\.snaps)
        value.originalSnapNodeIDs = Set(snaps.map(\.nodeID).filter { graph.nodes[$0] != nil })
        return value
    }
}
