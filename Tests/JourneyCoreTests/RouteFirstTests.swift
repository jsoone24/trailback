import Foundation
import Testing
@testable import JourneyCore

/// Made-up roads on a flat grid at the equator, in metres east and north of (0, 0). Nothing here is a
/// real place; every position is a synthetic fixture.
struct RouteFirstTests {
    // MARK: Fixtures

    struct Roads {
        var nodes: [Int64: NetworkNode] = [:]
        var ways: [NetworkWay] = []
        private var ids: [String: Int64] = [:]
        static func coordinate(_ east: Double, _ north: Double) -> GeoCoordinate {
            try! GeoCoordinate(latitude: north / 111_195, longitude: east / 111_195)
        }
        mutating func node(_ east: Double, _ north: Double) -> Int64 {
            let key = "\(Int(east.rounded())):\(Int(north.rounded()))"
            if let id = ids[key] { return id }
            let id = Int64(ids.count + 1)
            ids[key] = id
            nodes[id] = NetworkNode(id: id, coordinate: Self.coordinate(east, north), tags: [:])
            return id
        }
        /// A way through the given points; with `every`, long straights get a node at that spacing.
        mutating func way(_ id: Int64, _ tags: [String: String], _ points: [(Double, Double)], every: Double = 500) {
            var refs: [Int64] = []
            for (a, b) in zip(points, points.dropFirst()) {
                let length = hypot(b.0 - a.0, b.1 - a.1), steps = max(1, Int((length / every).rounded(.up)))
                for step in 0..<steps {
                    let t = Double(step) / Double(steps)
                    refs.append(node(a.0 + t * (b.0 - a.0), a.1 + t * (b.1 - a.1)))
                }
            }
            if let last = points.last { refs.append(node(last.0, last.1)) }
            ways.append(NetworkWay(id: id, nodeIDs: refs, tags: tags))
        }
        var network: RoadNetwork { RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: []) }
    }

    static let source = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    static func photo(_ number: Int, at seconds: Double, _ east: Double, _ north: Double,
                      origin: TrackObservation.Origin = .photoGPS) -> TrackObservation {
        let id = UUID(uuidString: String(format: "00000000-0000-4000-9000-%012d", number))!
        return TrackObservation(sourceID: source, segmentID: "photo:fixture:camera", timestamp: epoch.addingTimeInterval(seconds),
            coordinate: Roads.coordinate(east, north), accuracyMeters: 10, origin: origin,
            sourcePath: "photos/\(id.uuidString)/\(origin == .humanPhotoPlace ? "humanPlace" : "embeddedGPS")", id: id)
    }
    static func visit(_ points: [TrackObservation]) -> VisitCandidate {
        VisitCandidate(id: UUID(uuidString: String(format: "00000000-0000-4000-a000-%012d", Int(points[0].timestamp.timeIntervalSince(epoch))))!,
            sourceID: source, start: points[0].timestamp, end: points[points.count - 1].timestamp, coordinate: points[0].coordinate,
            radiusMeters: 25, pointIDs: points.map(\.id), method: "fixture")
    }
    static func movement(_ points: [TrackObservation]) -> MovementCandidate {
        MovementCandidate(id: UUID(), sourceID: source, start: points[0].timestamp, end: points[points.count - 1].timestamp,
            pointIDs: points.map(\.id), kind: .movement, minimumDistanceMeters: nil, modeAlternatives: [.unknown, .road], method: "fixture")
    }
    static func rules(_ points: [TrackObservation], _ parameters: RouteFirstParameters = .init()) -> [Int: RouteFirstWeakPosition.Rule] {
        let flags = RouteFirstWeakPositions.flags(points, parameters: parameters)
        return Dictionary(uniqueKeysWithValues: flags.compactMap { flag in
            points.firstIndex { $0.id == flag.observationID }.map { ($0, flag.rule) }
        })
    }
    static func meters(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double { GeoMath.distance(a, b) }
    static func east(_ coordinate: GeoCoordinate) -> Double { coordinate.longitude * 111_195 }
    static func north(_ coordinate: GeoCoordinate) -> Double { coordinate.latitude * 111_195 }

    /// A one-way motorway heading east along north = 0 for 30 km, with a two-way track 15 m north of it
    /// that joins the motorway's ends only through long side roads.
    static func motorway() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(0, 0), (30_000, 0)])
        roads.way(2, ["highway": "track"], [(2_000, 15), (28_000, 15)])
        roads.way(3, ["highway": "tertiary"], [(0, 0), (0, 800), (2_000, 800), (2_000, 15)])
        roads.way(4, ["highway": "tertiary"], [(28_000, 15), (28_000, 800), (30_000, 800), (30_000, 0)])
        return roads
    }
    /// A drive along the motorway at 30 m/s, one photo every `step` seconds from `start` metres east.
    static func drive(from start: Double = 1_000, count: Int, step: Double = 20, firstNumber: Int = 0, at time: Double = 0) -> [TrackObservation] {
        (0..<count).map { photo(firstNumber + $0, at: time + Double($0) * step, start + Double($0) * step * 30, 3) }
    }
    static func onlyJourney(_ points: [TrackObservation], visits: [VisitCandidate] = [], owners: Set<UUID> = [],
                            parameters: RouteFirstParameters = .init()) throws -> RouteFirstJourney {
        let plan = RouteFirstJourneys.plan(observations: points, visits: visits, ownerPositions: owners, parameters: parameters)
        return try #require(plan.journeys.count == 1 ? plan.journeys.first : nil)
    }

    @Test func journeysWorkedOutSideBySideAreTheSameAsOneAtATime() throws {
        // Twelve drives and walks hours apart, one of them a flight by the owner's word, with a stay and
        // a lone stationary stretch: more pieces than are worked out on one thread.
        var points: [TrackObservation] = [], hints: [RouteFirstModeHint] = []
        for run in 0..<12 {
            let start = Double(run) * 14_400, step: Double = run % 3 == 0 ? 60 : 20
            let speed: Double = run % 3 == 0 ? 1.4 : 30
            points += (0..<10).map { Self.photo(run * 100 + $0, at: start + Double($0) * step, 1_000 + Double($0) * step * speed, 3) }
            if run == 5 { hints.append(RouteFirstModeHint(interval: DateInterval(start: Self.epoch.addingTimeInterval(start), duration: 400), mode: .flight)) }
        }
        points += (0..<5).map { Self.photo(5_000 + $0, at: 200_000 + Double($0) * 30, 50 + Double($0), 3) }
        let visits = [Self.visit(Array(points[40..<44]))]
        let one = RouteFirstJourneys.plan(observations: points, visits: visits, modeHints: hints, workers: 1)
        let four = RouteFirstJourneys.plan(observations: points, visits: visits, modeHints: hints, workers: 4)
        #expect(one.journeys.count >= 8)
        #expect(one == four)
    }

    // MARK: Weak positions

    @Test func staleRepeatOnAMotorwayIsWeakAndDoesNotBendTheRoute() throws {
        var points = Self.drive(count: 8)
        // The fourth position again, three seconds later, while the car keeps going.
        points.insert(Self.photo(100, at: 63, 2_800, 3), at: 4)
        #expect(Self.rules(points) == [4: .staleRepeat])
        let journey = try Self.onlyJourney(points)
        #expect(journey.points.count == 9 && journey.weak.count == 1)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(abs(route.distanceMeters - 4_200) < 30)
        #expect(Set(route.wayIDs) == [1])
        let repeated = try #require(result.placements.first { $0.observationID == points[4].id })
        // Placed where its time falls between its neighbours, 90 m on; the recorded position is kept.
        #expect(repeated.basis == .timeInterpolated && repeated.recorded == points[4].coordinate)
        #expect(abs((repeated.alongMeters ?? 0) - 1_890) < 15)
        #expect(abs((repeated.movedMeters ?? 0) - 90) < 15)
    }

    @Test func repeatBesideAStopIsNotWeak() {
        // A car that stops: the repeat has a moving neighbour on one side only.
        let points = [Self.photo(0, at: 0, 0, 3), Self.photo(1, at: 20, 600, 3), Self.photo(2, at: 40, 1_200, 3),
                      Self.photo(3, at: 45, 1_200, 3), Self.photo(4, at: 400, 1_205, 3)]
        #expect(Self.rules(points).isEmpty)
    }

    @Test func backwardFixIsWeakAndTheRouteStaysOnTheMotorway() throws {
        var points = Self.drive(from: 3_000, count: 8)
        // 195 m behind the previous position, 10 s after it; the next is far ahead again.
        points.insert(Self.photo(100, at: 70, 4_605, 3), at: 4)
        #expect(Self.rules(points) == [4: .backward])
        let journey = try Self.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        // No hop onto the parallel track to drive backwards: one pass along the one-way road.
        #expect(Set(route.wayIDs) == [1] && abs(route.distanceMeters - 4_200) < 30)
        #expect(route.viaObservationIDs.isEmpty)
        let along = result.placements.compactMap(\.alongMeters)
        #expect(along == along.sorted())
    }

    @Test func backwardStepOnFootIsNotWeak() {
        let points = [Self.photo(0, at: 0, 0, 0), Self.photo(1, at: 60, 60, 0), Self.photo(2, at: 120, 120, 0),
                      Self.photo(3, at: 180, 70, 0), Self.photo(4, at: 240, 180, 0)]
        #expect(Self.rules(points).isEmpty)
    }

    @Test func crawlDipBetweenCruiseNeighboursIsWeakButAQueueIsNot() {
        var lagging = Self.drive(count: 6)
        // 20 s after the third photo but only 40 m on; the next step catches up.
        lagging[3] = Self.photo(3, at: 60, 2_240, 3)
        // Off by default; the rule itself still holds.
        var dips = RouteFirstParameters(); dips.flagsCrawlDips = true
        #expect(Self.rules(lagging).isEmpty && Self.rules(lagging, dips) == [3: .crawlDip])
        // A real queue: slow before and after, so no cruise-speed neighbours.
        let queue = [Self.photo(0, at: 0, 0, 3), Self.photo(1, at: 20, 600, 3), Self.photo(2, at: 40, 640, 3),
                     Self.photo(3, at: 60, 680, 3), Self.photo(4, at: 80, 720, 3), Self.photo(5, at: 100, 1_320, 3)]
        #expect(Self.rules(queue, dips).isEmpty)
    }

    @Test func pingPongBetweenTwoSourcesIsWeak() {
        let points = [Self.photo(0, at: 0, 0, 0), Self.photo(1, at: 6, 105, 0), Self.photo(2, at: 9, 0, 0),
                      Self.photo(3, at: 13, 98, 0), Self.photo(4, at: 22, 0, 0), Self.photo(5, at: 23, 0, 0)]
        #expect(Self.rules(points) == [1: .pingPong, 3: .pingPong])
        // Out and back over two minutes is a walk.
        let walk = [Self.photo(0, at: 0, 0, 0), Self.photo(1, at: 60, 105, 0), Self.photo(2, at: 120, 0, 0)]
        #expect(Self.rules(walk).isEmpty)
    }

    @Test func eachWeakRuleCanBeSwitchedOffAlone() {
        var points = Self.drive(count: 8)
        points.insert(Self.photo(100, at: 63, 2_800, 3), at: 4)
        var parameters = RouteFirstParameters()
        parameters.flagsStaleRepeats = false; parameters.flagsCrawlDips = false
        #expect(Self.rules(points, parameters).isEmpty)
    }

    /// A drive that stops recording: the fix 460 m on is kept for an hour while the car goes 91 km, and
    /// the next readings are on the motorway again.
    static func keptForAnHour() -> [TrackObservation] {
        [Self.photo(0, at: 0, 0, 3), Self.photo(1, at: 3_540, 460, 3), Self.photo(2, at: 3_541, 462, 3),
         Self.photo(3, at: 4_255, 91_500, 3), Self.photo(4, at: 4_282, 92_400, 3), Self.photo(5, at: 4_300, 93_000, 3)]
    }

    static func staleExits(_ points: [TrackObservation], exempt: Set<UUID> = []) -> [Int: RouteFirstWeakPosition.Rule] {
        Dictionary(uniqueKeysWithValues: RouteFirstWeakPositions.flags(points, exempt: exempt, staleExitsForFetching: true).compactMap { flag in
            points.firstIndex { $0.id == flag.observationID }.map { ($0, flag.rule) }
        })
    }

    @Test func aFixKeptLongerThanTheHeldRunRuleLooksIsAStaleExit() throws {
        let points = Self.keptForAnHour()
        // Leaving out the kept fix gives 77 km/h from the position before it; leaving out the next one
        // would still need 445 km/h. The kept fix and its burst are the stale ones.
        #expect(Self.staleExits(points) == [1: .heldRun, 2: .heldRun])
        // The matcher does not ask for the rule: its journeys stay cut at the impossible step.
        #expect(Self.rules(points).isEmpty)
        #expect(RouteFirstJourneys.plan(observations: points, visits: []).uncrossedSteps == 1)
        // The owner's position is never flagged.
        #expect(Self.staleExits(points, exempt: [points[1].id, points[2].id]).isEmpty)
    }

    @Test func aStaleExitNeedsTheOtherEndToBeTheBelievableOne() throws {
        // The far reading is the wrong one: the next position is back beside the kept one.
        var points = Self.keptForAnHour()
        points[4] = Self.photo(4, at: 4_282, 500, 3); points[5] = Self.photo(5, at: 4_300, 520, 3)
        #expect(!Self.staleExits(points).values.contains(.heldRun))
        // A flight leaves the gate faster than any car and lands far away: not a stale fix.
        let flight = [Self.photo(0, at: 0, 0, 3), Self.photo(1, at: 7_000, 200, 3), Self.photo(2, at: 7_010, 210, 3),
                      Self.photo(3, at: 10_600, 400_000, 3), Self.photo(4, at: 10_900, 401_000, 3), Self.photo(5, at: 11_000, 401_200, 3)]
        #expect(Self.staleExits(flight).isEmpty)
    }

    // MARK: Anchors

    /// A drive, then the fix is held for 862 s while the car goes on, then the true position 23.5 km on.
    static func heldFix() -> (points: [TrackObservation], held: [TrackObservation]) {
        let before = drive(count: 6)                                   // to 4,000 m at t = 100
        let first = photo(50, at: 158, 4_135, 3)
        let held = [1.0, 8, 511, 862].enumerated().map { photo(51 + $0.offset, at: 158 + $0.element, 4_135, 3) }
        let after = (0..<4).map { photo(60 + $0, at: 1_024 + Double($0) * 20, 27_700 + Double($0) * 600, 3) }
        return (before + [first] + held + after, [first] + held)
    }

    @Test func heldFixMakesNoStayAndTheJourneyRunsOn() throws {
        let fixture = Self.heldFix()
        let plan = RouteFirstJourneys.plan(observations: fixture.points, visits: [Self.visit(fixture.held)])
        #expect(plan.stays.isEmpty)
        #expect(plan.rejectedStays.values.map(\.rawValue) == ["noFirmSpan"])
        // The car needs 785 s at the speed it is seen at afterwards to be where the next position is: the
        // two positions stamped later than that are the kept fix. The two just after the first are not.
        #expect(plan.weak.filter { $0.rule == .heldRun }.map(\.observationID) == [fixture.held[3].id, fixture.held[4].id])
        var every = RouteFirstParameters(); every.heldRunsKeepTheStop = false
        #expect(RouteFirstWeakPositions.flags(fixture.points, parameters: every).filter { $0.rule == .heldRun }.count == 4)
        let journey = try #require(plan.journeys.count == 1 ? plan.journeys.first : nil)
        #expect(journey.start.observation.id == fixture.points[0].id && journey.end.observation.id == fixture.points.last?.id)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(Set(route.wayIDs) == [1] && abs(route.distanceMeters - 28_500) < 60)
        // Recorded positions are untouched, and the held photos are spread along the road by their times.
        let held = result.placements.filter { $0.weakRule == .heldRun }
        #expect(held.count == 2 && held.allSatisfy { $0.recorded == fixture.held[0].coordinate && $0.basis == .timeInterpolated })
        #expect((held.first?.alongMeters ?? 0) > 10_000 && (held.last?.alongMeters ?? 0) > 20_000)
    }

    @Test func realStopWithAKeptFixAtItsEndKeepsItsPhotosAndStaysAnAnchor() throws {
        // Fifteen minutes at a rest stop; the last photo there is stamped 70 s after the car left.
        let before = Self.drive(count: 6)                              // to 4,000 m at t = 100
        let stop = [0.0, 200, 500, 770].enumerated().map { Self.photo(50 + $0.offset, at: 130 + $0.element, 4_900 + Double($0.offset) * 3, 3) }
        let stale = Self.photo(59, at: 1_000, 4_909, 3)
        let after = Self.drive(from: 7_300, count: 6, firstNumber: 60, at: 1_010)
        let points = before + stop + [stale] + after
        #expect(Self.rules(points) == [10: .heldRun])
        let plan = RouteFirstJourneys.plan(observations: points, visits: [Self.visit(stop + [stale])])
        #expect(plan.stays.count == 1 && plan.rejectedStays.isEmpty && plan.journeys.count == 2)
        #expect(plan.journeys[0].end.observation.id == stop[0].id && plan.journeys[1].start.observation.id == stop[3].id)
        let onward = try RouteFirstMatcher.match(plan.journeys[1], index: RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving))
        let placed = try #require(onward.placements.first { $0.observationID == stale.id })
        // On the road where its time falls, about 2 km on; the photos of the stop itself are not moved along it.
        #expect(placed.basis == .timeInterpolated && abs((placed.alongMeters ?? 0) - 2_180) < 150)
    }

    @Test func falseStayIsRejectedByItsImpossibleExitWithoutTheWeakRule() {
        let fixture = Self.heldFix()
        var parameters = RouteFirstParameters()
        parameters.flagsHeldRuns = false; parameters.flagsStaleRepeats = false; parameters.flagsCrawlDips = false
        let plan = RouteFirstJourneys.plan(observations: fixture.points, visits: [Self.visit(fixture.held)], parameters: parameters)
        #expect(plan.stays.isEmpty && plan.rejectedStays.values.map(\.rawValue) == ["impossibleExit"])
        parameters.rejectsImpossibleExit = false
        let cruise = RouteFirstJourneys.plan(observations: fixture.points, visits: [Self.visit(fixture.held)], parameters: parameters)
        #expect(cruise.stays.isEmpty && cruise.rejectedStays.values.map(\.rawValue) == ["cruiseThrough"])
    }

    @Test func realRestStopIsKeptAsAnAnchor() throws {
        let before = Self.drive(count: 6)                              // to 4,000 m at t = 100
        let stop = [0.0, 200, 500, 825].enumerated().map { Self.photo(50 + $0.offset, at: 130 + $0.element, 4_900 + Double($0.offset) * 5, 3) }
        let after = Self.drive(from: 5_500, count: 6, firstNumber: 60, at: 975)
        let plan = RouteFirstJourneys.plan(observations: before + stop + after, visits: [Self.visit(stop)])
        #expect(plan.rejectedStays.isEmpty && plan.stays.count == 1)
        #expect(plan.journeys.count == 2)
        #expect(plan.journeys[0].end.kind == .stay && plan.journeys[0].end.observation.id == stop[0].id)
        #expect(plan.journeys[1].start.kind == .stay && plan.journeys[1].start.observation.id == stop[3].id)
        #expect(plan.weak.isEmpty)
    }

    @Test func stayWithASmallSnapOnLeavingIsKept() {
        let stop = [0.0, 200, 516].enumerated().map { Self.photo($0.offset, at: $0.element, 10, 3) }
        let after = [Self.photo(10, at: 518, 130, 3), Self.photo(11, at: 600, 200, 3)]
        let plan = RouteFirstJourneys.plan(observations: stop + after, visits: [Self.visit(stop)])
        #expect(plan.stays.count == 1 && plan.rejectedStays.isEmpty)
    }

    @Test func gapIsBridgedOnlyWhileTheTravellerKeepsMoving() {
        // 20 minutes with no photo at motorway speed: one journey. The same gap on foot: its own journey.
        let moving = Self.drive(count: 4) + Self.drive(from: 2_800 + 36_000 * 0 + 30 * 1_200, count: 4, firstNumber: 10, at: 60 + 1_200)
        #expect(RouteFirstJourneys.plan(observations: moving, visits: []).journeys.count == 1)
        let idle = Self.drive(count: 4) + Self.drive(from: 3_400, count: 4, firstNumber: 10, at: 60 + 1_200)
        let plan = RouteFirstJourneys.plan(observations: idle, visits: [])
        #expect(plan.journeys.map(\.points.count) == [4, 2, 4])
        #expect(plan.journeys[1].start.kind == .gapEdge && plan.journeys[1].end.kind == .gapEdge)
    }

    @Test func walkThenDriveIsCutWhereTheModeChanges() {
        let walk = (0..<6).map { Self.photo($0, at: Double($0) * 60, Double($0) * 70, 400) }       // 350 m in 5 min
        let ride = (1...5).map { Self.photo(10 + $0, at: 300 + Double($0) * 20, 350 + Double($0) * 500, 400) }
        let plan = RouteFirstJourneys.plan(observations: walk + ride, visits: [])
        #expect(plan.journeys.map(\.mode) == [.walking, .driving])
        #expect(plan.journeys[0].end.observation.id == walk[5].id && plan.journeys[1].start.observation.id == walk[5].id)
        #expect(plan.journeys[0].end.kind == .modeChange)
    }

    // MARK: Navigate, vote, via

    /// A main road east along north = 0, a dead-end spur north to a viewpoint at 2,000 m east, and a
    /// dead-end continuation east of the destination junction.
    static func viewpointRoads() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 0), (6_000, 0)])
        roads.way(2, ["highway": "unclassified"], [(2_000, 0), (2_000, 600)], every: 100)
        roads.way(3, ["highway": "tertiary"], [(4_000, 0), (4_000, -1_500)])
        return roads
    }

    @Test func realSinglePhotoDetourToAViewpointSurvives() throws {
        let points = [Self.photo(0, at: 0, 200, 2), Self.photo(1, at: 60, 1_200, 2), Self.photo(2, at: 180, 2_003, 590),
                      Self.photo(3, at: 330, 3_000, 2), Self.photo(4, at: 420, 3_998, -900)]
        #expect(Self.rules(points).isEmpty)
        let journey = try Self.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.viewpointRoads().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.viaObservationIDs == [points[2].id])
        // Out to the viewpoint and back: about 1,180 m more than the direct 4,700 m.
        #expect(abs(route.distanceMeters - 5_880) < 60)
        let viewpoint = try #require(result.placements.first { $0.observationID == points[2].id })
        #expect(viewpoint.basis == .via && (viewpoint.movedMeters ?? 99) < 10)
    }

    @Test func singlePhotoJustBesideTheRoadDoesNotSteer() throws {
        // 45 m off the road: side-of-road error, no via point and no spur.
        let points = [Self.photo(0, at: 0, 200, 2), Self.photo(1, at: 60, 1_200, 2), Self.photo(2, at: 110, 2_045, 45),
                      Self.photo(3, at: 160, 3_000, 2), Self.photo(4, at: 260, 3_998, -900)]
        let journey = try Self.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.viewpointRoads().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.viaObservationIDs.isEmpty && abs(route.distanceMeters - 4_700) < 30)
    }

    @Test func realUTurnWithTwoAgreeingPhotosIsKept() throws {
        // Past the turning for the destination, two photos 90 m and 120 m beyond it, then back.
        let points = [Self.photo(0, at: 0, 200, 2), Self.photo(1, at: 90, 2_500, 2), Self.photo(2, at: 150, 4_090, 2),
                      Self.photo(3, at: 160, 4_120, 2), Self.photo(4, at: 300, 3_998, -900)]
        let journey = try Self.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.viewpointRoads().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.viaObservationIDs.count == 1)
        // 3,800 m to the junction, at least 120 m on and back, then 900 m down the side road.
        #expect(route.distanceMeters > 4_700 + 2 * 115 && route.distanceMeters < 4_700 + 2 * 130)
        let placed = [points[2], points[3]].compactMap { point in result.placements.first { $0.observationID == point.id } }
        #expect(placed.count == 2 && placed.allSatisfy { ($0.movedMeters ?? 99) < 10 })
    }

    /// The motorway runs on east; a slip road leaves it at 5,000 m and curves down to a secondary road.
    static func rampRoads() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(0, 0), (12_000, 0)])
        roads.way(2, ["highway": "motorway_link", "oneway": "yes"], [(5_000, 0), (5_300, -18), (5_600, -60), (5_750, -200)], every: 100)
        roads.way(3, ["highway": "secondary"], [(5_750, -200), (5_750, -1_200)])
        // The next junction is far: missing the slip road costs a 13 km loop.
        roads.way(4, ["highway": "secondary"], [(12_000, 0), (12_000, -1_200), (5_750, -1_200)])
        return roads
    }

    @Test func exitRampIsTakenThoughTheLastMotorwayPhotoSitsBesideIt() throws {
        // The last motorway photo is 4 m from the carriageway and 14 m from the slip road, already past the nose.
        let points = Self.drive(from: 3_200, count: 4) + [Self.photo(10, at: 72, 5_300, -4), Self.photo(11, at: 100, 5_752, -400),
                                                           Self.photo(12, at: 130, 5_752, -800)]
        #expect(Self.rules(points).isEmpty)
        let journey = try Self.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.rampRoads().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.wayIDs.contains(2) && !route.wayIDs.contains(4))
        #expect(route.viaObservationIDs.isEmpty && route.distanceMeters < 3_400)
        // The photo beside the slip road is put on the road travelled, a few metres away.
        let beside = try #require(result.placements.first { $0.observationID == points[4].id })
        #expect(beside.basis == .projected && (beside.movedMeters ?? 99) < 20)
    }

    /// Two streets either side of a river, joined by one footbridge at 600 m east.
    static func riverStreets() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "residential"], [(0, 0), (1_200, 0)], every: 100)
        roads.way(2, ["highway": "residential"], [(0, 160), (1_200, 160)], every: 100)
        roads.way(3, ["highway": "footway"], [(600, 0), (600, 160)])
        return roads
    }

    @Test func walkAcrossABarrierCrossesOnceAtTheBridge() throws {
        // Along the south bank; one position drifts 40 m across the water before the bridge is reached.
        let points = [Self.photo(0, at: 0, 100, -3), Self.photo(1, at: 120, 250, -3), Self.photo(2, at: 240, 400, 42),
                      Self.photo(3, at: 360, 520, -3), Self.photo(4, at: 560, 700, 163), Self.photo(5, at: 740, 900, 163)]
        let journey = try Self.onlyJourney(points)
        #expect(journey.mode == .walking)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.riverStreets().network, mode: .walking))
        let route = try #require(result.isConfident ? result.route : nil)
        // Onto the bridge once: one unbroken run of its way in the route.
        #expect(zip(route.wayIDs, route.wayIDs.dropFirst()).filter { $0 != 3 && $1 == 3 }.count == 1 && route.wayIDs.first != 3)
        #expect(abs(route.distanceMeters - 960) < 15 && route.viaObservationIDs.isEmpty)
        // A car cannot use the footbridge: there is no confident driving route.
        let driven = RouteFirstJourney(id: 0, start: journey.start, end: journey.end, points: journey.points, weak: journey.weak,
            hardViaIDs: [], mode: .driving, modeIsOwners: true)
        let none = try RouteFirstMatcher.match(driven, index: RouteFirstMatcher.index(network: Self.riverStreets().network, mode: .driving))
        #expect(!none.isConfident && none.placements.isEmpty && none.piece(for: Self.movement(points)) == nil)
    }

    @Test func railJourneyFollowsTheLineNotTheParallelRoad() throws {
        var roads = Roads()
        roads.way(1, ["railway": "rail"], [(0, 0), (9_000, 0), (12_000, 2_000)])
        roads.way(2, ["highway": "primary"], [(0, 30), (9_000, 30), (9_000, -3_000), (12_000, -3_000)])
        // Photos from the train, nearer the road than the rails for half the way.
        let points = (0..<7).map { Self.photo($0, at: Double($0) * 40, 500 + Double($0) * 1_600, $0 < 4 ? 22 : ($0 < 6 ? 8 : 741)) }
        let hint = RouteFirstModeHint(interval: DateInterval(start: points[0].timestamp, end: points[6].timestamp), mode: .rail)
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], modeHints: [hint])
        let journey = try #require(plan.journeys.first)
        #expect(journey.mode == .rail && journey.modeIsOwners)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: roads.network, mode: .rail))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(Set(route.wayIDs) == [1])
    }

    @Test func carriagewayWithAnUnrelatedConditionalRuleCarriesTheDrive() throws {
        // A divided road: only the southern carriageway runs east, the way the photos go. It carries a
        // time ban on heavy goods vehicles and a wet-weather speed limit, which do not concern a car.
        func roads(_ rules: [String: String]) -> Roads {
            var roads = Roads()
            roads.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"].merging(rules) { $1 }, [(0, 0), (30_000, 0)])
            roads.way(2, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(30_000, 40), (0, 40)])
            roads.way(3, ["highway": "tertiary"], [(0, 0), (0, 40)])
            roads.way(4, ["highway": "tertiary"], [(30_000, 0), (30_000, 40)])
            return roads
        }
        let journey = try Self.onlyJourney(Self.drive(count: 8))
        let open = roads(["hgv:conditional": "no @ (05:00-02:00)", "maxspeed:conditional": "90 @ wet"])
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: open.network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(Set(route.wayIDs) == [1] && abs(route.distanceMeters - 4_200) < 30)
        // A conditional rule on cars themselves still closes it, and nothing else runs east.
        let closed = roads(["motor_vehicle:conditional": "no @ (Mo-Fr)"])
        #expect(try !RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: closed.network, mode: .driving)).isConfident)
    }

    @Test func photosFarOffTheOnlyRoadAtHandRefuseTheRouteAndNameTheStretch() throws {
        // The drive leaves the one road the network holds for a way it lacks, 1.5 km north, and comes
        // back: three photos up there are too few to be outvoted, and no road runs beside them.
        var roads = Roads()
        roads.way(1, ["highway": "primary", "maxspeed": "110"], [(0, 0), (20_000, 0)])
        let before = (0..<6).map { Self.photo($0, at: Double($0) * 20, 1_000 + Double($0) * 600, 3) }
        let away = [Self.photo(6, at: 243, 8_000, 1_500), Self.photo(7, at: 263, 8_000, 1_500), Self.photo(8, at: 283, 8_600, 1_500)]
        let after = (0..<7).map { Self.photo(9 + $0, at: 407 + Double($0) * 20, 12_000 + Double($0) * 600, 3) }
        let points = before + away + after
        let journey = try Self.onlyJourney(points)
        let index = try RouteFirstMatcher.index(network: roads.network, mode: .driving)
        let refused = try RouteFirstMatcher.match(journey, index: index)
        #expect(!refused.isConfident && refused.failure == .photosDisagree)
        #expect(refused.brokenLeg?.first == points[5].id && refused.brokenLeg?.last == points[9].id)
        // Without the bound the road is drawn past them, as it was.
        var lenient = RouteFirstParameters(); lenient.maximumMissMeters = 100_000
        #expect(try RouteFirstMatcher.match(journey, index: index, parameters: lenient).isConfident)
    }

    @Test func ownerTrustedPositionIsAHardViaPoint() throws {
        // Two roads between the same ends; the southern one is shorter. The owner's position is on the northern.
        var roads = Roads()
        roads.way(1, ["highway": "secondary"], [(0, 0), (4_000, 0)])
        roads.way(2, ["highway": "secondary"], [(0, 0), (0, 700), (4_000, 700), (4_000, 0)])
        let points = [Self.photo(0, at: 0, 300, 2), Self.photo(1, at: 150, 2_000, 702), Self.photo(2, at: 400, 3_700, 2)]
        let index = try RouteFirstMatcher.index(network: roads.network, mode: .driving)
        // A lone photo 700 m away is a via point by the vote as well; make it weak so only the owner can keep it.
        var loose = RouteFirstParameters(); loose.viaStrongMeters = 5_000
        let plain = try RouteFirstMatcher.match(Self.onlyJourney(points, parameters: loose), index: index, parameters: loose)
        #expect(plain.route.map { abs($0.distanceMeters - 3_400) < 20 } == true)
        let trusted = try Self.onlyJourney(points, owners: [points[1].id], parameters: loose)
        #expect(trusted.hardViaIDs == [points[1].id])
        let result = try RouteFirstMatcher.match(trusted, index: index, parameters: loose)
        let route = try #require(result.isConfident ? result.route : nil)
        #expect(route.wayIDs.contains(2) && abs(route.distanceMeters - 6_000) < 30)
        #expect(result.placements.first { $0.observationID == points[1].id }?.basis == .ownerVia)
        // A position the owner set is never flagged, whatever it looks like.
        var drive = Self.drive(count: 8)
        drive.insert(Self.photo(100, at: 63, 2_800, 3), at: 4)
        #expect(RouteFirstWeakPositions.flags(drive, exempt: [drive[4].id]).isEmpty)
        drive[4] = Self.photo(100, at: 63, 2_800, 3, origin: .humanPhotoPlace)
        #expect(RouteFirstWeakPositions.flags(drive).isEmpty)
    }

    // MARK: Result

    @Test func sameInputGivesTheSameRouteInAnyOrder() throws {
        let points = [Self.photo(0, at: 0, 200, 2), Self.photo(1, at: 60, 1_200, 2), Self.photo(2, at: 180, 2_003, 590),
                      Self.photo(3, at: 330, 3_000, 2), Self.photo(4, at: 420, 3_998, -900)]
        let index = try RouteFirstMatcher.index(network: Self.viewpointRoads().network, mode: .driving)
        let first = try RouteFirstMatcher.match(Self.onlyJourney(points), index: index)
        let again = try RouteFirstMatcher.match(Self.onlyJourney(points.reversed()), index: index)
        let rebuilt = try RouteFirstMatcher.match(Self.onlyJourney(points.shuffled()),
            index: RouteFirstMatcher.index(network: Self.viewpointRoads().network, mode: .driving))
        for other in [again, rebuilt] {
            #expect(other.route?.geometry == first.route?.geometry && other.route?.wayIDs == first.route?.wayIDs)
            #expect(other.placements == first.placements && other.route?.score == first.route?.score)
        }
        #expect(RouteFirstWeakPositions.flags(points.reversed()) == RouteFirstWeakPositions.flags(points))
    }

    @Test func noConfidentRouteWhenNothingFits() throws {
        let index = try RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving)
        // 60 m/s along a 110 km/h road: possible on the ground, but not on this road.
        let fast = [Self.photo(0, at: 0, 1_000, 3), Self.photo(1, at: 50, 4_000, 3), Self.photo(2, at: 150, 10_000, 3)]
        let late = try RouteFirstMatcher.match(Self.onlyJourney(fast), index: index)
        #expect(!late.isConfident && late.failure == .infeasibleTime && late.placements.isEmpty)
        #expect(late.piece(for: Self.movement(fast)) == nil)
        // Nothing within reach of the destination.
        let away = [Self.photo(0, at: 0, 1_000, 3), Self.photo(1, at: 600, 9_000, 5_000)]
        #expect(try RouteFirstMatcher.match(Self.onlyJourney(away), index: index).failure == .noNetworkNearAnchor)
        // Most photos far from any route between the anchors: the photos disagree.
        let astray = [Self.photo(0, at: 0, 1_000, 3), Self.photo(1, at: 100, 3_000, 400), Self.photo(2, at: 200, 5_000, 420),
                      Self.photo(3, at: 300, 7_000, 3)]
        #expect(try RouteFirstMatcher.match(Self.onlyJourney(astray), index: index).failure == .photosDisagree)
        // Against a one-way ring: the only legal way to a point 1 km behind is 13 km round.
        var ring = Roads()
        ring.way(1, ["highway": "primary", "oneway": "yes"], [(0, 0), (5_000, 0), (5_000, 2_000), (0, 2_000), (0, 0)])
        var wrinkle = RouteFirstParameters(); wrinkle.wrinkleRatio = 1.5
        let back = [Self.photo(0, at: 0, 3_000, 3), Self.photo(1, at: 3_000, 2_000, 3)]
        var asADrive = wrinkle; asADrive.walkingMetersPerSecond = 0
        let looped = try RouteFirstMatcher.match(Self.onlyJourney(back, parameters: asADrive),
            index: RouteFirstMatcher.index(network: ring.network, mode: .driving), parameters: wrinkle)
        #expect(looped.failure == .wrinkle && abs((looped.route?.distanceMeters ?? 0) - 13_000) < 30)
    }

    @Test func resultCutsBackToMovementsWithSharedBoundaryPositions() throws {
        var points = Self.drive(count: 9)
        points.insert(Self.photo(100, at: 63, 2_800, 3), at: 4)        // a stale repeat inside the second movement
        let journey = try Self.onlyJourney(points)
        let result = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving))
        let route = try #require(result.isConfident ? result.route : nil)
        // Today's fragments: 0…3, 3…4 (the zero-length repeat), 4…6, 6…9.
        let fragments = [Array(points[0...3]), Array(points[3...4]), Array(points[4...6]), Array(points[6...9])].map(Self.movement)
        let pieces = fragments.compactMap { result.piece(for: $0) }
        #expect(pieces.count == 4)
        #expect(abs(pieces.reduce(0) { $0 + $1.distanceMeters } - route.distanceMeters) < 1)
        for (before, after) in zip(pieces, pieces.dropFirst()) {
            #expect(before.geometry.last == after.geometry.first)
            #expect(before.placements.last == after.placements.first)
        }
        #expect(pieces.first?.geometry.first == route.geometry.first && pieces.last?.geometry.last == route.geometry.last)
        #expect(pieces.allSatisfy { $0.wayIDs.count == $0.geometry.count - 1 })
        // A movement reaching outside the journey has no piece.
        #expect(result.piece(for: Self.movement([points[8], Self.photo(200, at: 900, 9_000, 3)])) == nil)
    }
}
