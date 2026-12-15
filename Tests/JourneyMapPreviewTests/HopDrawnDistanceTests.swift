import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// A move's itinerary line says how far the road the map draws over it runs, not how far apart its ends are.
@MainActor
struct HopDrawnDistanceTests {
    @Test func aDrawnRoadGivesTheLineItsLengthAndItsWalks() throws {
        let start = Date(timeIntervalSince1970: 1_781_400_000), end = start.addingTimeInterval(1_200)
        let movement = UUID()
        // A drive 2 km east and 1 km north, then a walk: the ends are about 2.2 km apart, the line 3 km long.
        let points = try [GeoCoordinate(latitude: 10, longitude: 20), GeoCoordinate(latitude: 10, longitude: 20.018),
                          GeoCoordinate(latitude: 10.009, longitude: 20.018)]
        var road = RecallMapLayer(id: "drive", dayKey: nil, start: start, end: end, geometry: points, observationIDs: [],
            kind: .unreviewedHypothesis, title: "차량", attribution: "", licenseURL: nil)
        road.movementID = movement; road.roadProposalID = UUID(); road.roadMode = .driving
        road.roadTiming = .init(distanceMeters: 3_000, minimumSeconds: 600, repeatedDirectedEdges: 0)
        road.roadTiming?.accessWalk = .init(startMeters: 0, endMeters: 400)
        let store = ArchiveStore()
        let revision = UUID(), analysis = UUID()
        store.appleRecallDirections.load(RecallOnlineRoadPlan(tripID: UUID(), tripRevisionID: revision, analysisID: analysis, fingerprint: "drawn",
            requests: [], warnings: []))
        store.recallMapState = RecallMapWorkspace(tripRevisionID: revision, analysisID: analysis,
            map: RecallMapSnapshot(layers: [road], gapCount: 0, unknownPartCount: 0, multiDayRouteCount: 0, warnings: []))
        let drawn = try #require(store.drawnRoadMeters(movementID: movement, start: start, end: end, mode: .road))
        let length = GeoMath.distance(points[0], points[1]) + GeoMath.distance(points[1], points[2])
        #expect(abs(drawn - length) < 1 && drawn > GeoMath.distance(points[0], points[2]) + 500)
        let legs = try #require(store.accessLegs(movementID: movement, start: start, end: end))
        #expect(legs.map(\.walks) == [false, true] && abs(legs.reduce(0) { $0 + $1.meters } - drawn) < 1)
        // No road of the move drawn: the line keeps saying how far apart its points are.
        #expect(store.drawnRoadMeters(movementID: UUID(), start: start, end: end, mode: .road) == nil)
        // A row of another mode than the road drawn (a walk, a train) does not take the drive's length.
        #expect(store.drawnRoadMeters(movementID: movement, start: start, end: end, mode: .walking) == nil)
        #expect(store.drawnRoadMeters(movementID: movement, start: start, end: end, mode: .rail) == nil)
        // A map drawn for an earlier analysis says nothing about the hops planned now.
        store.recallMapState = RecallMapWorkspace(tripRevisionID: revision, analysisID: UUID(),
            map: RecallMapSnapshot(layers: [road], gapCount: 0, unknownPartCount: 0, multiDayRouteCount: 0, warnings: []))
        #expect(store.drawnRoadMeters(movementID: movement, start: start, end: end, mode: .road) == nil)
        #expect(store.accessLegs(movementID: movement, start: start, end: end) == nil)
    }
    @Test func eachHopOfAMoveTakesItsOwnRoad() throws {
        let start = Date(timeIntervalSince1970: 1_781_400_000), middle = start.addingTimeInterval(600), end = start.addingTimeInterval(1_200)
        let movement = UUID()
        func drive(_ id: String, _ from: Date, _ to: Date, _ points: [GeoCoordinate]) -> RecallMapLayer {
            var layer = RecallMapLayer(id: id, dayKey: nil, start: from, end: to, geometry: points, observationIDs: [],
                kind: .unreviewedHypothesis, title: "차량", attribution: "", licenseURL: nil)
            layer.movementID = movement; layer.roadProposalID = UUID(); layer.roadMode = .driving
            return layer
        }
        let a = try GeoCoordinate(latitude: 10, longitude: 20), b = try GeoCoordinate(latitude: 10, longitude: 20.01),
            c = try GeoCoordinate(latitude: 10, longitude: 20.05)
        let store = ArchiveStore()
        let revision = UUID(), analysis = UUID()
        store.appleRecallDirections.load(RecallOnlineRoadPlan(tripID: UUID(), tripRevisionID: revision, analysisID: analysis, fingerprint: "legs",
            requests: [], warnings: []))
        func show(_ layers: [RecallMapLayer]) {
            store.recallMapState = RecallMapWorkspace(tripRevisionID: revision, analysisID: analysis,
                map: RecallMapSnapshot(layers: layers, gapCount: 0, unknownPartCount: 0, multiDayRouteCount: 0, warnings: []))
        }
        // Two legs of one move: each hop says its own leg's length, whichever layer comes first.
        show([drive("second", middle, end, [b, c]), drive("first", start, middle, [a, b])])
        let first = try #require(store.drawnRoadMeters(movementID: movement, start: start, end: middle, mode: .road))
        let second = try #require(store.drawnRoadMeters(movementID: movement, start: middle, end: end, mode: .road))
        #expect(abs(first - GeoMath.distance(a, b)) < 1 && abs(second - GeoMath.distance(b, c)) < 1)
        // A road over the whole move is not one hop's.
        show([drive("whole", start, end, [a, b, c])])
        #expect(store.drawnRoadMeters(movementID: movement, start: start, end: middle, mode: .road) == nil)
        #expect(store.drawnRoadMeters(movementID: movement, start: start, end: end, mode: .road) != nil)
    }
}
