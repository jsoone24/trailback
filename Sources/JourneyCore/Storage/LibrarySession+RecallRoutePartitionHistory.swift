import Foundation

extension LibrarySession {
    public func recallRoutePartitions(tripID: UUID) throws -> [RecallRoutePartitionRevision] {
        try database.entities("recallRoutePartition", as: RecallRoutePartitionRevision.self).filter { $0.tripID == tripID }
    }

    func activeRecallRoutePartitions(workspace: TripWorkspace) throws -> [RecallRoutePartitionRevision] {
        guard !workspace.isAnalysisStale, let analysis = workspace.analysis else { return [] }
        var latest: [UUID: RecallRoutePartitionRevision] = [:]
        for revision in try recallRoutePartitions(tripID: workspace.revision.trip.id) where revision.analysisID == analysis.id {
            latest[revision.movementID] = revision
        }
        guard Set(workspace.observations.map(\.id)).count == workspace.observations.count else { throw invalidRecallPartition() }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        // A move whose newest composition was taken back has no stages, and the one taken back is not checked.
        latest = latest.filter { $0.value.isRetracted != true }
        for revision in latest.values {
            guard revision.method == RecallRoutePartitionRevision.methodVersion,
                  revision.tripRevisionID == workspace.revision.id, revision.analysisSignature == analysis.inputSignature,
                  analysis.movements.contains(where: { $0.id == revision.movementID }),
                  revision.createdAt.timeIntervalSince1970.isFinite, !revision.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  revision.reason.count <= 4000, (1...16).contains(revision.stages.count),
                  Set(revision.stages.map { $0.stage.id }).count == revision.stages.count else { throw invalidRecallPartition() }
            let points = revision.observationIDs.compactMap { byID[$0] }
            guard points.count == revision.observationIDs.count,
                  points.first?.timestamp == revision.start, points.last?.timestamp == revision.end,
                  Set(revision.observationIDs).isSubset(of: Set(revision.coveredObservationIDs)) else { throw invalidRecallPartition() }
            let input = try RecallRouteStageInput(points: points)
            let expected = try input.makeStages(boundaries: revision.stages.map {
                guard let end = $0.stage.observationIDs.last else { throw invalidRecallPartition() }
                return RecallRouteStageBoundary(endObservationID: end, mode: $0.stage.mode)
            })
            guard zip(expected, revision.stages).allSatisfy({ $0.observationIDs == $1.stage.observationIDs }),
                  revision.transfers.count == max(0, revision.stages.count - 1) else { throw invalidRecallPartition() }
        }
        return latest.values.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
    }

    /// Takes a move's saved stages back, so the move is worked out automatically again. Append-only, as a
    /// pinned route's retraction is: a copy of the composition marked retracted goes on top of it, and its
    /// own train, flight and road choices are withdrawn as a newer composition withdraws them, so none stays
    /// drawn over the move or stands in the way of stages saved there later.
    @discardableResult public func retractRecallRoutePartition(id: UUID, reason: String) throws -> RecallRoutePartitionRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000 else { throw invalidRecallPartition() }
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let old = try database.entities("recallRoutePartition", as: RecallRoutePartitionRevision.self).first(where: { $0.id == id }),
                  old.isRetracted != true,
                  try recallRoutePartitions(tripID: old.tripID)
                    .last(where: { $0.movementID == old.movementID && $0.analysisID == old.analysisID })?.id == id else {
                throw LibraryError.temporal(String(localized: "되돌릴 이동 단계가 이미 바뀌었습니다. 일정에서 다시 고르세요."))
            }
            let note = "이동 단계 \(old.id.uuidString)를 되돌렸습니다. 이전 경로는 이력에 보존됩니다."
            for proposalID in Set(old.stages.compactMap(\.transitProposalID)) {
                _ = try reviewTransitRoute(proposalID: proposalID, optionID: nil, reason: note)
            }
            for proposalID in Set(old.stages.compactMap(\.flightProposalID)) {
                _ = try reviewFlightRoute(proposalID: proposalID, keep: false, reason: note)
            }
            let routing = try routingSnapshot(tripID: old.tripID, analysisID: old.analysisID)
            for proposalID in Set(old.stages.compactMap(\.proposalID)) {
                let previous = routing.review(for: proposalID)
                if let previous, previous.pathID == nil { continue }
                let withdrawn = RoadRouteReview(id: UUID(), proposalID: proposalID, pathID: nil, reason: note,
                    createdAt: Date(), supersedesID: previous?.id)
                try database.insert(withdrawn, id: withdrawn.id, kind: "roadReview")
            }
            var value = RecallRoutePartitionRevision(id: UUID(), method: old.method, tripID: old.tripID,
                tripRevisionID: old.tripRevisionID, analysisID: old.analysisID, analysisSignature: old.analysisSignature,
                movementID: old.movementID, start: old.start, end: old.end, observationIDs: old.observationIDs,
                coveredObservationIDs: old.coveredObservationIDs, datasetID: old.datasetID, stages: old.stages,
                transfers: old.transfers, sourceDigests: old.sourceDigests, reason: reason, createdAt: Date(),
                supersedesID: old.id, modeSuggestion: old.modeSuggestion, languageReference: old.languageReference)
            value.isRetracted = true
            try database.insert(value, id: value.id, kind: "recallRoutePartition")
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// ⌘Z of `retractRecallRoutePartition`: the stages taken back (`id`, the retracting row) stand again, with
    /// the road, train and flight choices the retraction withdrew. Append-only too: a copy that is not
    /// retracted goes on top, and each choice gets a new review naming the same path. Turned away when
    /// anything was saved on the move since, so a later choice of the owner is never overwritten.
    /// When the trip has been worked out again since, the stages are saved on the same move of the analysis
    /// standing now, which never takes a retracted row along, and that row is returned.
    @discardableResult public func restoreRecallRoutePartition(id: UUID, reason: String) throws -> RecallRoutePartitionRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000 else { throw invalidRecallPartition() }
        if let carried = try restoreRecallRoutePartitionOnNewerAnalysis(id: id, reason: reason) { return carried }
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let old = try database.entities("recallRoutePartition", as: RecallRoutePartitionRevision.self).first(where: { $0.id == id }),
                  old.isRetracted == true,
                  try recallRoutePartitions(tripID: old.tripID)
                    .last(where: { $0.movementID == old.movementID && $0.analysisID == old.analysisID })?.id == id else {
                throw LibraryError.temporal(String(localized: "되살릴 이동 단계가 이미 바뀌었습니다. 일정에서 다시 고르세요."))
            }
            let routing = try routingSnapshot(tripID: old.tripID, analysisID: old.analysisID)
            for stage in old.stages {
                if let proposalID = stage.proposalID, routing.review(for: proposalID)?.pathID != stage.pathID {
                    let review = RoadRouteReview(id: UUID(), proposalID: proposalID, pathID: stage.pathID, reason: reason,
                        createdAt: Date(), supersedesID: routing.review(for: proposalID)?.id)
                    try database.insert(review, id: review.id, kind: "roadReview")
                }
                if let proposalID = stage.transitProposalID, let option = stage.transitOptionID {
                    _ = try reviewTransitRoute(proposalID: proposalID, optionID: option, reason: reason)
                }
                if let proposalID = stage.flightProposalID, stage.flightReviewID != nil {
                    _ = try reviewFlightRoute(proposalID: proposalID, keep: true, reason: reason)
                }
            }
            var value = RecallRoutePartitionRevision(id: UUID(), method: old.method, tripID: old.tripID,
                tripRevisionID: old.tripRevisionID, analysisID: old.analysisID, analysisSignature: old.analysisSignature,
                movementID: old.movementID, start: old.start, end: old.end, observationIDs: old.observationIDs,
                coveredObservationIDs: old.coveredObservationIDs, datasetID: old.datasetID, stages: old.stages,
                transfers: old.transfers, sourceDigests: old.sourceDigests, reason: reason, createdAt: Date(),
                supersedesID: old.id, modeSuggestion: old.modeSuggestion, languageReference: old.languageReference)
            value.isRetracted = nil
            try database.insert(value, id: value.id, kind: "recallRoutePartition")
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// `restoreRecallRoutePartition` of a row whose analysis the trip no longer uses: nil while it does.
    private func restoreRecallRoutePartitionOnNewerAnalysis(id: UUID, reason: String) throws -> RecallRoutePartitionRevision? {
        let rows = try database.entities("recallRoutePartition", as: RecallRoutePartitionRevision.self)
        guard let old = rows.first(where: { $0.id == id }) else { return nil }
        let current = try tripWorkspace(tripID: old.tripID)
        guard let analysis = current.analysis, analysis.id != old.analysisID else { return nil }
        let changed = LibraryError.temporal(String(localized: "되살릴 이동 단계가 이미 바뀌었습니다. 일정에서 다시 고르세요."))
        guard old.isRetracted == true, !current.isAnalysisStale,
              rows.last(where: { $0.tripID == old.tripID && $0.movementID == old.movementID && $0.analysisID == old.analysisID })?.id == id
        else { throw changed }
        let historical = try tripWorkspace(tripID: old.tripID, analysisID: old.analysisID)
        guard let earlier = historical.analysis,
              let movementID = RecallMovementMatch.pairs(old: RecallMovementMatch.spans(earlier, observations: historical.observations),
                new: RecallMovementMatch.spans(analysis, observations: current.observations))[old.movementID],
              // Stages saved on the move since stand: they are never overwritten.
              try !activeRecallRoutePartitions(workspace: current).contains(where: { $0.movementID == movementID }) else { throw changed }
        let routing = try routingSnapshot()
        let roads = Dictionary(routing.proposals.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        guard let carried = try carryRecallRoutePartition(old, to: movementID, of: analysis.id,
            remap: RecallMovementMatch.remapper(old: historical.observations, new: current.observations), reason: reason,
            roads: roads, flights: flightRouteSnapshot(), transit: transitRouteSnapshot()) else { throw changed }
        return carried
    }

    func invalidRecallPartition() -> LibraryError {
        .temporal(String(localized: "저장된 이동 단계와 현재 위치 근거를 확인할 수 없습니다. 기존 기록은 유지됩니다."))
    }
}
