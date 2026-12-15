import Foundation
import Testing
@testable import JourneyCore

struct FerryPassageReferenceTests {
    @Test func fullWayDurationIsNotAssignedToPartOfTheLine() throws {
        let a = try GeoCoordinate(latitude: 0, longitude: 0)
        let b = try GeoCoordinate(latitude: 0, longitude: 0.02)
        let mid = try GeoCoordinate(latitude: 0, longitude: 0.01)
        let ref = FerryPassageReference(name: nil, mappedSeconds: 900, first: a, last: b)
        #expect(ref.wholeWaySeconds(from: b, to: a) == 900)
        #expect(ref.wholeWaySeconds(from: a, to: mid) == nil)
        #expect(ref.wholeWaySeconds(from: b, to: b) == nil)
        #expect(FerryPassageReference.duration("00:01:30") == 90)
        #expect(FerryPassageReference.duration("15") == 900)
        #expect(FerryPassageReference.duration("00:15") == 900)
        for raw in ["00:99", ":", "0", "99999999", "-15", "PT", "0:2:60"] {
            #expect(FerryPassageReference.duration(raw) == nil)
        }
    }

    @Test func cameraSequenceCanExposeCrossingInterruptedByAnotherCameraAtTheDock() throws {
        let xml = Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0.003" lon="0.01"/><node id="3" lat="0" lon="0.02"/>
        <way id="8"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="route" v="ferry"/><tag k="duration" v="00:15"/></way></osm>
        """.utf8)
        let graph = try OSMNetworkParser.parse(xml, includeTransportWays: true)
        let start = Date(timeIntervalSince1970: 1000), source = UUID()
        func observation(_ n: Int64, _ dt: Double) -> TrackObservation {
            .init(sourceID: source, segmentID: "", timestamp: start.addingTimeInterval(dt),
                  coordinate: graph.nodes[n]!.coordinate, accuracyMeters: 10, origin: .photoGPS, sourcePath: "")
        }
        let a = observation(1, 0), mid = observation(2, 400), stuck = observation(1, 810), b = observation(3, 905)
        let pts = [a,mid,stuck,b], day = TripRecallDay(id: "test", number: 1, interval: .init(start: start, duration: 1000))
        let pairs = try FerryTerminalPairs.find(in: graph, observations: pts, departureDay: day, streams: [[a,mid,b]])
        #expect(pairs.count == 2)
        let dataset = NetworkDataset(id: UUID(), title: "synthetic", contentDigest: "", importedAt: start, origin: .synthetic, attribution: "", licenseURL: nil, nodeCount: 3, wayCount: 1, warnings: [])
        for pair in pairs {
            let paths = try TransportNetworkRouter.candidates(in: graph, mode: .ferry, points: [pair.departure, b], maximumSnapDistance: 100)
            let path = try #require(paths.first)
            let preview = FerryAnchorPreview(tripRevisionID: UUID(), analysisID: UUID(), departure: pair.departure, arrival: b, interveningObservationCount: 0, source: dataset, paths: paths, failure: nil, references: FerryPassageReference.references(in: graph))
            #expect(preview.conflictsWithPublishedDuration(path) == (pair.stream == nil))
            if pair.stream != nil {
                let comparison = try preview.compareIntermediate(pts, path: path)
                #expect(comparison.close == 2 && comparison.interiorClose == 1)
            }
        }
    }
}
