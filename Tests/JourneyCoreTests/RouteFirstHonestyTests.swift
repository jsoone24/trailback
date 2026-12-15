import Foundation
import Testing
@testable import JourneyCore

/// What the route-first matcher must not claim. Every scene is a made-up fixture on the flat grid of
/// `RouteFirstTests`; nothing here is a real place.
struct RouteFirstHonestyTests {
    typealias Fixture = RouteFirstTests

    static func driving(_ roads: Fixture.Roads) throws -> NetworkSnapper.Index {
        try RouteFirstMatcher.index(network: roads.network, mode: .driving)
    }

    // MARK: Mode

    /// A drive at 30 m/s, a slow stretch of `meters` in `seconds` with a photo each minute, then on.
    static func slowStretch(meters: Double, seconds: Double) -> [TrackObservation] {
        let before = Fixture.drive(count: 6)                                   // to 4,000 m at t = 100
        let steps = Int(seconds / 60)
        let slow = (1...steps).map { Fixture.photo(20 + $0, at: 100 + Double($0) * 60, 4_000 + meters * Double($0) / Double(steps), 3) }
        let after = Fixture.drive(from: 4_000 + meters + 600, count: 6, firstNumber: 60, at: 100 + seconds + 20)
        return before + slow + after
    }

    @Test(arguments: [(432.0, 360.0), (300.0, 1_200.0)])
    func slowTrafficOnAMotorwayStaysOnTheMotorway(meters: Double, seconds: Double) throws {
        let points = Self.slowStretch(meters: meters, seconds: seconds)
        let plan = RouteFirstJourneys.plan(observations: points, visits: [])
        let network = Fixture.motorway().network
        var roadMeters = 0.0
        for journey in plan.journeys {
            let result = try #require(try Self.matched(journey, network: network))
            let route = try #require(result.isConfident ? result.route : nil)
            // Never the track beside the carriageway: nobody left the car.
            #expect(result.mode == .driving && Set(route.wayIDs) == [1])
            roadMeters += route.distanceMeters
        }
        #expect(abs(roadMeters - (meters + 3_000 + 600 + 3_000)) < 60)
    }

    /// The journey in its own mode and, where the plan says the speeds allow another, in that one too.
    static func matched(_ journey: RouteFirstJourney, network: RoadNetwork, parameters: RouteFirstParameters = .init()) throws -> RouteFirstResult? {
        let results = try ([journey.mode] + (journey.alternateMode.map { [$0] } ?? [])).map { mode in
            try RouteFirstMatcher.match(journey.travelled(by: mode), index: RouteFirstMatcher.index(network: network, mode: mode), parameters: parameters)
        }
        return RouteFirstMatcher.preferred(results, comparing: journey.comparesModes, parameters: parameters)
    }

    @Test func walkOnAPathAwayFromTheRoadBetweenTwoRidesIsStillAWalk() throws {
        // Off the bus, 480 m along a footpath that leaves the road, onto another bus.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 0), (9_000, 0)])
        roads.way(2, ["highway": "footway"], [(3_000, 0), (3_240, 120), (3_480, 0)], every: 60)
        let ride = (0..<6).map { Fixture.photo($0, at: Double($0) * 30, Double($0) * 600, 2) }                 // to 3,000 m at t = 150
        let walk = [(3_120.0, 62.0), (3_240, 122), (3_360, 62), (3_480, 2)].enumerated().map {
            Fixture.photo(10 + $0.offset, at: 150 + Double($0.offset + 1) * 100, $0.element.0, $0.element.1)
        }
        let onward = (1...5).map { Fixture.photo(20 + $0, at: 550 + Double($0) * 30, 3_480 + Double($0) * 600, 2) }
        let plan = RouteFirstJourneys.plan(observations: ride + walk + onward, visits: [])
        #expect(plan.journeys.count == 3)
        let middle = try #require(try Self.matched(plan.journeys[1], network: roads.network))
        #expect(middle.isConfident && middle.mode == .walking && middle.route.map { Set($0.wayIDs) } == [2])
    }

    /// A journey taken through the driver, as the app and the replay take it.
    static func driven(_ journey: RouteFirstJourney, network: RoadNetwork) throws -> RouteFirstResult? {
        var driver = RouteFirstDriver<String>([journey])
        while !driver.isFinished {
            try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in try RouteFirstMatcher.prepare(network: network, mode: mode) })
        }
        return driver.results[journey.id]
    }

    @Test func aSlowHopThatEndsOnARoadNobodyWalksIsNotDrawnAsAWalkThatStopsShort() throws {
        // Two photos 3.5 km and 46 minutes apart: slow enough to have been walked. The second stands on
        // a motorway; the only footpath ends 180 m from it.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(-500, 0), (4_000, 0)])
        roads.way(2, ["highway": "footway"], [(0, 12), (3_500, 183)], every: 100)
        let points = [Fixture.photo(0, at: 0, 0, 3), Fixture.photo(1, at: 2_760, 3_500, 3)]
        let journey = try Fixture.onlyJourney(points)
        #expect(journey.mode == .walking && journey.alternateMode == .driving)
        // On foot alone the route is taken on trust, and it ends 180 m from the photo.
        let walked = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: roads.network, mode: .walking))
        #expect(walked.isConfident && (walked.route?.endGapMeters ?? 0) > 100)
        // The drive reaches both photos: that is the route kept.
        let kept = try #require(try Self.driven(journey, network: roads.network))
        #expect(kept.isConfident && kept.mode == .driving && kept.route.map { Set($0.wayIDs) } == [1])
        #expect((kept.route?.startGapMeters ?? .infinity) < 10 && (kept.route?.endGapMeters ?? .infinity) < 10)
        // Without a road to the second photo the walk stays, short as it stops.
        var paths = Fixture.Roads()
        paths.way(2, ["highway": "footway"], [(0, 12), (3_500, 183)], every: 100)
        paths.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(-500, 0), (1_000, 0)])
        let onFoot = try #require(try Self.driven(journey, network: paths.network))
        #expect(onFoot.mode == .walking && onFoot.isConfident)
        // And a walk that reaches both photos is not asked about a drive at all.
        var both = Fixture.Roads()
        both.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(-500, 0), (4_000, 0)])
        both.way(2, ["highway": "footway"], [(0, 12), (3_500, 12)], every: 100)
        let near = try #require(try Self.driven(journey, network: both.network))
        #expect(near.mode == .walking && near.isConfident && near.route.map { Set($0.wayIDs) } == [2])
    }

    // MARK: Evidence

    @Test(arguments: [200.0, 340.0])
    func travelThatNeverTouchesTheRoadHasNoConfidentRoute(offset: Double) throws {
        // Along a shore beside a road, 19 m/s, never nearer than `offset` metres.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "primary", "maxspeed": "90"], [(0, 0), (20_000, 0)])
        let points = (0..<9).map { Fixture.photo($0, at: Double($0) * 120, 800 + Double($0) * 2_280, offset) }
        let journey = try Fixture.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: Self.driving(roads))
        #expect(!result.isConfident && result.placements.isEmpty)
    }

    @Test func routeThatNoPhotoBetweenTheAnchorsSupportsIsNotConfident() throws {
        // The anchors are at the road; everything between them is 200 m off it.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "primary", "maxspeed": "90"], [(0, 0), (20_000, 0)])
        let points = (0..<9).map { Fixture.photo($0, at: Double($0) * 120, 800 + Double($0) * 2_280, $0 == 0 || $0 == 8 ? 5 : 200) }
        let result = try RouteFirstMatcher.match(Fixture.onlyJourney(points), index: Self.driving(roads))
        #expect(!result.isConfident && result.failure == .photosDisagree)
    }

    @Test func twoPhotosFarApartAreTheRoadBetweenThemOnTrust() throws {
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "motorway", "maxspeed": "110"], [(0, 0), (301_000, 0)], every: 5_000)
        // A road trip's day: 300 km with no photo on the way is still the road between its ends.
        let far = [Fixture.photo(0, at: 0, 500, 3), Fixture.photo(1, at: 10_800, 300_500, 3)]
        let journeys = RouteFirstJourneys.plan(observations: far, visits: []).journeys
        #expect(!journeys.isEmpty)
        for journey in journeys {
            let result = try RouteFirstMatcher.match(journey, index: Self.driving(roads))
            #expect(result.isConfident && result.evidence == .anchorsOnly)
        }
        // A coach ride of 60 km with no photo on the way is the road between its ends, on trust.
        let coach = [Fixture.photo(0, at: 0, 500, 3), Fixture.photo(1, at: 2_700, 60_500, 3)]
        let ride = try RouteFirstMatcher.match(Fixture.onlyJourney(coach), index: Self.driving(roads))
        #expect(ride.isConfident && ride.evidence == .anchorsOnly)
        // A short hop with nothing between is still navigated, and says that no photo voted.
        let near = [Fixture.photo(0, at: 0, 500, 3), Fixture.photo(1, at: 200, 3_500, 3)]
        let result = try RouteFirstMatcher.match(Fixture.onlyJourney(near), index: Self.driving(roads))
        #expect(result.isConfident && result.route?.supporters == 0 && result.evidence == .anchorsOnly)
    }

    @Test func routeDoesNotStopShortOfItsAnchor() throws {
        // The journey starts 450 m beyond the end of the only road.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 0), (6_000, 0)])
        let points = [Fixture.photo(0, at: 0, -450, 2), Fixture.photo(1, at: 60, 600, 2), Fixture.photo(2, at: 120, 1_600, 2),
                      Fixture.photo(3, at: 180, 2_600, 2), Fixture.photo(4, at: 240, 3_600, 2)]
        let journey = try Fixture.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: Self.driving(roads))
        #expect(!result.isConfident && result.failure == .noNetworkNearAnchor)
        // The part that has roads is offered instead, for the caller to navigate alone.
        #expect(result.reachable?.first == points[1].id && result.reachable?.last == points[4].id)
        // A start a little off the end of the road is reached, and the result says how far short it is.
        var near = points; near[0] = Fixture.photo(0, at: 0, -80, 2)
        let close = try RouteFirstMatcher.match(Fixture.onlyJourney(near), index: Self.driving(roads))
        let route = try #require(close.isConfident ? close.route : nil)
        #expect(abs(route.startGapMeters - 80) < 5 && route.endGapMeters < 5)
        #expect(close.placements.first?.basis == .anchor && abs((close.placements.first?.movedMeters ?? 0) - 80) < 5)
        // Farther off (but within reach) the route still begins at the road's end and says so; the photo
        // is not moved onto it, and the movement that starts with it is still cut from the route's start.
        var far = points; far[0] = Fixture.photo(0, at: 0, -180, 2)
        let distant = try RouteFirstMatcher.match(Fixture.onlyJourney(far), index: Self.driving(roads))
        let gapped = try #require(distant.isConfident ? distant.route : nil)
        let start = try #require(distant.placements.first)
        #expect(abs(gapped.startGapMeters - 180) < 5 && start.basis == .unplaced && start.placed == nil && start.cutMeters == 0)
        let piece = try #require(distant.piece(for: Fixture.movement(Array(far[0...2]))))
        #expect(piece.geometry.first == gapped.geometry.first && abs(piece.distanceMeters - 1_600) < 10)
    }

    // MARK: Short hops only their ends stand behind

    /// A walk between two photos 335 m apart in six minutes, over a fork: way 1 runs south-east 198 m to
    /// the junction, way 2 north-north-east 80 m and east 160 m to the second photo.
    static func fork() -> Fixture.Roads {
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (140, -140)])
        roads.way(2, ["highway": "residential"], [(140, -140), (170, -66), (330, -66)])
        return roads
    }
    static func walked(_ points: [TrackObservation], over roads: Fixture.Roads, parameters: RouteFirstParameters = .init()) throws -> RouteFirstResult {
        let journey = try Fixture.onlyJourney(points, parameters: parameters)
        return try RouteFirstMatcher.match(journey.travelled(by: .walking), index: RouteFirstMatcher.index(network: roads.network, mode: .walking),
            parameters: parameters)
    }

    @Test func aShortHopRoundAForkThatNoPhotoConfirmsIsNotConfident() throws {
        let ends = [Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 360, 330, -60)]
        let result = try Self.walked(ends, over: Self.fork())
        // The road is the network's only way, 1.3 times the line: no wrinkle, but it pivots by 113° where no photo is.
        #expect(!result.isConfident && result.failure == .noEvidence && result.placements.isEmpty)
        let route = try #require(result.route)
        #expect(!RouteFirstRoads.isWrinkle(roadMeters: route.distanceMeters, straightMeters: route.photoOrderMeters))
        // A photo of the second end a few seconds before it is that end again, not a photo on the way.
        let again = [ends[0], Fixture.photo(2, at: 354, 333, -58), ends[1]]
        let repeated = try Self.walked(again, over: Self.fork())
        #expect(!repeated.isConfident && repeated.failure == .noEvidence)
        // Before the pivot test the road was taken on trust.
        var old = RouteFirstParameters(); old.refusesUnconfirmedPivots = false
        #expect(try Self.walked(ends, over: Self.fork(), parameters: old).isConfident)
    }

    @Test func aCoarserAreaDoesNotStandInForAForkTheStreetsRefuse() throws {
        // The main roads of the same place: no fork, a tertiary road 74 m north of the first photo round the block.
        var main = Fixture.Roads()
        main.way(3, ["highway": "tertiary"], [(0, 80), (330, 80), (330, -66)])
        let journey = try Fixture.onlyJourney([Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 360, 330, -60)])
        let networks = ["streets": Self.fork().network, "main": main.network]
        func driven(_ offered: [String]) throws -> RouteFirstResult? {
            var driver = RouteFirstDriver<String>([journey])
            while !driver.isFinished {
                try driver.step(offered: { _, _ in offered }, prepared: { source, mode in
                    try networks[source].map { try RouteFirstMatcher.prepare(network: $0, mode: mode) }
                })
            }
            return driver.results[journey.id]
        }
        // On the main roads alone the way round the block is taken on trust.
        #expect(try driven(["main"])?.isConfident == true)
        // Offered after the streets, it does not stand in for their refusal.
        let kept = try #require(try driven(["streets", "main"]))
        #expect(!kept.isConfident && kept.failure == .noEvidence && kept.pivots)
    }

    @Test func aPhotoNearTheCornerOrAnOrdinaryShapeKeepsTheRoad() throws {
        // A photo 15 m from the junction confirms the way round it.
        let confirmed = [Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 180, 140, -125), Fixture.photo(2, at: 360, 330, -60)]
        let fork = try Self.walked(confirmed, over: Self.fork())
        #expect(fork.isConfident && fork.evidence == .photos)
        // Round a block: a 90° corner is a street corner.
        var block = Fixture.Roads()
        block.way(1, ["highway": "residential"], [(0, 0), (250, 0), (250, 200)])
        let corner = try Self.walked([Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 360, 244, 200)], over: block)
        #expect(corner.isConfident && corner.evidence == .anchorsOnly)
        // A 600 m road over a 500 m line bends by 67°.
        var bend = Fixture.Roads()
        bend.way(1, ["highway": "residential"], [(0, 0), (250, 166), (500, 0)])
        let bent = try Self.walked([Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 480, 500, 6)], over: bend)
        #expect(bent.isConfident && bent.evidence == .anchorsOnly && abs((bent.route?.distanceMeters ?? 0) - 600) < 20)
        // A ride's sharp corner beyond the short hops is the road's own: 2 km on, then 100 m back at 110°.
        var ramp = Fixture.Roads()
        ramp.way(1, ["highway": "primary", "maxspeed": "80"], [(0, 0), (2_000, 0), (1_966, 94)])
        let ride = try RouteFirstMatcher.match(Fixture.onlyJourney([Fixture.photo(0, at: 0, 0, 3), Fixture.photo(1, at: 150, 1_966, 97)]),
            index: Self.driving(ramp))
        #expect(ride.isConfident && ride.evidence == .anchorsOnly)
    }

    @Test func aForkDrawnWithManyNodesPivotsAsOneDrawnWithFew() throws {
        // The fork of `fork()` with a node every 15 m along both ways: no arm reaches the next node 25 m on.
        var dense = Fixture.Roads()
        dense.way(1, ["highway": "residential"], [(0, 0), (140, -140)], every: 15)
        dense.way(2, ["highway": "residential"], [(140, -140), (170, -66), (330, -66)], every: 15)
        let ends = [Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 360, 330, -60)]
        let result = try Self.walked(ends, over: dense)
        #expect(!result.isConfident && result.failure == .noEvidence && result.pivots && result.refusedForShape)
        let line = try #require(result.route?.geometry)
        #expect(line.count > 20 && RouteFirstRoads.pivots(line, photos: ends.map(\.coordinate)))
        // A quarter circle of 80 m radius drawn with a node every 12 m turns 90° over 126 m: no corner.
        let curve = (0...10).map { step -> GeoCoordinate in
            let angle = Double(step) / 10 * Double.pi / 2
            return Fixture.Roads.coordinate(80 * sin(angle), 80 - 80 * cos(angle))
        }
        #expect(!RouteFirstRoads.pivots(curve, photos: [curve[0], curve[10]]))
        // A spike 20 m into a side street and back, shorter than an arm, is still a pivot.
        let spike = [Fixture.Roads.coordinate(0, 0), Fixture.Roads.coordinate(100, 0), Fixture.Roads.coordinate(100, 20),
                     Fixture.Roads.coordinate(100, 0), Fixture.Roads.coordinate(200, 0)]
        #expect(RouteFirstRoads.pivots(spike, photos: [spike[0], spike[4]]))
    }

    @Test func aWalkRefusedForItsShapeIsNotDrawnAsADrive() throws {
        let refused = try Self.walked([Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 360, 330, -60)], over: Self.fork())
        #expect(refused.mode == .walking && refused.refusedForShape && !refused.isConfident)
        var road = Fixture.Roads()
        road.way(1, ["highway": "residential"], [(0, 0), (330, -66)])
        let drive = try RouteFirstMatcher.match(Fixture.onlyJourney([Fixture.photo(0, at: 0, 0, 3), Fixture.photo(1, at: 360, 330, -63)])
            .travelled(by: .driving), index: Self.driving(road))
        #expect(drive.isConfident && drive.mode == .driving)
        // Where the speeds leave both modes open, the drive is neither asked for nor taken in the walk's place.
        #expect(!RouteFirstMatcher.asksAlternate(after: refused, comparing: true))
        #expect(RouteFirstMatcher.preferred([refused, drive], comparing: true)?.mode == .walking)
        // A walk the footpaths do not join at all still gives way to a drive that reaches both ends.
        var cut = Fixture.Roads()
        cut.way(1, ["highway": "residential"], [(0, 0), (120, -20)])
        cut.way(2, ["highway": "residential"], [(220, -40), (330, -66)])
        let disconnected = try Self.walked([Fixture.photo(0, at: 0, 0, 6), Fixture.photo(1, at: 360, 330, -60)], over: cut)
        #expect(!disconnected.isConfident && !disconnected.refusedForShape)
        #expect(RouteFirstMatcher.asksAlternate(after: disconnected, comparing: true))
        #expect(RouteFirstMatcher.preferred([disconnected, drive], comparing: true)?.mode == .driving)
    }

    @Test func aShortRoadIsAWrinkleByItsOwnLength() {
        // A loop of 382 m for a 148 m hop, and a spike of 148 m for a 25 m hop.
        #expect(RouteFirstRoads.isWrinkle(roadMeters: 382, straightMeters: 148))
        #expect(RouteFirstRoads.isWrinkle(roadMeters: 148, straightMeters: 25))
        // Never under 50 m more, and over 300 m lines still 300 m more.
        #expect(!RouteFirstRoads.isWrinkle(roadMeters: 60, straightMeters: 20))
        #expect(!RouteFirstRoads.isWrinkle(roadMeters: 196, straightMeters: 148))
        #expect(!RouteFirstRoads.isWrinkle(roadMeters: 600, straightMeters: 500))
        #expect(!RouteFirstRoads.isWrinkle(roadMeters: 700, straightMeters: 450))
        #expect(RouteFirstRoads.isWrinkle(roadMeters: 1_000, straightMeters: 600))
        // Held to the whole excess, as a stretch between two placed photos is, the loop is no wrinkle.
        #expect(!RouteFirstRoads.isWrinkle(roadMeters: 382, straightMeters: 148, ratio: RouteFirstParameters.confidentWrinkleRatio,
            floor: RouteFirstParameters.wrinkleExcess))
    }

    @Test func aPhotoRecordedWhereARoadPhotoWasMomentsApartStandsWhereItDoes() throws {
        // Three seconds apart at one recorded position: the later photo starts a drawn road, the earlier
        // ends a stay whose centre is 97 m north. Both stand at the road's start.
        let stayed = Fixture.photo(0, at: 0, 0, 0), left = Fixture.photo(1, at: 3, 0, 0), later = Fixture.photo(2, at: 600, 0, 0)
        let observations = Dictionary(uniqueKeysWithValues: [stayed, left, later].map { ($0.id, $0) })
        let centre = Fixture.Roads.coordinate(0, 97), start = Fixture.Roads.coordinate(0, -30)
        let road = [UUID(): RoadPositionAdjustment(observationID: left.id, recorded: left.coordinate, placed: start)]
        let stayID = UUID(), laterID = UUID()
        let stay = [stayID: RoadPositionAdjustment(observationID: stayed.id, recorded: stayed.coordinate, placed: centre),
                    laterID: RoadPositionAdjustment(observationID: later.id, recorded: later.coordinate, placed: centre)]
        let merged = RecallPhotoDisplayPosition.merged(road: road, stay: stay, observations: observations)
        #expect(merged.count == 3 && merged[stayID]?.placed == start)
        // Ten minutes apart the same record is the stay's: it stays at the centre.
        #expect(merged[laterID]?.placed == centre)
    }

    // MARK: Via points

    /// The viewpoint drive of `RouteFirstTests`, with `extra` more photos along the main road.
    static func viewpointDrive(extra: Int, viewpoint: (Double, Double) = (2_003, 590)) -> [TrackObservation] {
        var points = [Fixture.photo(0, at: 0, 200, 2)]
        let half = extra / 2
        for index in 0..<half {                                               // 300 … 1,900 m, by t = 130
            let east = 300 + 1_600 * Double(index + 1) / Double(half + 1)
            points.append(Fixture.photo(1_000 + index, at: (east - 200) / 14, east, 2))
        }
        points.append(Fixture.photo(1, at: 280, viewpoint.0, viewpoint.1))
        for index in 0..<(extra - half) {                                     // 2,100 … 3,900 m
            let east = 2_100 + 1_800 * Double(index + 1) / Double(extra - half + 1)
            points.append(Fixture.photo(2_000 + index, at: 430 + (east - 2_000) / 14, east, 2))
        }
        points.append(Fixture.photo(2, at: 680, 3_998, -900))
        return points
    }

    @Test(arguments: [4, 64, 320])
    func singlePhotoDetourSurvivesHoweverManyPhotosTheJourneyHas(extra: Int) throws {
        let points = Self.viewpointDrive(extra: extra)
        let journey = try Fixture.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: Self.driving(Fixture.viewpointRoads()))
        let route = try #require(result.isConfident ? result.route : nil)
        let viewpoint = try #require(points.first { Fixture.north($0.coordinate) > 500 })
        #expect(route.viaObservationIDs == [viewpoint.id] && abs(route.distanceMeters - 5_880) < 60)
        #expect(result.placements.first { $0.observationID == viewpoint.id }?.basis == .via)
    }

    @Test func viewpointUpAWindingRoadSurvives() throws {
        // 398 m from the main road as the crow flies, 1,270 m up its own road.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 0), (6_000, 0)])
        roads.way(2, ["highway": "unclassified"], [(2_000, 0), (2_300, 130), (1_700, 260), (2_000, 400)], every: 100)
        roads.way(3, ["highway": "tertiary"], [(4_000, 0), (4_000, -1_500)])
        let points = Self.viewpointDrive(extra: 4, viewpoint: (2_002, 398))
        let result = try RouteFirstMatcher.match(Fixture.onlyJourney(points), index: Self.driving(roads))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.viaObservationIDs.count == 1 && abs(route.distanceMeters - (4_700 + 2 * 1_270)) < 80)
    }

    @Test func photoOnASideRoadIsReachedOrTheRouteIsNotConfident() throws {
        // 120 m up the spur and 2 m from it: beyond side-of-road error, on a road of its own.
        let points = Self.viewpointDrive(extra: 4, viewpoint: (2_002, 120))
        let result = try RouteFirstMatcher.match(Fixture.onlyJourney(points), index: Self.driving(Fixture.viewpointRoads()))
        let spur = try #require(points.first { Fixture.north($0.coordinate) > 100 })
        let placed = result.placements.first { $0.observationID == spur.id }
        #expect(!result.isConfident || (placed?.movedMeters ?? 999) < 25)
    }

    @Test func detourThatCannotBeTravelledInItsTimeIsNotDrawn() throws {
        // On foot along the south bank; one position lands on the far bank ten seconds after the one
        // before it. Crossing by the bridge and back is 900 m: not walked in twenty seconds.
        let points = [Fixture.photo(0, at: 0, 100, -3), Fixture.photo(1, at: 100, 200, -3), Fixture.photo(2, at: 190, 290, -3),
                      Fixture.photo(3, at: 200, 300, 163), Fixture.photo(4, at: 210, 310, -3), Fixture.photo(5, at: 300, 400, -3),
                      Fixture.photo(6, at: 400, 500, -3)]
        let journey = try Fixture.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Fixture.riverStreets().network, mode: .walking))
        if let route = result.isConfident ? result.route : nil {
            #expect(route.viaObservationIDs.isEmpty && abs(route.distanceMeters - 400) < 15)
            #expect(result.placements.first { $0.observationID == points[3].id }?.basis == .unplaced)
        }
        // Whatever is drawn, no stretch between two placed photos outruns the mode.
        let placed = result.placements.filter { $0.alongMeters != nil }
        for (a, b) in zip(placed, placed.dropFirst()) {
            let time = try #require(points.first { $0.id == b.observationID }).timestamp
                .timeIntervalSince(try #require(points.first { $0.id == a.observationID }).timestamp)
            #expect((b.alongMeters ?? 0) - (a.alongMeters ?? 0) <= RouteFirstMode.walking.ceilingMetersPerSecond * (time + 20) + 30)
        }
    }

    @Test func loopBetweenTwoPhotosFailsOnThatStretchAndTheRestIsKept() throws {
        // The road is broken for 300 m between two photos; the only way on is 6.3 km round.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "primary", "maxspeed": "80"], [(0, 0), (3_000, 0)])
        roads.way(2, ["highway": "primary", "maxspeed": "80"], [(3_300, 0), (6_000, 0)])
        roads.way(3, ["highway": "tertiary"], [(3_000, 0), (3_000, 3_000), (3_300, 3_000), (3_300, 0)])
        let points = [Fixture.photo(0, at: 0, 500, 3), Fixture.photo(1, at: 60, 1_500, 3), Fixture.photo(2, at: 150, 2_990, 3),
                      Fixture.photo(3, at: 600, 3_310, 3), Fixture.photo(4, at: 660, 4_300, 3), Fixture.photo(5, at: 720, 5_300, 3)]
        var whole = RouteFirstParameters(); whole.splitsAtModeChange = false
        let journey = try Fixture.onlyJourney(points, parameters: whole)
        let index = try Self.driving(roads)
        let result = try RouteFirstMatcher.match(journey, index: index)
        #expect(result.failure == .wrinkle && result.placements.isEmpty)
        let leg = try #require(result.brokenLeg)
        #expect(leg.first == points[2].id && leg.last == points[3].id)
        let parts = try #require(journey.split(around: leg.first, leg.last, nearbyMeters: whole.nearbyMeters, firstID: 10))
        #expect(parts.map(\.points.count) == [3, 2, 3] && parts.map(\.id) == [10, 11, 12])
        let results = try parts.map { try RouteFirstMatcher.match($0, index: index) }
        #expect(results.map(\.isConfident) == [true, false, true] && results[1].failure == .wrinkle)
        #expect(abs((results[0].route?.distanceMeters ?? 0) - 2_490) < 20 && abs((results[2].route?.distanceMeters ?? 0) - 1_990) < 20)
        // The stretch alone cannot be cut any smaller.
        #expect(parts[1].split(around: leg.first, leg.last, nearbyMeters: whole.nearbyMeters, firstID: 20) == nil)
    }

    @Test func photoTheRouteCannotReachNamesTheStretchAroundIt() throws {
        // A one-way ring: the last photo is 300 m behind the one before it, 13.7 km round by road.
        var ring = Fixture.Roads()
        ring.way(1, ["highway": "primary", "oneway": "yes", "maxspeed": "80"], [(0, 0), (5_000, 0), (5_000, 2_000), (0, 2_000), (0, 0)])
        let points = [Fixture.photo(0, at: 0, 500, 3), Fixture.photo(1, at: 60, 1_500, 3), Fixture.photo(2, at: 150, 3_000, 3),
                      Fixture.photo(3, at: 600, 2_700, 3)]
        var whole = RouteFirstParameters(); whole.splitsAtModeChange = false
        let journey = try Fixture.onlyJourney(points, parameters: whole)
        let index = try Self.driving(ring)
        let result = try RouteFirstMatcher.match(journey, index: index)
        // No route both passes the third photo and ends at the fourth without the loop.
        #expect(result.failure == .photosDisagree && result.placements.isEmpty)
        let leg = try #require(result.brokenLeg)
        #expect(leg.first == points[1].id && leg.last == points[3].id)
        let parts = try #require(journey.split(around: leg.first, leg.last, nearbyMeters: whole.nearbyMeters, firstID: 10))
        let results = try parts.map { try RouteFirstMatcher.match($0, index: index) }
        #expect(parts.map(\.points.count) == [2, 3] && results.map(\.isConfident) == [true, false])
    }

    @Test func stretchNoModeCoversInItsTimeFailsAndIsNamed() throws {
        // On foot along a street; two positions 150 m apart are stamped four seconds apart.
        let points = [Fixture.photo(0, at: 0, 100, -3), Fixture.photo(1, at: 100, 200, -3), Fixture.photo(2, at: 200, 300, -3),
                      Fixture.photo(3, at: 204, 450, -3), Fixture.photo(4, at: 300, 550, -3), Fixture.photo(5, at: 400, 650, -3)]
        let journey = try Fixture.onlyJourney(points)
        #expect(journey.mode == .walking)
        let index = try RouteFirstMatcher.index(network: Fixture.riverStreets().network, mode: .walking)
        let result = try RouteFirstMatcher.match(journey, index: index)
        #expect(result.failure == .infeasibleTime && result.brokenLeg?.first == points[2].id && result.brokenLeg?.last == points[3].id)
        let parts = try #require(journey.split(around: points[2].id, points[3].id, nearbyMeters: 100, firstID: 1))
        let confident = try parts.map { try RouteFirstMatcher.match($0, index: index).isConfident }
        #expect(confident == [true, false, true])
    }

    // MARK: Weak positions and stays

    @Test func quickOutAndBackByCarIsTravelNotPingPong() throws {
        // Past the turning, 600 m on in 50 s, back at the turning 50 s later, then down the side road.
        let points = [Fixture.photo(0, at: 0, 200, 2), Fixture.photo(1, at: 150, 2_500, 2), Fixture.photo(2, at: 250, 4_000, 2),
                      Fixture.photo(3, at: 300, 4_600, 2), Fixture.photo(4, at: 350, 4_004, 2), Fixture.photo(5, at: 450, 3_998, -900)]
        #expect(Fixture.rules(points).isEmpty)
        let result = try RouteFirstMatcher.match(Fixture.onlyJourney(points), index: Self.driving(Fixture.viewpointRoads()))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(abs(route.distanceMeters - (4_700 + 1_200)) < 60)
        #expect((result.placements.first { $0.observationID == points[3].id }?.movedMeters ?? 999) < 10)
    }

    @Test func stopReachedByAFasterRoadThanTheOnePhotographedBeforeItIsKept() {
        // Two photos in town at 10 m/s, nine minutes of motorway unphotographed, ten minutes at one
        // place, then a photo 1 km on 40 s after leaving.
        let town = [Fixture.photo(0, at: 0, 0, 3), Fixture.photo(1, at: 60, 600, 3)]
        let stop = [0.0, 200, 400, 600].enumerated().map { Fixture.photo(10 + $0.offset, at: 600 + $0.element, 16_260 + Double($0.offset) * 4, 3) }
        let after = [Fixture.photo(20, at: 1_240, 17_260, 3)]
        let plan = RouteFirstJourneys.plan(observations: town + stop + after, visits: [Fixture.visit(stop)])
        #expect(plan.rejectedStays.isEmpty && plan.stays.count == 1)
        // The same stop with nothing photographed for half an hour before it, left at 25 m/s and then
        // slow in the next town: pulling away fast is not a kept fix.
        let late = stop.map { Fixture.photo(30 + Int($0.timestamp.timeIntervalSince(Fixture.epoch)), at: $0.timestamp.timeIntervalSince(Fixture.epoch) + 1_800,
                                            Fixture.east($0.coordinate), 3) }
        let onward = [Fixture.photo(20, at: 3_040, 17_260, 3), Fixture.photo(21, at: 3_100, 17_860, 3)]
        let quiet = RouteFirstJourneys.plan(observations: town + late + onward, visits: [Fixture.visit(late)])
        #expect(quiet.rejectedStays.isEmpty && quiet.stays.count == 1)
    }

    // MARK: Cutting back and sharing

    @Test func movementWhoseBoundaryPhotoIsNotPlacedStillGetsItsSlice() throws {
        var points = Fixture.drive(count: 10)
        // An inferred position (never placed) and a firm one 140 m off the road (not placed either).
        points[3] = Fixture.photo(3, at: 60, 2_800, 3, origin: .automaticPhotoPlace)
        points[6] = Fixture.photo(6, at: 120, 4_600, 143)
        var parameters = RouteFirstParameters(); parameters.viaStrongMeters = 5_000
        let journey = try Fixture.onlyJourney(points, parameters: parameters)
        let result = try RouteFirstMatcher.match(journey, index: Self.driving(Fixture.motorway()), parameters: parameters)
        let route = try #require(result.isConfident ? result.route : nil)
        #expect([points[3], points[6]].allSatisfy { point in result.placements.first { $0.observationID == point.id }?.basis == .unplaced })
        let fragments = [Array(points[0...3]), Array(points[3...6]), Array(points[6...9])].map(Fixture.movement)
        let pieces = fragments.compactMap { result.piece(for: $0) }
        #expect(pieces.count == 3)
        #expect(abs(pieces.reduce(0) { $0 + $1.distanceMeters } - route.distanceMeters) < 1)
        for (before, after) in zip(pieces, pieces.dropFirst()) { #expect(before.geometry.last == after.geometry.first) }
        // The cut falls where the photo's time does: 60 s of 180 s along 5,400 m.
        #expect(abs(pieces[0].distanceMeters - 1_800) < 30 && abs(pieces[1].distanceMeters - 1_800) < 30)
        // The unplaced photos themselves are not moved.
        #expect(pieces[1].placements.first?.placed == nil && pieces[1].placements.first?.recorded == points[3].coordinate)
    }

    @Test func nextJourneyStartsWhereTheOneBeforeItEnded() throws {
        // A walk along a side street to a road, then a ride along the road. Left to itself the ride
        // starts on the road beside the last walking photo, 20 m from where the walk ended.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 400), (345, 400), (6_000, 400)])
        roads.way(2, ["highway": "residential"], [(0, 380), (345, 380), (345, 400)], every: 50)
        let walk = (0..<6).map { Fixture.photo($0, at: Double($0) * 60, Double($0) * 70, 383) }
        let ride = (1...5).map { Fixture.photo(10 + $0, at: 300 + Double($0) * 20, 350 + Double($0) * 500, 402) }
        let plan = RouteFirstJourneys.plan(observations: walk + ride, visits: [])
        #expect(plan.journeys.map(\.mode) == [.walking, .driving])
        let first = try RouteFirstMatcher.match(plan.journeys[0], index: RouteFirstMatcher.index(network: roads.network, mode: .walking))
        let end = try #require(first.isConfident ? first.placements.last?.placed : nil)
        let second = try RouteFirstMatcher.match(plan.journeys[1], index: Self.driving(roads), fixedStart: end)
        let start = try #require(second.isConfident ? second.placements.first?.placed : nil)
        #expect(Fixture.meters(start, end) < 1)
        let alone = try RouteFirstMatcher.match(plan.journeys[1], index: Self.driving(roads))
        #expect(Fixture.meters(try #require(alone.placements.first?.placed), end) > 15)
        // The other way round: the walk can be asked to end where the ride had to begin.
        let rideStart = try #require(alone.placements.first?.placed)
        let again = try RouteFirstMatcher.match(plan.journeys[0], index: RouteFirstMatcher.index(network: roads.network, mode: .walking),
            fixedStart: first.placements.first?.placed, fixedEnd: rideStart)
        let walkEnd = try #require(again.isConfident ? again.placements.last?.placed : nil)
        #expect(Fixture.meters(walkEnd, rideStart) < 1)
        #expect(again.placements.first?.placed == first.placements.first?.placed)
        // Where this mode cannot start from that point, the start is found afresh.
        var footpath = roads
        footpath.ways[1] = NetworkWay(id: 2, nodeIDs: footpath.ways[1].nodeIDs, tags: ["highway": "footway"])
        let apart = try RouteFirstMatcher.match(plan.journeys[1], index: Self.driving(footpath), fixedStart: end)
        #expect(apart.isConfident && apart.placements.first?.placed == alone.placements.first?.placed)
    }
}

/// Coarse photo fixes jump a few hundred metres inside a walk: one fast step there is not a ride, and
/// a walk whose footpaths are not joined is not driven instead.
struct RouteFirstWalkModeTests {
    typealias Fixture = RouteFirstTests

    /// A stay, one 518 m step in 77 s, sixteen positions jittering 80 m either side of a slow walk over
    /// 15 minutes, and a stay.
    static func jitteryWalk() -> (points: [TrackObservation], visits: [VisitCandidate]) {
        let first = [0.0, 150, 300].enumerated().map { Fixture.photo($0.offset, at: $0.element, 0, 0) }
        let jump = Fixture.photo(10, at: 377, 518, 0)
        let walk = (1...16).map { Fixture.photo(10 + $0, at: 377 + Double($0) * 56, 518 + Double($0) * 20, $0 % 2 == 0 ? 80 : -80) }
        let end = walk[walk.count - 1]
        let last = [150.0, 300].enumerated().map { Fixture.photo(40 + $0.offset, at: end.timestamp.timeIntervalSince(Fixture.epoch) + $0.element, 838, 80) }
        return (first + [jump] + walk + last, [Fixture.visit(first), Fixture.visit([end] + last)])
    }

    @Test func oneFastStepBetweenCoarseFixesIsPartOfTheWalk() {
        let (points, visits) = Self.jitteryWalk()
        let plan = RouteFirstJourneys.plan(observations: points, visits: visits)
        #expect(plan.journeys.count == 1)
        #expect(plan.journeys.first?.mode == .walking)
        #expect(plan.journeys.first?.start.kind == .stay && plan.journeys.first?.end.kind == .stay)
        // Every position, the fast step's two ends included, lies in the one walk.
        let walks = RouteFirstJourneys.walkedSteps(points)
        #expect(Set(points.compactMap { walks[$0.id] }).count == 1 && points.allSatisfy { walks[$0.id] != nil })
        // A place guessed for a photo is weak and in no walk, unless the owner trusts it, as in `plan`.
        let guessed = points.map { $0.id == points[8].id ? Fixture.photo(15, at: $0.timestamp.timeIntervalSince(Fixture.epoch),
            518 + 5 * 20, -80, origin: .automaticPhotoPlace) : $0 }
        #expect(RouteFirstJourneys.walkedSteps(guessed)[points[8].id] == nil)
        #expect(RouteFirstJourneys.walkedSteps(guessed, exempt: [points[8].id])[points[8].id] == walks[points[0].id])
        // Judged by length alone, the step was a ride.
        var lengthOnly = RouteFirstParameters()
        lengthOnly.modeChangeRideSeconds = 0
        #expect(RouteFirstJourneys.plan(observations: points, visits: visits, parameters: lengthOnly).journeys.map(\.mode) == [.driving, .walking])
    }

    @Test func aFourMinuteTaxiBetweenTwoWalksIsStillARide() {
        let before = (0..<6).map { Fixture.photo($0, at: Double($0) * 60, Double($0) * 70, 0) }          // 350 m in 5 min
        let taxi = (1...2).map { Fixture.photo(10 + $0, at: 300 + Double($0) * 120, 350 + Double($0) * 600, 0) }  // 1.2 km in 4 min
        let after = (1...6).map { Fixture.photo(20 + $0, at: 540 + Double($0) * 60, 1_550 + Double($0) * 70, 0) }
        let points = before + taxi + after
        let plan = RouteFirstJourneys.plan(observations: points, visits: [])
        #expect(plan.journeys.map(\.mode) == [.walking, .driving, .walking])
        #expect(plan.journeys.count == 3 && plan.journeys[1].start.kind == .modeChange && plan.journeys[1].end.kind == .modeChange)
        // The taxi's ends lie in two different walks, and its steps in none.
        let walks = RouteFirstJourneys.walkedSteps(points)
        #expect(walks[before[5].id] != nil && walks[after[0].id] != nil && walks[before[5].id] != walks[after[0].id])
        #expect(walks[taxi[0].id] == nil)
    }

    @Test func aFastHopInsideAWalkOpensAsAWalk() {
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 205, seconds: 5, walkable: false, gap: false,
            inWalk: true) == .walking)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 205, seconds: 5, walkable: false, gap: false) == .road)
        // A vehicle in its photos, or a trip the owner walked nowhere on, still opens it as a drive.
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: ["vehicle"], meters: 205, seconds: 5, walkable: false, gap: false,
            inWalk: true) == .road)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 205, seconds: 5, walkable: false, gap: false,
            unused: [.walking], inWalk: true) == .road)
        // The plan tries such a hop on foot too.
        let hop = [Fixture.photo(0, at: 0, 0, 0), Fixture.photo(1, at: 5, 205, 0)]
        guard case .tasks(let tasks) = RecallRoadRoutingPlan.outcome(Fixture.movement(hop), points: hop, selected: nil, taxiing: false, inWalk: true) else {
            Issue.record("no tasks"); return
        }
        #expect(Set(tasks.map(\.mode)) == [.walking, .driving])
        guard case .tasks(let alone) = RecallRoadRoutingPlan.outcome(Fixture.movement(hop), points: hop, selected: nil, taxiing: false) else {
            Issue.record("no tasks"); return
        }
        #expect(alone.map(\.mode) == [.driving])
    }

    /// A road nobody may walk 40 m south of two footpaths that do not meet, and a slow walk along them.
    static func disconnectedFootpaths() -> (network: RoadNetwork, journey: RouteFirstJourney)? {
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "primary", "foot": "no", "maxspeed": "50"], [(0, 0), (1_000, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(100, 40), (420, 40)], every: 50)
        roads.way(3, ["highway": "footway"], [(580, 40), (900, 40)], every: 50)
        let points = (0..<8).map { Fixture.photo($0, at: Double($0) * 180, 150 + Double($0) * 100, 40) }
        let plan = RouteFirstJourneys.plan(observations: points, visits: [])
        guard plan.journeys.count == 1, let journey = plan.journeys.first else { return nil }
        return (roads.network, journey)
    }

    @Test func aWalkWhoseFootpathsDoNotMeetIsNotDrivenInstead() throws {
        let (network, journey) = try #require(Self.disconnectedFootpaths())
        #expect(journey.mode == .walking && journey.alternateMode == .driving)
        func results(_ parameters: RouteFirstParameters) throws -> [RouteFirstResult] {
            var driver = RouteFirstDriver<String>([journey], parameters: parameters)
            while !driver.isFinished {
                try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in try RouteFirstMatcher.prepare(network: network, mode: mode) })
            }
            return Array(driver.results.values)
        }
        // No confident drive anywhere on the walk: it falls back on the photo order, as a failed walk.
        let kept = try results(.init())
        #expect(kept.allSatisfy { !($0.isConfident && $0.mode == .driving) })
        #expect(kept.contains { $0.mode == .walking && !$0.isConfident && [.disconnected, .noNetworkNearAnchor].contains($0.failure) })
        // Before, the confident drive took the walk's place.
        var old = RouteFirstParameters()
        old.keepsFailedWalks = false
        #expect(try results(old).contains { $0.isConfident && $0.mode == .driving })
    }

    /// A ride through the driver over `network`, every journey of it, and the result of each final journey.
    static func driven(_ journeys: [RouteFirstJourney], network: RoadNetwork,
                       parameters: RouteFirstParameters = .init()) throws -> [(journey: RouteFirstJourney, result: RouteFirstResult?)] {
        var driver = RouteFirstDriver<String>(journeys, parameters: parameters)
        while !driver.isFinished {
            try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in try RouteFirstMatcher.prepare(network: network, mode: mode) })
        }
        return driver.journeys.map { ($0, driver.results[$0.id]) }
    }

    @Test func aSlowStretchBetweenTwoRidesIsStillDriven() throws {
        let points = RouteFirstHonestyTests.slowStretch(meters: 300, seconds: 600)
        let plan = RouteFirstJourneys.plan(observations: points, visits: [])
        let slow = try #require(plan.journeys.first { $0.start.kind == .modeChange && $0.end.kind == .modeChange })
        #expect(slow.mode == .driving && slow.alternateMode == .walking && slow.comparesModes && !slow.isPlannedWalk)
        // Only the motorway, which nobody may walk, near the photos: walking finds no way at all.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(0, 0), (30_000, 0)])
        roads.way(2, ["highway": "footway"], [(0, 3_000), (1_000, 3_000)], every: 100)
        let walking = try RouteFirstMatcher.match(slow.travelled(by: .walking), index: RouteFirstMatcher.index(network: roads.network, mode: .walking))
        #expect(!walking.isConfident)
        // Through the driver, as the app takes it, with failed walks kept: the queue is still driven.
        #expect(RouteFirstParameters().keepsFailedWalks)
        let results = try Self.driven(plan.journeys, network: roads.network)
        let queue = try #require(results.first { $0.journey.start.observation.id == slow.start.observation.id })
        #expect(queue.result?.isConfident == true && queue.result?.mode == .driving)
        // Nor is any of its positions read as a walk for the hops the plan asks directions for.
        let walks = RouteFirstJourneys.walkedSteps(points)
        #expect(slow.points.allSatisfy { walks[$0.id] == nil })
        // A stay inside it would cut it into walks, as it cuts the plan's journeys.
        let inner = slow.points.dropFirst().dropLast().map(\.id)
        let stayed = RouteFirstJourneys.walkedSteps(points, stays: Set(inner))
        #expect(inner.allSatisfy { stayed[$0] != nil })
    }

    /// A ride of 3 km in 150 s along a road nobody may walk, then a slow walk of 21 minutes 40 m north of
    /// it along two footpaths that do not meet.
    static func rideThenWalkOnDisconnectedFootpaths() -> (network: RoadNetwork, points: [TrackObservation], walkStart: TrackObservation) {
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "primary", "foot": "no", "maxspeed": "80"], [(-3_000, 0), (1_000, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(100, 40), (420, 40)], every: 50)
        roads.way(3, ["highway": "footway"], [(580, 40), (900, 40)], every: 50)
        let ride = (0...5).map { Fixture.photo($0, at: Double($0) * 30, -3_000 + Double($0) * 600, 0) }
        let walk = (1...7).map { Fixture.photo(10 + $0, at: 150 + Double($0) * 180, 150 + Double($0 - 1) * 110, 40) }
        return (roads.network, ride + walk, ride[ride.count - 1])
    }

    @Test func aWalkAtOneEndOfARideWhoseFootpathsDoNotMeetIsNotDrivenInstead() throws {
        let (network, points, walkStart) = Self.rideThenWalkOnDisconnectedFootpaths()
        let plan = RouteFirstJourneys.plan(observations: points, visits: [])
        let walk = try #require(plan.journeys.first { $0.start.observation.id == walkStart.id })
        // The speeds leave it open whether the ride went on: both ways are navigated, a walk first.
        #expect(walk.start.kind == .modeChange && walk.mode == .walking && walk.alternateMode == .driving && walk.comparesModes)
        #expect(walk.isPlannedWalk)
        func onTheWalk(_ parameters: RouteFirstParameters) throws -> [RouteFirstResult] {
            try Self.driven(plan.journeys, network: network, parameters: parameters)
                .filter { $0.journey.start.observation.timestamp >= walkStart.timestamp }.compactMap(\.result)
        }
        // The photos cannot choose between a walk that was not found and a road beside it: the stretch
        // keeps its failed walk and falls back on the photo order.
        let kept = try onTheWalk(.init())
        #expect(kept.allSatisfy { !($0.isConfident && $0.mode == .driving) })
        #expect(kept.contains { $0.mode == .walking && !$0.isConfident && [.disconnected, .noNetworkNearAnchor].contains($0.failure) })
        // Before, the road took the walk's place.
        var old = RouteFirstParameters()
        old.keepsFailedWalks = false
        #expect(try onTheWalk(old).contains { $0.isConfident && $0.mode == .driving })
    }
}
