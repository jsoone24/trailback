import Foundation

/// Describes a public map feature, not a timetable or evidence of boarding.
public struct FerryPassageReference: Sendable {
    public let name: String?
    public let mappedSeconds: TimeInterval?
    let first: GeoCoordinate
    let last: GeoCoordinate

    static func duration(_ raw: String?) -> TimeInterval? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= 10 else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let v = parts.compactMap { Int($0) }
        guard v.count == parts.count, v.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let seconds = v.count == 1 ? v[0] * 60 : v[0] * 3600 + v[1] * 60 + (v.count == 3 ? v[2] : 0)
        return seconds > 0 && seconds <= 7 * 86400 ? Double(seconds) : nil
    }

    /// Only compare an opposite-end crossing of one explicitly timed way. Do
    /// not assign the entire duration to a partial path or add unrelated ways.
    func wholeWaySeconds(from a: GeoCoordinate, to b: GeoCoordinate) -> TimeInterval? {
        return spansEnds(from: a, to: b) == true ? mappedSeconds : nil
    }

    func spansEnds(from a: GeoCoordinate, to b: GeoCoordinate) -> Bool? {
        guard GeoMath.distance(first, last) > 200 else { return nil }
        return (GeoMath.distance(a, first) <= 100 && GeoMath.distance(b, last) <= 100) ||
              (GeoMath.distance(a, last) <= 100 && GeoMath.distance(b, first) <= 100)
    }

    static func references(in graph: RoadNetwork) -> [Int64: Self] {
        var result = [Int64: Self]()
        for way in graph.ways where way.tags["route"] == "ferry" {
            guard let a = way.nodeIDs.first.flatMap({ graph.nodes[$0]?.coordinate }),
                  let b = way.nodeIDs.last.flatMap({ graph.nodes[$0]?.coordinate }) else { continue }
            result[way.id] = Self(name: way.tags["name:ko"] ?? way.tags["name"], mappedSeconds: duration(way.tags["duration"]), first: a, last: b)
        }
        return result
    }
}
