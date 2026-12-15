import Foundation

extension LibrarySession {
    /// Keep all reviewed/partition-linked roads for overlap and provenance checks.
    /// Only unreviewed alternatives outside the selected movements can be omitted.
    private func coverageRoutingSnapshot(workspace: TripWorkspace, day: TripRecallDay?) throws -> RoutingSnapshot {
        guard let day, let analysis = workspace.analysis else { return try routingSnapshot() }
        let movements = analysis.movements.filter { day.overlaps(start: $0.start, end: $0.end) }.map { $0.id.uuidString }
        let reviews = try database.entities("roadReview", as: RoadRouteReview.self)
        let partitionIDs = try activeRecallRoutePartitions(workspace: workspace).flatMap { $0.stages.compactMap(\.proposalID) }
        let retained = Set(reviews.map(\.proposalID) + partitionIDs).map(\.uuidString)
        let encoder = JSONEncoder()
        let ids = String(decoding: try encoder.encode(retained), as: UTF8.self)
        let scope = String(decoding: try encoder.encode(movements), as: UTF8.self)
        let rows = try database.rows("""
            SELECT payload FROM entities WHERE kind='roadProposal' AND
                (id IN (SELECT value FROM json_each(?)) OR
                 CASE WHEN json_valid(CAST(payload AS TEXT)) THEN
                    coalesce(json_extract(CAST(payload AS TEXT),'$.movementID') IN (SELECT value FROM json_each(?)), 1)
                 ELSE 1 END)
            ORDER BY rowid
            """, [.text(ids), .text(scope)])
        return try RoutingSnapshot(datasets: networkDatasets(), proposals: database.decodeAll(rows, as: RoadRouteProposal.self), reviews: reviews)
    }

    /// Read-only, on-demand inspection. No new analyses, routes, pins or external
    /// lookups are created while explaining a missing line.
    public func recallRouteCoverage(tripID: UUID, analysisID: UUID? = nil,
        restrictingTo day: TripRecallDay? = nil) throws -> RecallRouteCoverageSnapshot {
        try database.execute("BEGIN DEFERRED")
        do {
            let isOverview = analysisID == nil && day == nil
            let workspace = try isOverview ? readOnlyPreviewWorkspace(tripID: tripID) : tripWorkspace(tripID: tripID, analysisID: analysisID)
            let (snapshot, checks) = try recallRouteCoverage(workspace: workspace, restrictingTo: day)
            if isOverview {
                overviewRoadInventory = nil
                let stamp = try database.readSnapshot()
                // Only reuse an inventory whose evidence is wholly in this pinned SQLite snapshot.
                if previewWorkspaceCache?.snapshot == stamp, let id = snapshot.analysisID,
                   let checks, checks.invalid.isEmpty, snapshot.warnings.isEmpty,
                   snapshot.records.count <= 10_000,
                   snapshot.records.reduce(0, { $0 + $1.calculationNotes.count }) <= 20_000 {
                    overviewRoadInventory = (stamp, workspace.revision.id, id,
                        snapshot.records.filter(\.canRetryRetainedRoad), checks)
                }
            }
            try database.execute("COMMIT")
            return snapshot
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Callers pin a read transaction. Only map previews may reuse source checks,
    /// and only while both the connection’s changes and external commit version match.
    func recallRouteCoverage(workspace: TripWorkspace, restrictingTo day: TripRecallDay?,
                            reusePreviewChecks: Bool = false) throws
        -> (RecallRouteCoverageSnapshot, RoadSourceChecks?) {
        var checkedSources: RoadSourceChecks?
        func result(_ records: [RecallRouteCoverage], _ warnings: [String] = []) -> RecallRouteCoverageSnapshot {
            .init(tripRevisionID: workspace.revision.id, analysisID: workspace.analysis?.id, records: records, warnings: warnings)
        }
        func blocked(_ state: RecallRouteCoverage.State, _ detail: String) -> [RecallRouteCoverage] {
            (workspace.analysis?.movements ?? []).filter {
                day?.overlaps(start: $0.start, end: $0.end) ?? true
            }.map {
                .init(id: $0.id, start: $0.start, end: $0.end, kind: $0.kind, state: state,
                    detail: detail, availableDatasetIDs: [], proposalID: nil)
            }
        }
        let snapshot: RecallRouteCoverageSnapshot
        if workspace.analysis == nil {
            snapshot = result([], [String(localized: "동선·길 찾기로 먼저 이동 구간을 정리하세요.")])
        } else if workspace.isAnalysisStale || workspace.isHistorical {
            snapshot = result(blocked(.staleEvidence, String(localized: "현재 자료의 최신 분석으로 돌아와 경로 누락을 점검하세요.")), [String(localized: "이전 분석이거나 자료가 변경된 상태입니다. 새 경로를 계산하지 않았습니다.")])
        } else {
            let routing = try coverageRoutingSnapshot(workspace: workspace, day: day)
            guard routing.datasets.count <= 64 else { throw LibraryError.temporal(String(localized: "한 번에64개 이하의 도로 자료 범위를 점검할 수 있습니다.")) }
            var access = [RetainedRoadNetworkKey: RoadAccessSummary]()
            let sources: RoadSourceChecks
            if reusePreviewChecks, let cached = previewRoadSources, try cached.stamp == database.readSnapshot() {
                sources = cached.checks
            } else {
                // Legacy maps without extent metadata must be decoded here. Read the access
                // flags from those same bytes before releasing the graph, rather than decoding
                // it again when checking saved proposals in this transaction.
                let requested = Set(routing.proposals.lazy.filter { $0.tripID == workspace.revision.trip.id && $0.analysisID == workspace.analysis?.id }
                    .flatMap { [$0.datasetID] + ($0.otherAreas ?? []).map(\.id) })
                let alreadyChecked = Set(restrictedRoadWayCache.keys)
                var remaining = 100_000
                sources = try checkRoadSources(routing.datasets) { dataset, graph in
                    let key = RetainedRoadNetworkKey(dataset)
                    guard requested.contains(dataset.id), !alreadyChecked.contains(key), remaining > 0 else { return }
                    let summary = RoadAccessSummary(graph)
                    if summary.count <= remaining { access[key] = summary; remaining -= summary.count }
                }
            }
            checkedSources = sources
            do {
                // Keep the original trip interval for reviewed routes: a route outside the
                // civil day can still classify an overlapping movement as partial.
                let partitions = try currentRecallRoutePartitionStates(workspace: workspace, routingInput: routing)
                let routes = try journalRoutes(workspace: workspace, interval: DateInterval(start: workspace.revision.trip.start, end: workspace.revision.trip.end), routingInput: routing, partitionInput: partitions, includeFerryAnchors: false, applyingOwnerRoutes: true)
                // The extent lookup verified raw bytes against these datasets in this same
                // SQLite snapshot. Never reuse this proof across snapshots.
                var restrictedMovements = Set<UUID>()
                let modes = try acceptedRecallMovementModes(workspace: workspace)
                let candidates = try recallRoadCandidateLayers(workspace: workspace, restrictingTo: day,
                    coverageInput: (routing, Set(sources.extents.keys)), acceptedModes: modes, parsedAccess: access,
                    onAccessRestricted: { restrictedMovements.insert($0) })
                let records = try RecallRouteCoverageBuilder.build(workspace: workspace, routing: routing,
                    plan: recallRoadRoutingPlan(workspace: workspace, acceptedModes: modes), routes: routes, candidates: candidates,
                    partitions: partitions, extents: sources.extents, invalidDatasets: sources.invalid,
                    accessRestrictedMovements: restrictedMovements, acceptedModes: modes, restrictingTo: day)
                snapshot = result(records, sources.warnings)
            } catch is CancellationError { throw CancellationError() }
            catch {
                snapshot = result(blocked(.sourceInvalid, String(localized: "경로·위치 원시 자료를 검증하지 못해 완전한 경로로 표시하지 않습니다.")), sources.warnings + [error.localizedDescription])
            }
        }
        return (snapshot, checkedSources)
    }

}
