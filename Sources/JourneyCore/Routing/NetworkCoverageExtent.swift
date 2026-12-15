import Foundation

/// A rejection filter for source coverage, never proof of a connected/legal path.
/// Longitude metadata describes nodes; rejection uses conservative spherical edge
/// bounds so curved or wide-region edges are never excluded by a node envelope.
public struct NetworkCoverageExtent: Codable, Equatable, Sendable {
    public let south: Double
    public let north: Double
    public let west: Double
    public let longitudeSpan: Double
    private var bounds: NetworkSphericalBounds

    private enum CodingKeys: String, CodingKey { case south, north, west, longitudeSpan, bounds }

    // A malformed optional derivative must not prevent reading the retained source.
    public init(from decoder: Decoder) {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        south = (try? values?.decode(Double.self, forKey: .south)) ?? .nan
        north = (try? values?.decode(Double.self, forKey: .north)) ?? .nan
        west = (try? values?.decode(Double.self, forKey: .west)) ?? .nan
        longitudeSpan = (try? values?.decode(Double.self, forKey: .longitudeSpan)) ?? .nan
        bounds = (try? values?.decode(NetworkSphericalBounds.self, forKey: .bounds)) ?? .init(low: [], high: [])
    }

    public init(network: RoadNetwork) throws {
        try self.init(coordinates: network.nodes.values.map(\.coordinate), ways: network.ways, nodes: network.nodes)
    }

    /// The extent of `coordinates` (a network's nodes, in any order) and of the segments of `ways`, whose
    /// nodes are looked up in `nodes`.
    init(coordinates: [GeoCoordinate], ways: [NetworkWay], nodes: [Int64: NetworkNode]) throws {
        try self.init(coordinates: coordinates)
        guard ways.reduce(0, { $0 + max(0, $1.nodeIDs.count - 1) }) <= 1_000_000 else {
            try Task.checkCancellation()
            throw LibraryError.temporal(String(localized: "도로 자료의 연결 범위가 너무 큽니다. 작은 자료로 나누어주세요."))
        }
        // The segments' bounds are worked out in runs of ways side by side and joined in order: a
        // smallest or largest edge is the same whichever runs it was gathered in.
        let run = max(64, ways.count / (RoutingTuning.workers * 4) + 1)
        let parts = try ParallelWork.orderedMap(Array(stride(from: 0, to: ways.count, by: run))) { start -> NetworkSphericalBounds? in
            var part: NetworkSphericalBounds?
            var count = 0
            for way in ways[start..<min(start + run, ways.count)] {
                try Task.checkCancellation()
                for (first, last) in zip(way.nodeIDs, way.nodeIDs.dropFirst()) {
                    count += 1
                    if count.isMultiple(of: 1024) { try Task.checkCancellation() }
                    guard let a = nodes[first], let b = nodes[last] else { continue }
                    let segment = NetworkSphericalBounds.segment(from: a.coordinate, to: b.coordinate)
                    part = part.map { $0.union(segment) } ?? segment
                }
            }
            return part
        }
        for case let part? in parts { bounds = bounds.union(part) }
    }
    init(coordinates: [GeoCoordinate]) throws {
        guard !coordinates.isEmpty, coordinates.count <= 1_000_000 else {
            throw LibraryError.temporal(String(localized: "도로 자료의 위치 범위를 확인할 수 없습니다."))
        }
        // The points are checked and measured in runs side by side; the runs are joined in order, so the
        // first point that fails is the one reported and the edges are those of one pass in order.
        let run = max(256, coordinates.count / (RoutingTuning.workers * 4) + 1)
        let parts = try ParallelWork.orderedMap(Array(stride(from: 0, to: coordinates.count, by: run))) {
            start -> (south: Double, north: Double, longitudes: [Double], bounds: NetworkSphericalBounds) in
            let points = coordinates[start..<min(start + run, coordinates.count)]
            var south = 90.0, north = -90.0, longitudes: [Double] = []
            longitudes.reserveCapacity(points.count)
            for point in points {
                try Task.checkCancellation()
                _ = try GeoCoordinate(latitude: point.latitude, longitude: point.longitude)
                south = min(south, point.latitude); north = max(north, point.latitude)
                longitudes.append(Self.wrap(point.longitude))
            }
            var bounds = NetworkSphericalBounds.point(points[points.startIndex])
            for coordinate in points.dropFirst() { bounds = bounds.union(.point(coordinate)) }
            return (south, north, longitudes, bounds)
        }
        var south = 90.0, north = -90.0, longitudes: [Double] = []
        longitudes.reserveCapacity(coordinates.count)
        for part in parts {
            south = min(south, part.south); north = max(north, part.north)
            longitudes += part.longitudes
        }
        longitudes.sort()
        var largestGap = -1.0, west = longitudes[0]
        for index in longitudes.indices {
            let next = index + 1 < longitudes.count ? longitudes[index + 1] : longitudes[0] + 360
            let gap = next - longitudes[index]
            if gap > largestGap { largestGap = gap; west = Self.wrap(next) }
        }
        self.south = south; self.north = north; self.west = west
        longitudeSpan = max(0, 360 - largestGap)
        var bounds = parts[0].bounds
        for part in parts.dropFirst() { bounds = bounds.union(part.bounds) }
        self.bounds = bounds
    }

    var isUsable: Bool {
        south.isFinite && north.isFinite && (-90...90).contains(south) && (south...90).contains(north) &&
        west.isFinite && (0..<360).contains(west) && (0...360).contains(longitudeSpan) && bounds.isUsable
    }

    public func contains(_ coordinate: GeoCoordinate, marginMeters: Double = 100) -> Bool {
        guard bounds.low.count == 3, bounds.high.count == 3, south.isFinite, north.isFinite,
              west.isFinite, longitudeSpan.isFinite, coordinate.latitude.isFinite, coordinate.longitude.isFinite,
              (-90...90).contains(coordinate.latitude), (-180...180).contains(coordinate.longitude),
              marginMeters.isFinite, (0...10_000).contains(marginMeters) else { return false }
        return bounds.intersects(SphericalVector(coordinate), radius: marginMeters)
    }
    private static func wrap(_ value: Double) -> Double { (value.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
}
