import Foundation

/// Distance from a recorded or reviewed observation to the inferred road.
public struct RoadPortionAttachment: Identifiable, Sendable {
    public let point: TrackObservation
    public let meters: Double
    /// Index on this exact candidate, including repeated visits to the same road node.
    public let vertex: Int?
    public var id: UUID { point.id }
    init(point: TrackObservation, road: GeoCoordinate, vertex: Int? = nil) {
        self.vertex = vertex
        self.point = point
        meters = GeoMath.distance(point.coordinate, road)
    }
}

/// A continuous portion of one inferred network path. A failed leg never
/// contributes a vertex pair, distance, or a connection to another portion.
public struct RoadTimeSupportedPortion: Sendable {
    public let firstPointID: UUID
    let pointRange, nodeRange: ClosedRange<Int>
    public let start, end: Date
    public let geometry: [GeoCoordinate]
    public let meters: Double
    public internal(set) var pace: RoadPaceEvidence? = nil

    static func contiguousMatches(count: Int, excluding unmatched: [Int]) -> [ClosedRange<Int>] {
        guard count >= 3, !unmatched.isEmpty, unmatched.allSatisfy({ (0..<count).contains($0) }) else { return [] }
        let missing = Set(unmatched)
        var ranges: [ClosedRange<Int>] = [], start = 0
        for i in 0...count where i == count || missing.contains(i) {
            if i - start >= 2 { ranges.append(start...(i - 1)) }
            start = i + 1
        }
        return ranges
    }

    static func permittedPortions(of proposal: RoadRouteProposal, restrictedWays: Set<Int64>) -> [Self] {
        guard proposal.unknownReason == nil, let option = proposal.options.first(where: {
            $0.path.feasibleUnderProfile == false && restrictedWays.isDisjoint(with: $0.path.wayIDs)
        }) else { return [] }
        return portions(of: option.path, points: proposal.points)
    }

    static func portions(of path: NetworkPath, points: [TrackObservation], on day: TripRecallDay? = nil) -> [Self] {
        guard path.feasibleUnderProfile == (day != nil), points.count >= 3,
              path.waypointNodeIDs.count == points.count, path.minimumLegDurations.count == points.count - 1,
              path.nodeIDs.count == path.geometry.count, path.wayIDs.count + 1 == path.geometry.count,
              path.nodeIDs.first == path.waypointNodeIDs.first, path.nodeIDs.last == path.waypointNodeIDs.last else { return [] }
        let indices: [Int]
        if let recorded = path.matchedWaypointVertices {
            guard recorded.count == points.count, recorded.first == 0, recorded.last == path.nodeIDs.count - 1,
                  zip(recorded, path.waypointNodeIDs).allSatisfy({ path.nodeIDs.indices.contains($0) && path.nodeIDs[$0] == $1 })
            else { return [] }
            indices = recorded
        } else {
            let anchors = Set(path.waypointNodeIDs)
            var offsets: [Int64:Int] = [:]
            for (i, node) in path.nodeIDs.enumerated() where anchors.contains(node) {
                guard offsets.updateValue(i, forKey: node) == nil else { return [] }
            }
            indices = path.waypointNodeIDs.compactMap { offsets[$0] }
        }
        guard indices.count == points.count, indices.dropLast().indices.allSatisfy({ i in
            indices[i] < indices[i + 1] || (indices[i] == indices[i + 1] && path.minimumLegDurations[i] == 0)
        }) else { return [] }
        let durations = zip(points, points.dropFirst()).map { $1.timestamp.timeIntervalSince($0.timestamp) }
        guard durations.allSatisfy({ $0 >= 0 && $0.isFinite }), path.minimumLegDurations.allSatisfy({ $0 >= 0 && $0.isFinite }) else { return [] }
        let fits = durations.indices.map { i in
            // Two photos can match the same road node. There is no edge between them;
            // keep the adjacent moving portions separately, without adding dwell time to either.
            indices[i] < indices[i + 1] && path.minimumLegDurations[i] <= durations[i] &&
                (day.map { $0.contains(points[i].timestamp) && points[i + 1].timestamp <= $0.interval.end } ?? true)
        }
        guard day != nil || fits.contains(false) else { return [] }
        var result: [Self] = [], i = 0
        while i < fits.count {
            guard fits[i] else { i += 1; continue }
            let first = i
            while i < fits.count, fits[i] { i += 1 }
            let geometry = Array(path.geometry[indices[first]...indices[i]])
            let meters = zip(geometry, geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
            if meters > 0 { result.append(.init(firstPointID: points[first].id, pointRange: first...i, nodeRange: indices[first]...indices[i], start: points[first].timestamp,
                end: points[i].timestamp, geometry: geometry, meters: meters,
                pace: RoadPaceEvidence(mode: path.mode, meters: meters, points: points[first...i], minima: path.minimumLegDurations[first..<i], geometry: geometry))) }
        }
        return result
    }
}
