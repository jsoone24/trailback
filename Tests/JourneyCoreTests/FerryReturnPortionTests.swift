import Foundation
import Testing
@testable import JourneyCore

struct FerryReturnPortionTests {
    @Test func partialReturnRequiresOrderedDistinctProgressOnTheSameMappedLine() throws {
        let xml = Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.012"/><node id="3" lat="0.002" lon="0.02"/>
        <way id="40"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="route" v="ferry"/></way></osm>
        """.utf8)
        let g = try OSMNetworkParser.parse(xml, includeTransportWays: true), t = Date(), source = UUID()
        let start = try #require(g.nodes[1]?.coordinate), end = try #require(g.nodes[3]?.coordinate)
        func obs(_ c: GeoCoordinate, _ dt: Double) -> TrackObservation {
            .init(sourceID: source, segmentID: "", timestamp: t.addingTimeInterval(dt), coordinate: c,
                  accuracyMeters: 5, origin: .recordedTrack, sourcePath: "")
        }
        let a = obs(start, 0), b = obs(end, 900), d = obs(end, 1500)
        let m = try obs(GeoCoordinate(latitude: 0.0015, longitude: 0.018), 1680)
        let x = try obs(GeoCoordinate(latitude: 0, longitude: 0.004), 2100)
        let stuck = obs(start, 1750)
        let dataset = NetworkDataset(id: UUID(), title: "test", contentDigest: "", importedAt: t,
            origin: .synthetic, attribution: "", licenseURL: nil, nodeCount: 3, wayCount: 1, warnings: [])
        func route(_ points: [TrackObservation]) throws -> FerryAnchorPreview {
            let paths = try TransportNetworkRouter.candidates(in: g, mode: .ferry, points: points, maximumSnapDistance: 100)
            return .init(tripRevisionID: UUID(), analysisID: UUID(), departure: points[0], arrival: points[1],
                interveningObservationCount: 0, source: dataset, paths: paths, failure: nil, references: FerryPassageReference.references(in:g))
        }
        let outbound = try route([a,b]), path = try #require(outbound.paths.first)
        let day = TripRecallDay(id: "day", number: 1, interval: .init(start: t, duration: 9000))
        let matches = try outbound.findReturnPortions(path: path, observations: [x,stuck,a,m,d,b], day: day)
        let part = try #require(matches.first)
        #expect(matches.count == 1 && part.first.id == d.id && part.middle.id == m.id && part.last.id == x.id)
        let back = try route([d,x]), valid = try #require(try back.matchingReturn(part))
        #expect(valid.paths.allSatisfy { valid.onlyPartOfMappedWay($0) })
        for seq in [[d,stuck,x], [d,m,obs(m.coordinate,1800)], [d,x,obs(m.coordinate,2300)],
                    [d,m,obs(x.coordinate,5000)], [d,m,obs(x.coordinate,1681)],
                    [d,m,try obs(GeoCoordinate(latitude: 0.5, longitude: 0.1), 1900),x]] {
            #expect(try outbound.findReturnPortions(path: path, observations: seq, day: day).isEmpty)
        }
    }
}
