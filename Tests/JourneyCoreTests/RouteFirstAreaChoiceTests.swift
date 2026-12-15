import Foundation
import Testing
@testable import JourneyCore

/// A long way whose ends lie in two areas far apart is navigated over the areas between them too.
/// Where a wide area and a narrow band of streets along the line hold as much of the gap, the wide one
/// is offered: the road between the two end areas seldom keeps to the straight line.
struct RouteFirstAreaChoiceTests {
    private static let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func point(_ number: Int, at seconds: Double, longitude: Double) throws -> TrackObservation {
        let id = UUID(uuidString: String(format: "00000000-0000-4000-9000-%012d", number))!
        return TrackObservation(sourceID: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, segmentID: "photo:fixture:camera",
            timestamp: Self.epoch.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: 10, longitude: longitude),
            accuracyMeters: 10, origin: .photoGPS, sourcePath: "photos/\(id.uuidString)/embeddedGPS", id: id)
    }

    private func area(_ west: Double, _ east: Double, halfHeight: Double, nodes: Int) throws -> NetworkDataset {
        var set = NetworkDataset(id: UUID(), title: "fixture", contentDigest: "", importedAt: Self.epoch, origin: .synthetic,
                                 attribution: "", licenseURL: nil, nodeCount: nodes, wayCount: 1, warnings: [])
        set.includesTransportWays = false
        set.coverageExtentV1 = try NetworkCoverageExtent(coordinates: [
            GeoCoordinate(latitude: 10 - halfHeight, longitude: west), GeoCoordinate(latitude: 10 + halfHeight, longitude: east)])
        return set
    }

    @Test func theGapBetweenTwoEndAreasIsHeldByTheWiderArea() throws {
        let start = try point(0, at: 0, longitude: 20), end = try point(1, at: 7_200, longitude: 20.9)
        let journey = try #require(RouteFirstJourneys.plan(observations: [start, end], visits: []).journeys.first)
        let west = try area(19.98, 20.41, halfHeight: 0.2, nodes: 50_000)
        let eastern = try area(20.5, 20.92, halfHeight: 0.2, nodes: 50_000)
        // Both hold the gap between 20.41 and 20.5; the band of streets is far denser for its size.
        let band = try area(20.4, 20.51, halfHeight: 0.014, nodes: 40_000)
        let wide = try area(20.35, 20.56, halfHeight: 0.2, nodes: 20_000)
        let networks = RouteFirstNetworks(datasets: [west, eastern, band, wide])
        let fewest = try #require(networks.offered(for: journey, mode: .driving).first).map(\.id)
        #expect(Set(fewest) == [west.id, eastern.id, wide.id])
    }
}
