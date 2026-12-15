import Foundation
import Testing
@testable import JourneyCore

/// A divided road on a made-up grid near (0, 0): an eastbound carriageway along latitude 0 and a
/// westbound one `gap` degrees north of it, joined only by one-way links 3.3 km east and west. On the
/// far side of the westbound carriageway run two westbound slip roads, so a position recorded there
/// has three roads nearer than the eastbound carriageway.
struct RoadSideCorrectionTests {
    static func roads(gap: Double = 0.0003) -> String {
        func lat(_ offset: Double) -> String { String(format: "%.5f", gap + offset) }
        return """
        <osm><node id='1' lat='0' lon='-.03'/><node id='2' lat='0' lon='.03'/>
        <node id='3' lat='\(lat(0))' lon='.03'/><node id='4' lat='\(lat(0))' lon='.02'/>
        <node id='5' lat='\(lat(0))' lon='-.02'/><node id='6' lat='\(lat(0))' lon='-.03'/>
        <node id='7' lat='\(lat(0.00005))' lon='.019'/><node id='8' lat='\(lat(0.00005))' lon='-.019'/>
        <node id='9' lat='\(lat(0.0001))' lon='.019'/><node id='10' lat='\(lat(0.0001))' lon='-.019'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='trunk'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/></way>
        <way id='11'><nd ref='3'/><nd ref='4'/><nd ref='5'/><nd ref='6'/><tag k='highway' v='trunk'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/></way>
        <way id='12'><nd ref='2'/><nd ref='3'/><tag k='highway' v='trunk_link'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/></way>
        <way id='13'><nd ref='6'/><nd ref='1'/><tag k='highway' v='trunk_link'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/></way>
        <way id='14'><nd ref='4'/><nd ref='7'/><nd ref='8'/><nd ref='5'/><tag k='highway' v='trunk_link'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/></way>
        <way id='15'><nd ref='7'/><nd ref='9'/><nd ref='10'/><nd ref='8'/><tag k='highway' v='trunk_link'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/></way></osm>
        """
    }

    struct Scene {
        let fixture: ArchiveFixture
        let library: LibrarySession
        let trip: TripRevision
        let photoIDs: [String: UUID]
        /// `network`: another made-up network than the divided road, for another means of travel.
        func route(gap: Double = 0.0003, withPins: Bool = false, network: String? = nil, mode: RoadMode = .driving) async throws -> RoadRouteProposal {
            let analysis = withPins ? try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndHumanPlaces)
                : try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
            let movement = try #require(analysis.movements.max { $0.pointIDs.count < $1.pointIDs.count })
            let url = fixture.root.appendingPathComponent("Divided.osm")
            try Data((network ?? RoadSideCorrectionTests.roads(gap: gap)).utf8).write(to: url)
            let imported = try await library.importNetwork(at: url, origin: .synthetic)
            return try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: imported.id, mode: mode)
        }
    }

    /// Photos by name, each `(seconds after the first, latitude, longitude, recorded accuracy)`.
    static func scene(_ photos: [(String, Int, Double, Double, Double?)]) async throws -> Scene {
        let fixture = try ArchiveFixture()
        let helper = PhotoGPSEvidenceTests()
        for (name, seconds, latitude, longitude, accuracy) in photos {
            _ = try helper.photo(fixture, name + ".jpg", time: String(format: "2026:06:14 00:%02d:%02d", seconds / 60, seconds % 60),
                coordinate: (latitude, longitude), horizontalError: accuracy)
        }
        let (library, trip) = try await helper.trip(fixture)
        let records = try await library.snapshot().photos
        let ids = Dictionary(uniqueKeysWithValues: records.map { (($0.relativePath as NSString).deletingPathExtension, $0.id) })
        return Scene(fixture: fixture, library: library, trip: trip, photoIDs: ids)
    }

    /// The reported case: driving east, the second position is recorded on the westbound carriageway.
    static let wrongSide: [(String, Int, Double, Double, Double?)] = [("A", 0, 0.00001, 0, nil), ("B", 20, 0.00028, 0.004, nil)]

    @Test func positionOnTheOppositeCarriagewayIsMovedOntoTheOneTravelled() async throws {
        let scene = try await Self.scene(Self.wrongSide); defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        let option = try #require(proposal.options.first)
        // 445 m along the eastbound carriageway, not 6 km to the eastern link and back.
        #expect(option.path.feasibleUnderProfile == true && option.path.distanceMeters < 500 && Set(option.path.wayIDs) == [10])
        let adjustment = try #require(proposal.positionAdjustments?.first)
        #expect(proposal.positionAdjustments?.count == 1)
        let moved = try #require(proposal.points.first { $0.id == adjustment.observationID })
        // The record keeps what the photo says; the move is a separate, inferred position on the road.
        #expect(moved.coordinate == adjustment.recorded && abs(moved.coordinate.latitude - 0.00028) < 1e-6)
        #expect(abs(adjustment.placed.latitude) < 1e-7 && abs(adjustment.placed.longitude - 0.004) < 1e-6)
        #expect(adjustment.movedMeters > 25 && adjustment.movedMeters <= RoadSideCorrection.Rule.driving.maximumMoveMeters)
        #expect(option.path.method.contains("inferred"))
        // Asking again returns the saved match.
        #expect(try await scene.library.proposeRoadRoute(tripID: scene.trip.trip.id, movementID: proposal.movementID,
            datasetID: proposal.datasetID, mode: .driving).id == proposal.id)
        // Directions are asked from the moved position, marked as inferred.
        let plan = try await scene.library.prepareOnlineRecallRoadRouting(tripID: scene.trip.trip.id)
        let request = try #require(plan.requests.first { $0.movementID == proposal.movementID })
        #expect(request.mode == .road && request.points.map(\.basis) == [.sourceObservation, .inferredRoadPosition])
        #expect(request.points.last?.coordinate == adjustment.placed && request.points.first?.coordinate == proposal.points.first?.coordinate)
    }

    @Test func travellerWithTimeToTurnRoundIsLeftOnTheOtherCarriageway() async throws {
        // Ten minutes between the two photos: the drive to the link and back fits.
        let scene = try await Self.scene([Self.wrongSide[0], ("B", 600, 0.00028, 0.004, nil)]); defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 6000 && option.path.wayIDs.contains(12))
    }

    @Test func positionBehindOnTheOtherCarriagewayIsNotMoved() async throws {
        // Two photos driving east, then one behind them on the westbound carriageway: the eastbound
        // one does not lead back there either, so moving it would win nothing.
        let scene = try await Self.scene([("A", 0, 0.00001, -0.004, nil), ("B", 20, 0.00001, 0, nil), ("C", 40, 0.00028, -0.004, nil)])
        defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        try #require(proposal.points.count == 3)
        #expect(proposal.positionAdjustments == nil)
        #expect(proposal.options.allSatisfy { $0.path.feasibleUnderProfile == false && $0.path.distanceMeters > 6000 })
    }

    @Test func positionFartherThanTheCapIsNotMoved() async throws {
        // The carriageways are 78 m apart; the position is 75 m from the eastbound one.
        let scene = try await Self.scene([Self.wrongSide[0], ("B", 20, 0.00068, 0.004, nil)]); defer { scene.fixture.clean() }
        let proposal = try await scene.route(gap: 0.0007)
        #expect(proposal.positionAdjustments == nil)
        #expect(proposal.options.allSatisfy { $0.path.feasibleUnderProfile == false && $0.path.distanceMeters > 6000 })
    }

    @Test func recordedAccuracyBoundsTheMove() async throws {
        // 42 m from the eastbound carriageway. Without an accuracy the cap applies; with 10 m, the 40 m
        // floor; with 15 m, three times it.
        let open = try await Self.scene([Self.wrongSide[0], ("B", 20, 0.00038, 0.004, nil)]); defer { open.fixture.clean() }
        #expect(try await open.route(gap: 0.0004).positionAdjustments?.count == 1)
        let exact = try await Self.scene([Self.wrongSide[0], ("B", 20, 0.00038, 0.004, 10)]); defer { exact.fixture.clean() }
        #expect(try await exact.route(gap: 0.0004).positionAdjustments == nil)
        let loose = try await Self.scene([Self.wrongSide[0], ("B", 20, 0.00038, 0.004, 15)]); defer { loose.fixture.clean() }
        #expect(try await loose.route(gap: 0.0004).positionAdjustments?.count == 1)
    }

    @Test func smallRecordedAccuracyDoesNotKeepAPositionOnTheWrongCarriageway() async throws {
        // 31 m from the eastbound carriageway with a recorded accuracy of 5 m: the gap between the
        // carriageways is the road's, and the reading is on the wrong one all the same.
        let scene = try await Self.scene([Self.wrongSide[0], ("B", 20, 0.00028, 0.004, 5)]); defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        let option = try #require(proposal.options.first)
        #expect(option.path.feasibleUnderProfile == true && option.path.distanceMeters < 500 && Set(option.path.wayIDs) == [10])
        let adjustment = try #require(proposal.positionAdjustments?.first)
        #expect(adjustment.movedMeters > 30 && adjustment.movedMeters < RoadSideCorrection.Rule.driving.minimumSearchMeters)
    }

    @Test func positionTheOwnerTrustsOrPinnedIsNeverMoved() async throws {
        let trusted = try await Self.scene(Self.wrongSide); defer { trusted.fixture.clean() }
        try await trusted.library.choosePhotoPlacement(tripID: trusted.trip.trip.id, photoID: try #require(trusted.photoIDs["B"]), choice: .recorded)
        let kept = try await trusted.route()
        #expect(kept.positionAdjustments == nil && kept.options.allSatisfy { $0.path.distanceMeters > 6000 })

        let pinned = try await Self.scene(Self.wrongSide); defer { pinned.fixture.clean() }
        try await pinned.library.setPhotoPlaceAnchor(photoID: try #require(pinned.photoIDs["B"]), expectedRevisionID: nil, placeName: "Synthetic stop",
            coordinate: try GeoCoordinate(latitude: 0.00028, longitude: 0.004), radiusMeters: 10, reason: "Synthetic owner pin")
        let held = try await pinned.route(withPins: true)
        #expect(held.points.contains { $0.origin == .humanPhotoPlace })
        #expect(held.positionAdjustments == nil && held.options.allSatisfy { $0.path.distanceMeters > 6000 })
    }

    /// Positions that could each be moved, some needing two sets tried at once.
    static let fewerMoveLayouts: [[(String, Int, Double, Double, Double?)]] = [
        Self.wrongSide,
        [("A", 0, 0.00001, 0, nil), ("P", 20, 0.00028, 0.004, nil), ("B", 40, 0.00001, 0.008, nil)],
        [("A", 0, 0.00001, 0, nil), ("P", 420, 0.00028, 0.004, 5), ("B", 840, 0.00001, 0.008, nil)],
        [("A", 0, 0.00012, 0, 30), ("P", 20, 0.00028, 0.004, 30), ("Q", 40, 0.00015, 0.008, 30), ("B", 60, 0.00001, 0.012, nil)],
        [("A", 0, 0.00015, 0, 40), ("P", 20, 0.00016, 0.004, 40), ("Q", 40, 0.00016, 0.008, 40), ("R", 60, 0.00015, 0.012, 40)],
        [("A", 0, 0.00001, 0, nil), ("P", 20, 0.00028, 0.004, nil), ("Q", 40, 0.00028, 0.008, nil), ("B", 60, 0.00001, 0.012, nil)],
        [("A", 0, 0.00014, 0, 25), ("P", 20, 0.00028, 0.004, 25), ("Q", 40, 0.00014, 0.008, 25), ("R", 60, 0.00028, 0.012, 25), ("B", 80, 0.00014, 0.016, 25)],
        [("A", 0, 0.00028, 0, 40), ("B", 20, 0.00028, 0.004, 40)],
        [("A", 0, 0.00015, 0, 40), ("B", 20, 0.00028, 0.004, 40)],
        [("A", 0, 0.00028, 0, nil), ("B", 20, 0.00028, 0.004, nil)],
        [("A", 0, 0.00001, 0, nil), ("P", 20, 0.00028, 0.004, 40), ("Q", 40, 0.00028, 0.006, 40), ("B", 60, 0.00001, 0.010, nil)],
    ]

    @Test func fewerMovesTriedSideBySideChooseAsOneByOne() async throws {
        // Positions that could each be moved: the smaller sets of moves are tried side by side and
        // the one kept is the one tried one by one would keep.
        let layouts = Self.fewerMoveLayouts
        var sideBySide = 0
        for layout in layouts {
            var found: [[String]] = []
            for width in [1, 4] {
                let scene = try await Self.scene(layout); defer { scene.fixture.clean() }
                await scene.library.useRoutingWorkers(width)
                let proposal = try await scene.route()
                if width > 1 { sideBySide += proposal.points.reduce(0) { $0 + RoadSideCorrection.sideBySideRounds.count($1.id) } }
                let moved = (proposal.positionAdjustments ?? []).map { move in
                    "\(proposal.points.firstIndex { $0.id == move.observationID } ?? -1) \(move.placed.latitude) \(move.placed.longitude)"
                }
                found.append(moved + proposal.options.map { "\($0.path.wayIDs) \($0.path.distanceMeters) \($0.path.geometry.count)" })
            }
            #expect(found[0] == found[1])
        }
        // The side-by-side path was taken: two of the layouts try two sets at once.
        #expect(sideBySide >= 2)
    }

    @Test func singleHopRoundTriesFewerMovesSideBySideAsOneByOne() async throws {
        // A batch of one hop (an owner's road looked for area by area) gives its side-of-road trials the
        // session's workers; the roads and the moves are those one worker finds.
        var corrected = 0, sideBySide = 0
        for layout in Self.fewerMoveLayouts {
            var found: [[String]] = []
            for width in [1, 4] {
                let scene = try await Self.scene(layout); defer { scene.fixture.clean() }
                await scene.library.useRoutingWorkers(width)
                _ = try await scene.library.analyzeTrip(tripID: scene.trip.trip.id, includePhotoGPS: true)
                let url = scene.fixture.root.appendingPathComponent("Divided.osm")
                try Data(Self.roads().utf8).write(to: url)
                let imported = try await scene.library.importNetwork(at: url, origin: .synthetic)
                let plan = try RecallRoadRoutingPlan(workspace: await scene.library.tripWorkspace(tripID: scene.trip.trip.id))
                guard let task = plan.tasks.first(where: { $0.mode == .driving }) else { found.append([]); continue }
                let proposals = try await scene.library.proposeRecallRoadRoutes(tripID: scene.trip.trip.id, datasetID: imported.id, tasks: [task])
                found.append(proposals.flatMap { proposal in
                    (proposal.positionAdjustments ?? []).map { move in
                        "\(proposal.points.firstIndex { $0.id == move.observationID } ?? -1) \(move.placed.latitude) \(move.placed.longitude)"
                    } + proposal.options.map { "\($0.path.wayIDs) \($0.path.distanceMeters) \($0.path.geometry.count)" }
                })
                if width == 1, proposals.contains(where: { $0.positionAdjustments != nil }) { corrected += 1 }
                if width > 1 {
                    sideBySide += proposals.flatMap(\.points).reduce(0) { $0 + RoadSideCorrection.sideBySideRounds.count($1.id) }
                }
            }
            #expect(found[0] == found[1])
        }
        #expect(corrected >= 2)
        // The side-by-side path was taken, not only one set at a time on four workers.
        #expect(sideBySide >= 2)
    }

    @Test func middlePositionOnTheWrongSideIsMovedAndItsNeighboursStay() async throws {
        let scene = try await Self.scene([("A", 0, 0.00001, 0, nil), ("P", 20, 0.00028, 0.004, nil), ("B", 40, 0.00001, 0.008, nil)])
        defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        try #require(proposal.points.count == 3)
        let option = try #require(proposal.options.first)
        #expect(option.path.feasibleUnderProfile == true && option.path.distanceMeters < 1000 && Set(option.path.wayIDs) == [10])
        #expect(proposal.positionAdjustments?.map(\.observationID) == [proposal.points[1].id])
    }

    @Test func middlePositionOnTheWrongSideIsMovedEvenWithTimeForTheDetours() async throws {
        // Seven minutes between the photos: driving to the eastern link and back, then to the western
        // one and back, fits the time, but 15 km of road through a position 890 m of road passes is
        // not what the three photos say.
        let scene = try await Self.scene([("A", 0, 0.00001, 0, nil), ("P", 420, 0.00028, 0.004, 5), ("B", 840, 0.00001, 0.008, nil)])
        defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        try #require(proposal.points.count == 3)
        let option = try #require(proposal.options.first)
        #expect(option.path.feasibleUnderProfile == true && option.path.distanceMeters < 1000 && Set(option.path.wayIDs) == [10])
        #expect(proposal.positionAdjustments?.map(\.observationID) == [proposal.points[1].id])
        #expect(proposal.points[1].coordinate.latitude > 0.0002)
    }

    @Test func travellerWhoTurnedRoundBetweenThreePhotosIsLeftOnTheOtherCarriageway() async throws {
        // East, round the eastern link, then west past the start: the second and third photos are on
        // the westbound carriageway. Moving the second one would only move the detour to the next leg.
        let scene = try await Self.scene([("A", 0, 0.00001, 0, nil), ("P", 420, 0.00028, 0.004, nil), ("B", 840, 0.00028, -0.0005, nil)])
        defer { scene.fixture.clean() }
        let proposal = try await scene.route()
        try #require(proposal.points.count == 3)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 6000 && option.path.wayIDs.contains(12) && !option.path.wayIDs.contains(13))
    }

    @Test func outAndBackPointsNeedADetourOnBothSidesTogether() throws {
        func point(_ seconds: Double, _ longitude: Double) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: Date(timeIntervalSince1970: seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: 5, origin: .photoGPS, sourcePath: "synthetic")
        }
        let points = [try point(0, 0), try point(600, 0.004), try point(1200, 0.008)]
        // The road into the middle position climbs `up` degrees north and comes back; the road out is straight.
        func path(up: Double) throws -> NetworkPath {
            var path = NetworkPath(id: UUID(), mode: .driving, waypointNodeIDs: [1, 2, 3], nodeIDs: [1, 4, 2, 3], wayIDs: [1, 1, 1],
                geometry: [points[0].coordinate, try GeoCoordinate(latitude: up, longitude: 0.002), points[1].coordinate, points[2].coordinate],
                distanceMeters: 1, matchingCost: 1, minimumDurationUnderProfile: 1, minimumLegDurations: [1, 1],
                feasibleUnderProfile: true, method: "synthetic", assumptions: [])
            path.matchedWaypointVertices = [0, 2, 3]
            return path
        }
        #expect(RoadSideCorrection.outAndBackPoints(points: points, path: try path(up: 0.02)) == [1])
        #expect(RoadSideCorrection.outAndBackPoints(points: points, path: try path(up: 0.002)).isEmpty)
        #expect(RoadSideCorrection.outAndBackPoints(points: Array(points.prefix(2)), path: try path(up: 0.02)).isEmpty)
        #expect(RoadSideCorrection.searchRadii(points: points, legs: [], through: [1], trustedPhotoIDs: []) == [1: 40])
    }

    @Test func moveThatLeavesADetourIsNotAccepted() throws {
        func point(_ seconds: Double, _ longitude: Double) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: Date(timeIntervalSince1970: seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: nil, origin: .photoGPS, sourcePath: "synthetic")
        }
        let points = [try point(0, 0), try point(600, 0.004)]   // 445 m apart
        // A made-up road of the wanted length that leaves the straight line to the north and returns.
        func path(meters: Double) throws -> NetworkPath {
            let up = (meters * meters / 4 - 222.4 * 222.4).squareRoot() / 111_195
            var path = NetworkPath(id: UUID(), mode: .driving, waypointNodeIDs: [1, 2], nodeIDs: [1, 3, 2], wayIDs: [1, 1],
                geometry: [points[0].coordinate, try GeoCoordinate(latitude: up, longitude: 0.002), points[1].coordinate],
                distanceMeters: meters, matchingCost: meters, minimumDurationUnderProfile: 1, minimumLegDurations: [1],
                feasibleUnderProfile: true, method: "synthetic", assumptions: [])
            path.matchedWaypointVertices = [0, 2]
            return path
        }
        let accepts = { (now: Double, was: Double) in
            RoadSideCorrection.accepts(try path(meters: now), over: try path(meters: was), points: points, legs: [0], durations: [600])
        }
        #expect(try accepts(500, 6000))
        #expect(try !accepts(2500, 6000))    // less than half, but still five times the straight distance
        #expect(try !accepts(500, 700))      // shorter, but not by 300 m
        #expect(try !accepts(900, 1400))     // 500 m shorter, but more than half is left
    }

    @Test func sameInputGivesTheSameMove() async throws {
        let first = try await Self.scene(Self.wrongSide); defer { first.fixture.clean() }
        let second = try await Self.scene(Self.wrongSide); defer { second.fixture.clean() }
        let a = try await first.route(), b = try await second.route()
        #expect(a.options.map(\.path.geometry) == b.options.map(\.path.geometry))
        #expect(a.options.map(\.path.distanceMeters) == b.options.map(\.path.distanceMeters))
        #expect(a.positionAdjustments?.map(\.placed) == b.positionAdjustments?.map(\.placed) && a.positionAdjustments != nil)
    }

    @Test func detourLegsNeedBothTheLengthAndTheTime() throws {
        func point(_ seconds: Double, _ longitude: Double) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: Date(timeIntervalSince1970: seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: nil, origin: .photoGPS, sourcePath: "synthetic")
        }
        let points = [try point(0, 0), try point(20, 0.004)]
        func path(meters: Double, seconds: Double, feasible: Bool) throws -> NetworkPath {
            // A made-up loop of the wanted length north of the two positions.
            let up = meters / 2 / 111_195
            var path = NetworkPath(id: UUID(), mode: .driving, waypointNodeIDs: [1, 2], nodeIDs: [1, 3, 2], wayIDs: [1, 1],
                geometry: [points[0].coordinate, try GeoCoordinate(latitude: up, longitude: 0.002), points[1].coordinate],
                distanceMeters: meters, matchingCost: meters, minimumDurationUnderProfile: seconds, minimumLegDurations: [seconds],
                feasibleUnderProfile: feasible, method: "synthetic", assumptions: [])
            path.matchedWaypointVertices = [0, 2]
            return path
        }
        let legs = { (path: NetworkPath) in RoadSideCorrection.detourLegs(points: points, durations: [20], path: path) }
        #expect(legs(try path(meters: 6000, seconds: 216, feasible: false)) == [0])
        #expect(legs(try path(meters: 6000, seconds: 216, feasible: true)).isEmpty)      // fits its time
        #expect(legs(try path(meters: 600, seconds: 22, feasible: false)).isEmpty)       // too slow, but no detour
        #expect(RoadSideCorrection.searchRadii(points: points, legs: [0], trustedPhotoIDs: []) == [0: 60, 1: 60])
    }
}
