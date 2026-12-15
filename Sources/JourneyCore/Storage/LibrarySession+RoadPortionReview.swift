import Foundation

public struct RoadPortionSelection: Sendable {
    public let sourceDigest, dayID: String
    public let tripID, analysisID, movementID: UUID
    public let mode: RoadMode
    public let portion: RoadTimeSupportedPortion

    public init?(preview: RecallRoadSourcePreview, movementID: UUID, mode: RoadMode, firstPointID: UUID) {
        guard let portion = preview.timeSupportedPortions[movementID]?[mode]?.first(where: { $0.firstPointID == firstPointID }) else { return nil }
        sourceDigest = preview.sourceDigest; dayID = preview.dayID; tripID = preview.tripID
        analysisID = preview.analysisID; self.movementID = movementID; self.mode = mode; self.portion = portion
    }
}

extension LibrarySession {
    /// Reproduce the entire trial from retained source bytes. A fresh subset
    /// search could snap the boundary to a different carriageway.
    @discardableResult public func reviewRoadPortion(_ selection: RoadPortionSelection, datasetID: UUID, day: TripRecallDay, reason: String) throws -> RoadRouteProposal {
        let changed = LibraryError.temporal(String(localized: "자료·경로 또는 검토 상태가 달라졌습니다. 현재 구간을 다시 확인하세요."))
        let shown = selection.portion, movementID = selection.movementID, mode = selection.mode
        let firstPointID = shown.firstPointID
        guard selection.dayID == day.id, day.overlaps(start: shown.start, end: shown.end), shown.start < shown.end else { throw changed }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let w = try tripWorkspace(tripID: selection.tripID)
            guard !w.isHistorical, !w.isAnalysisStale, w.analysis?.id == selection.analysisID,
                  let source = try networkDatasets().first(where: { $0.id == datasetID && $0.contentDigest == selection.sourceDigest }),
                  let state = try recallRouteCoverage(workspace: w, restrictingTo: day).0.records.first(where: { $0.id == movementID })?.state,
                  state.canPreviewNewRoadFile || state == .partial,
                  try acceptedRecallMovementModes(workspace: w)[movementID].map({ $0.recallRoadMode == mode }) ?? true,
                  try journalRoutes(workspace: w, interval: DateInterval(start: shown.start, end: shown.end)).isEmpty else { throw changed }
            let graph = try network(source: source)
            let restricted = Set(graph.ways.filter { NetworkAccess.requiresUnverifiedAccess($0.tags, mode: mode) }.map(\.id))
            var verified = Set<UUID>(), missing: [Int] = []
            let index = try roadSnapIndex(source: source, graph: graph, mode: mode)
            let constraints = try PhotoTrackRouteConstraints(observations: w.observations)
            let parent = try proposeRoadRoute(workspace: w, movementID: movementID, source: source, mode: mode,
                maximumSnapDistance: 100, includedPointIDs: nil, index: index,
                existing: [], trackConstraints: constraints, verifiedTrackSources: &verified,
                persist: false, omitProvablyInfeasibleSearch: true, onUnmatched: { missing = $0 })
            guard !parent.options.contains(where: { $0.path.feasibleUnderProfile == true && restricted.isDisjoint(with: $0.path.wayIDs) }) else { throw changed }
            var selected: (RoadRouteProposal, RoadRouteOption)?
            let reproduced = try recoverRoadPortions(parent, unmatched: missing, workspace: w, source: source, index: index,
                restricted: restricted, constraints: constraints, verified: &verified) { proposal, option in
                if proposal.points.first?.id == firstPointID { selected = (proposal, option) }
            }
            guard let (proposal, option) = selected, proposal.isPartial,
                  let part = reproduced.first(where: { $0.firstPointID == firstPointID }),
                  part.start == shown.start, part.end == shown.end, part.geometry == shown.geometry, part.meters == shown.meters,
                  option.path.geometry == shown.geometry else { throw changed }
            try database.insert(proposal, id: proposal.id, kind: "roadProposal")
            _ = try makeRoadRouteReview(proposalID: proposal.id, pathID: option.id, reason: reason, expectedReviewID: nil, checkExpectedReview: true)
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return proposal
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    /// Preserve the exact edges of the parent search, including repeated visits to a road node.
    static func slicedRoadProposal(_ parent: RoadRouteProposal, option: RoadRouteOption, part: RoadTimeSupportedPortion) -> RoadRouteProposal {
        let p = option.path, nodes = part.nodeRange, points = part.pointRange
        let legs = Array(p.minimumLegDurations[points.lowerBound..<points.upperBound])
        let snaps = Array(option.snaps[points])
        var path = NetworkPath(id: UUID(), mode: parent.mode, waypointNodeIDs: Array(p.waypointNodeIDs[points]), nodeIDs: Array(p.nodeIDs[nodes]),
            wayIDs: Array(p.wayIDs[nodes.lowerBound..<nodes.upperBound]), geometry: part.geometry, distanceMeters: part.meters,
            matchingCost: part.meters + 4 * snaps.reduce(0) { $0 + $1.distanceMeters },
            minimumDurationUnderProfile: legs.reduce(0,+), minimumLegDurations: legs, feasibleUnderProfile: true,
            method: "time-supported-road-portion-v1; inferred candidate", assumptions: ["Only this continuous part of the matched path fits the recorded leg times.", "The original search used:"] + p.assumptions)
        if let matched = p.matchedWaypointVertices, matched.count == parent.points.count {
            path.matchedWaypointVertices = matched[points].map { $0 - nodes.lowerBound }
        }
        var proposal = RoadRouteProposal(id: UUID(), tripID: parent.tripID, analysisID: parent.analysisID, analysisSignature: parent.analysisSignature,
            movementID: parent.movementID, datasetID: parent.datasetID, datasetDigest: parent.datasetDigest, mode: parent.mode, maximumSnapDistance: parent.maximumSnapDistance,
            requestSignature: parent.requestSignature + ":portion:" + part.firstPointID.uuidString, points: Array(parent.points[points]), isPartial: true,
            options: [.init(path: path, snaps: snaps)], unknownReason: nil, createdAt: Date())
        proposal.supportingTrackPoints = parent.supportingTrackPoints?.filter { part.start <= $0.timestamp && $0.timestamp <= part.end }
        proposal.drivingTimingVersion = parent.drivingTimingVersion
        return proposal
    }

}
