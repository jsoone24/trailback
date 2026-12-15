import Foundation

public enum RecallRoadRecheckKind: Sendable { case obsoleteDrivingTiming, walkingSearchLimit }

public struct RecallDrivingRecheckPlan: Sendable {
    let kind: RecallRoadRecheckKind
    public struct Batch: Sendable {
        let datasetID: UUID
        let proposalIDs: [UUID]
        public var count: Int { proposalIDs.count }
    }
    let tripID: UUID
    let revisionID: UUID
    let analysisID: UUID
    public let batches: [Batch]
    public var count: Int { batches.reduce(0) { $0 + $1.count } }
}

/// Per-source findings; a different source can still supply a drawable line for the same movement.
public enum RecallDrivingGap: Hashable, Sendable {
    case timeConflict, unattached, other

    init(_ proposal: RoadRouteProposal) {
        if !proposal.options.isEmpty && proposal.options.allSatisfy({ $0.path.feasibleUnderProfile == false }) ||
            proposal.unknownReason == RecallRoadSourcePreview.timeLowerBoundReason { self = .timeConflict }
        else if proposal.unknownReason?.contains("observations have no eligible edge within") == true { self = .unattached }
        else { self = .other }
    }
}

public struct RecallDrivingRecheckResult: Sendable {
    public let checked: Int
    public let candidates: Int
    public let skipped: Int
    public let gaps: [UUID: RecallDrivingGap]
    public let candidateProposalIDs: Set<UUID>
}

extension LibrarySession {
    /// Review-free refresh of obsolete full vehicle candidates, using their
    /// exact original evidence and retained source; no new trip analysis.
    public func prepareRecallDrivingRecheck(tripID: UUID, revisionID: UUID, analysisID: UUID,
        day: TripRecallDay? = nil) throws -> RecallDrivingRecheckPlan {
        try prepareRecallRoadRecheck(.obsoleteDrivingTiming, tripID: tripID, revisionID: revisionID, analysisID: analysisID, day: day)
    }

    /// Select intervals with no drawable saved road line, independently of the user's
    /// current camera, selected day, or visible map filters. Reading this plan never writes a route.
    public func prepareMissingRoadDrivingRecheck(tripID: UUID, revisionID: UUID, analysisID: UUID) throws -> RecallDrivingRecheckPlan {
        let map = try recallMapSnapshot(tripID: tripID, includeRoadCandidates: true)
        guard map.tripRevisionID == revisionID, map.analysisID == analysisID else { throw changedDrivingRecheck() }
        let drawn = Set(map.map.layers.compactMap { layer -> UUID? in
            guard layer.roadProposalID != nil, layer.mapLineParts.contains(where: { $0.count >= 2 }) else { return nil }
            return layer.movementID
        })
        return try prepareRecallRoadRecheck(.obsoleteDrivingTiming, tripID: tripID, revisionID: revisionID,
            analysisID: analysisID, day: nil, excludingDrawn: drawn)
    }

    public func prepareRecallRoadRecheck(_ kind: RecallRoadRecheckKind, tripID: UUID, revisionID: UUID,
        analysisID: UUID, day: TripRecallDay? = nil) throws -> RecallDrivingRecheckPlan {
        try prepareRecallRoadRecheck(kind, tripID: tripID, revisionID: revisionID, analysisID: analysisID, day: day, excludingDrawn: [])
    }

    private func prepareRecallRoadRecheck(_ kind: RecallRoadRecheckKind, tripID: UUID, revisionID: UUID,
        analysisID: UUID, day: TripRecallDay?, excludingDrawn: Set<UUID>) throws -> RecallDrivingRecheckPlan {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try drivingRecheckWorkspace(tripID: tripID, revisionID: revisionID, analysisID: analysisID)
            let ids = Set((workspace.analysis?.movements ?? []).filter {
                day?.overlaps(start: $0.start, end: $0.end) ?? true
            }.map(\.id))
            let selection = try roadRecheckSelection(kind, workspace: workspace, movementIDs: ids.subtracting(excludingDrawn))
            let ordered = Dictionary(grouping: selection, by: \.datasetID).sorted { $0.key.uuidString < $1.key.uuidString }
            let batches = ordered.flatMap { source, proposals in
                let ids = proposals.sorted { $0.points[0].timestamp == $1.points[0].timestamp ?
                    $0.id.uuidString < $1.id.uuidString : $0.points[0].timestamp < $1.points[0].timestamp }.map(\.id)
                return stride(from: 0, to: ids.count, by: 12).map { offset in
                    RecallDrivingRecheckPlan.Batch(datasetID: source, proposalIDs: Array(ids[offset..<min(offset + 12, ids.count)]))
                }
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return .init(kind: kind, tripID: tripID, revisionID: revisionID, analysisID: analysisID, batches: batches)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// An explicit analysisID on the general coverage API opens *history*.
    /// Read the live workspace and verify the exact plan revision inside one transaction.
    public func currentDrivingRecheckCoverage(plan: RecallDrivingRecheckPlan, day: TripRecallDay) throws -> RecallRouteCoverageSnapshot {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try drivingRecheckWorkspace(tripID: plan.tripID, revisionID: plan.revisionID, analysisID: plan.analysisID)
            let (coverage, _) = try recallRouteCoverage(workspace: workspace, restrictingTo: day)
            try database.execute("COMMIT")
            return coverage
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// A cancelled batch rolls back. Completed batches remain available, and
    /// reopening or repeating a plan does not write a second proposal.
    public func recheckRecallDrivingBatch(_ batch: RecallDrivingRecheckPlan.Batch,
        plan: RecallDrivingRecheckPlan) throws -> RecallDrivingRecheckResult {
        try recheckRecallRoadBatch(batch, plan: plan)
    }

    public func recheckRecallRoadBatch(_ batch: RecallDrivingRecheckPlan.Batch,
        plan: RecallDrivingRecheckPlan) throws -> RecallDrivingRecheckResult {
        try Task.checkCancellation()
        guard plan.batches.contains(where: { $0.datasetID == batch.datasetID && $0.proposalIDs == batch.proposalIDs })
        else { throw changedDrivingRecheck() }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try drivingRecheckWorkspace(tripID: plan.tripID, revisionID: plan.revisionID, analysisID: plan.analysisID)
            let requested = Set(batch.proposalIDs)
            let original = try roadProposals(for: [], including: requested)
            let permitted = try roadRecheckSelection(plan.kind, workspace: workspace, movementIDs: Set(original.map(\.movementID)))
                .filter { requested.contains($0.id) }
            var checked = 0
            var candidateIDs = Set<UUID>()
            var gaps: [UUID: RecallDrivingGap] = [:]
            if !permitted.isEmpty, let source = try networkDatasets().first(where: { $0.id == batch.datasetID }) {
                let graph: RoadNetwork?
                do { graph = try network(source: source) }
                catch is CancellationError { throw CancellationError() }
                catch { graph = nil }
                if let graph {
                    let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
                    var verified = Set<UUID>()
                    for old in permitted {
                        try Task.checkCancellation()
                        var proposal: RoadRouteProposal
                        let allowed: NetworkPath?
                        do {
                            (proposal, allowed) = try computeRetainedRoadTrial(workspace: workspace, attempt: old,
                                source: source, constraints: constraints, verified: &verified, preparedGraph: graph,
                                omitProvablyInfeasibleSearch: plan.kind != .walkingSearchLimit)
                        } catch is CancellationError { throw CancellationError() }
                        catch { continue }
                        if plan.kind == .walkingSearchLimit { proposal.walkingSearchRetryOf = old.id }
                        try database.insert(proposal, id: proposal.id, kind: "roadProposal")
                        checked += 1
                        if allowed != nil { candidateIDs.insert(proposal.id) }
                        else { gaps[proposal.movementID] = RecallDrivingGap(proposal) }
                    }
                }
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return .init(checked: checked, candidates: candidateIDs.count, skipped: batch.count - checked, gaps: gaps, candidateProposalIDs: candidateIDs)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func drivingRecheckWorkspace(tripID: UUID, revisionID: UUID, analysisID: UUID) throws -> TripWorkspace {
        let workspace = try tripWorkspace(tripID: tripID)
        guard workspace.revision.id == revisionID, workspace.analysis?.id == analysisID,
              !workspace.isAnalysisStale, !workspace.isHistorical else { throw changedDrivingRecheck() }
        return workspace
    }

    private func roadRecheckSelection(_ kind: RecallRoadRecheckKind, workspace: TripWorkspace, movementIDs: Set<UUID>) throws -> [RoadRouteProposal] {
        guard let analysis = workspace.analysis, !movementIDs.isEmpty else { return [] }
        let tripID = workspace.revision.trip.id
        let activeIDs = Set(analysis.movements.lazy.map(\.id)).intersection(movementIDs)
        let saved = try roadProposals(for: activeIDs).filter {
            activeIDs.contains($0.movementID) && $0.tripID == tripID &&
                $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
        }
        // The attempts at each movement's own road: a journey's slice is not one of them (a slice the
        // owner reviewed still protects its movement).
        let proposals = saved.filter { !$0.isRouteFirst }
        let reviews = Set(try database.entities("roadReview", as: RoadRouteReview.self).map(\.proposalID))
        let acceptedModes = try acceptedRecallMovementModes(workspace: workspace)
        let protected = Set(try activeRecallRoutePartitions(workspace: workspace).map(\.movementID))
            .union(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
            .union(saved.filter { $0.matchesMovementMode(acceptedModes[$0.movementID]) && reviews.contains($0.id) }.map(\.movementID))
        let sources = Dictionary(uniqueKeysWithValues: try networkDatasets().map { ($0.id, $0.contentDigest) })
        if kind == .walkingSearchLimit {
            let tripReviewed = Set(try database.entities("tripReview", as: TripReviewRevision.self)
                .filter { $0.analysisID == analysis.id }.map(\.candidateID))
            return Dictionary(grouping: proposals, by: \.movementID).flatMap { movement, rows -> [RoadRouteProposal] in
                guard !protected.contains(movement), !tripReviewed.contains(movement) else { return [] }
                let full = rows.filter { $0.mode == .walking && !$0.isPartial && sources[$0.datasetID] == $0.datasetDigest }
                guard !full.contains(where: { $0.options.contains { $0.path.feasibleUnderProfile == true } }) else { return [] }
                // SQLite insertion order: a newer full attempt supersedes the old failure for that source.
                return Dictionary(grouping: full, by: \.datasetID).values.compactMap { attempts in
                    guard let last = attempts.last, last.walkingSearchRetryOf == nil, last.options.isEmpty,
                          last.unknownReason == RoadRouter.SearchLimitExceeded().errorDescription,
                          (2...2000).contains(last.points.count), (0...1000).contains(last.maximumSnapDistance)
                    else { return nil }
                    return last
                }
            }
        }
        return Dictionary(grouping: proposals, by: \.movementID).flatMap { movement, values -> [RoadRouteProposal] in
            guard !protected.contains(movement), acceptedModes[movement].map({ $0 == .road }) ?? true else { return [] }
            let vehicles = values.filter { $0.mode == .driving && !$0.isPartial && sources[$0.datasetID] == $0.datasetDigest }
            let current = vehicles.filter(\.hasCurrentTiming)
            guard !current.contains(where: { $0.options.contains { $0.path.feasibleUnderProfile == true } }) else { return [] }
            // Different extracts can disagree about access, turns or road speeds.
            // Finishing one failed source must not mark the entire interval checked.
            return Dictionary(grouping: vehicles, by: \.datasetID).values.compactMap { attempts in
                guard let old = attempts.last(where: {
                    !$0.hasCurrentTiming && (2...2000).contains($0.points.count) &&
                        (0...1000).contains($0.maximumSnapDistance) &&
                        $0.options.contains { $0.path.feasibleUnderProfile == true }
                }), !attempts.contains(where: { $0.hasCurrentTiming && $0.maximumSnapDistance == old.maximumSnapDistance &&
                    $0.points == old.points && $0.supportingTrackPoints == old.supportingTrackPoints }) else { return nil }
                return old
            }
        }
    }

    private func changedDrivingRecheck() -> LibraryError {
        .temporal(String(localized: "여행 분석이나 경로가 바뀌었습니다. 현재 여행에서 경로 후보를 다시 확인하세요."))
    }
}
