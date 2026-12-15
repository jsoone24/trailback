import Foundation

extension LibrarySession {
    public func prepareRecallRouteStages(tripID: UUID, movementID: UUID, datasetID: UUID?,
        boundaries: [RecallRouteStageBoundary], maximumSnapDistance: Double = 100,
        modeSuggestion: RecallRouteModeSuggestionReference? = nil, automaticallySelectSources: Bool = false,
        languageReviewID: UUID? = nil) throws -> RecallRouteStagePreview {
        try prepareRecallRouteStages(tripID: tripID, movementID: movementID, datasetID: datasetID,
            boundaries: boundaries, maximumSnapDistance: maximumSnapDistance, modeSuggestion: modeSuggestion,
            automaticallySelectSources: automaticallySelectSources, languageReviewID: languageReviewID, railTrialContext: nil)
    }

    func prepareRecallRouteStages(tripID: UUID, movementID: UUID, datasetID: UUID?,
        boundaries: [RecallRouteStageBoundary], maximumSnapDistance: Double,
        modeSuggestion: RecallRouteModeSuggestionReference? = nil, automaticallySelectSources: Bool,
        languageReviewID: UUID? = nil, railTrialContext: RecallRailTrialContext?,
        transactionWorkspace: TripWorkspace? = nil) throws -> RecallRouteStagePreview {
        try Task.checkCancellation()
        guard (1...16).contains(boundaries.count), maximumSnapDistance.isFinite, (0...1000).contains(maximumSnapDistance) else {
            throw LibraryError.temporal(String(localized: "한 번에16개 이내의 이동 단계와0~1,000m의 도로 연결 범위를 정해주세요."))
        }
        let workspace = try railTrialContext?.workspace ?? transactionWorkspace ?? tripWorkspace(tripID: tripID)
        guard workspace.revision.trip.id == tripID, !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis,
              let movement = analysis.movements.first(where: { $0.id == movementID }),
              railTrialContext != nil || Set(workspace.observations.map(\.id)).count == workspace.observations.count,
              Set(movement.pointIDs).count == movement.pointIDs.count else {
            throw LibraryError.temporal(String(localized: "현재 여행의 위치·시각 자료를 다시 분석한 뒤 이동 단계를 확인하세요."))
        }
        let points = railTrialContext?.points ?? Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let base = movement.pointIDs.compactMap { points[$0] }
        guard base.count == movement.pointIDs.count else { throw LibraryError.temporal(String(localized: "이동 구간의 원래 위치 기록이 부족합니다.")) }
        let constraints = try railTrialContext?.constraints ?? PhotoTrackRouteConstraints(observations: workspace.observations)
        let selection = try constraints.select(photoPoints: base)
        if let reason = selection.unknownReason { throw LibraryError.temporal(reason) }
        guard Set(base.map(\.id)).isSubset(of: Set(selection.points.map(\.id))) else {
            throw LibraryError.temporal(String(localized: "원래 위치 기록 일부가 묶여 전환 기준을 하나로 고를 수 없습니다. 동시각 기록을 먼저 검토하세요."))
        }
        let input = try RecallRouteStageInput(points: selection.points)
        let stages = try input.makeStages(boundaries: boundaries)
        for (before, after) in zip(stages, stages.dropFirst()) where before.mode == after.mode {
            if [.road, .walking, .cycling].contains(before.mode) {
                throw LibraryError.temporal(String(localized: "같은 수단이 연속되면 하나의 단계로 합쳐주세요. 나누어 계산하면 전환 지점의 회전 제한을 놓칠 수 있습니다."))
            }
        }
        var verified = railTrialContext?.verifiedTrackSources ?? []
        try verifyRoutingTrackSupport(input.points.filter { $0.origin.isTrackEvidence } + selection.supportingTrackPoints,
            verified: &verified)
        railTrialContext?.verifiedTrackSources = verified
        let observations = input.points + selection.supportingTrackPoints
        let provenance: (digests: [String: String], mapPlaces: [PhotoMapPlaceReference])
        if let railTrialContext {
            let ids = Set(observations.map(\.sourceID))
            if let cached = railTrialContext.provenance[ids] {
                provenance = cached
            } else {
                provenance = try journalObservationProvenance(observations, knownSources: railTrialContext.evidenceSources)
                railTrialContext.provenance[ids] = provenance
            }
        } else {
            provenance = try journalObservationProvenance(observations)
        }
        var digests = provenance.digests
        var languageReference: AIRouteLanguageReference?
        if let languageReviewID {
            let value = try readAIRouteLanguageReference(reviewID: languageReviewID)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let inputDigest = FileDigest.sha256(try encoder.encode(input.points))
            guard value.context.tripID == tripID, value.context.tripRevisionID == workspace.revision.id,
                  value.context.analysisID == analysis.id, value.context.movementID == movementID,
                  value.context.fullInputDigest == inputDigest else { throw AIJournalError.staleInput }
            languageReference = value.reference
        }
        if let modeSuggestion {
            let current = try readRecallModeSuggestions(workspace: workspace, movementID: movementID, input: input, sourceDigests: provenance.digests)
            guard current.reference == modeSuggestion else {
                throw LibraryError.temporal(String(localized: "수단 제안에 쓰인 위치·이동 해석이나 사용자 검토가 바뀌었습니다. 최신 제안을 다시 확인해주세요."))
            }
            digests.merge(current.sourceDigests) { _, fresh in fresh }
        }
        let routing = try railTrialContext?.routing ?? reviewedRoadRoutingSnapshot()
        let dataset: NetworkDataset?
        let graph: RoadNetwork?
        if let datasetID {
            guard let source = routing.datasets.first(where: { $0.id == datasetID }) else {
                throw LibraryError.temporal(String(localized: "이 보관함에 가져온 도로·보행로 자료를 선택하세요."))
            }
            dataset = source; graph = try network(datasetID: source.id)
            digests[source.id.uuidString] = source.contentDigest
        } else { dataset = nil; graph = nil }
        let railTrialNetworks = railTrialContext?.networks
        var automaticExtents = railTrialNetworks?.extents ?? [:]
        if railTrialNetworks == nil && automaticallySelectSources && dataset == nil && stages.contains(where: { [.road, .walking, .cycling, .rail, .ferry].contains($0.mode) }) {
            guard routing.datasets.count <= 64 else { throw LibraryError.temporal(String(localized: "교통망 자료64개 이하에서 자동 선택할 수 있습니다.")) }
            for source in routing.datasets {
                try Task.checkCancellation()
                do { automaticExtents[source.id] = try networkExtent(datasetID: source.id) }
                catch is CancellationError { throw CancellationError() }
                catch { continue }
            }
        }
        var results: [RecallRouteStagePreviewItem] = [], transitNotes: [String] = []
        for stage in stages {
            try Task.checkCancellation()
            var timetableWithoutShape = false
            var timetableCheckedWithoutMatch = false
            if automaticallySelectSources, dataset == nil, railTrialNetworks?.fileOnly != true,
               [.rail, .ferry].contains(stage.mode) {
                let byID = Dictionary(uniqueKeysWithValues: input.points.map { ($0.id, $0) })
                let transit = try prepareRecallTransitStage(workspace: workspace, stage: stage,
                    points: stage.observationIDs.compactMap { byID[$0] }, trialInputs: railTrialContext?.transit)
                digests.merge(transit.digests) { _, fresh in fresh }; transitNotes += transit.notes
                timetableWithoutShape = transit.missingShape
                timetableCheckedWithoutMatch = !transit.digests.isEmpty && transit.options.isEmpty
                if !transit.options.isEmpty {
                    results.append(.init(stage: stage, proposal: nil, unknownReason: nil, transitOptions: transit.options)); continue
                }
            }
            if stage.mode == .flight {
                let byID = Dictionary(uniqueKeysWithValues: input.points.map { ($0.id, $0) })
                let options = try prepareRecallFlightStage(workspace: workspace, points: stage.observationIDs.compactMap { byID[$0] })
                for option in options {
                    digests[option.proposal.evidenceID.uuidString] = option.proposal.evidenceDigest
                    digests.merge(option.proposal.sourceDigests) { _, fresh in fresh }
                }
                results.append(.init(stage: stage, proposal: nil,
                    unknownReason: options.isEmpty ? "이 구간과 맞는 항공 문서·시각·비행 위치 근거를 먼저 연결하세요. 실제 항적을 임의로 만들지 않습니다." : nil,
                    flightOptions: options))
                continue
            }
            let mode: RoadMode?
            let unavailable: String
            switch stage.mode {
            case .road: mode = .driving; unavailable = "차량 경로를 계산할 도로망 자료가 필요합니다."
            case .walking: mode = .walking; unavailable = "도보 경로를 계산할 보행로 자료가 필요합니다."
            case .cycling: mode = .cycling; unavailable = "자전거 경로를 계산할 도로망 자료가 필요합니다."
            case .rail: mode = nil; unavailable = "철도·대중교통 노선 형상과 운행 근거를 연결해야 합니다. 현재 경로는 미확인입니다."
            case .flight: mode = nil; unavailable = "항공편·비행 경로 근거를 연결해야 합니다. 현재 경로는 미확인입니다."
            case .ferry: mode = nil; unavailable = "페리·선박의 항로 형상과 운항 근거를 연결해야 합니다. 도로 경로로 대신하지 않으며 현재 경로는 미확인입니다."
            case .unknown: mode = nil; unavailable = "이동 수단과 경로를 아직 정하지 않았습니다."
            }
            if automaticallySelectSources, dataset == nil, stage.mode != .unknown {
                var item = try prepareAutomaticRecallNetworkStage(workspace: workspace, movementID: movementID, stage: stage,
                    input: input, datasets: railTrialNetworks?.sources ?? routing.datasets, extents: automaticExtents, mode: mode,
                    maximumSnapDistance: maximumSnapDistance, constraints: constraints, verified: &verified,
                    verifiedTrialGraphs: railTrialNetworks?.graphs ?? [:])
                item.timetableWithoutShape = timetableWithoutShape
                item.timetableCheckedWithoutMatch = timetableCheckedWithoutMatch
                if item.transportPaths.isEmpty, item.transportFailure == .noEligibleWays || item.transportFailure == nil {
                    if timetableWithoutShape {
                        item.unknownReason = "시간표 후보는 있지만 지도에 그릴 노선 형상이 없습니다. 이 구간은 미확인입니다."
                    } else if timetableCheckedWithoutMatch {
                        item.unknownReason = "가까운 역·정류장의 시간표를 대조했지만 위치와 시각에 맞는 노선 형상 후보를 찾지 못했습니다. 실제 경로는 미확인입니다."
                    }
                }
                if let source = item.sourceDataset { digests[source.id.uuidString] = source.contentDigest }
                results.append(item); continue
            }
            guard let mode, let dataset, let graph else {
                if [.rail, .ferry].contains(stage.mode), let graph {
                    guard TransportNetworkRouter.hasEligibleWays(in: graph, mode: stage.mode) else {
                        results.append(.init(stage: stage, proposal: nil,
                            unknownReason: "선택한 자료에 이 이동 수단에 사용할 수 있는 선로·항로가 없습니다.",
                            sourceDataset: dataset))
                        continue
                    }
                    let byID = Dictionary(uniqueKeysWithValues: input.points.map { ($0.id, $0) })
                    let points = stage.observationIDs.compactMap { byID[$0] }
                    let result = try TransportNetworkRouter.evaluate(in: graph, mode: stage.mode, points: points,
                        maximumSnapDistance: maximumSnapDistance,
                        movingAsideExcept: trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id), width: routingWorkers)
                    results.append(.init(stage: stage, proposal: nil,
                        unknownReason: result.failure, transportPaths: result.paths, sourceDataset: dataset))
                    continue
                }
                results.append(RecallRouteStagePreviewItem(stage: stage, proposal: nil, unknownReason: unavailable))
                continue
            }
            let index = try roadSnapIndex(source: dataset, graph: graph, mode: mode)
            let proposal = try proposeRoadRoute(workspace: workspace, movementID: movementID, source: dataset,
                mode: mode, maximumSnapDistance: maximumSnapDistance, includedPointIDs: stage.observationIDs,
                index: index, existing: [], trackConstraints: constraints, verifiedTrackSources: &verified,
                persist: false)
            let reason = proposal.unknownReason ?? (proposal.options.contains { $0.path.feasibleUnderProfile == true }
                ? nil : "기록된 시간 안에 이동 가능한 경로를 찾지 못했습니다. 시각·수단·자료를 확인하세요.")
            results.append(RecallRouteStagePreviewItem(stage: stage, proposal: proposal, unknownReason: reason, sourceDataset: dataset))
        }
        let transfers = try RecallRouteStageTransfer.options(stages: results, graph: graph)
        var warnings = (movement.kind == .gap ? [String(localized: "기록 공백 안의 이동입니다. 선택한 수단·전환 기준은 검토할 가설입니다.")] : []) + transitNotes
        if transfers.contains(where: { $0.state != .sharedNetworkPosition }) {
            warnings.append(String(localized: "이동 단계 사이의 전환 연결이 미확인인 후보가 있습니다. 전환 위치를 별도로 검토하세요."))
        }
        try Task.checkCancellation()
        let start = input.points[0].timestamp, end = input.points[input.points.count - 1].timestamp
        let support = selection.supportingTrackPoints.filter { $0.timestamp >= start && $0.timestamp <= end }
        let scope = RecallRoutePartitionScope(tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
            movementID: movementID, start: start, end: end, observationIDs: Set((input.points + support).map(\.id)))
        // Day trials exclude movements with an existing stage review before
        // building the context, within the same immutable read transaction.
        let previousID = railTrialContext == nil
            ? try activeRecallRoutePartitions(workspace: workspace).first { $0.movementID == movementID }?.id : nil
        return RecallRouteStagePreview(tripID: tripID, tripRevisionID: workspace.revision.id, analysisID: analysis.id,
            analysisSignature: analysis.inputSignature, movementID: movementID, dataset: dataset,
            maximumSnapDistance: maximumSnapDistance, input: input, stages: results, transfers: transfers, sourceDigests: digests,
            warnings: warnings, previousPartitionID: previousID, modeSuggestion: modeSuggestion,
            reviewSignature: try recallTransitStageReviewSignature(results, previous: recallFlightStageReviewSignature(results,
                roadSignature: recallStageReviewSignature(routing: routing, scope: scope))),
            supportingTrackPoints: selection.supportingTrackPoints, automaticallySelectSources: automaticallySelectSources,
            languageReference: languageReference)
    }

    func recallStageReviewSignature(routing: RoutingSnapshot, scope: RecallRoutePartitionScope) throws -> String {
        let latest = Dictionary(routing.reviews.map { ($0.proposalID, $0) }, uniquingKeysWith: { _, newer in newer })
        let reviews = routing.proposals.filter { scope.contains($0) }
            .compactMap { latest[$0.id] }.sorted { $0.proposalID.uuidString < $1.proposalID.uuidString }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return FileDigest.sha256(try encoder.encode(reviews))
    }
}
