import Foundation

/// Reuses the bounded ordered-waypoint graph search with a private topology
/// adapter. Only source rail/ferry edges enter it: it cannot substitute roads,
/// bridge disconnected components or invent station-to-station chords.
public enum TransportNetworkRouter {
    enum FailureKind: Sendable { case noEligibleWays, unmatchedObservations, disconnected, infeasibleTime, sourceUnverified }
    static func hasEligibleWays(in source: RoadNetwork, mode: TravelMode) -> Bool {
        [.rail, .ferry].contains(mode) && source.ways.contains { eligible($0.tags, mode: mode) }
    }
    /// The fastest a train or a ferry is taken to travel, in metres a second: an upper bound for the
    /// time check, not an estimate of its speed.
    static func maximumMetersPerSecond(_ mode: TravelMode) -> Double { mode == .rail ? 100.0 : 25.0 }
    /// The farthest a point is joined to a line; a farther snap distance is refused.
    static let longestSnapMeters = 1_000.0

    public static func candidates(in source: RoadNetwork, mode: TravelMode, points: [TrackObservation],
        maximumSnapDistance: Double = 300) throws -> [TransportNetworkPath] {
        try evaluate(in: source, mode: mode, points: points, maximumSnapDistance: maximumSnapDistance).paths
    }

    /// `candidates`, with positions recorded beside a neighbouring line moved onto the line travelled
    /// (`RoadSideCorrection`), except those of the photos the owner trusts as recorded. `width`: the
    /// workers its fewer-move trials are shared out to (1 inside work already spread over the cores).
    static func candidates(in source: RoadNetwork, mode: TravelMode, points: [TrackObservation],
        maximumSnapDistance: Double, movingAsideExcept trustedPhotoIDs: Set<UUID>, width: Int = 1) throws -> [TransportNetworkPath] {
        try evaluate(in: source, mode: mode, points: points, maximumSnapDistance: maximumSnapDistance,
                     movingAsideExcept: trustedPhotoIDs, width: width).paths
    }

    /// `trustedPhotoIDs`: nil keeps every position on the line nearest to it. Otherwise a position on a
    /// neighbouring line, which sends the match to a far junction and back, may be moved onto the line
    /// travelled (`RoadSideCorrection`), never one of these photos nor one the owner placed. `width`: the
    /// workers the fewer-move trials of that correction are tried on; the set kept is the one tried one
    /// by one would keep.
    static func evaluate(in source: RoadNetwork, mode: TravelMode, points: [TrackObservation],
        maximumSnapDistance: Double, movingAsideExcept trustedPhotoIDs: Set<UUID>? = nil, width: Int = 1) throws -> (paths: [TransportNetworkPath], failure: String?, kind: FailureKind?) {
        guard [.rail, .ferry].contains(mode), maximumSnapDistance.isFinite,
              (0...longestSnapMeters).contains(maximumSnapDistance) else {
            throw LibraryError.temporal(String(localized: "철도·페리와0~1,000m의 연결 범위를 선택하세요."))
        }
        let input = try RecallRouteStageInput(points: points)
        // Building the topology passes over every way and node of the area: stop on either side of it.
        try Task.checkCancellation()
        let topology = topology(in: source, mode: mode)
        try Task.checkCancellation()
        let ways = topology.ways
        guard !ways.isEmpty else { return ([], "선택한 자료에 이 이동 수단에 사용할 수 있는 선로·항로가 없습니다.", .noEligibleWays) }
        let index = try NetworkSnapper.Index(network: topology, mode: .driving, selection: .componentCoverage)
        let attachment = try index.attach(input.points.map(\.coordinate), maximumDistance: maximumSnapDistance, candidatesPerPoint: 3)
        let unmatched = attachment.snaps.filter(\.isEmpty).count
        if unmatched > 0 {
            return ([], "위치 기록 \(input.points.count)개 중 \(unmatched)개를 \(Int(maximumSnapDistance))m 이내의 선로·항로에 연결하지 못했습니다. 위치 기록과 자료 범위를 확인하세요.", .unmatchedObservations)
        }
        func find(_ match: NetworkAttachment, limit: Int) throws -> (paths: [NetworkPath], unknownReason: String?) {
            let choices = match.snaps.map { group in
                Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: { min($0, $1) })
            }
            return try RoadRouter.captureSearch {
                try RoadRouter.matchedCandidates(in: match.network, waypointChoices: choices, mode: .driving, limit: limit)
            }
        }
        let search = try find(attachment, limit: 3)
        if let reason = search.unknownReason { throw LibraryError.temporal(reason) }
        let maximumSpeed = maximumMetersPerSecond(mode)
        guard !search.paths.isEmpty else {
            return ([], "모든 위치 기록에 가까운 선로·항로가 있지만, 기록 순서대로 잇는 연속 경로를 찾지 못했습니다.", .disconnected)
        }
        let elapsed = zip(input.points, input.points.dropFirst()).map { before, after in after.timestamp.timeIntervalSince(before.timestamp) }
        func candidates(_ found: [NetworkPath], _ attachment: NetworkAttachment, moved: [RoadPositionAdjustment]) throws -> [TransportNetworkPath] {
            try found.map { path in
                guard Set(path.wayIDs).isSubset(of: Set(ways.map(\.id))), path.geometry.count >= 2,
                      path.waypointNodeIDs.count == input.points.count else {
                    throw LibraryError.temporal(String(localized: "선로·항로의 출처 연결을 확인할 수 없습니다."))
                }
                let legDistances = try distances(path: path, network: attachment.network)
                let feasible = zip(legDistances, elapsed).allSatisfy { $0.0 / maximumSpeed <= $0.1 }
                let snaps = zip(attachment.snaps, path.waypointNodeIDs).compactMap { group, node in group.first { $0.nodeID == node } }
                guard snaps.count == input.points.count else { throw LibraryError.temporal(String(localized: "선로·항로의 촬영 위치 연결이 누락되었습니다.")) }
                // Each candidate keeps only the moves it uses itself.
                let aside = moved.filter { move in
                    zip(input.points, snaps).contains { $0.id == move.observationID && $1.coordinate == move.placed }
                }
                var candidate = TransportNetworkPath(id: UUID(), mode: mode, maximumSnapDistance: maximumSnapDistance, geometry: path.geometry, wayIDs: path.wayIDs, snaps: snaps,
                    distanceMeters: path.distanceMeters, minimumDurationUnderProfile: path.distanceMeters / maximumSpeed,
                    feasibleUnderProfile: feasible, assumptions: source.warnings + [
                        "보관한 자료의 선로·페리 항로 형상을 따라 계산한 물리적 경로 후보입니다. 도로로 대신하지 않습니다.",
                        "\(mode == .rail ? "열차·지하철" : "페리") 노선·운행 시각·탑승 사실·여행 당시 운행 상태는 별도 근거가 필요합니다.",
                        "최단 네트워크 길이와 촬영 위치 연결 오차로 후보를 비교합니다. 모든 역사적 이동 경로를 열거하지 않습니다.",
                        "\(mode == .rail ? "철도100" : "선박25")m/s 이하라는 상한으로 시간 내 가능성만 확인합니다. 실제 속도·대기·환승 시간의 추정이 아닙니다.",
                        "촬영 지점과 선로·항로에 연결된 지점 사이의 실제 접근·승하차 길은 미확인입니다. 그 사이에 선을 만들지 않습니다."
                    ])
                if !aside.isEmpty { candidate.positionAdjustments = aside }
                return candidate
            }
        }
        // A corrected match is used only when it gives candidates of its own: it never leaves the
        // evaluation with less than the positions as recorded give.
        var corrected: [TransportNetworkPath]?
        if let trustedPhotoIDs, let rule = RoadSideCorrection.Rule.transport(mode), let first = search.paths.first,
           let aside = try RoadSideCorrection.correct(first, matched: attachment, points: input.points, durations: elapsed, rule: rule,
               maximumSnapDistance: maximumSnapDistance, index: index, trustedPhotoIDs: { trustedPhotoIDs }, width: width,
               search: { match, limit in
                   let result = try find(match, limit: limit ?? 3)
                   return result.unknownReason == nil ? result.paths : nil
               }), let built = try? candidates(aside.paths, aside.attachment, moved: aside.adjustments), !built.isEmpty {
            corrected = built
        }
        let paths = try corrected ?? candidates(search.paths, attachment, moved: [])
        if paths.contains(where: \.feasibleUnderProfile) { return (paths, nil, nil) }
        return (paths, "선택한 교통망의 후보가 기록된 시각 안에 이동 가능한 조건을 충족하지 않습니다.", .infeasibleTime)
    }

    static func topology(in source: RoadNetwork, mode: TravelMode) -> RoadNetwork {
        let ways = source.ways.filter { eligible($0.tags, mode: mode) }
        let ids = Set(ways.flatMap(\.nodeIDs))
        let nodes = source.nodes.filter { ids.contains($0.key) }.mapValues {
            // Road barriers/access do not describe train or vessel passage.
            NetworkNode(id: $0.id, coordinate: $0.coordinate, tags: [:])
        }
        return RoadNetwork(nodes: nodes, ways: ways.map { way in
            // The graph engine needs an access/direction profile. This is an
            // internal edge adapter, never a persisted/exported "driving" path.
            var tags = ["highway": "service"]
            if let direction = way.tags["oneway"] { tags["oneway"] = direction }
            return NetworkWay(id: way.id, nodeIDs: way.nodeIDs, tags: tags)
        }, restrictions: [], warnings: [])
    }

    static func distances(path: NetworkPath, network: RoadNetwork) throws -> [Double] {
            var cursor = 0, legDistances: [Double] = []
            for pair in zip(path.waypointNodeIDs, path.waypointNodeIDs.dropFirst()) {
                guard let start = path.nodeIDs[cursor...].firstIndex(of: pair.0),
                      let end = path.nodeIDs[start...].firstIndex(of: pair.1) else {
                    throw LibraryError.temporal(String(localized: "선로·항로의 경유 순서를 확인할 수 없습니다."))
                }
                let coordinates = path.nodeIDs[start...end].compactMap { network.nodes[$0]?.coordinate }
                guard coordinates.count == end - start + 1 else { throw LibraryError.temporal(String(localized: "선로·항로 좌표가 누락되었습니다.")) }
                legDistances.append(zip(coordinates, coordinates.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) })
                cursor = end
            }
            return legDistances
    }

    private static func eligible(_ tags: [String: String], mode: TravelMode) -> Bool {
        guard tags["area"] != "yes", tags["construction"] == nil, tags["proposed"] == nil,
              !NetworkAccess.hasConditionalRule(tags, on: NetworkAccess.conditionalLineKeys) else { return false }
        if mode == .ferry { return tags["route"] == "ferry" && tags["access"] != "no" && tags["access"] != "private" }
        guard let railway = tags["railway"], ["rail", "subway", "light_rail", "tram", "monorail", "narrow_gauge"].contains(railway),
              !["yard", "siding", "spur"].contains(tags["service"] ?? ""),
              !["industrial", "military", "test"].contains(tags["usage"] ?? "") else { return false }
        return true
    }
}
