import Foundation

extension LibrarySession {
    /// Choose a source per stage/region/mode, not the last imported NYC extract.
    /// Each covering source still has to pass real connectivity and time bounds.
    func prepareAutomaticRecallNetworkStage(workspace: TripWorkspace, movementID: UUID, stage: RecallRouteStage,
        input: RecallRouteStageInput, datasets: [NetworkDataset], extents: [UUID: NetworkCoverageExtent], mode: RoadMode?,
        maximumSnapDistance: Double, constraints: PhotoTrackRouteConstraints, verified: inout Set<UUID>,
        verifiedTrialGraphs: [UUID: RoadNetwork] = [:]) throws -> RecallRouteStagePreviewItem {
        let index = Dictionary(uniqueKeysWithValues: input.points.map { ($0.id, $0) })
        let points = stage.observationIDs.compactMap { index[$0] }
        let isTransport = [.rail, .ferry].contains(stage.mode)
        let covering = datasets.filter { source in
            guard !isTransport || source.includesTransportWays == true else { return false }
            return extents[source.id].map { extent in points.allSatisfy { extent.contains($0.coordinate, marginMeters: maximumSnapDistance) } } ?? false
        }.sorted { $0.importedAt == $1.importedAt ? $0.id.uuidString < $1.id.uuidString : $0.importedAt > $1.importedAt }
        var firstFailure: RecallRouteStagePreviewItem?
        var bestTransport: (item: RecallRouteStagePreviewItem, quality: Int, worstSnap: Double, totalSnap: Double)?
        for source in covering {
            try Task.checkCancellation()
            do {
            let graph = try verifiedTrialGraphs[source.id] ?? network(datasetID: source.id)
            if isTransport {
                guard TransportNetworkRouter.hasEligibleWays(in: graph, mode: stage.mode) else { continue }
                let result = try TransportNetworkRouter.evaluate(in: graph, mode: stage.mode, points: points,
                    maximumSnapDistance: maximumSnapDistance,
                    movingAsideExcept: trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id), width: routingWorkers)
                let item = RecallRouteStagePreviewItem(stage: stage, proposal: nil,
                    unknownReason: result.failure, transportPaths: result.paths, sourceDataset: source,
                    transportFailure: result.kind).validatingSourceNodes(in: graph)
                if item.unknownReason == nil {
                    let scores = item.transportPaths.filter(\.feasibleUnderProfile).compactMap { path -> (Int, Double, Double)? in
                        path.maximumObservationOffsetMeters.map { maximum in
                            (path.weakObservationFit ? 1 : 0, maximum, path.snaps.reduce(0) { $0 + $1.distanceMeters })
                        }
                    }
                    if let score = scores.min(by: { $0 < $1 }),
                       bestTransport.map({ score < ($0.quality, $0.worstSnap, $0.totalSnap) }) ?? true {
                        bestTransport = (item, score.0, score.1, score.2)
                        // No source can improve an exact match; ordering already
                        // preserves the existing deterministic preference on ties.
                        if score.1 == 0 { break }
                    }
                } else if firstFailure == nil { firstFailure = item }
            } else if let mode {
                let snapIndex = try roadSnapIndex(source: source, graph: graph, mode: mode)
                let proposal = try proposeRoadRoute(workspace: workspace, movementID: movementID, source: source, mode: mode,
                    maximumSnapDistance: maximumSnapDistance, includedPointIDs: stage.observationIDs, index: snapIndex,
                    existing: [], trackConstraints: constraints, verifiedTrackSources: &verified, persist: false)
                let reason = proposal.unknownReason ?? (proposal.options.contains(where: { $0.path.feasibleUnderProfile == true })
                    ? nil : "촬영 시각 안에 이동 가능한 경로를 찾지 못했습니다.")
                let item = RecallRouteStagePreviewItem(stage: stage, proposal: proposal, unknownReason: reason, sourceDataset: source).validatingSourceNodes(in: graph)
                if reason == nil { return item }
                if firstFailure == nil { firstFailure = item }
            }
            } catch is CancellationError { throw CancellationError() }
            catch {
                if firstFailure == nil {
                    firstFailure = .init(stage: stage, proposal: nil,
                        unknownReason: "\(source.title) 자료의 연결을 확인하지 못했습니다. 다른 지역·수단 자료도 대조했습니다. " + error.localizedDescription,
                        transportFailure: isTransport ? .sourceUnverified : nil)
                }
            }
        }
        return bestTransport?.item ?? firstFailure ?? .init(stage: stage, proposal: nil,
            unknownReason: "이 지역·수단에 맞는 보관 자료가 없습니다. 필요한 지도·선로·항로 자료를 연결하세요.",
            transportFailure: isTransport ? .noEligibleWays : nil)
    }
}
