import Foundation
import Testing
@testable import JourneyCore

struct IndoorRoadReferenceTests {
    @Test func aNearbyBridgeIsNotAPedestrianMatchNorAnObservedGate() throws {
        let data = Data("""
        <osm version="0.6"><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.01"/>
        <node id="3" lat="0.004" lon="0"/><node id="4" lat="0.004" lon="0.01"/>
        <way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="corridor"/><tag k="aeroway" v="jet_bridge"/></way>
        <way id="11"><nd ref="3"/><nd ref="4"/><tag k="highway" v="corridor"/></way></osm>
        """.utf8)
        let graph = try OSMNetworkParser.parse(data), extent = try NetworkCoverageExtent(network: graph)
        let index = try NetworkSnapper.DiagnosticIndex(network: graph, modes: [.walking,.driving])
        func point(_ latitude: Double) throws -> TrackObservation {
            .init(sourceID: UUID(), segmentID: "indoor", timestamp: Date(timeIntervalSince1970: 999),
                coordinate: try .init(latitude: latitude, longitude: 0.005), accuracyMeters: nil,
                origin: .recordedTrack, sourcePath: "fixture")
        }
        let points = try [point(0.0012),point(0.003)]
        let walking = try index.inspect(points, mode: .walking, radius: 100, extent: extent)
        #expect(walking.0.map(\.indoorReference?.kind) == [.boardingBridge,.corridor])
        #expect(walking.0.allSatisfy { $0.roadPosition == nil && $0.attachment == .noMappedRoad })
        #expect(walking.1 == .notEvaluated)
        #expect((130...136).contains(try #require(walking.0[0].indoorReference).distanceMeters))
        #expect(try index.inspect(points, mode: .driving, radius: 100, extent: extent).0.allSatisfy { $0.indoorReference == nil })
        #expect(try index.inspect(points, mode: .walking, radius: 100, extent: extent, describeNearby: false).0.allSatisfy { $0.indoorReference == nil })
    }
    @Test func nearbyWaysRemainSeparateFromGatesAndFromRoadMatches() throws {
        // Several bridge ways share a printed label. Each has two segments, and
        // one farther bridge lies within 500 m but outside the comparison band.
        var xml = "<osm version='0.6'><node id='999' lat='-0.004' lon='0'/><node id='998' lat='-0.004' lon='0.006'/><way id='990'><nd ref='999'/><nd ref='998'/><tag k='highway' v='residential'/></way>"
        for i in 0..<9 {
            let highway = i.isMultiple(of: 2) ? "" : "<tag k='highway' v='corridor'/>"
            let y = i == 8 ? 0.003 : 0.0012 + Double(i) * 0.00003
            for j in 0..<3 {
                xml += "<node id='\(i*3+j+1)' lat='\(y)' lon='\(Double(j)*0.003)'/>"
            }
            xml += "<way id='\(100+i)'><nd ref='\(i*3+1)'/><nd ref='\(i*3+2)'/><nd ref='\(i*3+3)'/>\(highway)<tag k='aeroway' v='jet_bridge'/><tag k='ref' v='B2'/></way>"
        }
        let graph = try OSMNetworkParser.parse(Data((xml+"</osm>").utf8))
        #expect(graph.indoorReferenceWays?.count == 5)
        #expect(!graph.ways.contains { $0.id == 100 })
        let index = try NetworkSnapper.DiagnosticIndex(network: graph, modes: [.walking])
        let obs = TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: .distantPast,
            coordinate: try .init(latitude: 0, longitude: 0.003), accuracyMeters: nil, origin: .recordedTrack, sourcePath: "generated")
        let result = try index.inspect([obs], mode: .walking, radius: 100, extent: NetworkCoverageExtent(network: graph))
        let point = try #require(result.0.first)
        #expect(point.indoorReferenceCount == 8)
        #expect(point.indoorReferences.map(\.id) == Array(100...105).map(Int64.init))
        #expect(point.indoorReferences.allSatisfy { $0.mapLabel == "B2" && $0.kind == .boardingBridge })
        #expect(point.indoorReferences.map(\.distanceMeters) == point.indoorReferences.map(\.distanceMeters).sorted())
        #expect(point.roadPosition == nil && point.photoID == nil && point.coordinate == obs.coordinate)
    }
    @Test func ticketMarkingIsLiteralAndDoesNotChooseAmongMatchingWays() throws {
        let note = try #require(FlightTicketFacts(origin: "AAA", destination: "BBB", gate: "b2"))
        #expect(["B2","Gate B2","탑승구 B2"].allSatisfy { note.sharesGateMarking(with: $0) })
        #expect(["B20","B2-1","Pier B2","12", ""].allSatisfy { !note.sharesGateMarking(with: $0) })
        #expect(!note.sharesGateMarking(with: nil))
        #expect(FlightTicketFacts(origin: "AAA", destination: "BBB")?.sharesGateMarking(with: "B2") == false)
    }
}
