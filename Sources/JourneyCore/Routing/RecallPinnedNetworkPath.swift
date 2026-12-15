import Foundation

/// Untimed pins remain human constraints. Time bounds are checked between the
/// surviving measured anchors and over the original whole movement interval.
public struct RecallPinnedNetworkPath: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let geometry: [GeoCoordinate]
    public let wayIDs: [Int64]
    public let snaps: [NetworkSnap]
    public let distanceMeters: Double
    public let minimumLegDurations: [TimeInterval]
    public let feasible: Bool
    public let assumptions: [String]
    public var drivingTimingVersion: String? = nil
    public func matches(_ other: Self) -> Bool {
        geometry == other.geometry && wayIDs == other.wayIDs && snaps == other.snaps &&
        distanceMeters == other.distanceMeters && minimumLegDurations == other.minimumLegDurations &&
        feasible == other.feasible && assumptions == other.assumptions && drivingTimingVersion == other.drivingTimingVersion
    }
}

public enum RecallPinnedRouter {
    public static func candidates(in source: RoadNetwork, spec: RecallPinnedRouteSpec,
        input: RecallRouteStageInput) throws -> [RecallPinnedNetworkPath] {
        let points = try spec.waypoints(input: input)
        let transport = [.rail, .ferry].contains(spec.mode)
        let graph = transport ? TransportNetworkRouter.topology(in: source, mode: spec.mode) : source
        let mode: RoadMode = spec.mode == .walking ? .walking : spec.mode == .cycling ? .cycling : .driving
        let attachment = try NetworkSnapper.attach(points.map(\.coordinate), to: graph, mode: mode,
            maximumDistance: spec.maximumSnapDistance, candidatesPerPoint: 3, selection: .componentCoverage,
            excluding: spec.exclusions)
        let choices = attachment.snaps.map { group in
            Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min)
        }
        let result = try RoadRouter.captureSearch {
            try RoadRouter.matchedCandidates(in: attachment.network, waypointChoices: choices, mode: mode,
                limit: 3, excluding: spec.exclusions)
        }
        if let reason = result.unknownReason { throw LibraryError.temporal(reason) }
        return try result.paths.map { path in
            let durations: [Double]
            if transport {
                durations = try TransportNetworkRouter.distances(path: path, network: attachment.network)
                    .map { $0 / TransportNetworkRouter.maximumMetersPerSecond(spec.mode) }
            } else { durations = path.minimumLegDurations }
            let snaps = zip(attachment.snaps, path.waypointNodeIDs).compactMap { group, id in group.first { $0.nodeID == id } }
            guard durations.count == points.count - 1, snaps.count == points.count,
                  !zip(path.geometry, path.geometry.dropFirst()).contains(where: { pair in
                      spec.exclusions.contains { $0.intersectsSegment(from: pair.0, to: pair.1) }
                  }) else { throw LibraryError.temporal(String(localized: "핀·제외 구역과 계산된 네트워크 경로의 연결이 맞지 않습니다.")) }
            let feasible = fitsTimeBounds(waypoints: points, legDurations: durations,
                interval: DateInterval(start: input.points[0].timestamp, end: input.points[input.points.count - 1].timestamp))
            let notes = transport ? [
                "제공된 선로·항로 형상만 따릅니다. 운행 서비스·탑승·당시 운행 여부는 별도 확인이 필요합니다.",
                "철도100m/s·페리25m/s 이하의 상한으로만 시간 내 가능성을 확인합니다. 접근·대기 시간은 미확인입니다."
            ] : path.assumptions
            return .init(id: UUID(), geometry: path.geometry, wayIDs: path.wayIDs, snaps: snaps,
                distanceMeters: path.distanceMeters, minimumLegDurations: durations, feasible: feasible,
                assumptions: notes + ["핀은 사용자가 정한 경유 제약이며 관측 GPS가 아닙니다. 핀에 촬영 시각을 만들어 넣지 않습니다.",
                    "네트워크 연결 지점까지의 접근 경로는 미확인입니다. 촬영 지점과 연결 지점 사이에 임의의 선을 만들지 않습니다.",
                    "명시적으로 제외한 원래 위치 기록은 보관함에 그대로 남습니다."],
                drivingTimingVersion: spec.mode == .road ? DrivingTimingProfile.version : nil)
        }
    }

    public static func fitsTimeBounds(waypoints: [RecallRouteWaypoint], legDurations: [TimeInterval], interval: DateInterval) -> Bool {
        guard legDurations.count == waypoints.count - 1, interval.duration.isFinite, interval.duration > 0,
              legDurations.allSatisfy({ $0.isFinite && $0 >= 0 }),
              legDurations.reduce(0, +) <= interval.duration else { return false }
        var previousIndex = 0, previousTime = interval.start
        for index in waypoints.indices {
            guard let time = waypoints[index].time else { continue }
            guard time >= previousTime, time <= interval.end,
                  legDurations[previousIndex..<index].reduce(0, +) <= time.timeIntervalSince(previousTime) else { return false }
            previousIndex = index; previousTime = time
        }
        return legDurations[previousIndex...].reduce(0, +) <= interval.end.timeIntervalSince(previousTime)
    }
}
