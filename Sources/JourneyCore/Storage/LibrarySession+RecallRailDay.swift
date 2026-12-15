import Foundation

/// Scoped, read-only rail trials. An inferred mode is a search hint, not a ride.
public struct RecallRailDayTrial: Sendable {
    public enum Outcome: String, CaseIterable, Sendable {
        case candidate, weakCandidate, missingShape, noSource, unmatched, disconnected, timeConflict, unverified
    }
    public struct Interval: Identifiable, Sendable {
        public let movement: MovementCandidate
        public let preview: RecallRouteStagePreview?
        public let options: [Option]
        public let outcome: Outcome
        public let detail: String
        public let notes: [String]
        public var id: UUID { movement.id }
    }
    public struct Option: Identifiable, Sendable {
        public let id: UUID
        public let title: String
        public let geometry: [[GeoCoordinate]]
        public let hasGaps: Bool
        public let weakProximity: Bool
    }
    public let intervals: [Interval]
    public let eligibleCount: Int
    public let unreadableSourceCount: Int
    public var testedFile: TestedFile? = nil

    public struct TestedFile: Sendable {
        public let name: String
        public let declaration: NetworkSourceDeclaration?
    }
}

/// Valid only during the read transaction that verified these source bytes.
struct RecallRailTrialNetworks {
    let sources: [NetworkDataset]
    let extents: [UUID: NetworkCoverageExtent]
    let graphs: [UUID: RoadNetwork]
    var unreadableSourceCount: Int = 0
    var fileOnly = false
}

/// Reuse read-only inputs and proofs only inside one actor-isolated SQLite
/// transaction. Saving a candidate still rebuilds and verifies current evidence.
final class RecallRailTrialContext {
    let workspace: TripWorkspace
    let points: [UUID: TrackObservation]
    let constraints: PhotoTrackRouteConstraints
    let routing: RoutingSnapshot
    let networks: RecallRailTrialNetworks
    let evidenceSources: [EvidenceSource]
    var verifiedTrackSources = Set<UUID>()
    var provenance: [Set<UUID>: (digests: [String: String], mapPlaces: [PhotoMapPlaceReference])] = [:]
    let transit = RecallRailTrialTransitInputs()

    init(workspace: TripWorkspace, routing: RoutingSnapshot, networks: RecallRailTrialNetworks,
         evidenceSources: [EvidenceSource]) throws {
        guard Set(workspace.observations.map(\.id)).count == workspace.observations.count else {
            throw LibraryError.temporal(String(localized: "현재 여행의 위치·시각 자료를 다시 분석한 뒤 이동 단계를 확인하세요."))
        }
        self.workspace = workspace
        self.points = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        self.constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
        self.routing = routing
        self.networks = networks
        self.evidenceSources = evidenceSources
    }
}

extension LibrarySession {
    public func previewRecallRailDay(tripID: UUID, analysisID: UUID, day: TripRecallDay) throws -> RecallRailDayTrial {
        try previewRecallRailDay(tripID: tripID, analysisID: analysisID, day: day, file: nil)
    }

    /// Trial the chosen file independently of retained sources and timetables.
    /// No path returned by this call has a stage review or a save action.
    public func previewRecallRailFile(at url: URL, tripID: UUID, analysisID: UUID, day: TripRecallDay) throws -> RecallRailDayTrial {
        let access = ScopedAccess(url)
        defer { withExtendedLifetime(access) {} }
        let before = try FileFingerprint.read(url)
        guard before.bytes > 0, before.bytes <= 64 * 1024 * 1024 else {
            throw LibraryError.temporal(String(localized: "64MiB 이하의 OSM XML 선로 파일을 선택하세요."))
        }
        let bytes = try Data(contentsOf: url)
        guard bytes.count == before.bytes, try FileFingerprint.read(url) == before else {
            throw LibraryError.temporal(String(localized: "파일을 읽는 중 내용이 바뀌었습니다. 저장이 끝난 뒤 다시 선택하세요."))
        }
        let graph = try OSMNetworkParser.parse(bytes, includeTransportWays: true)
        try Task.checkCancellation()
        guard TransportNetworkRouter.hasEligibleWays(in: graph, mode: .rail) else {
            throw LibraryError.temporal(String(localized: "이 파일에 사용할 수 있는 철도 선로 형상이 없습니다."))
        }
        let declaration = NetworkSourceDeclaration.parse(try OSMFileContents.declarationPrefix(bytes))
        let source = NetworkDataset(id: UUID(), title: url.lastPathComponent, contentDigest: FileDigest.sha256(bytes),
            importedAt: Date(), origin: .other, attribution: declaration?.attribution ?? "출처는 가져오기 전에 확인하세요.",
            licenseURL: declaration?.licenseURL, nodeCount: graph.nodes.count, wayCount: graph.ways.count,
            warnings: graph.warnings, includesTransportWays: true)
        // Use the same extent definition as a retained file, so the trial can
        // be compared with the result after importing those same bytes.
        let networks = RecallRailTrialNetworks(sources: [source], extents: [source.id: try .init(network: graph)],
            graphs: [source.id: graph], fileOnly: true)
        var result = try previewRecallRailDay(tripID: tripID, analysisID: analysisID, day: day, file: networks)
        result.testedFile = .init(name: source.title, declaration: declaration)
        return result
    }

    private func previewRecallRailDay(tripID: UUID, analysisID: UUID, day: TripRecallDay,
        file: RecallRailTrialNetworks?) throws -> RecallRailDayTrial {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis,
                  analysis.id == analysisID else {
                throw LibraryError.temporal(String(localized: "현재 여행의 최신 분석에서 선로 후보를 다시 확인하세요."))
            }
            let reviewedModes = try acceptedRecallMovementModes(workspace: workspace)
            let saved = Set(try activeRecallRoutePartitions(workspace: workspace).map(\.movementID))
                .union(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
            let eligible = analysis.movements.filter {
                day.overlaps(start: $0.start, end: $0.end) && !saved.contains($0.id) &&
                    (2...2_000).contains($0.pointIDs.count) &&
                    (reviewedModes[$0.id].map { $0 == .rail } ?? $0.modeAlternatives.contains(.rail))
            }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
            // Longer days remain reviewable one interval at a time in the existing editor.
            let selected = eligible.prefix(24)
            guard !selected.isEmpty else {
                try Task.checkCancellation()
                try database.execute("COMMIT")
                return .init(intervals: [], eligibleCount: 0, unreadableSourceCount: 0)
            }
            let context = try RecallRailTrialContext(workspace: workspace, routing: reviewedRoadRoutingSnapshot(),
                networks: file ?? prepareRailTrialNetworks(workspace: workspace, movements: selected),
                evidenceSources: database.entities("evidenceSource", as: EvidenceSource.self))
            let intervals: [RecallRailDayTrial.Interval] = try selected.map { movement in
                try Task.checkCancellation()
                do {
                    let preview = try prepareRecallRouteStages(tripID: tripID, movementID: movement.id, datasetID: nil,
                        boundaries: [.init(endObservationID: movement.pointIDs[movement.pointIDs.count - 1], mode: .rail)],
                        maximumSnapDistance: 100, automaticallySelectSources: true, railTrialContext: context)
                    guard let stage = preview.stages.first else { throw LibraryError.temporal(String(localized: "철도 검토 단계를 찾지 못했습니다.")) }
                    let published = stage.transitOptions.map { option in
                        let lines = option.option.legs.compactMap { $0.geometry }.filter { $0.count >= 2 }
                        return RecallRailDayTrial.Option(id: option.id, title: option.label, geometry: lines,
                            hasGaps: !option.unrepresentedConnections.isEmpty || lines.count < option.option.legs.count,
                            weakProximity: false)
                    }
                    let physical = stage.transportPaths.filter { $0.feasibleUnderProfile && $0.geometry.count >= 2 }.map {
                        RecallRailDayTrial.Option(id: $0.id,
                            title: stage.sourceDataset.map { "\($0.title) · \($0.attribution)" } ?? String(localized: "보관한 선로 형상"),
                            geometry: [$0.geometry], hasGaps: false,
                            weakProximity: $0.weakObservationFit)
                    }
                    let options = published + physical
                    let detail: String
                    let outcome: RecallRailDayTrial.Outcome
                    let drawable = options.filter { !$0.geometry.isEmpty }
                    if !drawable.isEmpty, drawable.allSatisfy(\.weakProximity) {
                        detail = String(localized: "가까운 선로만 확인 · 실제 이동 판단에 근거 부족")
                        outcome = .weakCandidate
                    } else if !drawable.isEmpty {
                        detail = String(localized: "그릴 수 있는 후보 · 실제 노선·탑승 미확인")
                        outcome = .candidate
                    } else if stage.timetableWithoutShape || !published.isEmpty {
                        detail = String(localized: "시간표 후보는 있으나 지도에 그릴 노선 형상 없음")
                        outcome = .missingShape
                    } else {
                        switch stage.transportFailure {
                        case .noEligibleWays:
                            if stage.timetableCheckedWithoutMatch, let reason = stage.unknownReason {
                                outcome = .unmatched
                                detail = reason
                            } else if context.networks.unreadableSourceCount > 0 {
                                outcome = .unverified
                                detail = String(localized: "확인한 자료에 이 구간을 덮는 선로가 없고, 일부 자료는 읽지 못했습니다.")
                            } else {
                                outcome = .noSource
                                detail = String(localized: "이 구간을 덮는 보관 선로 자료가 없습니다.")
                            }
                        case .unmatchedObservations:
                            outcome = .unmatched
                            detail = stage.unknownReason ?? String(localized: "위치 기록을 선로에 연결하지 못했습니다.")
                        case .disconnected:
                            outcome = .disconnected
                            detail = stage.unknownReason ?? String(localized: "연속 선로를 찾지 못했습니다.")
                        case .infeasibleTime:
                            outcome = .timeConflict
                            detail = stage.unknownReason ?? String(localized: "기록 시각과 선로가 맞지 않습니다.")
                        case .sourceUnverified, nil:
                            outcome = .unverified
                            detail = stage.unknownReason ?? String(localized: "시간과 위치에 맞는 철도 후보를 확인하지 못했습니다.")
                        }
                    }
                    return .init(movement: movement, preview: file == nil ? preview : nil,
                        options: options, outcome: outcome, detail: detail, notes: preview.warnings)
                } catch is CancellationError { throw CancellationError() }
                catch { return .init(movement: movement, preview: nil, options: [], outcome: .unverified,
                    detail: error.localizedDescription, notes: []) }
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return .init(intervals: intervals, eligibleCount: eligible.count,
                unreadableSourceCount: context.networks.unreadableSourceCount)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func prepareRailTrialNetworks(workspace: TripWorkspace, movements: ArraySlice<MovementCandidate>) throws -> RecallRailTrialNetworks {
        let points = Dictionary(workspace.observations.map { ($0.id, $0.coordinate) }, uniquingKeysWith: { first, _ in first })
        let endpoints: [(GeoCoordinate, GeoCoordinate)] = movements.compactMap { movement in
            guard let first = movement.pointIDs.first.flatMap({ points[$0] }),
                  let last = movement.pointIDs.last.flatMap({ points[$0] }) else { return nil }
            return (first, last)
        }
        guard !endpoints.isEmpty else { return .init(sources: [], extents: [:], graphs: [:]) }
        let candidates = try networkDatasets().filter { $0.includesTransportWays == true }
        guard candidates.count <= 64 else { throw LibraryError.temporal(String(localized: "교통망 자료 64개 이하에서 시험할 수 있습니다.")) }
        var sources: [NetworkDataset] = [], extents: [UUID: NetworkCoverageExtent] = [:], graphs: [UUID: RoadNetwork] = [:]
        var unreadableSourceCount = 0
        // Every candidate's bytes are checked, so their digests are worked out side by side first. Then the
        // sources whose extent covers a movement are found in turn, their railways parsed side by side on
        // the graph store's threads, and each is taken in the same order as before: the same sources,
        // graphs kept and unreadable count, one source at a time or many.
        try checkNetworkBytesAhead(candidates)
        var covering: [(source: NetworkDataset, extent: NetworkCoverageExtent)] = []
        for source in candidates {
            try Task.checkCancellation()
            do {
                let extent = try networkExtent(dataset: source)
                guard endpoints.contains(where: {
                    extent.contains($0.0, marginMeters: 100) && extent.contains($0.1, marginMeters: 100)
                }) else { continue }
                covering.append((source, extent))
            } catch is CancellationError { throw CancellationError() }
            catch { unreadableSourceCount += 1 }
        }
        parseRailAreasAhead([covering.map(\.source)])
        for (source, extent) in covering {
            try Task.checkCancellation()
            do {
                let graph = try network(source: source)
                guard TransportNetworkRouter.hasEligibleWays(in: graph, mode: .rail) else { continue }
                sources.append(source)
                extents[source.id] = extent
                // Bound retained parsed graphs. Additional relevant sources
                // still take the ordinary verified path when needed.
                if graphs.count < 3 { graphs[source.id] = graph }
            } catch is CancellationError { throw CancellationError() }
            catch { unreadableSourceCount += 1 }
        }
        return .init(sources: sources, extents: extents, graphs: graphs, unreadableSourceCount: unreadableSourceCount)
    }
}
