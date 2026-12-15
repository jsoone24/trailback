import Foundation

public enum RailAccessSide: String, Codable, CaseIterable, Identifiable, Sendable {
    case approach, egress
    public var id: Self { self }
    public var title: String { self == .approach ? String(localized: "열차 출발 전") : String(localized: "열차 도착 후") }
    /// The Korean words kept in a saved route part (`connectionParts`), whatever language the app shows.
    var savedTitle: String { self == .approach ? "열차 출발 전" : "열차 도착 후" }
}

public struct RailAccessEvidence: Sendable {
    public let side: RailAccessSide
    public let points: [TrackObservation]
    public var canRoute: Bool {
        guard let first = points.first, let last = points.last, first.timestamp < last.timestamp else { return false }
        return points.allSatisfy { !TripAnalyzer.isUncertainPhotoCorrection($0) && ($0.accuracyMeters ?? 0) <= 100 } &&
            points.dropFirst().contains { GeoMath.distance($0.coordinate, first.coordinate) >
                max(25, ($0.accuracyMeters ?? 0) + (first.accuracyMeters ?? 0)) }
    }
}

public struct RailAccessRoad: Identifiable, Codable, Sendable {
    public let side: RailAccessSide
    public let start, end: Date
    public let observationIDs: [UUID]
    public let source: NetworkDataset
    public let path: NetworkPath
    public var id: UUID { path.id }
}

extension PhotoRailWindow {
    public func accessEvidence(candidateID: String, side: RailAccessSide) -> RailAccessEvidence? {
        guard let candidate = candidates.first(where: { $0.id == candidateID }) else { return nil }
        return .init(side: side, points: observations.filter {
            side == .approach ? $0.timestamp < candidate.leg.departure : $0.timestamp > candidate.lastLeg.arrival
        })
    }
}

extension LibrarySession {
    /// Only route the span between actual records. A schedule/stop is never a road endpoint.
    public func previewRailAccessRoads(tripID: UUID, revisionID: UUID, analysisID: UUID, movementID: UUID,
        window: PhotoRailWindow, candidateID: String, side: RailAccessSide, datasetID: UUID) throws -> [RailAccessRoad] {
        let workspace = try tripWorkspace(tripID: tripID)
        let current = try photoRailPoints(workspace: workspace, revisionID: revisionID, analysisID: analysisID, movementID: movementID)
        guard !workspace.isHistorical, current == window.observations,
              let evidence = window.accessEvidence(candidateID: candidateID, side: side), evidence.canRoute,
              let first = evidence.points.first, let last = evidence.points.last else {
            throw LibraryError.temporal(String(localized: "선택한 운행편 앞뒤에 서로 구분되는 위치 기록이 두 개 이상 필요합니다."))
        }
        guard let source = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "보관한 도로 자료를 다시 선택하세요."))
        }
        let graph = try network(source: source)
        let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
        var checked = Set<UUID>(), roads = [RailAccessRoad]()
        for mode: RoadMode in [.walking, .driving] {
            try Task.checkCancellation()
            if RoadRouter.exceedsStraightDistanceTimeBound(evidence.points, mode: mode, maximumSnapDistance: 35) { continue }
            let index = try roadSnapIndex(source: source, graph: graph, mode: mode)
            let p = try proposeRoadRoute(workspace: workspace, movementID: movementID, source: source, mode: mode,
                maximumSnapDistance: 35, includedPointIDs: evidence.points.map(\.id), index: index, existing: [],
                trackConstraints: constraints, verifiedTrackSources: &checked, persist: false, omitProvablyInfeasibleSearch: true)
            let restricted = Set(graph.ways.lazy.filter { NetworkAccess.requiresUnverifiedAccess($0.tags, mode: mode) }.map(\.id))
            if let path = p.options.map(\.path).first(where: { $0.feasibleUnderProfile == true && restricted.isDisjoint(with: $0.wayIDs) }) {
                roads.append(.init(side: side, start: first.timestamp, end: last.timestamp, observationIDs: evidence.points.map(\.id), source: source, path: path))
            }
        }
        return roads
    }
}

extension LibrarySession {
    func validateRailAccessRoads(_ roads: [RailAccessRoad], workspace: TripWorkspace, movementID: UUID,
                                 window: PhotoRailWindow, candidateID: String) throws {
        guard !roads.isEmpty else { return }
        guard roads.count <= 2, Set(roads.map(\.side)).count == roads.count,
              let analysis = workspace.analysis else { throw LibraryError.temporal(String(localized: "열차 전후 구간의 선택을 다시 확인하세요.")) }
        for old in roads {
            let options = try previewRailAccessRoads(tripID: workspace.revision.trip.id, revisionID: workspace.revision.id,
                analysisID: analysis.id, movementID: movementID, window: window, candidateID: candidateID, side: old.side, datasetID: old.source.id)
            let a = old.path
            guard let fresh = options.first(where: { $0.path.mode == a.mode }), fresh.start == old.start, fresh.end == old.end,
                  fresh.observationIDs == old.observationIDs, fresh.source.id == old.source.id,
                  fresh.source.contentDigest == old.source.contentDigest, fresh.source.title == old.source.title,
                  fresh.source.attribution == old.source.attribution, fresh.source.licenseURL == old.source.licenseURL,
                  fresh.path.wayIDs == a.wayIDs, fresh.path.nodeIDs == a.nodeIDs, fresh.path.waypointNodeIDs == a.waypointNodeIDs,
                  fresh.path.geometry.count == a.geometry.count, zip(fresh.path.geometry, a.geometry).allSatisfy({ GeoMath.distance($0, $1) <= 0.001 }),
                  abs(fresh.path.distanceMeters - a.distanceMeters) < 0.001, a.feasibleUnderProfile == true,
                  a.method == fresh.path.method, a.assumptions == fresh.path.assumptions else {
                throw LibraryError.temporal(String(localized: "보관한 도로와 현재 위치 기록에서 같은 경로를 확인하지 못했습니다."))
            }
        }
    }
}

extension TransitRouteProposal {
    /// Split only the portion explained by recorded timestamps. Never fill between a road and a stop.
    func connectionParts(gap: TransitRouteOption.UnrepresentedConnection, interval: DateInterval?, reason: String) -> [JournalRoutePart] {
        let unknown: (DateInterval?) -> JournalRoutePart = { .init(mode: "unknown", geometry: nil, state: .unknown, notes: [reason], interval: $0) }
        guard let interval, let road = railAccessRoads?.first(where: {
            ($0.side == .approach && gap == .approach) || ($0.side == .egress && gap == .egress)
        }), road.start >= interval.start, road.end <= interval.end, road.start < road.end else { return [unknown(interval)] }
        var parts: [JournalRoutePart] = []
        if interval.start < road.start { parts.append(unknown(DateInterval(start: interval.start, end: road.start))) }
        parts.append(.init(mode: road.path.mode.rawValue, geometry: road.path.geometry, state: .inferred,
            notes: [road.side.savedTitle + " · " + road.source.title, "검토한 도로 후보이며 실제 이동 수단은 미확인입니다."],
            interval: DateInterval(start: road.start, end: road.end),
            railAccess: .init(title: road.side.savedTitle + (road.path.mode == .walking ? " · 도보" : " · 차량"),
                attribution: road.source.attribution, licenseURL: road.source.licenseURL, observationIDs: road.observationIDs)))
        if interval.end > road.end { parts.append(unknown(DateInterval(start: road.end, end: interval.end))) }
        return parts
    }
}

extension LibrarySession {
    public func restoredRailAccessRoads(tripID: UUID, revisionID: UUID, analysisID: UUID, movementID: UUID,
        proposalID: UUID, window: PhotoRailWindow, candidateID: String) throws -> [RailAccessRoad] {
        let workspace = try tripWorkspace(tripID: tripID)
        let state = try transitRouteSnapshot()
        guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.revision.id == revisionID, workspace.analysis?.id == analysisID,
              let proposal = state.proposals.first(where: { $0.id == proposalID && $0.tripID == tripID && $0.analysisID == analysisID &&
                  $0.photoWindowMovementID == movementID && $0.datasetDigest == window.digest }),
              let picked = state.review(for: proposalID)?.optionID,
              let legs = proposal.options.first(where: { $0.id == picked })?.legs,
              candidateID == PhotoRailWindow.Candidate.key(day: proposal.serviceDay, legs: legs) else { return [] }
        let roads = proposal.railAccessRoads ?? []
        try validateRailAccessRoads(roads, workspace: workspace, movementID: movementID, window: window, candidateID: candidateID)
        return roads
    }
}
