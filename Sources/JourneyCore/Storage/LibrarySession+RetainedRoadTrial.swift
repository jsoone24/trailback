import Foundation

public struct RetainedRoadTrial: Sendable {
    public struct ChoiceKey: Hashable, Sendable {
        public let movementID: UUID
        public let mode: RoadMode
    }

    /// Within a movement, a complete path for one mode says nothing about another.
    /// The source digest and timing profile must still match before a path counts.
    static func missingModeAttempts(_ proposals: [RoadRouteProposal], catalog: [UUID: String]) -> [RoadRouteProposal] {
        // A journey's slice is not an attempt at this movement's own road.
        Dictionary(grouping: proposals.filter { !$0.isRouteFirst }, by: \.mode).values.compactMap { history in
            guard !history.contains(where: { proposal in
                proposal.hasCurrentTiming && !proposal.isPartial && catalog[proposal.datasetID] == proposal.datasetDigest &&
                    proposal.options.contains { $0.path.feasibleUnderProfile == true }
            }), let latest = history.max(by: { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }),
                !latest.isPartial, (2...2000).contains(latest.points.count), (0...1000).contains(latest.maximumSnapDistance),
                catalog[latest.datasetID] == latest.datasetDigest,
                !latest.hasCurrentTiming || !latest.options.contains(where: { $0.path.feasibleUnderProfile != false }) else { return nil }
            return latest
        }
    }
    static func coversConsecutivePoints(_ extent: NetworkCoverageExtent, _ attempt: RoadRouteProposal) -> Bool {
        var previous = false
        for point in attempt.points {
            let inside = extent.contains(point.coordinate, marginMeters: attempt.maximumSnapDistance)
            if inside && previous { return true }
            previous = inside
        }
        return false
    }

    public struct Result: Identifiable, Sendable {
        public let id: UUID
        public let attribution: String
        public let licenseURL: String?
        public let sourceTitle: String
        public let mode: RoadMode
        public let radiusMeters: Double
        public let candidate: NetworkPath?
        public internal(set) var portions: [RoadTimeSupportedPortion] = []
        public internal(set) var pace: RoadPaceEvidence? = nil
        public enum TimingBasis: Sendable { case testedPaths, straightDistanceBound }
        public internal(set) var timing: RecallRouteCoverage.TimingConflict?
        public internal(set) var timingBasis: TimingBasis?
        public let reason: String?
        public var movementID: UUID { failed.movementID }
        public var choiceKey: ChoiceKey { .init(movementID: movementID, mode: mode) }
        public var usesOriginalSource: Bool { datasetID == failed.datasetID }

        public func fullAttachments(start: Date, end: Date) -> [RoadPortionAttachment] {
            guard let path = candidate, path.waypointNodeIDs.count == failed.points.count,
                  let first = path.geometry.first, let last = path.geometry.last,
                  let a = failed.points.first, let b = failed.points.last,
                  a.timestamp == start, b.timestamp == end, a.id != b.id else { return [] }
            return [.init(point: a, road: first), .init(point: b, road: last)]
        }

        /// The cut points must be actual, unambiguous observation waypoints on this exact path.
        public func withinDayPortions(_ day: TripRecallDay, start: Date, end: Date) -> [RoadTimeSupportedPortion] {
            guard let candidate, failed.points.first?.timestamp == start, failed.points.last?.timestamp == end else { return portions }
            return RoadTimeSupportedPortion.portions(of: candidate, points: failed.points, on: day)
        }

        /// Only the two observations which actually constrain this portion.
        /// The last fix of the parent movement may be across an unknown gap.
        public func attachments(for portion: RoadTimeSupportedPortion) -> [RoadPortionAttachment] {
            let range = portion.pointRange
            guard range.lowerBound >= 0, range.upperBound < failed.points.count,
                  let first = portion.geometry.first, let last = portion.geometry.last else { return [] }
            let a = failed.points[range.lowerBound], b = failed.points[range.upperBound]
            guard a.id == portion.firstPointID, a.timestamp == portion.start, b.timestamp == portion.end else { return [] }
            return [RoadPortionAttachment(point: a, road: first), RoadPortionAttachment(point: b, road: last)]
        }
        let failed: RoadRouteProposal
        let datasetID: UUID
        let datasetDigest: String
    }
    /// Project previously computed rows when the caller has seen the end of their movement.
    public init(completedResults: [Result], unavailableSourceCount: Int) {
        self.init(results: completedResults, untestedCount: 0, unavailableSourceCount: unavailableSourceCount)
    }
    init(results: [Result], untestedCount: Int, unavailableSourceCount: Int) {
        self.results = results; self.untestedCount = untestedCount; self.unavailableSourceCount = unavailableSourceCount
    }
    public let results: [Result]
    public let untestedCount: Int
    public let unavailableSourceCount: Int
}

/// Opaque read version for resuming an evicted map day within the same library session.
public struct RetainedRoadDayInventory: Sendable {
    public struct Version: Equatable, Sendable {
        fileprivate let ownChanges: Int64
        fileprivate let otherCommits: Int64
    }
    public let records: [RecallRouteCoverage]
    public let version: Version?
}

extension LibrarySession {
    public func previewRetainedRoadAlternatives(tripID: UUID, analysisID: UUID,
        movementIDs: Set<UUID>, offset: Int = 0, limit: Int = 6) throws -> RetainedRoadTrial {
        guard (0...8_192).contains(offset), (1...64).contains(limit) else { throw changedRoadTrial() }
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
            let trial = try retainedRoadPreview(workspace: workspace, analysisID: analysisID, movementIDs: movementIDs,
                offset: offset, limit: limit)
            try database.execute("COMMIT")
            return trial
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Publish the chronological interval list before doing any graph searches.
    /// Both the evidence and the optional cached source inventory belong to this SQLite snapshot.
    public func prepareDayRetainedRoadAlternatives(tripID: UUID, expectedRevisionID: UUID,
        analysisID: UUID, day: TripRecallDay) throws -> [RecallRouteCoverage] {
        try prepareDayRetainedRoadInventory(tripID: tripID, expectedRevisionID: expectedRevisionID,
            analysisID: analysisID, day: day).records
    }

    public func prepareDayRetainedRoadInventory(tripID: UUID, expectedRevisionID: UUID,
        analysisID: UUID, day: TripRecallDay) throws -> RetainedRoadDayInventory {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
            let (records, sources) = try retainedDayInventory(workspace, expectedRevisionID, analysisID, day)
            let stamp = try database.readSnapshot()
            previewRoadSources = sources.flatMap { $0.invalid.isEmpty ? (stamp, $0) : nil }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return RetainedRoadDayInventory(records: records, version: previewWorkspaceCache?.snapshot == stamp
                ? .init(ownChanges: stamp.ownChanges, otherCommits: stamp.otherCommits) : nil)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func retainedDayInventory(_ workspace: TripWorkspace, _ revisionID: UUID, _ analysisID: UUID,
        _ day: TripRecallDay) throws -> ([RecallRouteCoverage], RoadSourceChecks?) {
        guard workspace.revision.id == revisionID, workspace.analysis?.id == analysisID else { throw changedRoadTrial() }
        if let cached = overviewRoadInventory {
            if cached.revision == revisionID, cached.analysis == analysisID, try cached.stamp == database.readSnapshot() {
                return (cached.records.filter { day.overlaps(start: $0.start, end: $0.end) }, cached.sources)
            }
            overviewRoadInventory = nil
        }
        let (coverage, sources) = try recallRouteCoverage(workspace: workspace, restrictingTo: day, reusePreviewChecks: true)
        return (coverage.records.filter(\.canRetryRetainedRoad), sources)
    }

    /// Map shortcut: classify the day and try its failed roads in one read
    /// transaction. Review and save still revalidate against current evidence.
    public func previewDayRetainedRoadAlternatives(tripID: UUID, expectedRevisionID: UUID, analysisID: UUID,
        day: TripRecallDay, initialLimit: Int = 48) throws -> (records: [RecallRouteCoverage], trial: RetainedRoadTrial)? {
        guard (1...64).contains(initialLimit) else { throw changedRoadTrial() }
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
            let (records, sources) = try retainedDayInventory(workspace, expectedRevisionID, analysisID, day)
            let result: (records: [RecallRouteCoverage], trial: RetainedRoadTrial)?
            if records.isEmpty {
                result = nil
            } else {
                guard let sources else { throw changedRoadTrial() }
                let trial = try retainedRoadPreview(workspace: workspace, analysisID: analysisID,
                    movementIDs: Set(records.prefix(32).map(\.id)), offset: 0,
                    limit: min(initialLimit, records.count > 1 ? 64 : 6), checkedSources: sources)
                result = (records, trial)
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// For a read-only preview inside a SQLite read transaction. Never used to
    /// commit a correction or route. Keep one bounded workspace, invalidate on edits.
    func readOnlyPreviewWorkspace(tripID: UUID) throws -> TripWorkspace {
        let stamp = try database.readSnapshot()
        if let cached = previewWorkspaceCache, cached.snapshot == stamp, cached.workspace.revision.trip.id == tripID {
            return cached.workspace
        }
        previewWorkspaceCache = nil
        let workspace = try tripWorkspace(tripID: tripID)
        let sources = Set(workspace.revision.trip.evidenceSourceIDs)
        if workspace.photos.count <= 20_000 && workspace.observations.count <= 100_000 &&
            workspace.photoNeighborIDs.values.reduce(0, { $0 + $1.count }) <= 500_000,
           try !database.entities("evidenceSource", as: EvidenceSource.self).contains(where: { sources.contains($0.id) && $0.kind == .photoLocations }) {
            previewWorkspaceCache = (stamp, workspace)
        }
        return workspace
    }

    private func retainedRoadPreview(workspace: TripWorkspace, analysisID: UUID,
        movementIDs: Set<UUID>, offset: Int, limit: Int, checkedSources: RoadSourceChecks? = nil) throws -> RetainedRoadTrial {
        let context = try retainedRoadTrialContext(workspace: workspace, analysisID: analysisID, movementIDs: movementIDs)
        guard context.routing.datasets.count <= 64 else {
            throw LibraryError.temporal(String(localized: "보관된 도로 자료가 64개를 넘습니다. 검토에서 자료를 직접 선택하세요."))
        }
        // No retry means no road file is needed. Avoid decoding unrelated retained
        // map extracts just to return an empty result after a review or save.
        guard !context.attempts.isEmpty else {
            try Task.checkCancellation()
            return .init(results: [], untestedCount: 0, unavailableSourceCount: checkedSources?.invalid.count ?? 0)
        }
        // The catalog and raw road bytes are SQLite rows. Reuse only the small
        // bounds/health inventory inside the same read snapshot on this connection.
        // Actual graphs and saved choices still verify their source bytes.
        let stamp = try database.readSnapshot()
        let sources: RoadSourceChecks
        if let checkedSources { sources = checkedSources }
        else if let memo = previewRoadSources, memo.stamp == stamp { sources = memo.checks }
        else { sources = try checkRoadSources(context.routing.datasets) }
        previewRoadSources = sources.invalid.isEmpty ? (stamp, sources) : nil
        let tasks = context.attempts.flatMap { attempt -> [(RoadRouteProposal, NetworkDataset)] in
            guard sources.readable.contains(attempt.datasetID) else { return [] }
            // A bounding box can contain the points even when all permitted
            // roads there are missing or disconnected. Try other sources too.
            let covering = context.routing.datasets.filter { source in
                sources.extents[source.id].map { RetainedRoadTrial.coversConsecutivePoints($0, attempt) } == true
            }
            return (covering.filter { $0.id == attempt.datasetID } + covering.filter { $0.id != attempt.datasetID })
                .map { (attempt, $0) }
        }
        let constraints = try PhotoTrackRouteConstraints(observations: context.workspace.observations)
        var verified = Set<UUID>()
        let page = Array(tasks.dropFirst(offset).prefix(limit))
        var results: [Int: RetainedRoadTrial.Result] = [:]
        // Sorted by source so a page retains only one verified graph at a time.
        // Retained bytes are SQLite blobs, consistent for the read transaction.
        let order = page.enumerated().sorted(by: {
            ($0.element.1.id.uuidString, $0.offset) < ($1.element.1.id.uuidString, $1.offset)
        })
        var runStart = 0
        while runStart < order.count {
            // The trials of one source: each is prepared here in order (it reads the session) and matched
            // on the routing workers as soon as it is; what each found is then checked here in the same
            // order. A lone trial gives its side-of-road trials the workers instead.
            let source = order[runStart].element.1
            let runEnd = order[runStart...].firstIndex { $0.element.1.id != source.id } ?? order.count
            let run = order[runStart..<runEnd]
            runStart = runEnd
            try Task.checkCancellation()
            let prepared = Result { try network(source: source) }
            let hopWidth = run.count == 1 ? routingWorkers : 1
            var steps: [Result<RoadRoutePreparation, Error>] = []
            let matched = try ParallelWork.pipelined(width: routingWorkers, { (match: (request: RoadMatchRequest, index: NetworkSnapper.Index)) -> Result<RoadMatchOutcome, Error> in
                do { return .success(try Self.matchRoad(match.request, index: match.index, width: hopWidth)) }
                catch is CancellationError { throw CancellationError() }
                catch { return .failure(error) }
            }, feeding: { submit in
                for (_, pair) in run {
                    try Task.checkCancellation()
                    let attempt = pair.0
                    do {
                        // The graph is checked first, as before; the index is read only for a hop that is matched.
                        let graph = try prepared.get()
                        var loaded: NetworkSnapper.Index?
                        func index() throws -> NetworkSnapper.Index {
                            if let loaded { return loaded }
                            let index = try roadSnapIndex(source: source, graph: graph, mode: attempt.mode)
                            loaded = index
                            return index
                        }
                        let preparation = try prepareRoadRoute(workspace: context.workspace, movementID: attempt.movementID, source: source,
                            mode: attempt.mode, maximumSnapDistance: attempt.maximumSnapDistance, includedPointIDs: nil, index: index,
                            existing: [], trackConstraints: constraints, verifiedTrackSources: &verified, persist: false,
                            omitProvablyInfeasibleSearch: true, acceptingUncertainEnds: false, keptWalkingRings: nil)
                        if case .match(let request) = preparation { submit((request, try index())) }
                        steps.append(.success(preparation))
                    } catch is CancellationError { throw CancellationError() }
                    catch { steps.append(.failure(error)) }
                }
            })
            var nextMatch = 0
            for ((position, pair), step) in zip(run, steps) {
                let attempt = pair.0
                try Task.checkCancellation()
                var path: NetworkPath?
                var portions: [RoadTimeSupportedPortion] = []
                var reason: String?
                var timing: RecallRouteCoverage.TimingConflict?
                var basis: RetainedRoadTrial.Result.TimingBasis?
                do {
                    let graph = try prepared.get()
                    var unmatched: [Int] = []
                    let found: RoadRouteProposal
                    switch try step.get() {
                    case .kept(let kept): found = kept
                    case .match(let request):
                        let outcome = matched[nextMatch]; nextMatch += 1
                        let match = try outcome.get()
                        if let missing = match.unmatched { unmatched = missing }
                        found = Self.roadProposal(request, match)
                    }
                    let (proposal, allowedPath) = try checkedRetainedRoadTrial(found, attempt: attempt, source: source, graph: graph)
                    if allowedPath == nil, let restricted = restrictedRoadWayCache[RetainedRoadNetworkKey(source)]?.access[attempt.mode] {
                        portions = try recoverRoadPortions(proposal, unmatched: unmatched, workspace: context.workspace,
                            source: source, index: roadSnapIndex(source: source, graph: graph, mode: attempt.mode),
                            restricted: restricted, constraints: constraints, verified: &verified)
                    }
                    if allowedPath == nil {
                        if proposal.unknownReason == RecallRoadSourcePreview.timeLowerBoundReason {
                            timing = RoadRouter.straightDistanceConflict(proposal.points, mode: attempt.mode, maximumSnapDistance: attempt.maximumSnapDistance)
                            if timing != nil { basis = .straightDistanceBound }
                        } else if let shared = RecallRouteCoverageBuilder.sharedTimingConflict(proposal) {
                            timing = shared; basis = .testedPaths
                        }
                    }
                    path = allowedPath
                    if path != nil { reason = nil }
                    else if let reported = proposal.unknownReason { reason = reported }
                    else if !proposal.options.isEmpty && proposal.options.allSatisfy({ $0.path.feasibleUnderProfile == false }) {
                        reason = String(localized: "계산한 경로로는 사진 사이의 기록 시간을 맞출 수 없습니다.")
                    } else if proposal.options.contains(where: { $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2 }) {
                        reason = String(localized: "시간 조건은 맞지만 통행 허가가 확인되지 않은 길이 포함돼 경로를 표시하지 않습니다.")
                    } else { reason = String(localized: "시간과 통행 조건을 확인한 경로가 없습니다.") }
                } catch is CancellationError { throw CancellationError() }
                catch { reason = String(localized: "이 도로 자료에서 같은 위치 기록과 연결 거리로 계산하지 못했습니다.") }
                results[position] = .init(id: UUID(), attribution: source.attribution, licenseURL: source.licenseURL, sourceTitle: source.title, mode: attempt.mode,
                    radiusMeters: attempt.maximumSnapDistance, candidate: path, portions: portions, pace: path.flatMap { RoadPaceEvidence(path: $0, points: attempt.points) }, timing: timing, timingBasis: basis, reason: reason,
                    failed: attempt, datasetID: source.id, datasetDigest: source.contentDigest)
            }
        }
        try Task.checkCancellation()
        return .init(results: page.indices.compactMap { results[$0] },
            untestedCount: max(0, tasks.count - offset - results.count), unavailableSourceCount: sources.invalid.count)
    }

    @discardableResult public func saveRetainedRoadAlternative(_ result: RetainedRoadTrial.Result) throws -> RoadRouteProposal {
        guard let saved = try saveRetainedRoadAlternatives([result]).first else { throw changedRoadTrial() }
        return saved
    }

    /// Revalidate every chosen path before any insert. One failure leaves the
    /// entire selection unchanged, including pre-existing candidates.
    @discardableResult public func saveRetainedRoadAlternatives(_ results: [RetainedRoadTrial.Result]) throws -> [RoadRouteProposal] {
        let movementIDs = Set(results.map(\.movementID))
        guard let first = results.first, (1...32).contains(movementIDs.count), results.count <= 32 * RoadMode.allCases.count,
              Set(results.map(\.choiceKey)).count == results.count,
              results.allSatisfy({ $0.failed.tripID == first.failed.tripID && $0.failed.analysisID == first.failed.analysisID && $0.candidate != nil }) else {
            throw changedRoadTrial()
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: first.failed.tripID)
            let context = try retainedRoadTrialContext(workspace: workspace, analysisID: first.failed.analysisID, movementIDs: movementIDs)
            let sources = Dictionary(uniqueKeysWithValues: context.routing.datasets.map { ($0.id, $0) })
            let constraints = try PhotoTrackRouteConstraints(observations: context.workspace.observations)
            var verified = Set<UUID>(), originalSourcesVerified = Set<UUID>(), extents: [UUID: NetworkCoverageExtent] = [:]
            var validated: [Int: (RoadRouteProposal, Bool)] = [:]
            func extent(_ source: NetworkDataset) throws -> NetworkCoverageExtent {
                if let value = extents[source.id] { return value }
                guard let value = try roadNetworkExtent(dataset: source) else { throw changedRoadTrial() }
                extents[source.id] = value
                return value
            }
            for (index, result) in results.enumerated().sorted(by: {
                ($0.element.datasetID.uuidString, $0.offset) < ($1.element.datasetID.uuidString, $1.offset)
            }) {
                try Task.checkCancellation()
                let failed = result.failed
                guard let shown = result.candidate, !context.protected.contains(failed.movementID),
                      context.acceptedModes[failed.movementID].map({ $0.recallRoadMode == failed.mode }) ?? true,
                      let source = sources[result.datasetID], source.contentDigest == result.datasetDigest,
                      let original = sources[failed.datasetID], original.contentDigest == failed.datasetDigest,
                      context.routing.proposals.contains(failed) else { throw changedRoadTrial() }
                let duplicate = context.routing.proposals.last {
                    $0.movementID == failed.movementID && $0.mode == failed.mode && $0.datasetID == source.id &&
                        $0.datasetDigest == source.contentDigest && $0.points == failed.points &&
                        $0.supportingTrackPoints == failed.supportingTrackPoints && $0.maximumSnapDistance == failed.maximumSnapDistance &&
                        !$0.isPartial && $0.options.contains { sameRoadTrial($0.path, shown) }
                }
                guard duplicate != nil || context.attempts.contains(failed) else { throw changedRoadTrial() }
                if originalSourcesVerified.insert(original.id).inserted { _ = try rawNetwork(source: original) }
                let trialExtent = try extent(source)
                guard coversRoadTrial(trialExtent, failed) else {
                    throw changedRoadTrial()
                }
                let (proposal, candidate) = try computeRetainedRoadTrial(workspace: context.workspace, attempt: failed, source: source,
                    constraints: constraints, verified: &verified)
                guard let candidate, sameRoadTrial(candidate, shown) else { throw changedRoadTrial() }
                validated[index] = (duplicate ?? proposal, duplicate == nil)
            }
            var saved: [RoadRouteProposal] = []
            for index in results.indices {
                try Task.checkCancellation()
                guard let (proposal, insert) = validated[index] else { throw changedRoadTrial() }
                if insert { try database.insert(proposal, id: proposal.id, kind: "roadProposal") }
                saved.append(proposal)
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return saved
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func retainedRoadTrialContext(workspace: TripWorkspace, analysisID: UUID, movementIDs: Set<UUID>) throws
        -> (workspace: TripWorkspace, routing: RoutingSnapshot, attempts: [RoadRouteProposal], protected: Set<UUID>, acceptedModes: [UUID: TravelMode]) {
        guard (1...32).contains(movementIDs.count) else { throw changedRoadTrial() }
        let tripID = workspace.revision.trip.id
        guard !workspace.isHistorical, !workspace.isAnalysisStale,
              let analysis = workspace.analysis, analysis.id == analysisID else { throw changedRoadTrial() }
        let movements = analysis.movements.filter { movementIDs.contains($0.id) }
        guard movements.count == movementIDs.count,
              let start = movements.map(\.start).min(), let end = movements.map(\.end).max(), end > start else { throw changedRoadTrial() }
        let partitions = try activeRecallRoutePartitions(workspace: workspace)
        let partitionRoadIDs = Set(partitions.flatMap { $0.stages.compactMap(\.proposalID) })
        let routing = try RoutingSnapshot(datasets: networkDatasets(),
            proposals: roadProposals(for: movementIDs, including: partitionRoadIDs).filter {
                $0.tripID == tripID && $0.analysisID == analysisID && $0.analysisSignature == analysis.inputSignature
            }, reviews: database.entities("roadReview", as: RoadRouteReview.self))
        var protected = Set(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
        protected.formUnion(partitions.map(\.movementID))
        let modes = try acceptedRecallMovementModes(workspace: workspace)
        protected.formUnion(routing.proposals.filter { $0.matchesMovementMode(modes[$0.movementID]) && routing.review(for: $0.id) != nil }.map(\.movementID))
        // Other modes can already cover part of an interval, independently of its road proposals.
        let reviewed = try journalRoutes(workspace: workspace, interval: .init(start: start, end: end),
            routingInput: routing, onInvalidSource: nil)
        for movement in movements where !protected.contains(movement.id) {
            let ids = Set(movement.pointIDs)
            if reviewed.contains(where: { $0.start < movement.end && $0.end > movement.start && ids.intersection($0.observationIDs).count >= 2 }) {
                protected.insert(movement.id)
            }
        }
        let applicable = routing.proposals.filter { proposal in
            movementIDs.contains(proposal.movementID) && !protected.contains(proposal.movementID) &&
                (modes[proposal.movementID].map { $0.recallRoadMode == proposal.mode } ?? true)
        }
        let catalog = Dictionary(uniqueKeysWithValues: routing.datasets.map { ($0.id, $0.contentDigest) })
        let history = Dictionary(grouping: applicable, by: \.movementID)
        let attempts = movements.sorted {
            ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString)
        }.flatMap { movement in
            RetainedRoadTrial.missingModeAttempts(history[movement.id] ?? [], catalog: catalog)
                .sorted { $0.mode.rawValue < $1.mode.rawValue }
        }
        guard attempts.reduce(0, { $0 + $1.points.count }) <= 4_096 else { throw changedRoadTrial() }
        return (workspace, routing, attempts, protected, modes)
    }

    func computeRetainedRoadTrial(workspace: TripWorkspace, attempt: RoadRouteProposal, source: NetworkDataset,
        constraints: PhotoTrackRouteConstraints, verified: inout Set<UUID>, preparedGraph: RoadNetwork? = nil, omitProvablyInfeasibleSearch: Bool = true, onUnmatched: (([Int]) -> Void)? = nil) throws
        -> (RoadRouteProposal, NetworkPath?) {
        let graph = try preparedGraph ?? network(source: source)
        let index = try roadSnapIndex(source: source, graph: graph, mode: attempt.mode)
        let proposal = try proposeRoadRoute(workspace: workspace, movementID: attempt.movementID, source: source,
            mode: attempt.mode, maximumSnapDistance: attempt.maximumSnapDistance, includedPointIDs: nil, index: index,
            existing: [], trackConstraints: constraints, verifiedTrackSources: &verified, persist: false, omitProvablyInfeasibleSearch: omitProvablyInfeasibleSearch, onUnmatched: onUnmatched)
        return try checkedRetainedRoadTrial(proposal, attempt: attempt, source: source, graph: graph)
    }

    /// A trial's road, once matched, asked for the same positions as the attempt, and its first option
    /// that fits the times on ways open to the mode.
    func checkedRetainedRoadTrial(_ proposal: RoadRouteProposal, attempt: RoadRouteProposal, source: NetworkDataset,
        graph: RoadNetwork) throws -> (RoadRouteProposal, NetworkPath?) {
        guard !proposal.isPartial, proposal.points == attempt.points,
              (proposal.supportingTrackPoints ?? []) == (attempt.supportingTrackPoints ?? []) else { throw changedRoadTrial() }
        let key = RetainedRoadNetworkKey(source)
        let restricted: Set<Int64>
        if let cached = restrictedRoadWayCache[key]?.access[attempt.mode] {
            restricted = cached
        } else {
            let byMode = Dictionary(uniqueKeysWithValues: RoadMode.allCases.map { mode in
                (mode, Set(graph.ways.lazy.filter {
                    NetworkAccess.requiresUnverifiedAccess($0.tags, mode: mode)
                }.map(\.id)))
            })
            if restrictedRoadWayCache.count >= 8 { restrictedRoadWayCache.removeAll() }
            restrictedRoadWayCache[key] = (byMode, Set(graph.ways.lazy.filter { PedestrianRoadProfile.uncertainRing($0.tags) }.map(\.id)))
            restricted = byMode[attempt.mode] ?? []
        }
        let allowed = proposal.options.first {
            $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2 &&
            restricted.isDisjoint(with: $0.path.wayIDs)
        }?.path
        return (proposal, allowed)
    }

    private func sameRoadTrial(_ a: NetworkPath, _ b: NetworkPath) -> Bool {
        a.mode == b.mode && a.geometry == b.geometry && a.wayIDs == b.wayIDs && a.waypointNodeIDs == b.waypointNodeIDs &&
            a.minimumLegDurations == b.minimumLegDurations && a.minimumDurationUnderProfile == b.minimumDurationUnderProfile &&
            a.distanceMeters == b.distanceMeters && a.feasibleUnderProfile == true && b.feasibleUnderProfile == true
    }

    /// Both kinds of previews and their save operations use the same boundaries and road search.
    func recoverRoadPortions(_ proposal: RoadRouteProposal, unmatched: [Int], workspace: TripWorkspace,
        source: NetworkDataset, index: NetworkSnapper.Index, restricted: Set<Int64>, constraints: PhotoTrackRouteConstraints,
        verified: inout Set<UUID>, onMatched: ((RoadRouteProposal, RoadRouteOption) -> Void)? = nil) throws -> [RoadTimeSupportedPortion] {
        let points = proposal.points
        if unmatched.isEmpty && proposal.networkDiscontinuity != true && proposal.unknownReason != RecallRoadSourcePreview.timeLowerBoundReason {
            guard proposal.unknownReason == nil,
                  let option = proposal.options.first(where: { $0.path.feasibleUnderProfile == false && restricted.isDisjoint(with: $0.path.wayIDs) }),
                  option.snaps.count == points.count else { return [] }
            let parts = RoadTimeSupportedPortion.portions(of: option.path, points: points).filter { part in
                index.uncertainWalkingRings.isDisjoint(with: option.path.wayIDs[part.nodeRange.lowerBound..<part.nodeRange.upperBound])
            }
            if let onMatched {
                for part in parts {
                    let sliced = Self.slicedRoadProposal(proposal, option: option, part: part)
                    onMatched(sliced, sliced.options[0])
                }
            }
            return parts
        }
        guard points.count >= 3 else { return [] }
        let missing = Set(unmatched)
        var runs: [ClosedRange<Int>] = [], start = 0
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            if missing.contains(i - 1) || missing.contains(i) || b.timestamp <= a.timestamp ||
                RoadRouter.exceedsStraightDistanceTimeBound([a, b], mode: proposal.mode, maximumSnapDistance: proposal.maximumSnapDistance) {
                if start < i - 1 { runs.append(start...(i - 1)) }
                start = i
            }
        }
        if start < points.count - 1 { runs.append(start...(points.count - 1)) }
        // A disconnected middle leg must not hide a public path before or after it.
        // Bisect only a demonstrated network discontinuity, never a source conflict,
        // search timeout or private-access rejection. Each result is a separate line.
        var extraSearches = 16
        func halves(_ range: ClosedRange<Int>) -> [ClosedRange<Int>] {
            guard range.count >= 3, extraSearches >= 2 else { return [] }
            extraSearches -= 2
            let middle = (range.lowerBound + range.upperBound) / 2
            return [range.lowerBound...middle, middle...range.upperBound]
        }
        if runs.first == 0...(points.count - 1) {
            guard proposal.networkDiscontinuity == true else { return [] }
            runs = halves(0...(points.count - 1))
        }
        var portions: [RoadTimeSupportedPortion] = [], pending = Array(runs.reversed())
        while let range = pending.popLast() {
            try Task.checkCancellation()
            let slice = points[range]
            guard zip(slice, slice.dropFirst()).allSatisfy({ $0.timestamp < $1.timestamp }) else { continue }
            let part = try proposeRoadRoute(workspace: workspace, movementID: proposal.movementID, source: source,
                mode: proposal.mode, maximumSnapDistance: proposal.maximumSnapDistance, includedPointIDs: slice.map(\.id),
                index: index, existing: [], trackConstraints: constraints, verifiedTrackSources: &verified, persist: false,
                omitProvablyInfeasibleSearch: true)
            guard part.isPartial, part.points.elementsEqual(slice) else { continue }
            if part.networkDiscontinuity == true {
                pending.append(contentsOf: halves(range).reversed()); continue
            }
            guard part.unknownReason == nil,
                  let option = part.options.first(where: { $0.path.feasibleUnderProfile == true &&
                    $0.path.geometry.count >= 2 && $0.path.distanceMeters > 0 && restricted.isDisjoint(with: $0.path.wayIDs) &&
                    index.uncertainWalkingRings.isDisjoint(with: $0.path.wayIDs) })
            else { continue }
            onMatched?(part, option)
            let path = option.path
            portions.append(.init(firstPointID: points[range.lowerBound].id, pointRange: range,
                nodeRange: 0...(path.geometry.count - 1), start: points[range.lowerBound].timestamp,
                end: points[range.upperBound].timestamp, geometry: path.geometry, meters: path.distanceMeters,
                pace: RoadPaceEvidence(path: path, points: part.points)))
        }
        return portions
    }

    private func coversRoadTrial(_ extent: NetworkCoverageExtent, _ attempt: RoadRouteProposal) -> Bool {
        attempt.points.allSatisfy { extent.contains($0.coordinate, marginMeters: attempt.maximumSnapDistance) }
    }

    private func changedRoadTrial() -> LibraryError {
        .temporal(String(localized: "이동 기록이나 검토 상태가 바뀌었습니다. 보관 자료를 다시 시험하세요."))
    }
}
