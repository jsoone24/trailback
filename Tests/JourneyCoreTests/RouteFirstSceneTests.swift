import Foundation
import Testing
@testable import JourneyCore

/// What the photos' scenes (as a local model read them) may and may not change in the route-first
/// plan. The scenes are made-up readings at made-up times on the flat grid of `RouteFirstTests`.
struct RouteFirstSceneTests {
    typealias Fixture = RouteFirstTests

    static var withScenes: RouteFirstParameters { var parameters = RouteFirstParameters(); parameters.ordersModesByScenes = true; return parameters }
    /// The plan's journeys without the scenes they keep for their parts: what the scenes changed, if anything.
    static func journeys(_ plan: RouteFirstPlan) -> [RouteFirstJourney] { plan.journeys.map { var journey = $0; journey.scenes = []; return journey } }
    static func scenes(_ kind: RouteFirstScene.Kind, at seconds: [Double]) -> [RouteFirstScene] {
        seconds.map { RouteFirstScene(time: Fixture.epoch.addingTimeInterval($0), kind: kind) }
    }

    /// Off the bus, 480 m on foot in six and a half minutes, onto another bus.
    static func walkBetweenRides() -> [TrackObservation] {
        let ride = (0..<6).map { Fixture.photo($0, at: Double($0) * 30, Double($0) * 600, 2) }
        let walk = [(3_120.0, 62.0), (3_240, 122), (3_360, 62), (3_480, 2)].enumerated().map {
            Fixture.photo(10 + $0.offset, at: 150 + Double($0.offset + 1) * 100, $0.element.0, $0.element.1)
        }
        let onward = (1...5).map { Fixture.photo(20 + $0, at: 550 + Double($0) * 30, 3_480 + Double($0) * 600, 2) }
        return ride + walk + onward
    }

    /// 350 m on foot in five minutes, then a ride.
    static func walkThenRide() -> [TrackObservation] {
        let walk = (0..<6).map { Fixture.photo($0, at: Double($0) * 60, Double($0) * 70, 400) }
        let ride = (1...5).map { Fixture.photo(10 + $0, at: 300 + Double($0) * 20, 350 + Double($0) * 500, 400) }
        return walk + ride
    }

    @Test func settingsThatTellARideFromAWalk() {
        let time = Fixture.epoch
        #expect(RouteFirstScene(time: time, setting: "vehicle")?.kind == .insideVehicle)
        #expect(["street", "nature", "water"].allSatisfy { RouteFirstScene(time: time, setting: $0)?.kind == .outdoors })
        // A train seat or a cabin is read on platforms and at gates as often as on the move.
        #expect(["train_or_station", "aircraft_cabin_in_flight", "aircraft_on_ground", "airport", "indoor", "other", ""]
            .allSatisfy { RouteFirstScene(time: time, setting: $0) == nil })
    }

    @Test func oneVehicleSeenOutweighsAFewWindowViewsButNotAWholeWalk() {
        let start = Fixture.epoch, end = Fixture.epoch.addingTimeInterval(600)
        let vehicle = Self.scenes(.insideVehicle, at: [100])
        #expect(RouteFirstJourneys.sceneVote(vehicle + Self.scenes(.outdoors, at: [110, 120, 130, 140]), from: start, to: end) == .insideVehicle)
        #expect(RouteFirstJourneys.sceneVote((vehicle + Self.scenes(.outdoors, at: [110, 120, 130, 140, 150])).sorted { $0.time < $1.time },
            from: start, to: end) == nil)
        #expect(RouteFirstJourneys.sceneVote(Self.scenes(.outdoors, at: [100]), from: start, to: end) == nil)
        #expect(RouteFirstJourneys.sceneVote(Self.scenes(.outdoors, at: [100, 200]), from: start, to: end) == .outdoors)
        // Only the photos taken during the stretch count.
        #expect(RouteFirstJourneys.sceneVote(vehicle + Self.scenes(.outdoors, at: [700, 800]), from: start.addingTimeInterval(650), to: end.addingTimeInterval(600)) == .outdoors)
    }

    @Test func theOpenAirBetweenTwoRidesPutsTheWalkFirst() {
        let points = Self.walkBetweenRides()
        let plain = RouteFirstJourneys.plan(observations: points, visits: [])
        #expect(plain.journeys.count == 3 && plain.journeys[1].mode == .driving && plain.journeys[1].alternateMode == .walking)
        // Two street photos without a position of their own, taken on the way.
        let outdoors = Self.scenes(.outdoors, at: [300, 400])
        let seen = RouteFirstJourneys.plan(observations: points, visits: [], scenes: outdoors, parameters: Self.withScenes)
        #expect(seen.journeys[1].mode == .walking && seen.journeys[1].alternateMode == .driving && seen.journeys[1].comparesModes
            && !seen.journeys[1].modeIsSeen)
        // The rides either side are left as they were, and so is everything with the scenes switched off.
        #expect(seen.journeys.map(\.mode) == [.driving, .walking, .driving])
        #expect(RouteFirstJourneys.plan(observations: points, visits: [], scenes: outdoors) == plain)
    }

    @Test func aVehicleSeenFromInsideHoldsARideButNeverMakesOne() {
        // A slow stretch at the end of a ride with a photo from a car seat stays a walk first.
        let points = Self.walkThenRide()
        let plain = RouteFirstJourneys.plan(observations: points, visits: [])
        #expect(plain.journeys.map(\.mode) == [.walking, .driving] && plain.journeys[0].comparesModes)
        let seen = RouteFirstJourneys.plan(observations: points, visits: [], scenes: Self.scenes(.insideVehicle, at: [120]), parameters: Self.withScenes)
        #expect(Self.journeys(seen) == plain.journeys)
        // Open air agrees with the walk: it stays first, and now the drive must lie nearer beyond side-of-road error.
        let outdoors = RouteFirstJourneys.plan(observations: points, visits: [], scenes: Self.scenes(.outdoors, at: [60, 120]), parameters: Self.withScenes)
        #expect(outdoors.journeys.map(\.mode) == plain.journeys.map(\.mode) && outdoors.journeys[0].modeIsSeen)
        // Between two rides the vehicle went on first already; a car seat seen holds it there.
        let between = Self.walkBetweenRides()
        let held = RouteFirstJourneys.plan(observations: between, visits: [], scenes: Self.scenes(.insideVehicle, at: [300]), parameters: Self.withScenes)
        #expect(held.journeys[1].mode == .driving && held.journeys[1].alternateMode == .walking && held.journeys[1].modeIsSeen)
    }

    @Test func aVehicleSeenBetweenTwoGapsIsNoRide() {
        // A slow stretch with nothing either side to ride on: a photo from a car seat does not make it a drive.
        let slow = (0..<6).map { Fixture.photo($0, at: Double($0) * 300, Double($0) * 120, 400) }
        let plain = RouteFirstJourneys.plan(observations: slow, visits: [])
        let seen = RouteFirstJourneys.plan(observations: slow, visits: [], scenes: Self.scenes(.insideVehicle, at: [600]), parameters: Self.withScenes)
        #expect(plain.journeys.map(\.mode) == [.walking] && Self.journeys(seen) == plain.journeys)
    }

    @Test func scenesNeverOverruleSpeedOrTheOwner() {
        // At 30 m/s nobody walks, whatever the photos show.
        let drive = Fixture.drive(count: 8)
        let outdoors = Self.scenes(.outdoors, at: [20, 40, 60])
        let fast = RouteFirstJourneys.plan(observations: drive, visits: [], scenes: outdoors, parameters: Self.withScenes)
        #expect(fast.journeys.map(\.mode) == [.driving] && fast.journeys[0].alternateMode == nil)
        // The owner said this stretch was walked: a vehicle in a photo changes nothing.
        let points = Self.walkThenRide()
        let hint = RouteFirstModeHint(interval: DateInterval(start: Fixture.epoch, end: Fixture.epoch.addingTimeInterval(300)), mode: .walking)
        let owned = RouteFirstJourneys.plan(observations: points, visits: [], scenes: Self.scenes(.insideVehicle, at: [120]),
            modeHints: [hint], parameters: Self.withScenes)
        #expect(owned.journeys[0].mode == .walking && owned.journeys[0].modeIsOwners && owned.journeys[0].alternateMode == nil)
    }

    @Test func positionsOnTheCarriagewayStillOutvoteAnOpenAirScene() throws {
        // Slow traffic on a motorway with the only path 80 m beside it; the photos are read as taken outdoors.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(0, 0), (30_000, 0)])
        roads.way(2, ["highway": "track"], [(2_000, 80), (28_000, 80)])
        roads.way(3, ["highway": "tertiary"], [(0, 0), (0, 800), (2_000, 800), (2_000, 80)])
        roads.way(4, ["highway": "tertiary"], [(28_000, 80), (28_000, 800), (30_000, 800), (30_000, 0)])
        let points = RouteFirstHonestyTests.slowStretch(meters: 300, seconds: 1_200)
        let outdoors = Self.scenes(.outdoors, at: [400, 700, 1_000])
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], scenes: outdoors, parameters: Self.withScenes)
        #expect(plan.journeys.contains { $0.mode == .walking && $0.comparesModes })
        for journey in plan.journeys {
            let result = try #require(try Self.matched(journey, network: roads.network))
            #expect(result.isConfident && result.mode == .driving && result.route.map { Set($0.wayIDs) } == [1])
        }
    }

    @Test func aSeenWalkThatCannotBeWalkedInTheTimeIsADrive() throws {
        // Read as outdoors, slow overall, but two minutes cover 1200 m along the road: nobody walked that.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 0), (9_000, 0)])
        roads.way(2, ["highway": "footway"], [(0, 30), (9_000, 30)])
        let ride = (0..<6).map { Fixture.photo($0, at: Double($0) * 30, Double($0) * 600, 2) }
        let stretch = [(3_050.0, 300.0), (4_250, 420), (4_300, 600)].enumerated().map {
            Fixture.photo(10 + $0.offset, at: $0.element.1, $0.element.0, 2)
        }
        let onward = (1...5).map { Fixture.photo(20 + $0, at: 750 + Double($0) * 30, 4_300 + Double($0) * 600, 2) }
        let points = ride + stretch + onward
        // Between two rides the speeds put the drive first; the open air puts the walk first, and both are navigated.
        let plain = RouteFirstJourneys.plan(observations: points, visits: [])
        #expect(plain.journeys.contains { $0.mode == .driving && $0.alternateMode == .walking && $0.comparesModes })
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], scenes: Self.scenes(.outdoors, at: [500, 600]), parameters: Self.withScenes)
        #expect(plan.journeys.contains { $0.mode == .walking && $0.alternateMode == .driving && $0.comparesModes && !$0.modeIsSeen })
        #expect(!plan.journeys.contains { $0.mode == .walking && $0.alternateMode == nil })
        // The times still decide: matched with the scenes or without them, every stretch is a drive.
        for (journeys, parameters) in [(plan.journeys, Self.withScenes), (plain.journeys, RouteFirstParameters())] {
            for journey in journeys {
                let result = try #require(try Self.matched(journey, network: roads.network, parameters: parameters))
                #expect(result.mode == .driving)
            }
        }
    }

    @Test func aWalkTheScenesShowIsNotHandedToACarByOneJitteryFix() throws {
        // Off a ride onto a footpath 60 m from the road. Halfway along the walk one fix jumps 150 m ahead
        // in five seconds, then the walk goes on from there; the photos are read as taken in the open air.
        var roads = Fixture.Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(-6_000, 60), (2_000, 60)])
        roads.way(2, ["highway": "footway"], [(0, 60), (0, 0), (2_000, 0)], every: 50)
        let ride = (0..<11).map { Fixture.photo($0, at: Double($0) * 30, -6_000 + Double($0) * 600, 60) }
        var walk = (1...5).map { Fixture.photo(20 + $0, at: 300 + Double($0) * 60, 20 + Double($0) * 60, 2) }
        walk += (0..<5).map { Fixture.photo(30 + $0, at: 605 + Double($0) * 60, 470 + Double($0) * 60, 2) }
        let outdoors = Self.scenes(.outdoors, at: [400, 500, 700, 800])
        /// The confident results from the walk on: their mode and how many photos they hold.
        func kept(_ parameters: RouteFirstParameters, scenes: [RouteFirstScene]) throws -> [(mode: RouteFirstMode, photos: Int)] {
            let plan = RouteFirstJourneys.plan(observations: ride + walk, visits: [], scenes: scenes, parameters: parameters)
            var driver = RouteFirstDriver<String>(plan.journeys, parameters: parameters)
            while !driver.isFinished {
                try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in try RouteFirstMatcher.prepare(network: roads.network, mode: mode) })
            }
            return driver.journeys.filter { $0.start.observation.timestamp >= walk[0].timestamp.addingTimeInterval(-60) }.compactMap { journey in
                driver.results[journey.id].flatMap { $0.isConfident ? ($0.mode, journey.firmPoints.count) : nil }
            }
        }
        // Without scenes a step over in under two minutes is jitter, not a ride (`modeChangeRideSeconds`): the
        // walk is no longer handed to a drive along the road by the speeds alone.
        #expect(try !kept(.init(), scenes: outdoors).contains { $0.mode == .driving && $0.photos > 2 })
        // With them the walk either side of the step stays a walk; at most the jump itself, two photos too
        // far apart to walk, is left to the speeds.
        let seen = try kept(Self.withScenes, scenes: outdoors)
        #expect(seen.contains { $0.mode == .walking } && seen.allSatisfy { $0.mode == .walking || $0.photos == 2 })
    }

    @Test func aPartCutFromASeenJourneyIsSeenOnlyByItsOwnScenes() throws {
        // 350 m on foot in five minutes, read as outdoors in its first two minutes only.
        let points = Self.walkThenRide()
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], scenes: Self.scenes(.outdoors, at: [60, 120]), parameters: Self.withScenes)
        let walk = try #require(plan.journeys.first)
        #expect(walk.mode == .walking && walk.modeIsSeen && walk.scenes.count == 2)
        let early = try #require(walk.between(points[0].id, points[2].id, id: 10))
        let late = try #require(walk.between(points[3].id, points[5].id, id: 11))
        // A part is not seen until its own scenes are voted; then only the part the scenes fall in is.
        #expect(!early.modeIsSeen && !late.modeIsSeen)
        #expect(early.seen(parameters: Self.withScenes).modeIsSeen && early.scenes.count == 2)
        #expect(!late.seen(parameters: Self.withScenes).modeIsSeen && late.scenes.isEmpty)
        // So, too, the parts of a journey cut around one stretch: the order of the modes stays as planned.
        let parts = try #require(walk.split(around: points[2].id, points[3].id, nearbyMeters: 10, firstID: 20)).map { $0.seen(parameters: Self.withScenes) }
        #expect(parts.map(\.modeIsSeen) == [true, false, false])
        #expect(parts.allSatisfy { $0.mode == walk.mode && $0.alternateMode == walk.alternateMode && $0.comparesModes == walk.comparesModes })
    }

    @Test func theSceneThresholdsArePartOfTheParameters() {
        // Retuned, they change the parameters the inputs digest encodes, so stored routes are worked out again.
        let start = Fixture.epoch, end = Fixture.epoch.addingTimeInterval(600)
        let two = Self.scenes(.outdoors, at: [100, 200])
        var stricter = Self.withScenes
        stricter.sceneOutdoorsMinimum = 3
        #expect(RouteFirstJourneys.sceneVote(two, from: start, to: end, parameters: Self.withScenes) == .outdoors)
        #expect(RouteFirstJourneys.sceneVote(two, from: start, to: end, parameters: stricter) == nil)
        #expect(stricter != Self.withScenes)
        var fewer = Self.withScenes
        fewer.sceneOutdoorsPerVehicle = 1
        let mixed = (Self.scenes(.insideVehicle, at: [100]) + Self.scenes(.outdoors, at: [150, 200])).sorted { $0.time < $1.time }
        #expect(RouteFirstJourneys.sceneVote(mixed, from: start, to: end, parameters: Self.withScenes) == .insideVehicle)
        #expect(RouteFirstJourneys.sceneVote(mixed, from: start, to: end, parameters: fewer) == nil)
    }

    static func result(_ mode: RouteFirstMode, failure: RouteFirstResult.Failure? = nil, residual: Double) -> RouteFirstResult {
        var route = RouteFirstResult.Route(geometry: [], wayIDs: [], cumulativeMeters: [], distanceMeters: 500, minimumSeconds: 60,
            viaObservationIDs: [], score: 1, voters: 10, outliers: 0, outOfOrder: 0, lateLegs: 0, photoOrderMeters: 500)
        route.meanResidualMeters = residual
        return RouteFirstResult(journeyID: 0, mode: mode, failure: failure, route: route, placements: [], candidatesScored: 1)
    }

    @Test func aSeenModeHurriedByOneFixIsNotDrawnAsTheOtherMode() {
        let drive = Self.result(.driving, residual: 40)
        func kept(_ walk: RouteFirstResult, _ other: RouteFirstResult = drive, seen: Bool) -> RouteFirstMode? {
            let best = RouteFirstMatcher.preferred([walk, other], comparing: true, seen: seen)
            return best.map { $0.isConfident ? $0.mode : .rail }   // .rail marks "the first, without a confident route"
        }
        // Both confident: the drive must lie nearer by more than side-of-road error once the walk is seen.
        #expect(kept(Self.result(.walking, residual: 50), seen: false) == .driving)
        #expect(kept(Self.result(.walking, residual: 50), seen: true) == .walking)
        #expect(kept(Self.result(.walking, residual: 80), seen: true) == .driving)
        // A walk whose photos disagree with the paths gives way to a confident drive, seen or not.
        #expect(kept(Self.result(.walking, failure: .photosDisagree, residual: 20), seen: true) == .driving)
        // Too fast to walk: the drive stands in unless one fix hurried a walk that fits the photos better.
        #expect(kept(Self.result(.walking, failure: .infeasibleTime, residual: 45), seen: true) == .driving)
        #expect(kept(Self.result(.walking, failure: .infeasibleTime, residual: 40), seen: true) == .driving)
        #expect(kept(Self.result(.walking, failure: .infeasibleTime, residual: 30), seen: true) == .rail)
        #expect(kept(Self.result(.walking, failure: .infeasibleTime, residual: 30), seen: false) == .driving)
        // No way to walk at all: the drive, seen or not.
        #expect(kept(Self.result(.walking, failure: .disconnected, residual: 0), seen: true) == .driving)
    }

    /// The journey in its own mode and, where the plan says the speeds allow another, in that one too,
    /// kept as the driver keeps it.
    static func matched(_ journey: RouteFirstJourney, network: RoadNetwork, parameters: RouteFirstParameters = withScenes) throws -> RouteFirstResult? {
        let results = try ([journey.mode] + (journey.alternateMode.map { [$0] } ?? [])).map { mode in
            try RouteFirstMatcher.match(journey.travelled(by: mode), index: RouteFirstMatcher.index(network: network, mode: mode), parameters: parameters)
        }
        return RouteFirstMatcher.preferred(results, comparing: journey.comparesModes, seen: journey.modeIsSeen, parameters: parameters)
    }
}
