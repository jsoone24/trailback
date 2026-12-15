import CryptoKit
import Foundation

public struct RecallRoadSourcePreview: Sendable {
    public static let timeLowerBoundReason = "위치 연결 거리와 기록 오차를 감안해도 직선거리만으로 이 수단의 기록 시간 조건을 넘습니다. 실제 이동 수단이나 촬영 시각은 별도로 확인하세요."
    public enum Outcome: Equatable, Sendable {
        case candidates(Set<RoadMode>)
        case noCandidate
        case couldNotEvaluate
    }
    public enum ModeResult: Sendable {
        case candidate(distanceMeters: Double, minimumSeconds: TimeInterval)
        case noCandidate(reason: String?)
        case couldNotEvaluate
    }
    public struct AttachmentSummary: Equatable, Sendable {
        public let outsideExtent: Int
        public let noMappedRoad: Int
        public let excludedByProfile: Int
        public let disconnected: Bool
        /// First failed observations in route order. Exact photo references
        /// allow local review without exposing coordinates or altering a trial.
        public let failedPoints: [RecallRoadAttachmentDiagnostic.Point]
        public var failedPointCount: Int { outsideExtent + noMappedRoad + excludedByProfile }

        init(points: [RecallRoadAttachmentDiagnostic.Point], connectivity: RecallRoadAttachmentDiagnostic.Connectivity) {
            outsideExtent = points.count { $0.attachment == .outsideExtract }
            noMappedRoad = points.count { $0.attachment == .noMappedRoad }
            excludedByProfile = points.count { $0.attachment == .excludedByProfile }
            disconnected = connectivity == .disconnected
            failedPoints = Array(points.lazy.filter { $0.attachment != .eligible }.prefix(12))
        }

        var explainsFailure: Bool { outsideExtent + noMappedRoad + excludedByProfile > 0 || disconnected }
    }
    struct ProofKey: Hashable, Sendable { let movement: UUID; let mode: RoadMode; let portion: UUID? }
    var proof: [ProofKey: [RoadPortionAttachment]] = [:]
    public func attachments(movement: UUID, mode: RoadMode, portion: UUID? = nil) -> [RoadPortionAttachment] {
        proof[ProofKey(movement: movement, mode: mode, portion: portion)] ?? []
    }
    public internal(set) var outsideRegionIntervals = 0
    public let sourceName: String
    public let sourceDigest: String
    public let tripID: UUID
    public let analysisID: UUID
    public let dayID: String
    public let outcomes: [UUID: Outcome]
    public let modeResults: [UUID: [RoadMode: ModeResult]]
    /// Spatial checks of the same observations and mode. Missing means the
    /// file did not offer a spatial explanation, not that a route exists.
    public let attachmentSummaries: [UUID: [RoadMode: AttachmentSummary]]
    /// First feasible path per tested mode. Display only; never saved by a trial.
    public let timeSupportedPortions: [UUID: [RoadMode: [RoadTimeSupportedPortion]]]
    public let candidateGeometry: [UUID: [RoadMode: [GeoCoordinate]]]
    /// Among unmatched intervals only, whether every analysis anchor is within the
    /// conservative file bounds (including snap tolerance). Missing means unknown.
    public let unmatchedAnchorCoverage: [UUID: Bool]
    public var outsideBoundsCount: Int { unmatchedAnchorCoverage.values.count { !$0 } }
    public var withinBoundsWithoutCandidateCount: Int { unmatchedAnchorCoverage.values.count { $0 } }
    public var intervalCount: Int { outcomes.count }
    public var walkingCandidateCount: Int { candidateCount(.walking) }
    public var drivingCandidateCount: Int { candidateCount(.driving) }
    public var cyclingCandidateCount: Int { candidateCount(.cycling) }
    public var unmatchedIntervalCount: Int { outcomes.values.count { $0 == .noCandidate } }
    public var couldNotEvaluateCount: Int { outcomes.values.count { $0 == .couldNotEvaluate } }
    private func candidateCount(_ mode: RoadMode) -> Int {
        outcomes.values.count {
            if case .candidates(let modes) = $0 { return modes.contains(mode) }
            return false
        }
    }
}

public enum TripRoadMapInput: Sendable {
    case file(URL)
    case retained(UUID)
}

/// Bound to the read snapshot used for the coverage ledger. Never used to write a route.
public struct TripRoadFileContext: Sendable {
    fileprivate let owner: ObjectIdentifier
    fileprivate let stamp: Database.ReadSnapshot
    fileprivate let workspace: TripWorkspace
    fileprivate let coverage: RecallRouteCoverageSnapshot
}

extension LibrarySession {
    private static func roadFileAttachments(_ proposal: RoadRouteProposal, _ option: RoadRouteOption) -> [RoadPortionAttachment] {
        guard proposal.points.count == option.snaps.count else { return [] }
        let path = option.path, offsets = path.matchedWaypointVertices ?? []
        let indexed = offsets.count == option.snaps.count && offsets.enumerated().allSatisfy { i, v in
            path.nodeIDs.indices.contains(v) && path.nodeIDs[v] == option.snaps[i].nodeID
        } && zip(offsets, offsets.dropFirst()).allSatisfy { $0 <= $1 }
        return proposal.points.indices.map { i in
            RoadPortionAttachment(point: proposal.points[i], road: option.snaps[i].coordinate, vertex: indexed ? offsets[i] : nil)
        }
    }

    /// Recompute only the successful interval/mode pairs from a local file trial.
    /// The matching imported bytes are required; trial geometry itself is not persisted.
    public func proposeImportedTrialRoadRoutes(_ preview: RecallRoadSourcePreview, datasetID: UUID,
        tripID: UUID, analysisID: UUID, day: TripRecallDay) throws -> Set<UUID> {
        guard preview.tripID == tripID, preview.analysisID == analysisID, preview.dayID == day.id else {
            throw LibraryError.temporal(String(localized: "시험한 여행·날짜와 현재 선택이 다릅니다. 현재 구간을 다시 시험하세요."))
        }
        let plan = try prepareRegionalRecallRoadRouting(tripID: tripID, preferredDatasetID: datasetID, restrictingTo: day)
        guard plan.analysisID == analysisID, plan.datasetDigests[datasetID] == preview.sourceDigest else {
            throw LibraryError.temporal(String(localized: "시험 후 분석이나 도로 자료가 바뀌었습니다. 현재 구간을 다시 시험하세요."))
        }
        let coverage = try recallRouteCoverage(tripID: tripID, restrictingTo: day)
        let protected = Set(coverage.records.filter {
            $0.state == .reviewed || $0.state == .candidate || $0.state == .partial ||
                $0.state == .userUnknown || $0.state == .restrictedAccess
        }.map(\.id))
        let tasks = plan.assignments.compactMap { assignment -> RecallRoadRoutingTask? in
            let task = assignment.task
            // The file is credited only with what it routes alone, as its preview did: a hop no area alone
            // holds is not tried, and the others are not joined to the areas across them.
            guard assignment.datasetIDs.contains(datasetID), !assignment.matchesJoinedFirst, !protected.contains(task.movementID),
                  case .candidates(let modes) = preview.outcomes[task.movementID],
                  modes.contains(task.mode) else { return nil }
            return task
        }
        var feasible: Set<UUID> = []
        for offset in stride(from: 0, to: tasks.count, by: 16) {
            try Task.checkCancellation()
            let batch = Array(tasks[offset..<min(offset + 16, tasks.count)])
            let proposals = try proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: batch, joining: false)
            feasible.formUnion(proposals.filter { $0.options.contains { $0.path.feasibleUnderProfile == true } }.map(\.movementID))
        }
        return feasible
    }

    /// Runs the same road search against an unregistered local file. Neither the
    /// file nor the proposals are written to the library.
    public func previewRecallRoadSource(at file: URL, tripID: UUID, analysisID: UUID,
        day: TripRecallDay, retrying movementID: UUID? = nil, includingFailed: Bool = false) throws -> RecallRoadSourcePreview {
        try runRoadFileTrial(.file(file), tripID: tripID, analysisID: analysisID, day: day, movementID: movementID,
                             includingFailed: includingFailed, mode: nil, progress: nil)
    }

    /// Read the selected map and build its spatial index once for the whole trip.
    /// A movement spanning midnight is searched once; the map clips at timed observations.
    public func previewTripRoadFile(at file: URL, tripID: UUID, analysisID: UUID, mode: RoadMode,
                                    progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> RecallRoadSourcePreview {
        try runRoadFileTrial(.file(file), tripID: tripID, analysisID: analysisID, day: nil, movementID: nil,
                             includingFailed: true, mode: mode, progress: progress)
    }

    public func prepareTripRoadFileComparison(tripID: UUID) throws -> TripRoadFileContext {
        try roadFileContext(tripID: tripID, day: nil)
    }

    public func compareTripRoadMap(_ input: TripRoadMapInput, context: TripRoadFileContext, analysisID: UUID, mode: RoadMode,
                                   progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> RecallRoadSourcePreview {
        try runRoadFileTrial(input, tripID: context.workspace.revision.trip.id, analysisID: analysisID, day: nil, movementID: nil,
                             includingFailed: true, mode: mode, progress: progress, prepared: context)
    }

    private func roadFileContext(tripID: UUID, day: TripRecallDay?) throws -> TripRoadFileContext {
        try database.execute("BEGIN DEFERRED")
        do {
            let stamp = try database.readSnapshot()
            let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
            let coverage = try recallRouteCoverage(workspace: workspace, restrictingTo: day, reusePreviewChecks: false).0
            try database.execute("COMMIT")
            return .init(owner: ObjectIdentifier(self), stamp: stamp, workspace: workspace, coverage: coverage)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    public func verifyRoadFileContext(_ context: TripRoadFileContext) throws {
        // A reader's integrity check behind opening answers first, as opening it would have refused a damaged library.
        try database.confirmIntact()
        try database.execute("BEGIN DEFERRED")
        do {
            guard context.owner == ObjectIdentifier(self), try database.readSnapshot() == context.stamp else {
                throw LibraryError.temporal(String(localized: "계산 중 보관함이 바뀌었습니다. 현재 여행에서 다시 비교하세요."))
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func runRoadFileTrial(_ input: TripRoadMapInput, tripID: UUID, analysisID: UUID, day: TripRecallDay?,
                                  movementID: UUID?, includingFailed: Bool, mode selectedMode: RoadMode?,
                                  progress: (@Sendable (Int, Int) -> Void)?, prepared: TripRoadFileContext? = nil) throws -> RecallRoadSourcePreview {
        let context = try prepared ?? roadFileContext(tripID: tripID, day: day)
        if prepared != nil { try verifyRoadFileContext(context) }
        let workspace = context.workspace, coverage = context.coverage
        guard !workspace.isHistorical, !workspace.isAnalysisStale,
              coverage.analysisID == analysisID, workspace.analysis?.id == analysisID,
              coverage.tripRevisionID == workspace.revision.id else {
            throw LibraryError.temporal(String(localized: "여행 자료가 바뀌었습니다. 동선 검토 창을 다시 열어주세요."))
        }
        var intervalIDs: Set<UUID>
        if let movementID {
            guard coverage.records.contains(where: { $0.id == movementID && $0.state.canPreviewNewRoadFile }) else {
                throw LibraryError.temporal(String(localized: "선택한 날짜에서 아직 확인하지 못한 도로 구간을 선택하세요."))
            }
            intervalIDs = [movementID]
        } else {
            intervalIDs = Set(coverage.records.filter {
                $0.state == .missingNetwork || (includingFailed && $0.state.canPreviewNewRoadFile)
            }.map(\.id))
            guard day == nil || (!intervalIDs.isEmpty && intervalIDs.count <= 64) else {
                throw LibraryError.temporal(String(localized: "하루에 아직 확인하지 못한 도로 구간을 1~64개까지 시험할 수 있습니다."))
            }
        }
        let graph: RoadNetwork, source: NetworkDataset
        switch input {
        case .retained(let id):
            guard let dataset = try networkDatasets().first(where: { $0.id == id }) else {
                throw LibraryError.temporal(String(localized: "보관한 도로 자료를 찾지 못했습니다."))
            }
            source = dataset
            graph = try network(source: dataset)
        case .file(let file):
            let access = ScopedAccess(file)
            defer { withExtendedLifetime(access) {} }
            let before = try FileFingerprint.read(file)
            guard before.bytes > 0, before.bytes <= 64 * 1024 * 1024 else {
                throw LibraryError.temporal(String(localized: "64MiB 이하의 OSM XML 파일을 선택하세요."))
            }
            let bytes = try Data(contentsOf: file)
            graph = try OSMNetworkParser.parse(bytes)
            guard try FileFingerprint.read(file) == before else {
                throw LibraryError.temporal(String(localized: "파일을 읽는 중 내용이 바뀌었습니다. 저장이 끝난 뒤 다시 선택하세요."))
            }
            source = NetworkDataset(id: UUID(), title: file.lastPathComponent,
                contentDigest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                importedAt: Date(), origin: .other, attribution: "", licenseURL: nil,
                nodeCount: graph.nodes.count, wayCount: graph.ways.count, warnings: graph.warnings)
        }
        let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
        var outside = 0
        let available = try recallRoadRoutingPlan(workspace: workspace)
            .tasks.filter { intervalIDs.contains($0.movementID) }
        var tasks = available
        if let selectedMode {
            tasks = available.filter { $0.mode == selectedMode }
            let extent = try NetworkCoverageExtent(network: graph)
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            let eligible = Set(tasks.map(\.movementID))
            var inside = Set<UUID>()
            for movement in workspace.analysis?.movements ?? [] where eligible.contains(movement.id) {
                try Task.checkCancellation()
                let selected = try constraints.select(photoPoints: movement.pointIDs.compactMap { byID[$0] })
                if selected.points.lazy.filter({ extent.contains($0.coordinate) }).prefix(2).count == 2 {
                    inside.insert(movement.id)
                }
            }
            outside = eligible.count - inside.count
            intervalIDs = inside
            tasks = tasks.filter { inside.contains($0.movementID) }
        }
        var finished = 0
        progress?(0, tasks.count)
        var verifiedSources = Set<UUID>()
        var proof: [RecallRoadSourcePreview.ProofKey: [RoadPortionAttachment]] = [:]
        var candidates: [RoadMode: Set<UUID>] = [:]
        var details: [UUID: [RoadMode: RecallRoadSourcePreview.ModeResult]] = [:]
        var portions: [UUID: [RoadMode: [RoadTimeSupportedPortion]]] = [:]
        var geometry: [UUID: [RoadMode: [GeoCoordinate]]] = [:]
        var unmatched: [(task: RecallRoadRoutingTask, points: [TrackObservation])] = []
        var failed = intervalIDs.subtracting(tasks.map(\.movementID))
        for mode in RoadMode.allCases {
            let requests = tasks.filter { $0.mode == mode }
            guard !requests.isEmpty else { continue }
            let index = try NetworkSnapper.Index(network: graph, mode: mode, selection: .componentCoverage)
            let restricted = Set(graph.ways.lazy.filter { NetworkAccess.requiresUnverifiedAccess($0.tags, mode: mode) }.map(\.id))
            // Each hop is prepared here in order (it reads the session) and matched on the helper threads
            // as soon as it is; what each found is then taken here in the same order. A lone hop gives its
            // side-of-road trials the workers instead.
            let hopWidth = requests.count == 1 ? routingWorkers : 1
            var prepared: [Result<RoadRoutePreparation, Error>] = []
            let matched = try ParallelWork.pipelined(width: routingWorkers, { (request: RoadMatchRequest) -> Result<RoadMatchOutcome, Error> in
                do { return .success(try Self.matchRoad(request, index: index, width: hopWidth)) }
                catch is CancellationError { throw CancellationError() }
                catch { return .failure(error) }
            }, feeding: { submit in
                for request in requests {
                    try Task.checkCancellation()
                    do {
                        let preparation = try prepareRoadRoute(workspace: workspace, movementID: request.movementID, source: source, mode: mode,
                            maximumSnapDistance: 100, includedPointIDs: nil, index: { index }, existing: [], trackConstraints: constraints,
                            verifiedTrackSources: &verifiedSources, persist: false, omitProvablyInfeasibleSearch: true,
                            acceptingUncertainEnds: false, keptWalkingRings: nil)
                        if case .match(let match) = preparation { submit(match) }
                        prepared.append(.success(preparation))
                    } catch is CancellationError { throw CancellationError() }
                    catch { prepared.append(.failure(error)) }
                }
            })
            var nextMatch = 0
            for (request, preparation) in zip(requests, prepared) {
                try Task.checkCancellation()
                defer { finished += 1; progress?(finished, tasks.count) }
                do {
                    var missing: [Int] = []
                    let proposal: RoadRouteProposal
                    switch try preparation.get() {
                    case .kept(let kept): proposal = kept
                    case .match(let match):
                        let found = matched[nextMatch]; nextMatch += 1
                        let outcome = try found.get()
                        if let unmatched = outcome.unmatched { missing = unmatched }
                        proposal = Self.roadProposal(match, outcome)
                    }
                    if let option = proposal.options.first(where: { $0.path.feasibleUnderProfile == true && restricted.isDisjoint(with: $0.path.wayIDs) }) {
                        let path = option.path
                        proof[.init(movement: proposal.movementID, mode: mode, portion: nil)] = Self.roadFileAttachments(proposal, option)
                        candidates[mode, default: []].insert(request.movementID)
                        details[request.movementID, default: [:]][mode] = .candidate(
                            distanceMeters: path.distanceMeters, minimumSeconds: path.minimumDurationUnderProfile)
                        geometry[request.movementID, default: [:]][mode] = path.geometry
                    } else {
                        var partProof: [RecallRoadSourcePreview.ProofKey: [RoadPortionAttachment]] = [:]
                        let parts = try recoverRoadPortions(proposal, unmatched: missing, workspace: workspace, source: source, index: index,
                            restricted: restricted, constraints: constraints, verified: &verifiedSources) { part, option in
                            if let first = part.points.first {
                                partProof[.init(movement: part.movementID, mode: part.mode, portion: first.id)] = Self.roadFileAttachments(part, option)
                            }
                        }
                        proof.merge(partProof) { _, new in new }
                        if !parts.isEmpty { portions[request.movementID, default: [:]][mode] = parts }
                        let reason = proposal.unknownReason ?? (proposal.options.contains(where: { $0.path.feasibleUnderProfile == true })
                            ? String(localized: "통행 허가가 확인되지 않은 길을 포함합니다.") : proposal.options.isEmpty ? nil : String(localized: "사진 사이의 기록 시간에 이 길을 이동하기 어렵습니다."))
                        details[request.movementID, default: [:]][mode] = .noCandidate(reason: reason)
                        if proposal.options.isEmpty, proposal.unknownReason != RecallRoadSourcePreview.timeLowerBoundReason {
                            unmatched.append((request, proposal.points))
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    failed.insert(request.movementID)
                    details[request.movementID, default: [:]][mode] = .couldNotEvaluate
                }
            }
        }
        let outcomes = Dictionary(uniqueKeysWithValues: intervalIDs.map { id in
            let modes = Set(candidates.keys.filter { candidates[$0]?.contains(id) == true })
            let outcome: RecallRoadSourcePreview.Outcome = modes.isEmpty
                ? (failed.contains(id) ? .couldNotEvaluate : .noCandidate) : .candidates(modes)
            return (id, outcome)
        })
        var anchorCoverage: [UUID: Bool] = [:]
        var attachments: [UUID: [RoadMode: RecallRoadSourcePreview.AttachmentSummary]] = [:]
        if outcomes.values.contains(.noCandidate) || !unmatched.isEmpty,
           let extent = try? NetworkCoverageExtent(network: graph) {
            let observations = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0.coordinate) })
            for movement in workspace.analysis?.movements ?? [] where outcomes[movement.id] == .noCandidate {
                let points = movement.pointIDs.compactMap { observations[$0] }
                if !points.isEmpty, points.count == movement.pointIDs.count {
                    anchorCoverage[movement.id] = points.allSatisfy { extent.contains($0) }
                }
            }
            if !unmatched.isEmpty {
                // This is explanatory only; the unfiltered index never
                // supplies route geometry, nor does failure erase results.
                do {
                    let index = try NetworkSnapper.DiagnosticIndex(network: graph, modes: Set(unmatched.map(\.task.mode)))
                    for item in unmatched {
                        let (points, connectivity) = try index.inspect(item.points, mode: item.task.mode, radius: 100, extent: extent)
                        let summary = RecallRoadSourcePreview.AttachmentSummary(points: points, connectivity: connectivity)
                        if summary.explainsFailure {
                            attachments[item.task.movementID, default: [:]][item.task.mode] = summary
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { /* The calculation result is still available without an explanation. */ }
            }
        }
        try Task.checkCancellation()
        try verifyRoadFileContext(context)
        return .init(proof: proof, outsideRegionIntervals: outside, sourceName: source.title, sourceDigest: source.contentDigest,
            tripID: tripID, analysisID: analysisID, dayID: day?.id ?? "", outcomes: outcomes,
            modeResults: details, attachmentSummaries: attachments, timeSupportedPortions: portions, candidateGeometry: geometry, unmatchedAnchorCoverage: anchorCoverage)
    }
}
