import Foundation
import Testing
@testable import JourneyCore

struct RecallRegionalRoadSourcesTests {
    func dataset(_ seconds: Double) -> NetworkDataset {
        .init(id: UUID(), title: "Generated region", contentDigest: String(repeating: "a", count: 64),
            importedAt: Date(timeIntervalSince1970: seconds), origin: .synthetic, attribution: "Generated only",
            licenseURL: nil, nodeCount: 2, wayCount: 1, warnings: [])
    }
    func extent(_ longitude: Double) throws -> NetworkCoverageExtent {
        let xml = "<osm><node id='1' lat='0' lon='\(longitude)'/><node id='2' lat='0' lon='\(longitude+0.01)'/><way id='1'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/></way></osm>"
        return try NetworkCoverageExtent(network: OSMNetworkParser.parse(Data(xml.utf8)))
    }
    func points(_ longitudes: [Double]) throws -> [TrackObservation] {
        let source = UUID()
        return try longitudes.enumerated().map { index, longitude in
            .init(sourceID: source, segmentID: "generated", timestamp: TripTests.start.addingTimeInterval(Double(index)*60),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "generated")
        }
    }
    @Test func aLastOrPreferredDatasetInAnotherRegionDoesNotHideAnEligibleSource() throws {
        let here = dataset(0), elsewhere = dataset(100)
        let extents = try [here.id: extent(0), elsewhere.id: extent(120)]
        let chosen = try RecallRegionalRoadSources.candidates(points: points([0, 0.005]), datasets: [here, elsewhere],
            verifiedExtents: extents, preferredDatasetID: elsewhere.id)
        #expect(chosen == [here.id])
        #expect(try RecallRegionalRoadSources.candidates(points: points([60, 60.005]), datasets: [here, elsewhere],
            verifiedExtents: extents, preferredDatasetID: elsewhere.id).isEmpty)
    }
    @Test func everyWaypointMustBeCoveredAndOtherSourcesRemainAvailableForRetry() throws {
        let old = dataset(0), recent = dataset(100), bounds = try extent(0)
        let extents = [old.id: bounds, recent.id: bounds]
        #expect(try RecallRegionalRoadSources.candidates(points: points([0, 0.005]), datasets: [old, recent],
            verifiedExtents: extents, preferredDatasetID: old.id) == [old.id, recent.id])
        #expect(try RecallRegionalRoadSources.candidates(points: points([0, 80, 0.005]), datasets: [old, recent],
            verifiedExtents: extents, preferredDatasetID: old.id).isEmpty)
        #expect(try RecallRegionalRoadSources.candidates(points: points([0, 0.005]), datasets: [old],
            verifiedExtents: [:], preferredDatasetID: old.id).isEmpty)
    }
}
