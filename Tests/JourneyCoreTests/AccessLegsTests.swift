import Foundation
import Testing
@testable import JourneyCore

/// Walks at the ends of a vehicle leg (`AccessLegs`), on made-up roads on a flat grid at the equator, in
/// metres east and north of (0, 0). Nothing here is a real place; every position is a synthetic fixture.
struct AccessLegsTests {
    typealias Roads = RouteFirstTests.Roads
    static func at(_ east: Double, _ north: Double) -> GeoCoordinate { Roads.coordinate(east, north) }

    /// A street along north = 0 from 0 to 3 km, and a footpath from it at 2 km up 200 m and then 200 m east:
    /// a square no car may enter.
    static func square() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (3_000, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(2_000, 0), (2_000, 200), (2_200, 200)], every: 50)
        return roads
    }

    static func plan(_ roads: Roads, from: GeoCoordinate, to: GeoCoordinate, seconds: Double, snap: Double = 100,
                     walks: (start: Bool, end: Bool) = (true, true), forcing: Bool = false) throws -> AccessLegs.Outcome {
        let index = try NetworkSnapper.Index(network: roads.network, mode: .driving, selection: .componentCoverage)
        let navigator = try RoadRouter.Navigator(network: index.indexedNetwork, mode: .driving)
        return try AccessLegs.plan(vehicleIndex: index, vehicleNavigator: navigator, from: from, to: to, availableSeconds: seconds,
            vehicleSnapMeters: snap, walks: walks, forcing: forcing)
    }

    @Test func aDriveEndingOffTheRoadEndsWithAWalk() throws {
        // The end photo is 3 m from the footpath and 203 m from the street.
        let outcome = try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 1_200)
        let plan = try #require(outcome.plan)
        #expect(plan.startWalk.isEmpty && plan.startWalkMeters == 0)
        #expect(abs(plan.driveMeters - 2_000) < 5)
        #expect(abs(plan.endWalkMeters - 303) < 5)
        #expect(plan.endWalk.count >= 3)
        #expect(GeoMath.distance(plan.endWalk.first!, Self.at(2_000, 0)) < 1)
        #expect(plan.endWalk.last == Self.at(2_100, 203))
        #expect(plan.seconds <= 1_220)
        // The line runs walk-free from the start, along the street, then on foot to the photo.
        #expect(GeoMath.distance(plan.geometry.first!, Self.at(0, 0)) < 1 && plan.geometry.last == Self.at(2_100, 203))
    }

    @Test func tooLittleTimeLeavesTheHopUnfit() throws {
        let outcome = try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 200)
        #expect(outcome == .unfit)
    }

    @Test func anEndWithinTheWideSnapButFarFromTheRoadStillWalks() throws {
        // A 250 m reach would join the street 203 m away; the footpath 3 m away wins.
        let plan = try #require(try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 1_200, snap: 250).plan)
        #expect(abs(plan.endWalkMeters - 303) < 5)
    }

    @Test func anEndBesideTheStreetNeedsNoWalk() throws {
        // 20 m from the street and 20 m from the footpath: the vehicle's road reaches it.
        let outcome = try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(1_980, 20), seconds: 1_200)
        #expect(outcome == .notWanted)
    }

    @Test func anEndDeepInsideASiteIsLeftToTheFaintJoin() throws {
        // The footpath runs 700 m into the site before it meets the street: farther than a walk is looked for.
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (3_000, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(2_000, 0), (2_000, 700)], every: 50)
        let outcome = try Self.plan(roads, from: Self.at(0, 0), to: Self.at(2_003, 700), seconds: 3_600)
        #expect(outcome == .unfit)
    }

    @Test func anAreaWithoutFootpathsFallsThrough() throws {
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (3_000, 0)], every: 100)
        // 120 m from the street, the only way near: the street reaches it, no walk is wanted.
        #expect(try Self.plan(roads, from: Self.at(0, 0), to: Self.at(2_000, 120), seconds: 3_600) == .notWanted)
        // 200 m from it: neither on foot nor by car does this area reach the photo, so it cannot tell.
        #expect(try Self.plan(roads, from: Self.at(0, 0), to: Self.at(2_000, 200), seconds: 3_600) == .notReached)
    }

    @Test func anAreaThatStopsShortOfAnEndLeavesItToAnotherArea() throws {
        // The square's footpath is cut off from this area: it holds the street only, which ends 900 m short
        // of the end photo, so it says nothing of the walk there; the area with the footpath walks it.
        var cut = Roads()
        cut.way(1, ["highway": "residential"], [(0, 0), (1_200, 0)], every: 100)
        #expect(try Self.plan(cut, from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 1_200) == .notReached)
        #expect(try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 1_200).plan != nil)
    }

    @Test func aLongDriveDoesNotWidenWhatCountsAsReachingAnEnd() throws {
        // A hop over 5 km joins a plain end up to 500 m from the road; an area whose street passes 300 m
        // from the end photo, with no footpath near it, still does not reach that end.
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (6_000, 0)], every: 100)
        #expect(try Self.plan(roads, from: Self.at(0, 0), to: Self.at(5_500, 300), seconds: 3_600, snap: 500) == .notReached)
        // 120 m from it, the street reaches the photo at any hop length.
        #expect(try Self.plan(roads, from: Self.at(0, 0), to: Self.at(5_500, 120), seconds: 3_600, snap: 500) == .notWanted)
    }

    @Test func nobodyBoardsOnAMotorway() throws {
        // The footpath crosses a motorway after 100 m and meets a street after 300 m: the walk goes to the street.
        var roads = Roads()
        roads.way(1, ["highway": "motorway"], [(0, 100), (3_000, 100)], every: 100)
        roads.way(2, ["highway": "residential"], [(0, -100), (3_000, -100)], every: 100)
        roads.way(3, ["highway": "footway"], [(2_000, 200), (2_000, 100), (2_000, -100)], every: 50)
        roads.way(4, ["highway": "residential"], [(0, -100), (0, 100)], every: 50)
        let plan = try #require(try Self.plan(roads, from: Self.at(500, -100), to: Self.at(2_003, 200), seconds: 1_800).plan)
        #expect(abs(plan.endWalkMeters - 303) < 5)
        #expect(GeoMath.distance(plan.endWalk.first!, Self.at(2_000, -100)) < 1)
    }

    @Test func aShortWalkIsNotDrawnAsALeg() throws {
        // The footpath meets the street after 40 m: walked, timed, but left to the faint join.
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (3_000, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(2_000, 0), (2_000, 40), (2_400, 40)], every: 50)
        let plan = try #require(try Self.plan(roads, from: Self.at(0, 0), to: Self.at(2_000, 43), seconds: 1_200, forcing: true).plan)
        #expect(plan.endWalk.isEmpty && plan.endWalkMeters > 0 && plan.endWalkMeters < AccessLegs.shortestLegMeters)
    }

    @Test func aWalkThenRideIsTooFastForAWalkOnlyWhenLongAndQuick() {
        #expect(AccessLegs.isTooFastForAWalk(meters: 2_800, seconds: 1_200))
        #expect(!AccessLegs.isTooFastForAWalk(meters: 450, seconds: 1_200))
        #expect(!AccessLegs.isTooFastForAWalk(meters: 1_500, seconds: 1_200))
    }

    // MARK: Route-first

    static func journey(_ points: [TrackObservation], owner: TravelMode? = nil) throws -> RouteFirstJourney {
        let hints = owner.map { [RouteFirstModeHint(interval: DateInterval(start: points[0].timestamp, end: points[points.count - 1].timestamp), mode: $0)] } ?? []
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], modeHints: hints)
        return try #require(plan.journeys.count == 1 ? plan.journeys.first : nil)
    }

    @Test func theOwnersRideWalksFromTheKerbToThePhoto() throws {
        let points = [RouteFirstTests.photo(0, at: 0, 0, 0), RouteFirstTests.photo(1, at: 1_200, 2_100, 203)]
        let journey = try Self.journey(points, owner: .road)
        #expect(journey.mode == .driving && journey.modeIsOwners)
        let prepared = try RouteFirstMatcher.prepare(network: Self.square().network, mode: .driving)
        let result = try RouteFirstMatcher.match(journey, prepared: prepared)
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.accessStartMeters == 0 && abs(route.accessEndMeters - 303) < 5)
        #expect(route.geometry.last == Self.at(2_100, 203) && route.endGapMeters < 1)
        #expect(route.wayIDs.count == route.geometry.count - 1 && route.wayIDs.suffix(2).allSatisfy { $0 == 0 })
        let end = try #require(result.placements.first { $0.observationID == points[1].id })
        #expect(end.basis == .anchor && end.placed == Self.at(2_100, 203) && end.cutMeters == route.distanceMeters)
        // The movement's slice carries the walk, for the itinerary.
        let movement = RouteFirstTests.movement(points)
        let piece = try #require(result.piece(for: movement))
        #expect(abs((piece.accessWalk?.endMeters ?? 0) - 303) < 5 && piece.accessWalk?.startMeters == 0)
        // Without walks the same ride stops at the kerb, 203 m short of the photo.
        var plain = RouteFirstParameters(); plain.walksToRides = false
        let short = try RouteFirstMatcher.match(journey, prepared: prepared, parameters: plain)
        #expect(short.route.map { $0.accessEndMeters == 0 && $0.endGapMeters > 150 } ?? true)
    }

    @Test func theOwnersRideWithTooLittleTimeDoesNotWalk() throws {
        let points = [RouteFirstTests.photo(0, at: 0, 0, 0), RouteFirstTests.photo(1, at: 200, 2_100, 203)]
        let journey = try Self.journey(points, owner: .road)
        let result = try RouteFirstMatcher.match(journey, prepared: RouteFirstMatcher.prepare(network: Self.square().network, mode: .driving))
        #expect(result.route?.accessEndMeters ?? 0 == 0)
    }

    @Test func theOwnersRideIsJudgedByItsTimeNotTheStraightLine() throws {
        // 800 m apart in a straight line; the only road goes 1.5 km out and back round a block: 3.8 km.
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (1_500, 0), (1_500, 800), (0, 800)], every: 100)
        let points = [RouteFirstTests.photo(0, at: 0, 0, 0), RouteFirstTests.photo(1, at: 600, 0, 800)]
        let prepared = try RouteFirstMatcher.prepare(network: roads.network, mode: .driving)
        let owners = try RouteFirstMatcher.match(Self.journey(points, owner: .road), prepared: prepared)
        #expect(owners.isConfident && abs((owners.route?.distanceMeters ?? 0) - 3_800) < 10)
        // Guessed from the speeds, the same drive is far longer than the line: not drawn.
        let guessed = try Self.journey(points)
        #expect(!guessed.modeIsOwners)
        let automatic = try RouteFirstMatcher.match(guessed.travelled(by: .driving), prepared: prepared)
        #expect(!automatic.isConfident)
    }

    // MARK: Walk, then ride

    /// A street along north = 0 for 4 km, with footpaths 150 m long up from it at 100 m and 2.9 km east.
    static func avenue() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (4_000, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(100, 0), (100, 150)], every: 50)
        roads.way(3, ["highway": "footway"], [(2_900, 0), (2_900, 150)], every: 50)
        return roads
    }

    /// The result the driver keeps for the one journey of `points`.
    static func driven(_ points: [TrackObservation], roads: Roads, owner: TravelMode? = nil, splits: Bool) throws -> RouteFirstResult? {
        var parameters = RouteFirstParameters(); parameters.splitsFastWalks = splits
        let hints = owner.map { [RouteFirstModeHint(interval: DateInterval(start: points[0].timestamp, end: points[points.count - 1].timestamp), mode: $0)] } ?? []
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], modeHints: hints, parameters: parameters)
        let journey = try #require(plan.journeys.count == 1 ? plan.journeys.first : nil)
        let prepared = try Dictionary(uniqueKeysWithValues: [RouteFirstMode.walking, .driving].map { ($0, try RouteFirstMatcher.prepare(network: roads.network, mode: $0)) })
        var driver = RouteFirstDriver<String>(plan.journeys, parameters: parameters)
        while !driver.isFinished {
            try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in prepared[mode] })
        }
        return driver.results[journey.id]
    }

    /// 2.8 km apart in 25 minutes: under the pace a walk is planned at, but 3.1 km along the footpaths.
    static let fastWalk = [RouteFirstTests.photo(0, at: 0, 103, 150), RouteFirstTests.photo(1, at: 1_500, 2_903, 150)]

    @Test func aWalkTooFastToBeWalkedIsAWalkARideAndAWalk() throws {
        let walked = try #require(try Self.driven(Self.fastWalk, roads: Self.avenue(), splits: false))
        #expect(walked.isConfident && walked.mode == .walking)
        let split = try #require(try Self.driven(Self.fastWalk, roads: Self.avenue(), splits: true))
        let route = try #require(split.isConfident ? split.route : nil)
        #expect(split.mode == .driving)
        #expect(abs(route.accessStartMeters - 153) < 5 && abs(route.accessEndMeters - 153) < 5)
        #expect(abs(route.distanceMeters - 3_106) < 10)
    }

    @Test func aWalkTooFastToBeWalkedFromKerbToKerbIsARide() throws {
        // Both photos stand 5 m off the street: the walks to it are too short to draw, and the ride is kept.
        let points = [RouteFirstTests.photo(0, at: 0, 100, 5), RouteFirstTests.photo(1, at: 1_500, 2_900, 5)]
        let walked = try #require(try Self.driven(points, roads: Self.avenue(), splits: false))
        #expect(walked.isConfident && walked.mode == .walking)
        let split = try #require(try Self.driven(points, roads: Self.avenue(), splits: true))
        let route = try #require(split.isConfident ? split.route : nil)
        #expect(split.mode == .driving && route.accessStartMeters == 0 && route.accessEndMeters == 0)
        #expect(abs(route.distanceMeters - 2_800) < 20)
    }

    @Test func anUnhurriedWalkStaysAWalk() throws {
        // 450 m in 20 minutes, and 1.2 km at a brisk 1.4 m/s.
        for (east, seconds) in [(550.0, 1_200.0), (1_300.0, 860.0)] {
            let points = [RouteFirstTests.photo(0, at: 0, 100, 10), RouteFirstTests.photo(1, at: seconds, east, 10)]
            let result = try #require(try Self.driven(points, roads: Self.avenue(), splits: true))
            #expect(result.isConfident && result.mode == .walking && result.route?.accessStartMeters == 0)
        }
    }

    @Test func theOwnersWalkIsNeverSplit() throws {
        let result = try #require(try Self.driven(Self.fastWalk, roads: Self.avenue(), owner: .walking, splits: true))
        #expect(result.mode == .walking)
    }

    @Test func theOwnersRideMayWalkAtBothEnds() throws {
        let result = try #require(try Self.driven(Self.fastWalk, roads: Self.avenue(), owner: .road, splits: false))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(result.mode == .driving && route.accessStartMeters > 100 && route.accessEndMeters > 100)
    }

    /// A street round a made-up lake 1 km across, with a pier 150 m long out from the middle of its west and
    /// east shores: a boat between the pier ends crosses 1.3 km of water, the way round is 2.3 km.
    static func lake() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (1_000, 0), (1_000, 1_000), (0, 1_000), (0, 0)], every: 100)
        roads.way(2, ["highway": "footway"], [(0, 500), (-150, 500)], every: 50)
        roads.way(3, ["highway": "footway"], [(1_000, 500), (1_150, 500)], every: 50)
        return roads
    }

    @Test func aCrossingOfWaterIsNeverAWalkARideAndAWalkRoundIt() throws {
        // Ten minutes from pier end to pier end, and twenty: the way round on foot is too fast to walk, and
        // too long against the line crossed for a confident walk, so it is never split into a ride.
        for seconds in [600.0, 1_200.0] {
            let points = [RouteFirstTests.photo(0, at: 0, -150, 500), RouteFirstTests.photo(1, at: seconds, 1_150, 500)]
            let result = try #require(try Self.driven(points, roads: Self.lake(), splits: true))
            let unsplit = try #require(try Self.driven(points, roads: Self.lake(), splits: false))
            // No walk to a road is added, and no photo is stood anywhere the plain match would not stand it.
            #expect((result.route?.accessStartMeters ?? 0) == 0 && (result.route?.accessEndMeters ?? 0) == 0)
            #expect(result.mode == unsplit.mode && result.isConfident == unsplit.isConfident)
            #expect(result.placements.map(\.placed) == unsplit.placements.map(\.placed))
        }
    }

    // MARK: Itinerary legs

    @Test func aRideWithLongWalksIsToldAsAWalkARideAndAWalk() {
        let walk = NetworkPath.AccessWalk(startMeters: 160, endMeters: 400)
        #expect(AccessLegs.legs(meters: 3_560, walk: walk) == [
            .init(walks: true, meters: 160), .init(walks: false, meters: 3_000), .init(walks: true, meters: 400)])
    }

    @Test func aShortWalkAtAnEndIsToldAsPartOfTheRide() {
        // 150 m is under two minutes at walking pace and is folded; 40 m always is.
        let walk = NetworkPath.AccessWalk(startMeters: 150, endMeters: 40)
        #expect(AccessLegs.legs(meters: 3_190, walk: walk) == [.init(walks: false, meters: 3_190)])
        let oneSide = NetworkPath.AccessWalk(startMeters: 40, endMeters: 300)
        #expect(AccessLegs.legs(meters: 3_340, walk: oneSide) == [.init(walks: false, meters: 3_040), .init(walks: true, meters: 300)])
        #expect(AccessLegs.legs(meters: 900, walk: nil) == [.init(walks: false, meters: 900)])
    }

    @Test func slicesJoinedAtAPhotoOffTheRoadKeepTheWalkBetweenTheirRides() throws {
        // One journey rides 2 km and walks its last 200 m to a photo; the next walks 100 m from it to a road
        // and rides 1 km. Made-up points along one meridian.
        func point(_ meters: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: meters / 111_195, longitude: 0) }
        let movement = UUID()
        let first = RouteFirstPiece(movementID: movement, geometry: [try point(0), try point(2_200)], wayIDs: [1],
            distanceMeters: 2_200, placements: [], accessWalk: .init(startMeters: 0, endMeters: 200))
        let second = RouteFirstPiece(movementID: movement, geometry: [try point(2_200), try point(3_300)], wayIDs: [2],
            distanceMeters: 1_100, placements: [], accessWalk: .init(startMeters: 100, endMeters: 0))
        let joined = try #require(RouteFirstPiece.joined([first, second]))
        let walk = try #require(joined.accessWalk)
        #expect(walk.inner == [.init(alongMeters: 2_000, meters: 300)])
        #expect(abs(walk.vehicleMeters(of: joined.distanceMeters) - 3_000) < 0.001)
        #expect(AccessLegs.legs(meters: joined.distanceMeters, walk: walk) == [
            .init(walks: false, meters: 2_000), .init(walks: true, meters: 300), .init(walks: false, meters: 1_000)])
        // Slices with no walk between them keep none.
        let plain = RouteFirstPiece(movementID: movement, geometry: [try point(0), try point(2_200)], wayIDs: [1],
            distanceMeters: 2_200, placements: [])
        #expect(RouteFirstPiece.joined([plain, second])?.accessWalk == .init(startMeters: 0, endMeters: 0, inner: [.init(alongMeters: 2_200, meters: 100)]))
        #expect(RouteFirstPiece.joined([plain, plain])?.accessWalk == nil)
    }

    // MARK: Photos placed by their time on a drawn route

    @Test func aPhotoTheRoutePlacedByItsTimeStandsThereHoweverFar() throws {
        let photo = RouteFirstTests.photo(7, at: 0, 0, 0)
        let far = Self.at(0, 400)
        let byTime = RoadPositionAdjustment(observationID: photo.id, recorded: photo.coordinate, placed: far, basis: .timeInterpolated)
        let projected = RoadPositionAdjustment(observationID: photo.id, recorded: photo.coordinate, placed: far, basis: .projected)
        #expect(RouteFirstRoads.isShown(byTime) && !RouteFirstRoads.isShown(projected))
        let photoID = try #require(photo.recallPhotoID)
        let road = RecallPhotoDisplayPosition.DrawnRoad(movementID: UUID(), mode: .walking)
        let moves = RecallPhotoDisplayPosition.adjustments(drawn: [road], moves: [road.movementID: [.walking: [photo.id: far]]],
            observations: [photo.id: photo], byTime: [photo.id])
        #expect(moves[photoID]?.basis == .timeInterpolated && moves[photoID]?.placed == far)
        // It wins over a fused estimate; a photo with no estimate, or a move not made by time, is left alone.
        #expect(RecallPhotoDisplayPosition.placedOnRouteByTime(moves, estimated: [photoID]) == [photoID])
        #expect(RecallPhotoDisplayPosition.placedOnRouteByTime(moves, estimated: []).isEmpty)
        let plain = RecallPhotoDisplayPosition.adjustments(drawn: [road], moves: [road.movementID: [.walking: [photo.id: far]]], observations: [photo.id: photo])
        #expect(RecallPhotoDisplayPosition.placedOnRouteByTime(plain, estimated: [photoID]).isEmpty)
    }

    @Test func theSameNetworkGivesTheSamePlan() throws {
        let a = try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 1_200)
        let b = try Self.plan(Self.square(), from: Self.at(0, 0), to: Self.at(2_100, 203), seconds: 1_200)
        #expect(a == b)
    }
}

/// The owner's drive with a walk at its end, found and saved by the library (`proposeOwnerAccessRoad`):
/// synthetic roads near (1°, 0°) and synthetic photos only.
@Suite(.serialized)
struct OwnerAccessRoadTests {
    /// A street along latitude 1° from `west` to 0.027° east, and a footpath from it at 0.018° east, 200 m
    /// north and then 200 m east: a square no car may enter.
    static func square(_ f: ArchiveFixture, _ s: LibrarySession, west: Double = 0) async throws {
        _ = try await OwnerRoadGapTests.area(f, s, "Square",
            nodes: [(1, 1.0, west, []), (2, 1.0, 0.009, []), (3, 1.0, 0.018, []), (4, 1.0, 0.027, []),
                    (5, 1.0009, 0.018, []), (6, 1.0018, 0.018, []), (7, 1.0018, 0.0189, []), (8, 1.0018, 0.0198, [])],
            ways: [(10, [("highway", "residential")], [1, 2, 3, 4]), (11, [("highway", "footway")], [3, 5, 6, 7, 8])])
    }
    /// The end photo: 3 m north of the footpath, about 203 m from the street.
    static let end = (1.00183, 0.0189)

    @Test func theOwnersDriveEndsWithAWalkToThePhoto() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, mid) = try await OwnerRoadGapTests.ownerDrive(f, from: (1.0, 0.0), to: Self.end, minutes: 20)
        try await Self.square(f, s)
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: mid))
        let option = try #require(road.options.first)
        let walk = try #require(option.path.accessWalk)
        #expect(walk.startMeters == 0 && abs(walk.endMeters - 303) < 10)
        #expect(road.accessLegsVersion == AccessLegs.version && road.mode == .driving)
        #expect(Set(option.path.wayIDs) == [10])
        let last = try #require(option.path.geometry.last)
        #expect(GeoMath.distance(last, try GeoCoordinate(latitude: Self.end.0, longitude: Self.end.1)) < 1)
        let line = try #require(try await s.recallPresentation(tripID: tid).map.map.layers.first { $0.roadProposalID == road.id })
        #expect(line.kind == .unreviewedHypothesis && line.ownerChoseMode && line.roadTiming?.accessWalk == walk)
        // Looked for under the current rules: not looked for again on the next open.
        #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
    }

    @Test func aNewerAreaThatStopsShortOfThePhotoDoesNotSettleTheWalk() async throws {
        // The square, then a newer area around it with streets only: one along the start's latitude that
        // stops 1 km short of the end photo, and one 460 m north of the photo that only stretches its
        // bounds over it. It is read first and reaches the photo neither on foot nor by car; the square walks it.
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, mid) = try await OwnerRoadGapTests.ownerDrive(f, from: (1.0, 0.0), to: Self.end, minutes: 20)
        try await Self.square(f, s)
        _ = try await OwnerRoadGapTests.area(f, s, "Fringe",
            nodes: [(1, 1.0, 0.0, []), (2, 1.0, 0.009, []), (3, 1.006, 0.0, []), (4, 1.006, 0.03, [])],
            ways: [(20, [("highway", "residential")], [1, 2]), (21, [("highway", "residential")], [3, 4])])
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: mid))
        #expect(abs((road.options.first?.path.accessWalk?.endMeters ?? 0) - 303) < 10)
        #expect(Set(road.options.first?.path.wayIDs ?? []) == [10])
        #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
    }

    @Test func tooLittleTimeLeavesTheOwnersDriveWithoutAWalk() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, mid) = try await OwnerRoadGapTests.ownerDrive(f, from: (1.0, 0.0), to: Self.end, minutes: 1)
        try await Self.square(f, s)
        let road = try await s.proposeOwnerRoad(tripID: tid, movementID: mid)
        #expect(road?.options.contains { $0.path.accessWalk != nil } != true)
        // The empty row says the walk was looked for: the move is not listed again.
        #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
    }

    @Test func anOwnersDriveNoWalkCanBeLookedForInIsRecordedOnceAndNotListedAgain() async throws {
        // A recorded track along the street between the photos: the move is not photos alone.
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1.0, 0.0))
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:20:00", coordinate: Self.end)
        let s = try LibrarySession.create(at: f.library, title: "Synthetic photo GPS")
        _ = try await s.reference(folder: f.source, minimumAge: 0)
        let ids = try await s.snapshot().photos.map(\.id)
        let file = f.root.appendingPathComponent("Track.gpx")
        let readings = (1...9).map { minute in
            "<trkpt lat='1.0' lon='\(0.002 * Double(minute))'><time>2026-06-14T10:\(String(format: "%02d", minute * 2)):00Z</time></trkpt>"
        }.joined()
        try Data("<gpx><trk><trkseg>\(readings)</trkseg></trk></gpx>".utf8).write(to: file)
        let track = try await s.importEvidence(at: file)
        let saved = try await s.saveTrip(title: "Synthetic", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: ids, evidenceSourceIDs: [track.id])
        let tid = saved.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let workspace = try await s.tripWorkspace(tripID: tid)
        let tracked = Set(workspace.observations.filter { !$0.origin.isPhotoEvidence }.map(\.id))
        let movement = try #require(analysis.movements.first { !tracked.isDisjoint(with: $0.pointIDs) })
        _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        try await Self.square(f, s)
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movement.id)
        func markers() async throws -> [RoadRouteProposal] {
            try await s.roadProposals(for: [movement.id]).filter { $0.accessLegsVersion == AccessLegs.version && $0.options.isEmpty }
        }
        #expect(try await markers().map(\.requestSignature) == [AccessLegs.version + "|not-applicable"])
        #expect(try await !s.movesMissingOwnerRoad(tripID: tid).contains(movement.id))
        // Looked for again, it writes no second record.
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movement.id)
        #expect(try await markers().count == 1)
    }

    @Test func aLongDriveWhoseEndTheWideReachJoinsStillEndsWithAWalk() async throws {
        // 3.1 km: the 250 m reach would end the drive on the street 203 m from the photo.
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, mid) = try await OwnerRoadGapTests.ownerDrive(f, from: (1.0, -0.01), to: Self.end, minutes: 20)
        try await Self.square(f, s, west: -0.01)
        #expect(LibrarySession.ownerEndSnapRadii(try GeoCoordinate(latitude: 1, longitude: -0.01),
            try GeoCoordinate(latitude: Self.end.0, longitude: Self.end.1)).contains(250))
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: mid))
        #expect(abs((road.options.first?.path.accessWalk?.endMeters ?? 0) - 303) < 10)
    }
}
