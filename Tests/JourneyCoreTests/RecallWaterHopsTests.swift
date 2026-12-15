import Testing
import Foundation
@testable import JourneyCore

struct RecallWaterHopsTests {
    /// A street along the equator from longitude 0 to 0.02 (about 2.2 km) with nodes only at its ends,
    /// as a long bridge is drawn.
    private func street() throws -> RoadNetwork {
        let nodes = [
            1: NetworkNode(id: 1, coordinate: try GeoCoordinate(latitude: 0, longitude: 0), tags: [:]),
            2: NetworkNode(id: 2, coordinate: try GeoCoordinate(latitude: 0, longitude: 0.02), tags: [:]),
            3: NetworkNode(id: 3, coordinate: try GeoCoordinate(latitude: 0.001, longitude: 0), tags: [:]),
        ] as [Int64: NetworkNode]
        return RoadNetwork(nodes: nodes, ways: [
            NetworkWay(id: 10, nodeIDs: [1, 2], tags: ["highway": "primary"]),
            // A railway is not a street: a photo beside it is still off the streets.
            NetworkWay(id: 11, nodeIDs: [3, 2], tags: ["railway": "rail"]),
        ], restrictions: [], warnings: [])
    }

    @Test func distanceIsToTheStreetNotOnlyToItsNodes() throws {
        let network = try street()
        // Halfway along the street, 1.1 km from either node, 55 m off it.
        let onTheBridge = RecallWaterHops.streetMeters(from: try GeoCoordinate(latitude: 0.0005, longitude: 0.01), in: network)
        #expect(abs(onTheBridge - 55.7) < 1)
        // Beyond the search distance a position is simply far.
        #expect(RecallWaterHops.streetMeters(from: try GeoCoordinate(latitude: 0.05, longitude: 0.01), in: network) == RecallWaterHops.searchMeters)
    }

    /// A grid of streets made in parts on several threads holds what one pass makes, cell by cell, and
    /// measures every position the same.
    @Test func aLargeAreaGriddedOnAllCoresMeasuresAsOnePass() throws {
        var state: UInt64 = 0x9E37_79B9
        func next(_ bound: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(state >> 33) % bound }
        var nodes: [Int64: NetworkNode] = [:], ways: [NetworkWay] = []
        for id in 0..<Int64(30_000) {
            nodes[id] = NetworkNode(id: id, coordinate: try GeoCoordinate(latitude: Double(next(20_000)) / 100_000,
                longitude: Double(next(20_000)) / 100_000), tags: [:])
        }
        let kinds = [["highway": "residential"], ["railway": "rail"], ["highway": "proposed"], ["waterway": "river"]]
        for id in 0..<Int64(3 * RecallWaterHops.StreetIndex.partWays + 77) {
            ways.append(NetworkWay(id: id, nodeIDs: (0..<(1 + next(4))).map { _ in Int64(next(30_100)) }, tags: kinds[next(kinds.count)]))
        }
        let network = RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: [])
        let plain = RecallWaterHops.StreetIndex(network, width: 1), wide = RecallWaterHops.StreetIndex(network, width: 6)
        #expect(plain.holdsTheSameAs(wide) && wide.holdsTheSameAs(plain))
        let points = try (0..<400).map { _ in try GeoCoordinate(latitude: Double(next(21_000)) / 100_000, longitude: Double(next(21_000)) / 100_000) }
        let near = points.map { plain.meters(from: $0) }
        #expect(near == points.map { wide.meters(from: $0) })
        #expect(near.contains { $0 < RecallWaterHops.StreetIndex.reachMeters })
    }

    @Test func onlyAPositionWellInsideTheAskedBoxIsMeasured() throws {
        // An area returns whole roads that cross its box; beyond the box, the streets beside them never came.
        let box = OpenStreetMapAreas.Box(south: 0, west: 0, north: 0.01, east: 0.01)
        #expect(RecallWaterHops.measures(try GeoCoordinate(latitude: 0.005, longitude: 0.005), in: box))
        // 55 m inside the edge: a street just outside the box may be nearer than the ones that came.
        #expect(!RecallWaterHops.measures(try GeoCoordinate(latitude: 0.0095, longitude: 0.005), in: box))
        #expect(!RecallWaterHops.measures(try GeoCoordinate(latitude: 0.02, longitude: 0.005), in: box))
        // The box is read back from the name the area is kept under.
        #expect(OpenStreetMapAreas.Box(fileTitle: "OSM 자동 · 거리 · \(box.overpass).osm") == box)
        #expect(OpenStreetMapAreas.Box(fileTitle: "OSM 자동 · 거리") == nil)
    }

    @Test func aHopIsOnTheWaterOnlyWhenMostPositionsAreOffTheStreetsAndAPhotoShowsWater() {
        // A harbour cruise: most positions far off the streets, a photo of the water.
        #expect(RecallWaterHops.onWater(streetMeters: [63, 237, 258, 380, 1189], scenes: ["water", "vehicle"]))
        // Off the streets, but most photos show something else: a hike above a lake.
        #expect(!RecallWaterHops.onWater(streetMeters: [63, 237, 258, 380, 1189], scenes: ["water", "nature", "nature"]))
        // The same positions without a water photo: a park, a hike, a field.
        #expect(!RecallWaterHops.onWater(streetMeters: [63, 237, 258, 380, 1189], scenes: ["nature"]))
        // Walking along a quay: near the streets, though the photos show water.
        #expect(!RecallWaterHops.onWater(streetMeters: [18, 63, 21, 4], scenes: ["water"]))
        // One position off the streets is not enough: a pier's end.
        #expect(!RecallWaterHops.onWater(streetMeters: [18, 563], scenes: ["water"]))
        // Positions no downloaded area covers say nothing either way.
        #expect(!RecallWaterHops.onWater(streetMeters: [nil, nil, 400], scenes: ["water"]))
        #expect(RecallWaterHops.onWater(streetMeters: [nil, 554, 853], scenes: ["water"]))
    }

    @Test func aHopOnTheWaterOpensAsAFerryUnlessTheOwnerSaysNoFerryWasTaken() {
        let ferry = RecallOnlineRoadPlan.openingMode(railLine: false, scenes: ["water"], meters: 2_000, seconds: 600,
            walkable: false, gap: false, onWater: true)
        #expect(ferry == .ferry)
        let unused = RecallOnlineRoadPlan.openingMode(railLine: false, scenes: ["water"], meters: 2_000, seconds: 600,
            walkable: false, gap: false, unused: [.ferry], onWater: true)
        #expect(unused == .road)
        // At a walk's pace: out along a pier or a beach, not a boat.
        let pier = RecallOnlineRoadPlan.openingMode(railLine: false, scenes: ["water"], meters: 900, seconds: 600,
            walkable: true, gap: false, onWater: true)
        #expect(pier == .walking)
        // Faster than any boat: not a ferry.
        let fast = RecallOnlineRoadPlan.openingMode(railLine: false, scenes: ["water"], meters: 60_000, seconds: 600,
            walkable: false, gap: false, onWater: true)
        #expect(fast == .road)
    }

    private func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60) }
    private func leg(_ a: Double, _ b: Double, from: (Double, Double), to: (Double, Double)) throws -> RecallWaterHops.Leg {
        .init(start: at(a), end: at(b), from: try GeoCoordinate(latitude: from.0, longitude: from.1), to: try GeoCoordinate(latitude: to.0, longitude: to.1))
    }

    @Test func legsReadSideBySideGiveTheCrossingsReadInTurn() throws {
        let index = RecallWaterHops.StreetIndex(try street())
        let measure: (GeoCoordinate) -> Double? = { $0.longitude > 0.0125 && $0.longitude < 0.0171 ? nil : index.meters(from: $0) }
        let ferry = [try GeoCoordinate(latitude: 0.005, longitude: 0), try GeoCoordinate(latitude: 0.005, longitude: 0.02)]
        // Boats, taxis, deck hops, unmeasured stretches and walks, over and over, out of order.
        var legs: [RecallWaterHops.Leg] = []
        for round in 0..<60 {
            let t = Double(round) * 40, lift = Double(round % 3) * 0.0001
            legs += [try leg(t, t + 3, from: (0.0052 + lift, 0.002), to: (0.0052, 0.01)),
                     try leg(t + 3, t + 4, from: (0.0052, 0.0128), to: (0.0052, 0.0168)),
                     try leg(t + 4, t + 7, from: (0.0001, 0.01), to: (0.0001, 0.018)),
                     try leg(t + 7, t + 10, from: (0.0052, 0.01), to: (0.0052 - lift, 0.018)),
                     try leg(t + 10, t + 10.2, from: (0.0052, 0.018), to: (0.0052, 0.0185)),
                     try leg(t + 20, t + 32, from: (0.0001, 0.002), to: (0.0001, 0.01 + lift))]
        }
        legs.reverse()
        for lines in [[], [ferry]] {
            let inTurn = RecallWaterHops.crossings(legs, streetMeters: measure, ferryLines: lines)
            #expect(!inTurn.isEmpty)
            #expect(RecallWaterHops.crossings(legs, streetMeters: measure, ferryLines: lines, width: 6) == inTurn)
        }
    }

    @Test func aCrossingCutIntoShortHopsIsOneFerryRideAtAnyPace() throws {
        // A ferry way straight east along the equator for 1.1 km, pier to pier; the boat swings 350 m north.
        let ferry = [try GeoCoordinate(latitude: 0, longitude: 0), try GeoCoordinate(latitude: 0, longitude: 0.01)]
        let legs = [try leg(0, 2, from: (0.0003, 0.0003), to: (0.0031, 0.005)),
                    try leg(2, 4, from: (0.0031, 0.005), to: (0.0005, 0.0098)),
                    // The far pier, then a walk on the quay across the crossing's end.
                    try leg(30, 33, from: (0.0005, 0.0098), to: (0.004, 0.0099))]
        let none: (GeoCoordinate) -> Double? = { _ in nil }
        let crossings = RecallWaterHops.crossings(legs, streetMeters: none, ferryLines: [ferry])
        #expect(crossings == [DateInterval(start: at(0), end: at(4))])
        // A hop inside the crossing opens as a ferry though its pace (queue included) is a walk's.
        #expect(RecallWaterHops.isCrossing(start: at(0), end: at(3), in: crossings))
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 300, seconds: 600, walkable: true, gap: false,
            crossing: true) == .ferry)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 300, seconds: 600, walkable: true, gap: false,
            unused: [.ferry], crossing: true) == .walking)
        // A reading that jumps 105 m in the same second inside the crossing is the boat, not a car.
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 105, seconds: 0, walkable: true, gap: false,
            crossing: true) == .ferry)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 3_000, seconds: 60, walkable: false, gap: false,
            crossing: true) != .ferry)
        // Too fast for a boat: a train or a GPS jump.
        #expect(!RecallWaterHops.isWater(try leg(0, 0.5, from: (0, 0), to: (0, 0.01)), streetMeters: none, ferryLines: [ferry]))
    }

    @Test func withoutAMappedFerryAStretchOffEveryStreetAndRailwayIsWater() throws {
        let network = try street()
        let index = RecallWaterHops.StreetIndex(network)
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        // Out from the street to 1 km north and back east: off every street for most of the line.
        #expect(RecallWaterHops.isWater(try leg(0, 5, from: (0.0012, 0.005), to: (0.009, 0.006)), streetMeters: measure))
        // Along the street, or along the railway on its north side: land.
        #expect(!RecallWaterHops.isWater(try leg(0, 5, from: (0.0002, 0.002), to: (0.0002, 0.012)), streetMeters: measure))
        #expect(!RecallWaterHops.isWater(try leg(0, 5, from: (0.0009, 0.0005), to: (0.0002, 0.015)), streetMeters: measure))
        // Unmeasured ground (no all-street area there) says nothing.
        #expect(!RecallWaterHops.isWater(try leg(0, 5, from: (0.0012, 0.005), to: (0.009, 0.006)), streetMeters: { _ in nil }))
    }

    @Test func atAWalksPaceOffTheStreetsIsABreakwaterNotWater() throws {
        let index = RecallWaterHops.StreetIndex(try street())
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        // The same line off every street as a crossing, walked in a quarter of an hour: a breakwater or a beach.
        let walk = try leg(0, 15, from: (0.0012, 0.005), to: (0.009, 0.006))
        #expect(!RecallWaterHops.isWater(walk, streetMeters: measure))
        #expect(RecallWaterHops.crossings([walk], streetMeters: measure).isEmpty)
    }

    @Test func aWalkOnTheQuayBesideAMappedFerryIsLand() throws {
        let index = RecallWaterHops.StreetIndex(try street())
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        // A water-bus line 78 m north of the street, and one 556 m out on the water.
        let nearLine = [try GeoCoordinate(latitude: 0.0007, longitude: 0), try GeoCoordinate(latitude: 0.0007, longitude: 0.02)]
        let farLine = [try GeoCoordinate(latitude: 0.005, longitude: 0), try GeoCoordinate(latitude: 0.005, longitude: 0.02)]
        // Along the street beside the line, on foot or by car: on the streets the whole way.
        #expect(!RecallWaterHops.isWater(try leg(0, 12, from: (0.0001, 0.002), to: (0.0001, 0.01)), streetMeters: measure, ferryLines: [nearLine]))
        #expect(!RecallWaterHops.isWater(try leg(0, 1, from: (0.0001, 0.002), to: (0.0001, 0.01)), streetMeters: measure, ferryLines: [nearLine]))
        // Along the line out on the water: a boat, at any pace.
        #expect(RecallWaterHops.isWater(try leg(0, 12, from: (0.0052, 0.002), to: (0.0052, 0.01)), streetMeters: measure, ferryLines: [farLine]))
    }

    @Test func aDriveBetweenTwoBoatsEndsTheCrossing() throws {
        let index = RecallWaterHops.StreetIndex(try street())
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        let ferry = [try GeoCoordinate(latitude: 0.005, longitude: 0), try GeoCoordinate(latitude: 0.005, longitude: 0.02)]
        let first = try leg(0, 3, from: (0.0052, 0.002), to: (0.0052, 0.01))
        let second = try leg(7, 10, from: (0.0052, 0.01), to: (0.0052, 0.018))
        // Two boats four minutes apart are one crossing.
        #expect(RecallWaterHops.crossings([first, second], streetMeters: measure, ferryLines: [ferry])
            == [DateInterval(start: at(0), end: at(10))])
        // A taxi on the street between them: two crossings, and the taxi in neither.
        let taxi = try leg(3, 7, from: (0.0001, 0.01), to: (0.0001, 0.018))
        let crossings = RecallWaterHops.crossings([first, taxi, second], streetMeters: measure, ferryLines: [ferry])
        #expect(crossings == [DateInterval(start: at(0), end: at(3)), DateInterval(start: at(7), end: at(10))])
        #expect(!RecallWaterHops.isCrossing(start: at(3), end: at(7), in: crossings))
    }

    @Test func aShortOrUnmeasuredDeckHopDoesNotCutAnUnmappedCrossing() throws {
        let index = RecallWaterHops.StreetIndex(try street())
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        // No ferry line mapped. 1.2 km out, 250 m on deck, then 1.5 km on, all 580 m off the street.
        let out = try leg(0, 3, from: (0.0052, 0.002), to: (0.0052, 0.0128))
        let deck = try leg(3, 4, from: (0.0052, 0.0128), to: (0.0052, 0.01505))
        let on = try leg(4, 8, from: (0.0052, 0.01505), to: (0.0052, 0.02855))
        let crossings = RecallWaterHops.crossings([out, deck, on], streetMeters: measure)
        #expect(crossings == [DateInterval(start: at(0), end: at(8))])
        #expect(RecallWaterHops.isCrossing(start: at(3), end: at(4), in: crossings))
        // A 450 m middle leg where no downloaded area measures the positions, or one jittery reading
        // faster than a boat: neither cuts the crossing either.
        let middle = try leg(3, 4, from: (0.0052, 0.0128), to: (0.0052, 0.0168))
        let rest = try leg(4, 8, from: (0.0052, 0.0168), to: (0.0052, 0.0303))
        let unmeasured: (GeoCoordinate) -> Double? = { $0.longitude > 0.0125 && $0.longitude < 0.0171 ? nil : index.meters(from: $0) }
        #expect(RecallWaterHops.crossings([out, middle, rest], streetMeters: unmeasured) == [DateInterval(start: at(0), end: at(8))])
        let jitter = try leg(3, 3.1, from: (0.0052, 0.0128), to: (0.0052, 0.0168))
        let after = try leg(3.1, 8, from: (0.0052, 0.0168), to: (0.0052, 0.0303))
        #expect(RecallWaterHops.crossings([out, jitter, after], streetMeters: measure) == [DateInterval(start: at(0), end: at(8))])
    }

    @Test func theBoatPullingOutAndComingInIsPartOfTheCrossing() throws {
        let index = RecallWaterHops.StreetIndex(try street())
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        // Two short steps as the boat leaves (one in the same second), 1.2 km across, one short step in.
        let leave = try leg(0, 1, from: (0.0052, 0.0007), to: (0.0052, 0.002))
        let turn = try leg(1, 1, from: (0.0052, 0.002), to: (0.0052, 0.0035))
        let across = try leg(1, 4, from: (0.0052, 0.0035), to: (0.0052, 0.0143))
        let dock = try leg(4, 5, from: (0.0052, 0.0143), to: (0.0052, 0.0158))
        let crossings = RecallWaterHops.crossings([leave, turn, across, dock], streetMeters: measure)
        #expect(crossings == [DateInterval(start: at(0), end: at(5))])
        // A few seconds' step too short to be a leg between the pull-out and the crossing.
        let pullOut = try leg(0, 0.95, from: (0.0052, 0.0007), to: (0.0052, 0.002))
        #expect(RecallWaterHops.crossings([pullOut, across], streetMeters: measure) == [DateInterval(start: at(0), end: at(4))])
        #expect(RecallWaterHops.isCrossing(start: at(0), end: at(1), in: crossings))
        // A walk on the streets straight off the boat stays a walk.
        let landing = try leg(1, 4, from: (0.0052, 0.0035), to: (0.0012, 0.0143))
        let walk = try leg(4.2, 6, from: (0.0005, 0.0143), to: (0.0005, 0.016))
        #expect(RecallWaterHops.crossings([landing, walk], streetMeters: measure) == [DateInterval(start: at(1), end: at(4))])
        // A short step a quarter of an hour before boarding stays apart.
        let early = try leg(-15, -14, from: (0.0052, 0.0), to: (0.0052, 0.0007))
        #expect(RecallWaterHops.crossings([early, across], streetMeters: measure) == [DateInterval(start: at(1), end: at(4))])
    }

    @Test func aProposedBridgeIsNotLand() throws {
        let base = try street()
        var nodes = base.nodes
        nodes[4] = NetworkNode(id: 4, coordinate: try GeoCoordinate(latitude: 0.005, longitude: 0), tags: [:])
        nodes[5] = NetworkNode(id: 5, coordinate: try GeoCoordinate(latitude: 0.005, longitude: 0.02), tags: [:])
        let network = RoadNetwork(nodes: nodes, ways: base.ways + [NetworkWay(id: 12, nodeIDs: [4, 5], tags: ["highway": "proposed"])],
            restrictions: [], warnings: [])
        let index = RecallWaterHops.StreetIndex(network)
        let measure: (GeoCoordinate) -> Double? = { index.meters(from: $0) }
        // Along the planned bridge's line, out on the water.
        #expect(RecallWaterHops.isWater(try leg(0, 3, from: (0.0052, 0.002), to: (0.0052, 0.012)), streetMeters: measure))
        #expect(RecallWaterHops.streetMeters(from: try GeoCoordinate(latitude: 0.005, longitude: 0.01), in: network) > 500)
    }

    @Test func ferriesAreAskedForAroundLegsOnTheWaterOnce() throws {
        let legs = [try leg(0, 4, from: (0, 0), to: (0, 0.01)), try leg(5, 8, from: (0, 0.01), to: (0.001, 0.02))]
        let areas = OpenStreetMapAreas.ferryAreas(for: legs) { _, _ in false }
        #expect(areas.count == 1 && areas.allSatisfy { $0.ferries && $0.box.contains(legs[1].to) })
        #expect(OpenStreetMapAreas.query(areas[0]).contains("way[\"route\"=\"ferry\"]") && !OpenStreetMapAreas.query(areas[0]).contains("highway"))
        #expect(OpenStreetMapAreas.ferryAreas(for: legs) { _, _ in true }.isEmpty)
    }
}
