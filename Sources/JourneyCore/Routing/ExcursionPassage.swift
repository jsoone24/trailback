import Foundation

/// One retained excursion way. Never turns an attraction outline into a path, joins operators,
/// or converts a cruise to a scheduled ferry service.
public struct ExcursionPassage: Identifiable, Sendable {
    public let source: NetworkDataset
    public let wayID: Int64, name: String, geometry: [GeoCoordinate], attachmentMeters: [Double], lengthMeters: Double
    public let timeConflict: Bool
    public var id: String { "\(source.id):\(wayID)" }

    static func isLine(_ way: NetworkWay) -> Bool {
        let t = way.tags
        guard t["attraction"] == "boat_ride", t["area"] != "yes", t["building"] == nil, t["natural"] == nil,
              way.nodeIDs.first != way.nodeIDs.last || t["area"] == "no",
              t["construction"] == nil, t["proposed"] == nil, !NetworkAccess.hasConditionalRule(t, on: NetworkAccess.conditionalLineKeys),
              [nil, "yes", "permissive", "designated", "customers"].contains(t["access"]),
              [nil, "no", "yes", "1", "-1", "true", "false", "0"].contains(t["oneway"]) else { return false }
        return true
    }

    static func compare(_ way: NetworkWay, graph: RoadNetwork, source: NetworkDataset,
                        points: [TrackObservation]) throws -> Self? {
        guard isLine(way), (2...4096).contains(way.nodeIDs.count), (2...64).contains(points.count) else { return nil }
        let first = points[0]
        guard points.dropFirst().contains(where: {
            let radii = max(0, first.accuracyMeters ?? 0) + max(0, $0.accuracyMeters ?? 0)
            return GeoMath.distance(first.coordinate, $0.coordinate) > max(20, radii)
        }) else { return nil }
        var vertices = way.nodeIDs.compactMap { graph.nodes[$0]?.coordinate }
        guard vertices.count == way.nodeIDs.count else { return nil }
        if way.tags["oneway"] == "-1" { vertices.reverse() }
        let loop = way.nodeIDs.first == way.nodeIDs.last
        let directed = ["yes","true","1","-1"].contains(way.tags["oneway"] ?? "")
        var offsets = [0.0]
        for (a,b) in zip(vertices, vertices.dropFirst()) { offsets.append(offsets.last! + GeoMath.distance(a,b)) }
        let total = offsets.last!
        guard total >= 2 else { return nil }
        struct Hit { let along: Double, gap: Double, coord: GeoCoordinate }
        var hits: [Hit] = []
        for p in points {
            try Task.checkCancellation()
            var near: [Hit] = []
            for j in 0..<(vertices.count-1) where offsets[j+1] > offsets[j] {
                guard let foot = GeoMath.project(p.coordinate, onto: vertices[j], to: vertices[j+1]),
                      foot.isUnique, foot.distanceMeters <= 50 else { continue }
                near.append(Hit(along: offsets[j]+foot.fraction*(offsets[j+1]-offsets[j]), gap: foot.distanceMeters, coord: foot.coordinate))
            }
            guard let best = near.min(by: { $0.gap < $1.gap }) else { return nil }
            // At a crossing, two equally near positions can mean different parts of the outing.
            guard !near.contains(where: { h in
                let delta = abs(h.along-best.along)
                return h.gap <= best.gap+2 && (loop ? min(delta,total-delta) : delta) > 25
            }) else { return nil }
            hits.append(best)
        }
        var geometry = [hits[0].coord], length = 0.0, conflict = false
        for i in 1..<hits.count {
            let a = hits[i-1], b = hits[i], elapsed = points[i].timestamp.timeIntervalSince(points[i-1].timestamp)
            guard elapsed > 0 else { return nil }
            var delta = b.along-a.along
            if loop {
                if directed && delta < 0 {
                    // A few metres of backward GPS drift do not establish a full lap.
                    if abs(delta) <= max(20, a.gap + b.gap) { return nil }
                    delta += total
                }
                if !directed {
                    // When both arcs fit the clock there is no evidence to choose a direction.
                    if max(abs(delta),total-abs(delta)) <= elapsed*25 { return nil }
                    if abs(delta) > total/2 { delta += delta > 0 ? -total : total }
                }
            }
            guard !directed || delta >= 0 else { return nil }
            if abs(delta) > elapsed*25 { conflict = true }
            let start = a.along, end = start+delta
            let laps = end > total ? [0,1] : (end < 0 ? [0,-1] : [0])
            for lap in laps {
                let indices = delta >= 0 ? Array(vertices.indices) : Array(vertices.indices.reversed())
                for k in indices {
                    let s = offsets[k]+Double(lap)*total
                    if s > min(start,end), s < max(start,end), geometry.last != vertices[k] { geometry.append(vertices[k]) }
                }
            }
            if geometry.last != b.coord { geometry.append(b.coord) }
            length += abs(delta)
        }
        guard geometry.count > 1, length >= 2 else { return nil }
        return Self(source: source, wayID: way.id, name: way.tags["name"] ?? String(localized: "이름 없는 유람 항로"),
            geometry: geometry, attachmentMeters: hits.map(\.gap), lengthMeters: length, timeConflict: conflict)
    }
}
