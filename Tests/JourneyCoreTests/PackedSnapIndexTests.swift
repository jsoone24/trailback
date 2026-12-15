import Foundation
import Testing
@testable import JourneyCore

struct PackedSnapIndexTests {
    @Test func worldwidePackedLeavesMatchExhaustiveProjectionRegardlessOfWayOrder() throws {
        var nodes = [Int64: NetworkNode](), ways = [NetworkWay](), points = [GeoCoordinate]()
        for (band, latitude) in [-82.0, -30, 0, 70, 89].enumerated() {
            for i in 0..<32 {
                let lat = latitude + 0.0007 * Double(i), lon = i.isMultiple(of: 2) ? 179.993 : -45.0
                let end = lon > 179 ? -179.993 : lon + 0.014
                let a = try GeoCoordinate(latitude: lat, longitude: lon)
                let b = try GeoCoordinate(latitude: lat, longitude: end)
                let key = Int64(band * 1000 + i * 2 + 1)
                nodes[key] = .init(id: key, coordinate: a, tags: [:])
                nodes[key + 1] = .init(id: key + 1, coordinate: b, tags: [:])
                ways.append(.init(id: key, nodeIDs: [key, key + 1], tags: ["highway": "residential"]))
                if i.isMultiple(of: 3) {
                    points.append(try .init(latitude: lat + 0.00012, longitude: lon > 179 ? 179.9998 : lon + 0.006))
                }
            }
        }
        points.append(try .init(latitude: 3, longitude: 42))
        let expected: [Int64?] = points.map { point in
            ways.compactMap { way -> (Double, Int64)? in
                let a = nodes[way.nodeIDs[0]]!, b = nodes[way.nodeIDs[1]]!
                guard let p = GeoMath.project(point, onto: a.coordinate, to: b.coordinate), p.distanceMeters <= 100 else { return nil }
                return (p.distanceMeters, way.id)
            }.min(by: { $0 < $1 })?.1
        }
        for order in [ways, Array(ways.reversed())] {
            let graph = RoadNetwork(nodes: nodes, ways: order, restrictions: [], warnings: [])
            let index = try NetworkSnapper.Index(network: graph, mode: .walking)
            let matches = try index.attach(points, maximumDistance: 100, candidatesPerPoint: 1)
            #expect(matches.snaps.map { $0.first?.wayID } == expected)
        }
    }

    /// The box an index keeps for a segment is the shared bounds type's, number for number, and a query
    /// looks inside it exactly when it would look inside that one.
    @Test func theBoxKeptForASegmentIsTheSharedBounds() throws {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        for _ in 0..<2000 {
            let latitude = next() * 178 - 89, longitude = next() * 359.9 - 179.95
            func near(_ spread: Double) throws -> GeoCoordinate {
                try GeoCoordinate(latitude: min(90, max(-90, latitude + (next() - 0.5) * spread)),
                                  longitude: min(180, max(-180, longitude + (next() - 0.5) * spread)))
            }
            let a = try near(0.02), b = try near(0.02), c = try near(0.05), d = try near(0.05), center = try near(0.06)
            let radius = next() * 800
            let one = NetworkSnapper.keptBox(from: a, to: b, center: center, radius: radius)
            let shared = NetworkSphericalBounds.segment(from: a, to: b)
            #expect(one.box == shared)
            #expect(one.reached == shared.intersects(SphericalVector(center), radius: radius))
            let two = NetworkSnapper.keptBox(from: a, to: b, with: (c, d), center: center, radius: radius)
            let both = NetworkSphericalBounds.union([shared, NetworkSphericalBounds.segment(from: c, to: d)])
            #expect(two.box == both && two.box == shared.union(NetworkSphericalBounds.segment(from: c, to: d)))
            #expect(two.reached == both.intersects(SphericalVector(center), radius: radius))
        }
    }
}
