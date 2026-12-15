import Foundation
import Testing
@testable import JourneyCore

struct ExcursionPassageTests {
    let dataset = NetworkDataset(id: UUID(), title: "Local cruise", contentDigest: "fixture", importedAt: Date(),
        origin: .synthetic, attribution: "Generated", licenseURL: nil, nodeCount: 4, wayCount: 1, warnings: [])
    let xml = """
    <osm><node id="1" lat="1" lon="1"/><node id="2" lat="1" lon="1.002"/><node id="3" lat="1.003" lon="1.002"/><node id="4" lat="1.003" lon="1"/>
    <way id="99"><nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="4"/><nd ref="1"/><tag k="area" v="no"/><tag k="attraction" v="boat_ride"/><tag k="oneway" v="yes"/><tag k="name" v="Water loop"/></way></osm>
    """
    func p(_ lat: Double, _ lon: Double, _ t: Double) throws -> TrackObservation {
        .init(sourceID: UUID(), segmentID: "Fixture", timestamp: Date(timeIntervalSince1970:t), coordinate: try .init(latitude: lat,longitude: lon),
            accuracyMeters: nil, origin: .photoGPS, sourcePath: "Fixture")
    }
    @Test func closedCircuitWrapsOnlyAlongSourceAndNeverBecomesARoadOrFerry() throws {
        let g = try OSMNetworkParser.parse(Data(xml.utf8),includeTransportWays:true), way = try #require(g.ways.first)
        let points = try [p(1.0009,1.00003,0),p(1.00002,1.0009,50)]
        let path = try #require(try ExcursionPassage.compare(way,graph:g,source:dataset,points:points))
        #expect(!path.timeConflict && path.geometry.count == 3 && path.geometry[1] == g.nodes[1]?.coordinate)
        #expect(path.attachmentMeters.allSatisfy { $0 < 5 } && (195...205).contains(path.lengthMeters))
        #expect(!TransportNetworkRouter.hasEligibleWays(in:g,mode:.ferry) && NetworkAccess.directions(tags:way.tags,mode:.driving).isEmpty)
        #expect(try ExcursionPassage.compare(way,graph:g,source:dataset,points:[points[0],p(1,1.0009,1)])?.timeConflict == true)
        #expect(try ExcursionPassage.compare(way,graph:g,source:dataset,points:[points[0],p(1.03,1.03,20),points[1]]) == nil)
    }
    @Test func reverseDirectionAndAccessAndAreaChecksPreserveUnknowns() throws {
        let reverse = xml.replacingOccurrences(of:"k=\"oneway\" v=\"yes\"",with:"k=\"oneway\" v=\"-1\"")
        let g = try OSMNetworkParser.parse(Data(reverse.utf8),includeTransportWays:true), w = try #require(g.ways.first)
        // Only the long arc is allowed and cannot fit the elapsed time.
        #expect(try ExcursionPassage.compare(w,graph:g,source:dataset,points:[p(1.0009,1,0),p(1,1.0009,15)])?.timeConflict == true)
        #expect(try ExcursionPassage.compare(w,graph:g,source:dataset,points:[p(1.00001,1,0),p(1.00003,1,1800)]) == nil)
        for invalid in [xml.replacingOccurrences(of:"v=\"no\"",with:"v=\"yes\""),
                        xml.replacingOccurrences(of:"</way>",with:"<tag k=\"access\" v=\"private\"/></way>"),
                        xml.replacingOccurrences(of:"ref=\"2\"",with:"ref=\"1000\"")] {
            #expect(throws:(any Error).self) { try OSMNetworkParser.parse(Data(invalid.utf8),includeTransportWays:true) }
        }
    }
}
