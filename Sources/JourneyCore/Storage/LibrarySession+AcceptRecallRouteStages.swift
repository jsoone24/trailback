import Foundation

extension LibrarySession {
    /// One append-only transaction, including all stage choices and suppression of
    /// earlier whole-interval candidates. A failed/cancelled save changes no rows.
    @discardableResult public func acceptRecallRouteStages(_ preview: RecallRouteStagePreview,
        choices: [RecallRouteStageChoice], reason: String, allowUnknownTransfers: Bool = false,
        allowUncertainFlightGeometry: Bool = false, allowWeakTransportGeometry: Bool = false) throws -> RecallRoutePartitionRevision {
        try Task.checkCancellation()
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000,
              choices.count == preview.stages.count, Set(choices.map(\.stageID)).count == choices.count,
              Set(choices.map(\.stageID)) == Set(preview.stages.map(\.id)) else {
            throw LibraryError.temporal(String(localized: "모든 이동 단계의 경로 또는 미확인을 선택하고 검토 이유를 적어주세요(4,000자 이내)."))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            // The transaction pins the current analysis, source bytes and reviews
            // while recomputing. Never persist geometry supplied by the caller.
            let boundaries = try preview.stages.map { item -> RecallRouteStageBoundary in
                guard let end = item.stage.observationIDs.last else { throw invalidRecallPartition() }
                return .init(endObservationID: end, mode: item.stage.mode)
            }
            let fresh = try prepareRecallRouteStages(tripID: preview.tripID, movementID: preview.movementID,
                datasetID: preview.dataset?.id, boundaries: boundaries, maximumSnapDistance: preview.maximumSnapDistance,
                modeSuggestion: preview.modeSuggestion, automaticallySelectSources: preview.automaticallySelectSources,
                languageReviewID: preview.languageReference?.humanReviewID)
            guard fresh.tripRevisionID == preview.tripRevisionID, fresh.analysisID == preview.analysisID,
                  fresh.analysisSignature == preview.analysisSignature, fresh.input.points == preview.input.points,
                  fresh.sourceDigests == preview.sourceDigests, fresh.dataset == preview.dataset,
                  fresh.supportingTrackPoints == preview.supportingTrackPoints,
                  fresh.reviewSignature == preview.reviewSignature, fresh.previousPartitionID == preview.previousPartitionID,
                  fresh.languageReference == preview.languageReference,
                  fresh.stages.count == preview.stages.count else { throw changedRecallStages() }
            let workspace = try tripWorkspace(tripID: preview.tripID)
            let active = try activeRecallRoutePartitions(workspace: workspace)
            guard !active.contains(where: { partition in
                partition.movementID != preview.movementID && partition.start < fresh.scope.end && partition.end > fresh.scope.start &&
                !Set(partition.coveredObservationIDs).isDisjoint(with: fresh.scope.observationIDs)
            }) else { throw LibraryError.temporal(String(localized: "이미 검토한 다른 이동 단계와 겹칩니다. 해당 이동을 먼저 수정해주세요.")) }
            // Preserve independently reviewed routes. Only flight reviews owned
            // by the partition being replaced may be superseded atomically.
            let previousFlightIDs = Set(active.first(where: { $0.id == fresh.previousPartitionID })?.stages.compactMap(\.flightProposalID) ?? [])
            let previousTransitIDs = Set(active.first(where: { $0.id == fresh.previousPartitionID })?.stages.compactMap(\.transitProposalID) ?? [])
            let otherRoutes = try journalRoutes(workspace: workspace, interval: DateInterval(start: fresh.scope.start, end: fresh.scope.end))
            guard !otherRoutes.contains(where: { ($0.kind == .transit && !previousTransitIDs.contains($0.proposalID)) || ($0.kind == .flight && !previousFlightIDs.contains($0.proposalID)) }) else {
                throw LibraryError.temporal(String(localized: "이 시간에 검토한 철도·항공 경로가 있습니다. 해당 경로를 먼저 검토해주세요. 기존 기록은 유지됩니다."))
            }
            // Every proposal read below is matched to this trip and analysis (`matches`, `scope.contains`),
            // so only those are read and decoded, not every road of the library.
            let routing = try routingSnapshot(tripID: preview.tripID, analysisID: fresh.analysisID)
            var selections: [RecallRouteStageSelection] = [], savedItems: [RecallRouteStagePreviewItem] = []
            var chosenPaths: [UUID: UUID] = [:]
            for (original, computed) in zip(preview.stages, fresh.stages) {
                try Task.checkCancellation()
                guard original.stage.mode == computed.stage.mode, original.stage.observationIDs == computed.stage.observationIDs,
                      original.unknownReason == computed.unknownReason,
                      let choice = choices.first(where: { $0.stageID == original.id }) else { throw changedRecallStages() }
                let proposal: RoadRouteProposal?
                let pathID: UUID?
                var transportPath: TransportNetworkPath?
                var flightOption: RecallFlightStageOption?
                var flightReviewID: UUID?
                var transitOption: RecallTransitStageOption?
                var transitReviewID: UUID?
                switch (original.proposal, computed.proposal) {
                case (nil, nil):
                    if let selected = choice.pathID {
                        if let old = original.transportPaths.first(where: { $0.id == selected && $0.feasibleUnderProfile }),
                           let freshPath = computed.transportPaths.first(where: { $0.matchesComputation(old) && $0.feasibleUnderProfile }) {
                            guard !freshPath.weakObservationFit || allowWeakTransportGeometry else {
                                throw LibraryError.temporal(String(localized: "위치 기록이 선로·항로에서 벗어난 정도를 확인하세요. 이 후보는 탑승을 확인하지 못합니다."))
                            }
                            transportPath = freshPath; pathID = freshPath.id
                        } else if let old = original.flightOptions.first(where: { $0.id == selected }),
                                  let freshOption = try computed.flightOptions.first(where: { try $0.matchesComputation(old) }) {
                            guard !freshOption.needsUncertaintyAcknowledgement || allowUncertainFlightGeometry else {
                                throw LibraryError.temporal(String(localized: "실제 항적이 없는 예상 경로나 항적 공백을 먼저 확인해주세요. 실제 비행 동선으로 확정하지 않습니다."))
                            }
                            let value = freshOption.proposal
                            let state = try flightRouteSnapshot()
                            if !state.proposals.contains(where: { $0.id == value.id }) {
                                try database.insert(value, id: value.id, kind: "flightProposal")
                            }
                            let review = try reviewFlightRoute(proposalID: value.id, keep: true, reason: reason)
                            flightOption = .init(label: freshOption.label, proposal: value, latestReviewID: review.id)
                            flightReviewID = review.id; pathID = value.id
                        } else if let old = original.transitOptions.first(where: { $0.id == selected }),
                                  let computedOption = try computed.transitOptions.first(where: { try $0.matchesComputation(old) }) {
                            let value = computedOption.proposal
                            let state = try transitRouteSnapshot()
                            if !state.proposals.contains(where: { $0.id == value.id }) {
                                try database.insert(value, id: value.id, kind: "transitProposal")
                            }
                            let review = try reviewTransitRoute(proposalID: value.id, optionID: computedOption.option.id, reason: reason)
                            transitOption = .init(label: computedOption.label, proposal: value, option: computedOption.option, latestReviewID: review.id)
                            transitReviewID = review.id; pathID = computedOption.option.id
                        } else {
                            throw changedRecallStages()
                        }
                    } else { pathID = nil }
                    proposal = nil
                case let (old?, new?):
                    guard RecallRouteComputation.matches(old, new) else { throw changedRecallStages() }
                    let selectedIndex: Int?
                    if let selected = choice.pathID {
                        guard let index = old.options.firstIndex(where: { $0.id == selected }),
                              old.options[index].path.feasibleUnderProfile == true else { throw changedRecallStages() }
                        selectedIndex = index
                    } else { selectedIndex = nil }
                    let retained = routing.proposals.last { RecallRouteComputation.matches($0, new) } ?? new
                    if retained.id == new.id { try database.insert(retained, id: retained.id, kind: "roadProposal") }
                    proposal = retained; pathID = selectedIndex.map { retained.options[$0].id }
                default: throw changedRecallStages()
                }
                let review: RoadRouteReview?
                if let proposal {
                    let value = RoadRouteReview(id: UUID(), proposalID: proposal.id, pathID: pathID, reason: reason,
                        createdAt: Date(), supersedesID: routing.review(for: proposal.id)?.id)
                    try database.insert(value, id: value.id, kind: "roadReview"); review = value
                } else { review = nil }
                if let pathID { chosenPaths[original.id] = pathID }
                let unknown = pathID == nil ? (computed.unknownReason ?? "이 단계의 경로를 미확인으로 남겼습니다.") : nil
                selections.append(.init(stage: original.stage, proposalID: proposal?.id, pathID: pathID,
                    reviewID: review?.id, unknownReason: unknown, transportPath: transportPath,
                    flightProposalID: flightOption?.proposal.id, flightReviewID: flightReviewID,
                    stageDatasetID: computed.sourceDataset?.id, transitProposalID: transitOption?.proposal.id,
                    transitOptionID: transitOption?.option.id, transitReviewID: transitReviewID))
                var savedItem = RecallRouteStagePreviewItem(stage: original.stage, proposal: proposal, unknownReason: unknown,
                    transportPaths: transportPath.map { [$0] } ?? [], flightOptions: flightOption.map { [$0] } ?? [],
                    transitOptions: transitOption.map { [$0] } ?? [],
                    sourceDataset: computed.sourceDataset)
                savedItem.originalSnapNodeIDs = computed.originalSnapNodeIDs
                savedItems.append(savedItem)
            }
            let graph = try fresh.dataset.map { try network(datasetID: $0.id) }
            let transfers = try RecallRouteStageTransfer.options(stages: savedItems, graph: graph, selectedPathIDs: chosenPaths)
            guard allowUnknownTransfers || transfers.allSatisfy({ $0.state == .sharedNetworkPosition }) else {
                throw LibraryError.temporal(String(localized: "단계 사이 연결이 미확인입니다. 공백을 확인한 뒤 미확인으로 남기기에 동의해주세요. 연결선은 만들지 않습니다."))
            }
            let id = UUID(), selectedIDs = Set(selections.compactMap(\.proposalID))
            let selectedFlightIDs = Set(selections.compactMap(\.flightProposalID))
            let selectedTransitIDs = Set(selections.compactMap(\.transitProposalID))
            for oldID in previousTransitIDs.subtracting(selectedTransitIDs) {
                _ = try reviewTransitRoute(proposalID: oldID, optionID: nil,
                    reason: "이동 단계 검토 \(id)로 대체했습니다. 이전 시간표 경로는 이력에 보존됩니다.")
            }
            for oldID in previousFlightIDs.subtracting(selectedFlightIDs) {
                _ = try reviewFlightRoute(proposalID: oldID, keep: false,
                    reason: "이동 단계 검토 \(id)로 대체했습니다. 이전 항공 경로는 이력에 보존됩니다.")
            }
            for proposal in routing.proposals where fresh.scope.contains(proposal) && !selectedIDs.contains(proposal.id) {
                let previous = routing.review(for: proposal.id)
                if let previous, previous.pathID == nil { continue }
                let replacement = RoadRouteReview(id: UUID(), proposalID: proposal.id, pathID: nil,
                    reason: "이동 단계 검토 \(id.uuidString)로 대체했습니다. 이전 경로는 이력에 보존됩니다.",
                    createdAt: Date(), supersedesID: previous?.id)
                try database.insert(replacement, id: replacement.id, kind: "roadReview")
            }
            let revision = RecallRoutePartitionRevision(id: id, method: RecallRoutePartitionRevision.methodVersion,
                tripID: fresh.tripID, tripRevisionID: fresh.tripRevisionID, analysisID: fresh.analysisID,
                analysisSignature: fresh.analysisSignature, movementID: fresh.movementID, start: fresh.scope.start, end: fresh.scope.end,
                observationIDs: fresh.input.points.map(\.id), coveredObservationIDs: fresh.scope.observationIDs.sorted { $0.uuidString < $1.uuidString },
                datasetID: fresh.dataset?.id, stages: selections, transfers: transfers, sourceDigests: fresh.sourceDigests,
                reason: reason, createdAt: Date(), supersedesID: fresh.previousPartitionID, modeSuggestion: fresh.modeSuggestion,
                languageReference: fresh.languageReference)
            try database.insert(revision, id: revision.id, kind: "recallRoutePartition")
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return revision
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func changedRecallStages() -> LibraryError {
        .temporal(String(localized: "위치·시각 자료나 경로 검토가 바뀌었습니다. 최신 이동 단계를 다시 계산한 뒤 저장하세요."))
    }
}
