import Foundation
import Testing
@testable import JourneyCore

struct RoadTimeSupportedPortionTests {
    @Test(arguments: [RoadMode.walking, .cycling, .driving]) func searchRetainsTheExactVisitToARepeatedIntersection(mode: RoadMode) throws {
        let xml = """
        <osm version="0.6"><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.001"/>
        <node id="3" lat="0.001" lon="0.001"/><node id="4" lat="0" lon="0.002"/>
        <way id="10"><nd ref="1"/><nd ref="2"/><nd ref="4"/><tag k="highway" v="residential"/></way>
        <way id="11"><nd ref="2"/><nd ref="3"/><tag k="highway" v="residential"/></way></osm>
        """
        let graph = try OSMNetworkParser.parse(Data(xml.utf8))
        let waypointIDs: [Int64] = [1, 2, 3, 2, 2, 4]
        var path = try #require(RoadRouter.candidates(in: graph, waypoints: waypointIDs, mode: mode,
            legDurations: [120,120,120,60,1], limit: 1).first)
        #expect(path.matchedWaypointVertices == [0,1,2,3,3,4])
        let points = zip(waypointIDs,[0,120,240,360,420,421]).map { id,t in
            TrackObservation(sourceID: UUID(), segmentID: "test", timestamp: Date(timeIntervalSince1970: Double(t)),
                coordinate: graph.nodes[id]!.coordinate, accuracyMeters: nil, origin: .photoGPS, sourcePath: "generated")
        }
        #expect(RoadTimeSupportedPortion.portions(of: path, points: points).map(\.pointRange) == [0...3])
        path.matchedWaypointVertices = nil
        #expect(RoadTimeSupportedPortion.portions(of: path, points: points).isEmpty)
        path.matchedWaypointVertices = [0,1,2,3,3,40]
        #expect(RoadTimeSupportedPortion.portions(of: path, points: points).isEmpty)
    }

    @Test func stationaryMatchDoesNotHideNearbyRoadOrContributeTravelTime() throws {
        let coords = try (0..<4).map { try GeoCoordinate(latitude: 0, longitude: Double($0) / 1000) }
        let observations = zip([0, 100, 220, 230, 360], [0,1,1,2,3]).map { t, i in
            TrackObservation(sourceID: UUID(), segmentID: "test", timestamp: Date(timeIntervalSince1970: Double(t)),
                coordinate: coords[i], accuracyMeters: nil, origin: .photoGPS, sourcePath: "generated")
        }
        func parts(_ still: Double) -> [RoadTimeSupportedPortion] {
            let path = NetworkPath(id: UUID(), mode: .driving, waypointNodeIDs: [1,2,2,3,4],
                nodeIDs: [1,2,3,4], wayIDs: [9,9,9], geometry: coords, distanceMeters: 333,
                matchingCost: 333, minimumDurationUnderProfile: 65 + still, minimumLegDurations: [20,still,25,20],
                feasibleUnderProfile: false, method: "fixture", assumptions: [])
            return RoadTimeSupportedPortion.portions(of: path, points: observations)
        }
        #expect(parts(0).map(\.pointRange) == [0...1, 3...4])
        #expect(parts(0).map(\.geometry) == [Array(coords[0...1]), Array(coords[2...3])])
        #expect(parts(1).isEmpty)
    }

    @Test func failedMiddleLegNeverBecomesConnectingGeometryOrDistance() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let coords = try (0..<7).map { try GeoCoordinate(latitude: 30 + Double($0) * 0.001, longitude: -79) }
        let points = [0, 10, 12, 24].enumerated().map { i, offset in
            TrackObservation(sourceID: UUID(), segmentID: "fixture", timestamp: start.addingTimeInterval(Double(offset)),
                coordinate: coords[i*2], accuracyMeters: nil, origin: .photoGPS, sourcePath: "generated")
        }
        func route(_ nodes: [Int64], minima: [Double] = [10, 2.1, 12]) -> NetworkPath {
            .init(id: UUID(), mode: .driving, waypointNodeIDs: [1,3,5,7], nodeIDs: nodes, wayIDs: [1,1,1,1,1,1],
                  geometry: coords, distanceMeters: 1000, matchingCost: 0, minimumDurationUnderProfile: minima.reduce(0,+),
                  minimumLegDurations: minima, feasibleUnderProfile: false, method: "fixture", assumptions: [])
        }
        func proposal(_ reason: String?) -> RoadRouteProposal {
            let path = route([1,2,3,4,5,6,7])
            return .init(id: UUID(), tripID: UUID(), analysisID: UUID(), analysisSignature: "fixture",
                movementID: UUID(), datasetID: UUID(), datasetDigest: "fixture", mode: .driving, maximumSnapDistance: 100,
                requestSignature: "", points: points, isPartial: false, options: [.init(path: path, snaps: [])],
                unknownReason: reason, createdAt: start)
        }
        #expect(RoadTimeSupportedPortion.permittedPortions(of: proposal(nil), restrictedWays: [1]).isEmpty)
        #expect(RoadTimeSupportedPortion.permittedPortions(of: proposal("unknown"), restrictedWays: []).isEmpty)
        #expect(RoadTimeSupportedPortion.permittedPortions(of: proposal(nil), restrictedWays: [2]).map(\.geometry) ==
            [Array(coords[0...2]),Array(coords[4...6])])
        let parts = RoadTimeSupportedPortion.portions(of: route([1,2,3,4,5,6,7]), points: points)
        #expect(parts.map(\.geometry) == [Array(coords[0...2]),Array(coords[4...6])])
        #expect(parts.map(\.firstPointID) == [points[0].id, points[2].id])
        #expect(parts.first?.end == points[1].timestamp && parts.last?.start == points[2].timestamp)
        #expect(RoadTimeSupportedPortion.portions(of: route([1,3,3,4,5,6,7]), points: points).isEmpty)
        #expect(RoadTimeSupportedPortion.portions(of: route([1,2,3,4,5,6,7], minima: [11,3,13]), points: points).isEmpty)
    }
}
