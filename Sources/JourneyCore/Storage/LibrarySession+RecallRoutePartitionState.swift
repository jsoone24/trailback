import CryptoKit
import Foundation

extension LibrarySession {
    public func recallRoutePartitionStates(tripID: UUID) throws -> [RecallRoutePartitionState] {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try currentRecallRoutePartitionStates(workspace: tripWorkspace(tripID: tripID))
            try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func currentRecallRoutePartitionStates(workspace: TripWorkspace, routingInput: RoutingSnapshot? = nil) throws -> [RecallRoutePartitionState] {
        let partitions = try activeRecallRoutePartitions(workspace: workspace)
        if partitions.isEmpty { return [] }
        // A stage's proposal counts only within its partition's trip and analysis, the workspace's own.
        let routing = try routingInput ?? routingSnapshot(tripID: workspace.revision.trip.id, analysisID: workspace.analysis?.id)
        let flights = try flightRouteSnapshot()
        let transit = try transitRouteSnapshot()
        let proposals = Dictionary(routing.proposals.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        let reviews = Dictionary(routing.reviews.map { ($0.proposalID, $0) }, uniquingKeysWith: { _, newer in newer })
        let tripReviews = partitions.contains(where: { $0.modeSuggestion != nil }) ? try tripReviews() : []
        let latestTripReviews = Dictionary(tripReviews.filter { $0.analysisID == workspace.analysis?.id }
            .map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
        var sourceGraphs: [UUID: RoadNetwork] = [:]
        return try partitions.map { revision in
            var stages: [RecallRouteStagePreviewItem] = [], choices: [RecallRouteStageChoice] = [], selected: [UUID: UUID] = [:]
            for value in revision.stages {
                guard (value.proposalID == nil || (value.transportPath == nil && value.flightProposalID == nil && value.transitProposalID == nil)),
                      (value.flightProposalID != nil || value.flightReviewID == nil),
                      (value.transitProposalID != nil || (value.transitOptionID == nil && value.transitReviewID == nil)),
                      (value.transportPath == nil || (value.flightProposalID == nil && value.transitProposalID == nil)),
                      (value.flightProposalID == nil || value.transitProposalID == nil) else { throw invalidRecallPartition() }
                let proposal: RoadRouteProposal?, pathID: UUID?, unknown: String?
                var flightOption: RecallFlightStageOption?
                var transitOption: RecallTransitStageOption?
                var transportPath = value.transportPath
                if let id = value.proposalID {
                    guard let retained = proposals[id], let review = reviews[id], revision.scope.contains(retained),
                          retained.points.map(\.id) == value.stage.observationIDs,
                          retained.datasetID == (value.stageDatasetID ?? revision.datasetID),
                          routing.reviews.contains(where: { $0.id == value.reviewID && $0.proposalID == id && $0.pathID == value.pathID }) else {
                        throw invalidRecallPartition()
                    }
                    if let path = review.pathID {
                        guard retained.options.contains(where: { $0.id == path && $0.path.feasibleUnderProfile == true }) else { throw invalidRecallPartition() }
                    }
                    if retained.hasCurrentTiming {
                        proposal = retained; pathID = review.pathID
                        unknown = pathID == nil ? "이 단계의 경로는 미확인입니다. \(review.reason)" : nil
                    } else {
                        proposal = nil; pathID = nil
                        unknown = "이전 차량 속도 기준으로 계산한 단계입니다. 이전 선택은 이력에 남고 새 기준으로 다시 계산할 수 있습니다."
                    }
                } else if let flightID = value.flightProposalID {
                    guard value.stage.mode == .flight, value.transportPath == nil, value.reviewID == nil,
                          value.pathID == flightID, let retained = flights.proposals.first(where: { $0.id == flightID }),
                          retained.tripID == revision.tripID, retained.analysisID == revision.analysisID,
                          retained.analysisSignature == revision.analysisSignature, retained.fitsEvidenceBounds,
                          let evidence = flights.evidence.first(where: { $0.id == retained.evidenceID }),
                          revision.sourceDigests[evidence.id.uuidString] == evidence.bundleDigest,
                          flights.reviews.contains(where: { $0.id == value.flightReviewID && $0.proposalID == flightID && $0.keep }),
                          let latest = flights.review(for: flightID) else { throw invalidRecallPartition() }
                    try validateFlightProposal(retained)
                    proposal = nil; pathID = latest.keep ? retained.id : nil
                    unknown = latest.keep ? nil : "항공 경로의 최근 검토가 채택 해제로 바뀌었습니다. 이전 선택은 이력에 남아 있습니다."
                    if latest.keep { flightOption = .init(label: evidence.annotation.label, proposal: retained, latestReviewID: latest.id) }
                } else if let transitID = value.transitProposalID {
                    guard [.rail, .ferry].contains(value.stage.mode), value.reviewID == nil,
                          value.pathID == value.transitOptionID,
                          let retained = transit.proposals.first(where: { $0.id == transitID }),
                          retained.tripID == revision.tripID, retained.analysisID == revision.analysisID,
                          retained.analysisSignature == revision.analysisSignature,
                          retained.observations.map(\.id) == value.stage.observationIDs,
                          revision.sourceDigests[retained.datasetID.uuidString] == retained.datasetDigest,
                          transit.reviews.contains(where: { $0.id == value.transitReviewID && $0.proposalID == transitID && $0.optionID == value.transitOptionID }),
                          let latest = transit.review(for: transitID) else { throw invalidRecallPartition() }
                    try validateTransitProposal(retained)
                    let choice = retained.options.first { $0.id == latest.optionID && $0.fitsEndpointConstraints }
                    let matched: Bool
                    if let choice, choice.legs.allSatisfy({ transitMode($0.mode, matches: value.stage.mode) }) {
                        matched = try TransitShapeObservationMatch.fits(points: retained.observations, option: choice,
                            radius: retained.maximumStopDistance, tolerance: retained.timeTolerance)
                    } else { matched = false }
                    proposal = nil; pathID = matched ? choice?.id : nil
                    unknown = matched ? nil : "최근 시간표 검토가 변경되었거나 원래 위치·노선 형상과 맞지 않습니다. 이전 선택은 이력에 남습니다."
                    if let choice, matched {
                        transitOption = .init(label: String(localized: "시간표·노선 형상 후보"), proposal: retained, option: choice, latestReviewID: latest.id)
                    }
                } else if let transport = value.transportPath {
                    guard let datasetID = value.stageDatasetID ?? revision.datasetID, value.pathID == transport.id, value.reviewID == nil,
                          transport.mode == value.stage.mode, transport.feasibleUnderProfile,
                          let source = routing.datasets.first(where: { $0.id == datasetID }),
                          revision.sourceDigests[datasetID.uuidString] == source.contentDigest else { throw invalidRecallPartition() }
                    let points = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
                    let ordered = value.stage.observationIDs.compactMap { points[$0] }
                    let graph = try network(datasetID: datasetID)
                    // A stage saved before positions could be moved off a neighbouring line, or after:
                    // either match is the one the owner saw and saved.
                    let aside = try TransportNetworkRouter.candidates(in: graph, mode: transport.mode, points: ordered,
                        maximumSnapDistance: transport.maximumSnapDistance,
                        movingAsideExcept: trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id), width: routingWorkers)
                    if try aside.contains(where: { $0.matchesComputation(transport) })
                        || TransportNetworkRouter.candidates(in: graph, mode: transport.mode, points: ordered,
                            maximumSnapDistance: transport.maximumSnapDistance).contains(where: { $0.matchesComputation(transport) }) {
                        proposal = nil; pathID = transport.id; unknown = nil
                    } else if transport.positionAdjustments != nil {
                        // The stage was saved with positions moved onto the line, and the match no longer
                        // makes those moves: the owner trusts one of the photos as recorded since, or the
                        // rule that moves them is another. The saved line is not shown as if it still
                        // stood; the stage is matched again as it would be today, or left unknown.
                        // It is named after the saved line and its own shape, so every read gives the
                        // same choice and the map, the coverage and the stage list agree on it.
                        let again = try aside.first(where: \.feasibleUnderProfile).map { try $0.rematch(of: transport) }
                        transportPath = again
                        proposal = nil; pathID = again?.id
                        unknown = again == nil ? "저장한 선로·항로는 옮겨 맞춘 위치를 썼지만 지금은 그 위치를 옮기지 않습니다. 이 단계의 경로는 미확인입니다. 이전 선택은 이력에 남습니다." : nil
                    } else {
                        throw invalidRecallPartition()
                    }
                } else {
                    guard value.pathID == nil, value.reviewID == nil, let reason = value.unknownReason, !reason.isEmpty else { throw invalidRecallPartition() }
                    proposal = nil; pathID = nil; unknown = value.unknownReason
                }
                var item = RecallRouteStagePreviewItem(stage: value.stage, proposal: proposal, unknownReason: unknown,
                    transportPaths: transportPath.map { [$0] } ?? [], flightOptions: flightOption.map { [$0] } ?? [],
                    transitOptions: transitOption.map { [$0] } ?? [],
                    sourceDataset: (value.stageDatasetID ?? revision.datasetID).flatMap { id in routing.datasets.first { $0.id == id } })
                if let source = item.sourceDataset {
                    guard revision.sourceDigests[source.id.uuidString] == source.contentDigest,
                          proposal.map({ $0.datasetDigest == source.contentDigest }) ?? true else { throw invalidRecallPartition() }
                    let graph: RoadNetwork
                    if let retained = sourceGraphs[source.id] { graph = retained }
                    else { graph = try network(datasetID: source.id); sourceGraphs[source.id] = graph }
                    item = item.validatingSourceNodes(in: graph)
                }
                stages.append(item)
                choices.append(.init(stageID: value.stage.id, pathID: pathID))
                if let pathID { selected[value.stage.id] = pathID }
            }
            let graph = try revision.datasetID.map { try network(datasetID: $0) }
            let transfers = try RecallRouteStageTransfer.options(stages: stages, graph: graph, selectedPathIDs: selected)
            let changed: Bool
            if let context = revision.modeSuggestion {
                let ids = Set(context.stages.flatMap(\.evidence).flatMap(\.intervalIDs))
                let current = ids.compactMap { latestTripReviews[$0]?.id }.sorted { $0.uuidString < $1.uuidString }
                changed = current != context.intervalReviewIDs || latestTripReviews[revision.movementID]?.id != context.movementReviewID
            } else { changed = false }
            return RecallRoutePartitionState(revision: revision, stages: stages, choices: choices, transfers: transfers,
                modeSuggestionReviewChanged: changed)
        }
    }
}

extension TransportNetworkPath {
    /// This match standing in for a saved line that no longer holds, under an id that depends only
    /// on that line and on the shape of this one.
    func rematch(of saved: TransportNetworkPath) throws -> TransportNetworkPath {
        struct Name: Encodable { let saved: UUID; let geometry: [GeoCoordinate]; let wayIDs: [Int64] }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let digest = Array(SHA256.hash(data: try encoder.encode(Name(saved: saved.id, geometry: geometry, wayIDs: wayIDs))))
        let id = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                             digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        var path = TransportNetworkPath(id: id, mode: mode, maximumSnapDistance: maximumSnapDistance, geometry: geometry, wayIDs: wayIDs,
            snaps: snaps, distanceMeters: distanceMeters, minimumDurationUnderProfile: minimumDurationUnderProfile,
            feasibleUnderProfile: feasibleUnderProfile, assumptions: assumptions)
        path.positionAdjustments = positionAdjustments
        return path
    }
}
