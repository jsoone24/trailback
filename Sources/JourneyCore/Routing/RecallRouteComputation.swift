import Foundation

/// Allocated IDs and computation time are not route evidence. All other content
/// must agree before an immutable cached proposal can stand for a fresh result.
enum RecallRouteComputation {
    static func matches(_ a: RoadRouteProposal, _ b: RoadRouteProposal) -> Bool {
        a.tripID == b.tripID && a.analysisID == b.analysisID && a.analysisSignature == b.analysisSignature &&
        a.movementID == b.movementID && a.datasetID == b.datasetID && a.datasetDigest == b.datasetDigest &&
        a.mode == b.mode && a.maximumSnapDistance == b.maximumSnapDistance && a.requestSignature == b.requestSignature &&
        a.points == b.points && a.supportingTrackPoints == b.supportingTrackPoints && a.isPartial == b.isPartial &&
        a.unknownReason == b.unknownReason && a.options.count == b.options.count &&
        zip(a.options, b.options).allSatisfy { $0.snaps == $1.snaps && matches($0.path, $1.path) }
    }

    private static func matches(_ a: NetworkPath, _ b: NetworkPath) -> Bool {
        a.mode == b.mode && a.waypointNodeIDs == b.waypointNodeIDs && a.nodeIDs == b.nodeIDs && a.wayIDs == b.wayIDs &&
        a.geometry == b.geometry && a.distanceMeters == b.distanceMeters && a.matchingCost == b.matchingCost &&
        a.minimumDurationUnderProfile == b.minimumDurationUnderProfile && a.minimumLegDurations == b.minimumLegDurations &&
        a.feasibleUnderProfile == b.feasibleUnderProfile && a.method == b.method && a.assumptions == b.assumptions
    }
}
