import Foundation
import Testing
@testable import JourneyCore

struct AirfieldReferenceTests {
    @Test func taxiTracePreservesMappedCornerAndUserDirection() throws {
        let asset = try AirfieldReference(data: Data("""
        {"version":1,"airport":"ZZZ","lines":[
          {"id":2,"kind":"taxiway","coordinates":[{"latitude":0,"longitude":0},{"latitude":0,"longitude":0.001},{"latitude":0.001,"longitude":0.001}]}
        ]}
        """.utf8))
        let start = try GeoCoordinate(latitude: 0.00002, longitude: 0.0005)
        let end = try GeoCoordinate(latitude: 0.0005, longitude: 0.00102)
        let corner = try GeoCoordinate(latitude: 0, longitude: 0.001)
        guard case .match(let id, let points) = try asset.traceTaxiCenterline(from: start, to: end, visibleLineIDs: [2]),
              case .match(_, let reversed) = try asset.traceTaxiCenterline(from: end, to: start, visibleLineIDs: [2]) else {
            Issue.record("The selected taxiway was not traced"); return
        }
        #expect(id == 2 && points.count == 3 && points[1] == corner)
        #expect(GeoMath.distance(points[0], start) < 3 && GeoMath.distance(points[2], end) < 3)
        #expect(reversed == Array(points.reversed()))
    }

    @Test func taxiTraceNeverStitchesWaysOrUsesRunwaysAndRefusesOverlaps() throws {
        let asset = try AirfieldReference(data: Data("""
        {"version":1,"airport":"ZZZ","lines":[
          {"id":1,"kind":"runway","coordinates":[{"latitude":0,"longitude":0},{"latitude":0,"longitude":0.003}]},
          {"id":2,"kind":"taxiway","coordinates":[{"latitude":0,"longitude":0},{"latitude":0,"longitude":0.001}]},
          {"id":3,"kind":"taxilane","coordinates":[{"latitude":0,"longitude":0.001},{"latitude":0,"longitude":0.003}]},
          {"id":4,"kind":"taxilane","coordinates":[{"latitude":0.00005,"longitude":0},{"latitude":0.00005,"longitude":0.001}]}
        ]}
        """.utf8))
        let start = try GeoCoordinate(latitude: 0, longitude: 0.0002)
        let end = try GeoCoordinate(latitude: 0, longitude: 0.0025)
        let near = try GeoCoordinate(latitude: 0, longitude: 0.0008)
        let result = try asset.traceTaxiCenterline(from: start, to: end, visibleLineIDs: [1, 2, 3, 4])
        if case .noSharedLine = result {} else { Issue.record("Connected two separate ways or used a runway") }
        let overlapping = try asset.traceTaxiCenterline(from: start, to: near, visibleLineIDs: [2, 4])
        if case .ambiguous = overlapping {} else { Issue.record("Picked a line despite nearby alternatives") }
    }

    @Test func longCenterlineIsFoundNearItsInteriorWithoutJoiningWays() throws {
        let asset = try AirfieldReference(data: Data("""
        {"version":1,"airport":"ZZZ","lines":[
          {"id":1,"kind":"runway","coordinates":[{"latitude":0,"longitude":-0.02},{"latitude":0,"longitude":0.02}]},
          {"id":2,"kind":"taxiway","coordinates":[{"latitude":0.002,"longitude":0},{"latitude":0.002,"longitude":0.005}]},
          {"id":3,"kind":"taxilane","coordinates":[{"latitude":1,"longitude":0},{"latitude":1,"longitude":0.005}]}
        ]}
        """.utf8))
        let anchor = try GeoCoordinate(latitude: 0.001, longitude: 0)
        let lines = try asset.nearbyLines(anchors: [anchor], radiusMeters: 150)
        #expect(Set(lines.map(\.id)) == [1, 2])
        #expect(lines.allSatisfy { $0.coordinates.count == 2 })
        #expect(try asset.nearbyLines(anchors: [anchor], radiusMeters: 80).isEmpty)
        #expect(try asset.nearbyLines(anchors: [anchor], radiusMeters: 150, limit: 1).count == 1)
    }

    @Test func invalidCenterlineCoordinatesCannotReachMapKit() {
        #expect(throws: LibraryError.self) {
            try AirfieldReference(data: Data("""
            {"version":1,"airport":"ZZZ","lines":[
              {"id":1,"kind":"taxilane","coordinates":[{"latitude":0,"longitude":0},{"latitude":91,"longitude":0}]}
            ]}
            """.utf8))
        }
    }
}
