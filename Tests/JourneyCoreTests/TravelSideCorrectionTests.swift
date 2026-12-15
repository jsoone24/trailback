import Foundation
import Testing
@testable import JourneyCore

/// `RoadSideCorrection` for the means of travel other than a car: the same rule, each in its own
/// network and speeds. Everything is on a made-up grid near (0, 0), where 0.00001 degrees is 1.1 m.
struct TravelSideCorrectionTests {
    typealias Photo = (String, Int, Double, Double, Double?)

    /// Two parallel ways 33 m apart, 3.3 km to the west and to the east: one along latitude 0, drawn
    /// with close nodes where the first photo is (longitude 0), and one north of it, drawn with close
    /// nodes at `photo`, where the photo on the wrong side is. So each of those two photos has its
    /// three nearest pieces of way on its own side, as on a winding path or a street with many nodes.
    /// Both have a node at longitude `join`, numbered 107 and 207; `joined` adds the ways that join the two.
    static func parallel(photo: Double, tags: String, northReversed: Bool = false, join: Double = 0.02, joined: String) -> String {
        func close(_ centre: Double) -> [Double] { [-0.00002, -0.00001, 0, 0.00001, 0.00002].map { centre + $0 } }
        let south = [-0.03] + close(0) + [join, 0.03], north = [-0.03] + close(photo) + [join, 0.03]
        func nodes(_ longitudes: [Double], latitude: String, from id: Int) -> String {
            longitudes.enumerated().map { "<node id='\(id + $0.offset)' lat='\(latitude)' lon='\(String(format: "%.6f", $0.element))'/>" }.joined()
        }
        func way(_ id: Int, _ refs: [Int]) -> String {
            "<way id='\(id)'>" + refs.map { "<nd ref='\($0)'/>" }.joined() + tags + "</way>"
        }
        let northRefs = Array(201...208)
        return "<osm>" + nodes(south, latitude: "0", from: 101) + nodes(north, latitude: ".0003", from: 201)
            + way(20, Array(101...108)) + way(21, northReversed ? northRefs.reversed() : northRefs) + joined + "</osm>"
    }

    /// Two footpaths along a river, the south bank (way 20) and the north bank (way 21), joined by one
    /// bridge (way 22) east of the photos: 2.2 km east, or at `bridge`.
    static func banks(bridge: Double = 0.02) -> String {
        parallel(photo: 0.003, tags: "<tag k='highway' v='footway'/>", join: bridge,
            joined: "<way id='22'><nd ref='107'/><nd ref='207'/><tag k='highway' v='footway'/><tag k='bridge' v='yes'/></way>")
    }

    /// Two one-way streets, eastbound along latitude 0 (way 20) and westbound north of it (way 21),
    /// joined only by one-way streets 3.3 km east (way 32) and west (way 33).
    static let onewayPair = parallel(photo: 0.004, tags: "<tag k='highway' v='residential'/><tag k='oneway' v='yes'/>", northReversed: true,
        joined: "<way id='32'><nd ref='108'/><nd ref='208'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>"
            + "<way id='33'><nd ref='201'/><nd ref='101'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>")

    /// Walking east along the south bank; the second position is recorded on the north bank.
    static let farBank: [Photo] = [("A", 0, 0.00001, 0.000005, 5), ("B", 180, 0.00028, 0.003005, nil)]

    // MARK: Walking

    @Test func walkerRecordedOnTheFarBankIsMovedOntoTheBankWalked() async throws {
        let scene = try await RoadSideCorrectionTests.scene(Self.farBank); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.banks(), mode: .walking)
        let option = try #require(proposal.options.first)
        // 334 m along the south bank, not 4 km over the bridge and back.
        #expect(option.path.feasibleUnderProfile == true && option.path.distanceMeters < 400 && Set(option.path.wayIDs) == [20])
        let adjustment = try #require(proposal.positionAdjustments?.first)
        #expect(proposal.positionAdjustments?.count == 1)
        let moved = try #require(proposal.points.first { $0.id == adjustment.observationID })
        #expect(moved.coordinate == adjustment.recorded && abs(moved.coordinate.latitude - 0.00028) < 1e-6)
        #expect(abs(adjustment.placed.latitude) < 1e-7 && adjustment.movedMeters > 25 && adjustment.movedMeters <= RoadSideCorrection.Rule.walking.maximumMoveMeters)
        #expect(option.path.method.contains("inferred"))
        // Asking again returns the saved match.
        #expect(try await scene.library.proposeRoadRoute(tripID: scene.trip.trip.id, movementID: proposal.movementID,
            datasetID: proposal.datasetID, mode: .walking).id == proposal.id)
    }

    @Test func walkerWithTimeToCrossTheBridgeIsLeftOnTheFarBank() async throws {
        // 59 minutes between the two photos: 4 km over the bridge and back is a walk.
        let scene = try await RoadSideCorrectionTests.scene([Self.farBank[0], ("B", 3540, 0.00028, 0.003005, nil)]); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.banks(), mode: .walking)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 4000 && option.path.wayIDs.contains(22))
    }

    @Test func walkerWhoCrossedAndStayedOnTheFarBankIsNotMoved() async throws {
        // Over a bridge 1 km east, then two photos on the north bank, 45 m apart. The way through the
        // first of them is five times the way past it, but the next one is on the north bank too:
        // matching the first to the south bank would need the second pushed 31 m from where it was
        // recorded, and a position that is not suspect is never pushed away.
        let scene = try await RoadSideCorrectionTests.scene([("A", 0, 0.00001, 0.000005, 5), ("P", 600, 0.00028, 0.003005, nil), ("B", 840, 0.00028, 0.0026, nil)])
        defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.banks(bridge: 0.0092), mode: .walking)
        try #require(proposal.points.count == 3)
        let option = try #require(proposal.options.first)
        #expect(RoadSideCorrection.outAndBackPoints(points: proposal.points, path: option.path, rule: .walking) == [1])
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 1700 && option.path.wayIDs.filter { $0 == 22 }.count == 1 && option.snaps.map(\.wayID) == [20, 21, 21])
    }

    @Test func walkersMiddlePositionOnTheFarBankIsMovedOnlyWhenTheCrossingsDoNotFitTheTime() async throws {
        // The middle photo is 31 m from the bank walked, the bridge 1 km east. Ten minutes a leg leave
        // time to cross, take the photo and come back, which is an ordinary thing to do on foot: the
        // position stays where it was recorded, with or without a recorded accuracy.
        func photos(_ accuracy: Double?, leg: Int) -> [Photo] {
            [("A", 0, 0.00001, 0.000005, 5), ("P", leg, 0.00028, 0.003005, accuracy), ("B", 2 * leg, 0.00001, -0.000005, nil)]
        }
        for accuracy in [nil, 12.0] {
            let scene = try await RoadSideCorrectionTests.scene(photos(accuracy, leg: 600)); defer { scene.fixture.clean() }
            let kept = try await scene.route(network: Self.banks(bridge: 0.0092), mode: .walking)
            try #require(kept.points.count == 3)
            let first = try #require(kept.options.first)
            #expect(kept.positionAdjustments == nil && first.path.feasibleUnderProfile == true && first.path.distanceMeters > 2000)
            #expect(first.snaps.map(\.wayID) == [20, 21, 20])
            // The way through the position is long, but nothing says it was not walked.
            #expect(RoadSideCorrection.outAndBackPoints(points: kept.points, path: first.path, rule: .walking) == [1])
            let suspects = RoadSideCorrection.suspects(points: kept.points, durations: [600, 600], path: first.path, rule: .walking)
            #expect(suspects.legs.isEmpty && suspects.through.isEmpty)
        }
        // Two and a half minutes a leg: 1 km and more over the bridge is not walked in that, 335 m
        // along the bank is. With a recorded accuracy of 12 m the search reaches 36 m and the position
        // is moved; with 5 m a walker's position is held within 25 m and stays as recorded.
        let loose = try await RoadSideCorrectionTests.scene(photos(12, leg: 150)); defer { loose.fixture.clean() }
        let moved = try await loose.route(network: Self.banks(bridge: 0.0092), mode: .walking)
        try #require(moved.points.count == 3)
        #expect(moved.positionAdjustments?.map(\.observationID) == [moved.points[1].id])
        #expect(moved.options.first.map { $0.path.feasibleUnderProfile == true && $0.path.distanceMeters < 800 && Set($0.path.wayIDs) == [20] } == true)
        let exact = try await RoadSideCorrectionTests.scene(photos(5, leg: 150)); defer { exact.fixture.clean() }
        let held = try await exact.route(network: Self.banks(bridge: 0.0092), mode: .walking)
        #expect(held.positionAdjustments == nil && held.options.allSatisfy { $0.path.distanceMeters > 2000 })
        #expect(RoadSideCorrection.Rule.walking.minimumSearchMeters < RoadSideCorrection.Rule.driving.minimumSearchMeters)
    }

    /// Over the bridge 1 km east, two photos on the north bank 45 m and a minute apart, and back to
    /// the south bank.
    static func visit(leg: Int) -> [Photo] {
        [("A", 0, 0.00001, 0.000005, 5), ("P", leg, 0.00028, 0.003005, nil), ("Q", leg + 60, 0.00028, 0.00341, nil), ("B", 2 * leg + 60, 0.00001, -0.000005, nil)]
    }

    @Test func walkerWhoCrossedTookTwoPhotosAndCameBackIsNotMoved() async throws {
        // Each of the two photos on the north bank is reached and left by a detour, taken alone. But
        // they say the same thing, and ten minutes a leg are time for the bridge: both stay.
        let scene = try await RoadSideCorrectionTests.scene(Self.visit(leg: 600)); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.banks(bridge: 0.0092), mode: .walking)
        try #require(proposal.points.count == 4)
        let option = try #require(proposal.options.first)
        #expect(RoadSideCorrection.outAndBackPoints(points: proposal.points, path: option.path, rule: .walking) == [1, 2])
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 2000 && option.path.wayIDs.filter { $0 == 22 }.count == 2 && option.snaps.map(\.wayID) == [20, 21, 21, 20])
    }

    @Test func walkersTwoPositionsOnTheFarBankAreMovedWhenTheCrossingsDoNotFitTheTime() async throws {
        // The same four photos with a little over three minutes for each crossing: no one walks 1.7 km in
        // that. Both positions on the north bank are then readings from the wrong side.
        let scene = try await RoadSideCorrectionTests.scene(Self.visit(leg: 200)); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.banks(bridge: 0.0092), mode: .walking)
        try #require(proposal.points.count == 4)
        let option = try #require(proposal.options.first)
        #expect(option.path.feasibleUnderProfile == true && option.path.distanceMeters < 900 && Set(option.path.wayIDs) == [20])
        #expect(proposal.positionAdjustments?.map(\.observationID) == [proposal.points[1].id, proposal.points[2].id])
        #expect(proposal.positionAdjustments?.allSatisfy { $0.movedMeters <= RoadSideCorrection.Rule.walking.maximumMoveMeters } == true)
    }

    @Test func walkersPositionTheOwnerTrustsIsNotMoved() async throws {
        let scene = try await RoadSideCorrectionTests.scene(Self.farBank); defer { scene.fixture.clean() }
        try await scene.library.choosePhotoPlacement(tripID: scene.trip.trip.id, photoID: try #require(scene.photoIDs["B"]), choice: .recorded)
        let proposal = try await scene.route(network: Self.banks(), mode: .walking)
        #expect(proposal.positionAdjustments == nil && proposal.options.allSatisfy { $0.path.distanceMeters > 4000 })
    }

    @Test func sameWalkGivesTheSameMove() async throws {
        let first = try await RoadSideCorrectionTests.scene(Self.farBank); defer { first.fixture.clean() }
        let second = try await RoadSideCorrectionTests.scene(Self.farBank); defer { second.fixture.clean() }
        let a = try await first.route(network: Self.banks(), mode: .walking), b = try await second.route(network: Self.banks(), mode: .walking)
        #expect(a.options.map(\.path.geometry) == b.options.map(\.path.geometry))
        #expect(a.positionAdjustments?.map(\.placed) == b.positionAdjustments?.map(\.placed) && a.positionAdjustments != nil)
    }

    @Test func driverWithTwoPositionsOnTheParallelStreetAndTimeToGoRoundIsLeftThere() async throws {
        // The same visit by car on two parallel two-way streets joined 1 km east. Two positions that
        // follow each other are evidence of having been on the other street, and ten minutes a leg
        // are time for it.
        let streets = Self.parallel(photo: 0.003, tags: "<tag k='highway' v='residential'/>", join: 0.0092,
            joined: "<way id='22'><nd ref='107'/><nd ref='207'/><tag k='highway' v='residential'/></way>")
        let scene = try await RoadSideCorrectionTests.scene(Self.visit(leg: 600)); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: streets, mode: .driving)
        try #require(proposal.points.count == 4)
        let option = try #require(proposal.options.first)
        #expect(RoadSideCorrection.outAndBackPoints(points: proposal.points, path: option.path) == [1, 2])
        #expect(RoadSideCorrection.suspects(points: proposal.points, durations: [600, 60, 600], path: option.path, rule: .driving).through.isEmpty)
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 2000 && option.snaps.map(\.wayID) == [20, 21, 21, 20])
        // One position there alone, with the same time for it, stays as well: a car may have driven
        // to that street and back, and two-way streets are not the two carriageways of one road.
        // (It was moved whatever the time before; a real stop on the other street was rewritten.)
        let single = try await RoadSideCorrectionTests.scene([Self.visit(leg: 600)[0], Self.visit(leg: 600)[1], ("B", 1200, 0.00001, -0.000005, nil)])
        defer { single.fixture.clean() }
        let stopped = try await single.route(network: streets, mode: .driving)
        #expect(stopped.positionAdjustments == nil && stopped.options.first.map { $0.path.distanceMeters > 2000 && $0.snaps.map(\.wayID) == [20, 21, 20] } == true)
    }

    // MARK: Cycling

    /// Riding east; the second position is recorded on the westbound street.
    static let wrongStreet: [Photo] = [("A", 0, 0.00001, 0.000005, nil), ("B", 60, 0.00028, 0.004005, nil)]

    @Test func cyclistRecordedOnTheOtherStreetOfAOneWayPairIsMovedOntoTheOneRidden() async throws {
        let scene = try await RoadSideCorrectionTests.scene(Self.wrongStreet); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.onewayPair, mode: .cycling)
        let option = try #require(proposal.options.first)
        #expect(option.path.mode == .cycling && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters < 500 && Set(option.path.wayIDs) == [20])
        #expect(proposal.positionAdjustments?.count == 1)
        #expect(proposal.positionAdjustments?.allSatisfy { $0.movedMeters > 25 && $0.movedMeters <= RoadSideCorrection.Rule.cycling.maximumMoveMeters } == true)
    }

    @Test func cyclistWithTimeToRideRoundIsLeftOnTheOtherStreet() async throws {
        // Ten minutes: 6 km round the eastern end is a ride.
        let scene = try await RoadSideCorrectionTests.scene([Self.wrongStreet[0], ("B", 600, 0.00028, 0.004005, nil)]); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.onewayPair, mode: .cycling)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 6000 && option.path.wayIDs.contains(32))
    }

    @Test func cyclistWhoRodeRoundBetweenThreePhotosIsLeftOnTheOtherStreet() async throws {
        let scene = try await RoadSideCorrectionTests.scene([("A", 0, 0.00001, 0.000005, nil), ("P", 480, 0.00028, 0.004005, nil), ("B", 960, 0.00028, -0.0005, nil)])
        defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.onewayPair, mode: .cycling)
        try #require(proposal.points.count == 3)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 6000 && option.path.wayIDs.contains(32) && !option.path.wayIDs.contains(33))
    }

    // MARK: A hop with no known means of travel

    @Test func hopTriedAsAWalkAndAsADriveIsCorrectedOnlyWhereItsOwnSpeedAllows() async throws {
        // 445 m in a minute. As a drive the position on the westbound street is moved and the road
        // fits. As a walk the same move would leave 445 m in a minute, which no one walks: the walk
        // keeps its recorded positions and stays impossible, so it is not preferred to the drive.
        let scene = try await RoadSideCorrectionTests.scene(Self.wrongStreet); defer { scene.fixture.clean() }
        let drive = try await scene.route(network: Self.onewayPair, mode: .driving)
        #expect(drive.positionAdjustments?.count == 1)
        #expect(drive.options.first.map { $0.path.feasibleUnderProfile == true && $0.path.distanceMeters < 500 } == true)
        let walk = try await scene.library.proposeRoadRoute(tripID: scene.trip.trip.id, movementID: drive.movementID,
            datasetID: drive.datasetID, mode: .walking)
        #expect(walk.positionAdjustments == nil && !walk.options.isEmpty)
        #expect(walk.options.allSatisfy { $0.path.feasibleUnderProfile == false && $0.path.distanceMeters > 5000 })
    }

    @Test func movingPositionsTogetherDoesNotMakeAWalkOfAHopTooFastToWalk() throws {
        func point(_ seconds: Double, _ longitude: Double) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: Date(timeIntervalSince1970: seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: nil, origin: .photoGPS, sourcePath: "synthetic")
        }
        // Recorded 445 m apart. The corrected walk is a made-up 340 m, as if both ends had been moved
        // towards each other; the first match was 6 km.
        func path(meters: Double, from: Double, to: Double) throws -> NetworkPath {
            var path = NetworkPath(id: UUID(), mode: .walking, waypointNodeIDs: [1, 2], nodeIDs: [1, 2], wayIDs: [1],
                geometry: [try GeoCoordinate(latitude: 0, longitude: from), try GeoCoordinate(latitude: 0, longitude: to)],
                distanceMeters: meters, matchingCost: meters, minimumDurationUnderProfile: meters / 3, minimumLegDurations: [meters / 3],
                feasibleUnderProfile: true, method: "synthetic", assumptions: [])
            path.matchedWaypointVertices = [0, 1]
            return path
        }
        let points = [try point(0, 0), try point(120, 0.004)]
        let accepts = { (seconds: Double) in
            RoadSideCorrection.accepts(try path(meters: 340, from: 0.0005, to: 0.00356), over: try path(meters: 6000, from: 0, to: 0.054),
                points: points, legs: [0], durations: [seconds], rule: .walking)
        }
        #expect(try accepts(150))     // 445 m in 150 s can be walked
        #expect(try !accepts(120))    // the moved 340 m fits 120 s at 3 m/s, the recorded 445 m does not
        #expect(try !accepts(100))    // nor does the moved road itself
    }

    @Test func eachMeansOfTravelHasItsOwnSpeedAndReach() throws {
        let rules: [RoadSideCorrection.Rule] = [.walking, .cycling, .driving, .rail, .ferry]
        #expect(rules.map(\.envelopeMetersPerSecond) == [3, 15, 200 / 3.6, 100, 25])
        #expect(rules.allSatisfy { $0.minimumSearchMeters <= $0.maximumMoveMeters && $0.maximumMoveMeters == 60 && $0.detourExcessMeters >= 200 })
        #expect(RoadSideCorrection.Rule.road(.walking) == .walking && RoadSideCorrection.Rule.road(.cycling) == .cycling && RoadSideCorrection.Rule.road(.driving) == .driving)
        #expect(RoadSideCorrection.Rule.transport(.rail) == .rail && RoadSideCorrection.Rule.transport(.ferry) == .ferry)
        #expect(RoadSideCorrection.Rule.transport(.flight) == nil && RoadSideCorrection.Rule.transport(.unknown) == nil)
        func point(_ accuracy: Double?) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: Date(timeIntervalSince1970: 0),
                coordinate: try GeoCoordinate(latitude: 0, longitude: 0), accuracyMeters: accuracy, origin: .photoGPS, sourcePath: "synthetic")
        }
        let radius = { (accuracy: Double?, rule: RoadSideCorrection.Rule) in
            RoadSideCorrection.searchRadii(points: [try point(accuracy)], legs: [], through: [0], trustedPhotoIDs: [], rule: rule)[0]
        }
        let exact = [try radius(5, .walking), try radius(5, .driving), try radius(5, .rail)]
        let walker = [try radius(15, .walking), try radius(100, .walking), try radius(nil, .walking)]
        #expect(exact == [25, 40, 40] && walker == [45, 60, 60])
    }

    // MARK: Rail

    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func observation(_ seconds: Double, _ latitude: Double, _ longitude: Double, photoID: UUID? = nil,
                            origin: TrackObservation.Origin = .photoGPS) throws -> TrackObservation {
        TrackObservation(sourceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, segmentID: "synthetic",
            timestamp: start.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude),
            accuracyMeters: nil, origin: origin, sourcePath: photoID.map { "photos/\($0.uuidString)/embeddedGPS" } ?? "synthetic")
    }

    static func network(nodes: [(Double, Double)], ways: [(Int64, [Int64], [String: String])]) throws -> RoadNetwork {
        RoadNetwork(nodes: try Dictionary(uniqueKeysWithValues: nodes.enumerated().map { index, point in
            let id = Int64(index + 1)
            return (id, NetworkNode(id: id, coordinate: try GeoCoordinate(latitude: point.0, longitude: point.1), tags: [:]))
        }), ways: ways.map { NetworkWay(id: $0.0, nodeIDs: $0.1, tags: $0.2) }, restrictions: [], warnings: [])
    }

    /// The line travelled (way 1) runs east along latitude 0. A neighbouring line (way 2) comes in from
    /// the north, runs 17 m beside it for 2.9 km, drawn with close nodes where the photo is, and joins
    /// it only at a junction 3.3 km east. A street (way 3) runs between the two lines.
    static func lines() throws -> RoadNetwork {
        try network(nodes: [(0, -0.01), (0, 0.03), (0.01, 0.002), (0.00015, 0.0035), (0.00015, 0.00398), (0.00015, 0.00399),
                            (0.00015, 0.004), (0.00015, 0.00401), (0.00015, 0.00402), (0.00015, 0.0299), (0.00008, -0.01), (0.00008, 0.03)],
            ways: [(1, [1, 2], ["railway": "rail"]), (2, [3, 4, 5, 6, 7, 8, 9, 10, 2], ["railway": "rail"]),
                   (3, [11, 12], ["highway": "residential"])])
    }

    /// On the train: a photo on the line, one recorded a metre from the neighbouring line, one on the line again.
    static func ride(middleAfter seconds: Double = 30, photoID: UUID? = nil) throws -> [TrackObservation] {
        [try observation(0, 0, 0), try observation(seconds, 0.00014, 0.004005, photoID: photoID), try observation(2 * seconds, 0, 0.008)]
    }

    @Test func trainPositionBesideANeighbouringLineIsMovedOntoTheLineTravelled() throws {
        let points = try Self.ride()
        // Left where it was recorded, the train runs to the junction and back along the other line.
        let detour = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: points, maximumSnapDistance: 50).first)
        #expect(detour.distanceMeters > 6000 && detour.wayIDs.contains(2) && detour.positionAdjustments == nil)
        let paths = try TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: points, maximumSnapDistance: 50, movingAsideExcept: [])
        let path = try #require(paths.first)
        #expect(path.feasibleUnderProfile && path.distanceMeters < 1000 && Set(path.wayIDs) == [1])
        let moved = try #require(path.positionAdjustments?.first { $0.observationID == points[1].id })
        // 16 m from where it was recorded onto the line; the observation itself is unchanged.
        #expect(moved.recorded == points[1].coordinate && abs(moved.placed.latitude) < 1e-7 && moved.movedMeters > 10 && moved.movedMeters < 20)
        #expect(path.positionAdjustments?.allSatisfy { $0.movedMeters <= RoadSideCorrection.Rule.rail.maximumMoveMeters } == true)
        #expect(path.snaps.map(\.wayID) == [1, 1, 1])
        // The same again, in every detail but the candidates' own ids.
        let again = try TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: points, maximumSnapDistance: 50, movingAsideExcept: [])
        #expect(again.count == paths.count && zip(again, paths).allSatisfy { $0.matchesComputation($1) && $0.positionAdjustments == $1.positionAdjustments })
    }

    @Test func trainPositionOnAStreetBesideTheLineStaysOnTheLine() throws {
        // The middle photo is recorded on the street 9 m north of the line. A street is no way for a
        // train: the position is matched to a railway line, and to the one travelled.
        let points = [try Self.observation(0, 0, 0), try Self.observation(30, 0.00008, 0.006), try Self.observation(60, 0, 0.008)]
        let path = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: points, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(path.feasibleUnderProfile && path.distanceMeters < 1000 && Set(path.wayIDs) == [1] && !path.wayIDs.contains(3))
    }

    @Test func trainThatHadTimeToRunToTheJunctionAndBackIsLeftOnTheOtherLine() throws {
        // Two photos ten minutes apart, the second beside the neighbouring line: 6 km by the junction
        // is a train ride. With 20 seconds between them it is not, and the second is moved.
        let slow = [try Self.observation(0, 0, 0), try Self.observation(600, 0.00014, 0.004005)]
        let kept = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: slow, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(kept.positionAdjustments == nil && kept.feasibleUnderProfile && kept.distanceMeters > 6000 && kept.wayIDs.contains(2))
        let fast = [try Self.observation(0, 0, 0), try Self.observation(20, 0.00014, 0.004005)]
        let moved = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: fast, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(moved.positionAdjustments?.count == 1 && moved.feasibleUnderProfile && moved.distanceMeters < 500 && Set(moved.wayIDs) == [1])
    }

    @Test func trainWithTwoPositionsBesideTheOtherLineAndTimeToRunThereIsLeftOnIt() throws {
        // Two photos 55 m apart beside the neighbouring line, five minutes from the photos on the
        // first line: they agree with each other, and there was time for the junction both ways.
        let points = [try Self.observation(0, 0, 0), try Self.observation(300, 0.00014, 0.004005),
                      try Self.observation(330, 0.00014, 0.0045), try Self.observation(630, 0, 0.0005)]
        let plain = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: points, maximumSnapDistance: 50).first)
        let path = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: points, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(path.positionAdjustments == nil && path.feasibleUnderProfile && path.distanceMeters > 10_000 && path.matchesComputation(plain))
        #expect(path.snaps.map(\.wayID) == [1, 2, 2, 1])
        // Ten seconds from them there was not: both are moved onto the line travelled.
        let fast = [try Self.observation(0, 0, 0), try Self.observation(10, 0.00014, 0.004005),
                    try Self.observation(12, 0.00014, 0.0045), try Self.observation(22, 0, 0.0005)]
        let moved = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: fast, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(moved.positionAdjustments?.count == 2 && moved.feasibleUnderProfile && moved.distanceMeters < 1000 && Set(moved.wayIDs) == [1])
    }

    @Test func trainFewerMoveTrialsSideBySideKeepWhatOneByOneKeeps() throws {
        // The moves of a train's positions tried on four workers give the lines, the moves and the
        // failure one worker gives. The divided road of the road tests laid as two one-way tracks has
        // layouts where two sets of moves are tried at once.
        let road = try OSMNetworkParser.parse(Data(RoadSideCorrectionTests.roads().utf8))
        let tracks = RoadNetwork(nodes: road.nodes, ways: road.ways.map { way in
            NetworkWay(id: way.id, nodeIDs: way.nodeIDs, tags: way.tags.filter { $0.key == "oneway" }.merging(["railway": "rail"]) { kept, _ in kept })
        }, restrictions: [], warnings: [])
        var rides: [(RoadNetwork, [TrackObservation], Double)] = [
            (try Self.lines(), try Self.ride(), 50),
            (try Self.lines(), [try Self.observation(0, 0, 0), try Self.observation(10, 0.00014, 0.004005),
                                try Self.observation(12, 0.00014, 0.0045), try Self.observation(22, 0, 0.0005)], 50),
            (try Self.station(), [try Self.observation(0, 0, 0), try Self.observation(3, 0.00014, 0.000705)], 15),
        ]
        for layout in RoadSideCorrectionTests.fewerMoveLayouts {
            rides.append((tracks, try layout.map { _, seconds, latitude, longitude, accuracy in
                TrackObservation(sourceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, segmentID: "synthetic",
                    timestamp: Self.start.addingTimeInterval(Double(seconds)), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude),
                    accuracyMeters: accuracy, origin: .photoGPS, sourcePath: "synthetic")
            }, 50))
        }
        var sideBySide = 0
        for (network, points, radius) in rides {
            let before = points.first.map { RoadSideCorrection.sideBySideRounds.count($0.id) } ?? 0
            let found = [1, 4].map { width in
                Result { try TransportNetworkRouter.evaluate(in: network, mode: .rail, points: points, maximumSnapDistance: radius,
                                                             movingAsideExcept: [], width: width) }.map { result in
                    result.paths.map { "\($0.wayIDs) \($0.distanceMeters) \($0.geometry.count) \($0.feasibleUnderProfile) \(String(describing: $0.positionAdjustments))" }
                        + ["\(String(describing: result.failure)) \(String(describing: result.kind))"]
                }
            }
            #expect(ParallelWork.sameOutcome(found[0], found[1], ==))
            sideBySide += (points.first.map { RoadSideCorrection.sideBySideRounds.count($0.id) } ?? 0) - before
        }
        // The side-by-side path was taken: two rides try two sets at once.
        #expect(sideBySide >= 2)
    }

    /// The line travelled (way 1) along latitude 0; a neighbouring line (way 2) 17 m north of it that
    /// joins it only 3.3 km east, drawn with close nodes where the second photo is; and a third line
    /// (way 3) that ends south of the two photos, so its end is the nearest point of it to both.
    static func station() throws -> RoadNetwork {
        try network(nodes: [(0, -0.01), (0, 0.03), (0.01, 0.0006), (0.00015, 0.00068), (0.00015, 0.00069), (0.00015, 0.0007),
                            (0.00015, 0.00071), (0.00015, 0.00072), (0.00015, 0.0299), (-0.0002, 0.00035), (-0.01, 0.00035)],
            ways: [(1, [1, 2], ["railway": "rail"]), (2, [3, 4, 5, 6, 7, 8, 9, 2], ["railway": "rail"]),
                   (3, [10, 11], ["railway": "rail"])])
    }

    @Test func correctedTrainMatchWithAnAlternativeOfNoLengthStillGivesItsCandidates() throws {
        // Two photos three seconds and 78 m apart. Once both may use other lines, one alternative puts
        // them on the same end of the third line: a way of no length, which is no candidate and must
        // not take the others with it.
        let points = [try Self.observation(0, 0, 0), try Self.observation(3, 0.00014, 0.000705)]
        let plain = try TransportNetworkRouter.evaluate(in: Self.station(), mode: .rail, points: points, maximumSnapDistance: 15)
        #expect(plain.paths.first.map { $0.distanceMeters > 6000 && !$0.feasibleUnderProfile } == true)
        let aside = try TransportNetworkRouter.evaluate(in: Self.station(), mode: .rail, points: points, maximumSnapDistance: 15, movingAsideExcept: [])
        let path = try #require(aside.paths.first)
        #expect(aside.failure == nil && path.feasibleUnderProfile && path.distanceMeters < 100 && path.positionAdjustments?.isEmpty == false)
        #expect(aside.paths.allSatisfy { $0.geometry.count >= 2 && $0.distanceMeters > 0 })
    }

    @Test func trainPositionTheOwnerTrustsOrPlacedIsNotMoved() throws {
        let photo = UUID()
        let trusted = try Self.ride(photoID: photo)
        let kept = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: trusted, maximumSnapDistance: 50, movingAsideExcept: [photo]).first)
        #expect(kept.positionAdjustments?.contains { $0.observationID == trusted[1].id } != true && kept.distanceMeters > 6000)
        // The same photo, not trusted, is moved.
        let free = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: trusted, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(free.distanceMeters < 1000)
        var placed = try Self.ride()
        placed[1] = try Self.observation(30, 0.00014, 0.004005, origin: .humanPhotoPlace)
        let held = try #require(TransportNetworkRouter.candidates(in: Self.lines(), mode: .rail, points: placed, maximumSnapDistance: 50, movingAsideExcept: []).first)
        #expect(held.positionAdjustments?.contains { $0.observationID == placed[1].id } != true && held.distanceMeters > 6000)
    }

    // MARK: Ferry

    /// The ferry taken (way 1) sails east from its pier to a far terminal. Another ferry (way 2) leaves
    /// from a pier 33 m north, drawn with close nodes there, and reaches the same terminal by a wide
    /// arc to the north. A shore road (way 3) passes both piers.
    static func ferries() throws -> RoadNetwork {
        try network(nodes: [(0, 0), (0, 0.05), (0.0003, 0), (0.0003, 0.00048), (0.0003, 0.00049), (0.0003, 0.0005), (0.0003, 0.00051),
                            (0.0003, 0.00052), (0.02, 0.02), (-0.01, 0.00045), (0.01, 0.00045)],
            ways: [(1, [1, 2], ["route": "ferry"]), (2, [3, 4, 5, 6, 7, 8, 9, 2], ["route": "ferry"]),
                   (3, [10, 11], ["highway": "residential"])])
    }

    @Test func ferryPositionBesideAnotherFerrysLineIsMovedOntoTheLineSailed() throws {
        // Leaving the pier, the first photo is recorded a metre from the other ferry's line and 6 m
        // from the shore road; 200 seconds later the second is 2 km out on the line sailed.
        let points = [try Self.observation(0, 0.00029, 0.0005), try Self.observation(200, 0, 0.02)]
        let detour = try #require(TransportNetworkRouter.candidates(in: Self.ferries(), mode: .ferry, points: points, maximumSnapDistance: 100).first)
        #expect(detour.distanceMeters > 10_000 && !detour.feasibleUnderProfile && detour.wayIDs.contains(2))
        let path = try #require(TransportNetworkRouter.candidates(in: Self.ferries(), mode: .ferry, points: points, maximumSnapDistance: 100, movingAsideExcept: []).first)
        #expect(path.feasibleUnderProfile && path.distanceMeters < 2300 && Set(path.wayIDs) == [1] && !path.wayIDs.contains(3))
        let moved = try #require(path.positionAdjustments?.first)
        #expect(path.positionAdjustments?.count == 1 && moved.observationID == points[0].id && moved.recorded == points[0].coordinate)
        #expect(moved.movedMeters > 25 && moved.movedMeters <= RoadSideCorrection.Rule.ferry.maximumMoveMeters)
    }

    @Test func ferryThatHadTimeToSailTheOtherLineIsLeftOnIt() throws {
        // An hour between the photos: the other ferry's arc and the way back fit.
        let points = [try Self.observation(0, 0.00029, 0.0005), try Self.observation(3600, 0, 0.02)]
        let path = try #require(TransportNetworkRouter.candidates(in: Self.ferries(), mode: .ferry, points: points, maximumSnapDistance: 100, movingAsideExcept: []).first)
        #expect(path.positionAdjustments == nil && path.feasibleUnderProfile && path.distanceMeters > 10_000 && path.wayIDs.contains(2))
    }
}
