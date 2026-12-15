import Foundation
import Testing
@testable import JourneyCore

/// The index of stored areas must give the same choices as asking each area one by one (the way
/// `railAreas` once did), for areas named by their box, ferries, and files holding an extent.
struct RailAreaIndexTests {
    private func dataset(_ title: String, extent: NetworkCoverageExtent? = nil) -> NetworkDataset {
        var set = NetworkDataset(id: UUID(), title: title, contentDigest: "", importedAt: Date(timeIntervalSince1970: 0), origin: .synthetic,
                                 attribution: "", licenseURL: nil, nodeCount: 1, wayCount: 1, warnings: [])
        set.includesTransportWays = true
        set.coverageExtentV1 = extent
        return set
    }

    /// The reading `railAreas` had before the index: title read again for every question.
    private func reference(_ datasets: [NetworkDataset], from: GeoCoordinate, to: GeoCoordinate, margin: Double) -> [[UUID]] {
        let ordered = datasets.sorted { a, b in
            let x = a.title.hasPrefix(LibrarySession.autoStreetsTitle), y = b.title.hasPrefix(LibrarySession.autoStreetsTitle)
            return x == y ? a.id.uuidString < b.id.uuidString : !x
        }
        let single = ordered.filter { set in [from, to].allSatisfy { LibrarySession.railHolds(set, $0, marginMeters: margin) } }.prefix(2).map { [$0.id] }
        let steps = max(1, min(400, Int(GeoMath.distance(from, to) / 1_000)))
        let samples = (0...steps).compactMap { GeoMath.interpolate(from, to, fraction: Double($0) / Double(steps)) }
        let along = Array(ordered.filter { set in samples.contains { LibrarySession.railHolds(set, $0, marginMeters: margin) } }.prefix(16))
        let joined = along.count > 1 && [from, to].allSatisfy({ end in along.contains { LibrarySession.railHolds($0, end, marginMeters: margin) } })
            ? [along.map(\.id)] : []
        return Array(single) + joined
    }

    @Test func theIndexChoosesTheSameAreasAsAskingEachOne() throws {
        var state: UInt64 = 0x2545F4914F6CDD1D
        func random() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state % 1_000_000) / 1_000_000
        }
        var datasets: [NetworkDataset] = []
        for index in 0..<90 {
            let south = 34 + random() * 6, west = -60 + random() * 10
            let box = String(format: "%.5f,%.5f,%.5f,%.5f", south, west, south + 1 + random() * 4, west + 1 + random() * 4)
            let kind = ["OSM 자동 · 거리", "OSM 자동 · 주요 도로", "OSM 자동 · 페리"][index % 3]
            datasets.append(dataset("\(kind) · \(box).osm"))
        }
        datasets.append(dataset("owner file", extent: nil))
        datasets.append(dataset("OSM 자동 · 거리 · not-a-box.osm"))
        var asked = 0
        for _ in 0..<60 {
            let from = try GeoCoordinate(latitude: 34 + random() * 8, longitude: -60 + random() * 12)
            let to = try GeoCoordinate(latitude: from.latitude + (random() - 0.5) * 1.5, longitude: from.longitude + (random() - 0.5) * 1.5)
            for margin in [600.0, 1_000] {
                let expected = reference(datasets, from: from, to: to, margin: margin)
                let actual = LibrarySession.railAreas(datasets, from: from, to: to, marginMeters: margin).map { $0.map(\.id) }
                #expect(actual == expected)
                if !expected.isEmpty { asked += 1 }
            }
        }
        #expect(asked > 40, "the check must reach areas that hold both ends: \(asked)")
    }
}
