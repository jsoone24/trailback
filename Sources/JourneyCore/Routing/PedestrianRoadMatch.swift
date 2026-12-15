import Foundation

/// A locally computed preference, not an access rule or an observed journey.
public enum PedestrianRoadMatch: String, Codable, Sendable {
    case mappedWalkway, unresolvedRing
}

/// Closest considered replacement at a waypoint, not a measurement of the traveler's position.
public struct WalkwayAnchorConflict: Equatable, Codable, Sendable {
    public let index: Int
    public let baselineMeters: Double
    public let alternativeMeters: Double
}

/// Read-only comparison geometry. Never returned as a selectable or reviewable route option.
public struct WalkwayComparison: Equatable, Codable, Sendable {
    public enum Reason: Equatable, Codable, Sendable {
        case pedestrianEdgeTooFar(meters: Double)
        case noMappedPedestrianEdge
        case insufficientTime(leg: Int, minimum: Double, recorded: Double)
    }
    public let reason: Reason
    public let distanceMeters: Double
    public let geometry: [GeoCoordinate]
    public let ringCenter: GeoCoordinate?
}

enum PedestrianRoadProfile {
    static let version = "pedestrian-ring-comparison-v2"
    static let extraSnapMeters = 10.0

    static func taggedSidewalk(_ tags: [String: String]) -> Bool {
        ["sidewalk", "sidewalk:both", "sidewalk:left", "sidewalk:right"].contains {
            ["yes", "both", "left", "right"].contains(tags[$0] ?? "")
        }
    }
    static func uncertainRing(_ t: [String: String]) -> Bool {
        ["roundabout","circular"].contains(t["junction"] ?? "") &&
        ["primary","primary_link","secondary","secondary_link","trunk","trunk_link"].contains(t["highway"] ?? "") &&
        !taggedSidewalk(t) && !["yes","designated","permissive","official"].contains(t["foot"] ?? "")
    }
    /// Keep each uninterrupted run separate; never bridge a missing pedestrian crossing.
    static func mapParts(geometry: [GeoCoordinate], wayIDs: [Int64], rings: Set<Int64>) -> [[GeoCoordinate]]? {
        guard !rings.isDisjoint(with: wayIDs) else { return nil }
        guard geometry.count == wayIDs.count + 1 else { return [] }
        var parts = [[GeoCoordinate]](), run = [GeoCoordinate]()
        for (i, id) in wayIDs.enumerated() {
            if rings.contains(id) {
                if !run.isEmpty { parts.append(run); run = [] }
            } else {
                if run.isEmpty { run.append(geometry[i]) }
                run.append(geometry[i + 1])
            }
        }
        if !run.isEmpty { parts.append(run) }
        return parts
    }
    static func pedestrianWay(_ t: [String: String]) -> Bool {
        ["footway","pedestrian","steps"].contains(t["highway"] ?? "") || taggedSidewalk(t) ||
        (t["highway"] == "path" && ["designated","yes","official"].contains(t["foot"] ?? ""))
    }

    /// Keep one point on each continuous ambiguous arc. Pedestrian evidence elsewhere
    /// on a long walk cannot justify replacing this particular road.
    static func ringCenters(_ path: NetworkPath, rings: Set<Int64>) -> [GeoCoordinate] {
        guard path.geometry.count == path.wayIDs.count + 1 else { return [] }
        var centers = [GeoCoordinate](), start: Int?
        for i in 0...path.wayIDs.count {
            if i < path.wayIDs.count, rings.contains(path.wayIDs[i]) {
                if start == nil { start = i }
            } else if let first = start {
                let middle = (first + i) / 2
                if (i-first).isMultiple(of: 2) { centers.append(path.geometry[middle]) }
                else if let p = GeoMath.interpolate(path.geometry[middle], path.geometry[middle+1], fraction: 0.5) { centers.append(p) }
                else { return [] }
                start = nil
            }
        }
        return centers
    }

    static func compare(options: [RoadRouteOption], points: [TrackObservation], radius: Double,
                        index: NetworkSnapper.Index) throws -> [RoadRouteOption] {
        guard let i = options.firstIndex(where: { $0.path.feasibleUnderProfile == true }),
              !index.uncertainWalkingRings.isDisjoint(with: options[i].path.wayIDs) else { return options }
        var fallback = options
        fallback[i].pedestrianMatch = .unresolvedRing
        let original = options[i], centers = ringCenters(original.path, rings: index.uncertainWalkingRings)
        guard original.snaps.count == points.count, !centers.isEmpty, centers.count <= 16 else { return fallback }
        let graph = index.walkwayComparisonNetwork
        let pedestrian = Set(graph.ways.lazy.filter { pedestrianWay($0.tags) }.map(\.id))
        guard !pedestrian.isEmpty else { return fallback }
        let attached = try NetworkSnapper.attach(points.map(\.coordinate), to: graph, mode: .walking,
            maximumDistance: radius, selection: .componentCoverage)
        let groups = zip(attached.snaps, original.snaps).map { group, old in
            group.filter { $0.distanceMeters <= old.distanceMeters + extraSnapMeters }
        }
        guard groups.allSatisfy({ !$0.isEmpty }) else {
            fallback[i].walkwayAnchorConflict = groups.indices.compactMap { n -> WalkwayAnchorConflict? in
                guard groups[n].isEmpty, let nearest = attached.snaps[n].map(\.distanceMeters).min() else { return nil }
                return .init(index: n, baselineMeters: original.snaps[n].distanceMeters, alternativeMeters: nearest)
            }.max { $0.alternativeMeters - $0.baselineMeters < $1.alternativeMeters - $1.baselineMeters }
            return fallback
        }
        let choices = groups.map { Dictionary($0.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
        let durations = zip(points, points.dropFirst()).map { $1.timestamp.timeIntervalSince($0.timestamp) }
        let search = try RoadRouter.captureSearch {
            try RoadRouter.matchedCandidates(in: attached.network, waypointChoices: choices, mode: .walking,
                legDurations: durations, preferLessRepeatedRoad: true)
        }
        func retainComparison(_ path: NetworkPath, _ reason: WalkwayComparison.Reason, at center: GeoCoordinate?) {
            guard fallback[i].walkwayComparison == nil else { return }
            // Large paths still get an explanation; avoid duplicating an unbounded polyline in the archive.
            fallback[i].walkwayComparison = .init(reason: reason, distanceMeters: path.distanceMeters,
                geometry: path.geometry.count <= 4096 ? path.geometry : [], ringCenter: center)
        }
        for path in search.paths where path.distanceMeters > 0 && path.geometry.count == path.wayIDs.count + 1 {
            if path.feasibleUnderProfile != true {
                if path.minimumLegDurations.count == durations.count,
                   let leg = durations.indices.first(where: { path.minimumLegDurations[$0] > durations[$0] }) {
                    retainComparison(path, .insufficientTime(leg: leg, minimum: path.minimumLegDurations[leg],
                        recorded: durations[leg]), at: nil)
                }
                continue
            }
            guard path.distanceMeters <= original.path.distanceMeters + max(30, 0.25 * original.path.distanceMeters),
                  path.repeatedDirectedEdgeCount <= original.path.repeatedDirectedEdgeCount else { continue }
            let pedestrianEdges = path.wayIDs.indices.filter { pedestrian.contains(path.wayIDs[$0]) }
            var supported = true
            for center in centers {
                try Task.checkCancellation()
                var nearest: Double?
                for edge in pedestrianEdges {
                    if let projection = GeoMath.project(center, onto: path.geometry[edge], to: path.geometry[edge + 1]), projection.isUnique {
                        nearest = min(nearest ?? .infinity, projection.distanceMeters)
                        if projection.distanceMeters <= 100 { break }
                    }
                }
                if let nearest, nearest <= 100 { continue }
                retainComparison(path, nearest.map { .pedestrianEdgeTooFar(meters: $0) } ?? .noMappedPedestrianEdge, at: center)
                supported = false
                break
            }
            guard supported else { continue }
            let snaps = zip(groups, path.waypointNodeIDs).compactMap { group,id in group.first { $0.nodeID == id } }
            guard snaps.count == points.count else { continue }
            let remaining = fallback.indices.first { $0 != i }.map { [fallback[$0]] } ?? []
            return [.init(path: path, snaps: snaps, pedestrianMatch: .mappedWalkway), fallback[i]] + remaining
        }
        return fallback
    }
}
