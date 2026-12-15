import CryptoKit
import Foundation
import Testing
@testable import JourneyCore

/// `RoadSideCorrection` where a truthful record and a recording error look alike, and what is saved
/// of it. Everything is on a made-up grid near (0, 0), where 0.00001 degrees is 1.1 m.
struct TravelSideReviewTests {
    typealias Photo = TravelSideCorrectionTests.Photo

    static let street = "<tag k='highway' v='residential'/>"

    /// Way 20 along latitude 0 and way 21 33 m north of it, each from 3.3 km west to 3.3 km east,
    /// drawn with close nodes at the given longitudes: a photo there has its three nearest pieces of
    /// way on its own side. `link` joins the two at longitude `join` (way 22); `ring` joins them only
    /// at their far ends, eastern end northwards (way 32) and western end southwards (way 33).
    static func pair(south: [Double], north: [Double], join: Double = 0.0092, southTags: String = street, northTags: String = street,
                     northReversed: Bool = false, link: String? = nil, ring: String? = nil) -> String {
        func longitudes(_ centres: [Double]) -> [Double] {
            ([-0.03, join, 0.03] + centres.flatMap { centre in [-0.00002, -0.00001, 0, 0.00001, 0.00002].map { centre + $0 } }).sorted()
        }
        let southern = longitudes(south), northern = longitudes(north)
        func nodes(_ values: [Double], latitude: String, from id: Int) -> String {
            values.enumerated().map { "<node id='\(id + $0.offset)' lat='\(latitude)' lon='\(String(format: "%.6f", $0.element))'/>" }.joined()
        }
        func way(_ id: Int, _ refs: [Int], _ tags: String) -> String {
            "<way id='\(id)'>" + refs.map { "<nd ref='\($0)'/>" }.joined() + tags + "</way>"
        }
        let southRefs = southern.indices.map { 1000 + $0 }, northRefs = northern.indices.map { 2000 + $0 }
        var text = "<osm>" + nodes(southern, latitude: "0", from: 1000) + nodes(northern, latitude: ".0003", from: 2000)
            + way(20, southRefs, southTags) + way(21, northReversed ? northRefs.reversed() : northRefs, northTags)
        if let link, let low = southern.firstIndex(of: join), let high = northern.firstIndex(of: join) {
            text += way(22, [1000 + low, 2000 + high], link)
        }
        if let ring {
            text += way(32, [southRefs[southRefs.count - 1], northRefs[northRefs.count - 1]], ring) + way(33, [northRefs[0], southRefs[0]], ring)
        }
        return text + "</osm>"
    }

    // MARK: Positions on both sides in turn

    @Test(arguments: [RoadMode.walking, .cycling, .driving])
    func oneMoveThatKeepsTheCrossingIsPreferredToTwoThatEraseIt(mode: RoadMode) async throws {
        // South, over the link 1 km east to the north side ten minutes later, then one position on
        // the south side and one on the north side again, each too soon after the last to have gone
        // round (a minute for 1.4 km of street). The second and the fourth agree with each other and the second was reached in time:
        // only the third is a reading from the wrong side.
        let photos: [Photo] = [("A", 0, 0.00001, 0.000005, nil), ("B", 600, 0.00028, 0.003005, nil),
                               ("C", 660, 0.00001, 0.003405, nil), ("D", 720, 0.00028, 0.003805, nil)]
        let scene = try await RoadSideCorrectionTests.scene(photos); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.pair(south: [0, 0.0034], north: [0.003, 0.0038], link: Self.street), mode: mode)
        try #require(proposal.points.count == 4)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments?.map(\.observationID) == [proposal.points[2].id])
        #expect(option.path.feasibleUnderProfile == true && option.snaps.map(\.wayID) == [20, 21, 21, 21])
        #expect(option.path.wayIDs.filter { $0 == 22 }.count == 1 && option.path.distanceMeters > 1700 && option.path.distanceMeters < 2000)
    }

    @Test func positionsThatAgreeAfterACrossingStayAndTheOneBetweenThemIsMoved() async throws {
        // South, then two on the north side, one on the south side and one on the north side again.
        let photos: [Photo] = [("A", 0, 0.00001, 0.000005, nil), ("B", 600, 0.00028, 0.003005, nil), ("C", 660, 0.00028, 0.003405, nil),
                               ("D", 720, 0.00001, 0.003805, nil), ("E", 780, 0.00028, 0.004205, nil)]
        let scene = try await RoadSideCorrectionTests.scene(photos); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.pair(south: [0, 0.0038], north: [0.003, 0.0034, 0.0042], link: Self.street), mode: .walking)
        try #require(proposal.points.count == 5)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments?.map(\.observationID) == [proposal.points[3].id])
        #expect(option.path.feasibleUnderProfile == true && option.snaps.map(\.wayID) == [20, 21, 21, 21, 21])
        #expect(option.path.wayIDs.filter { $0 == 22 }.count == 1)
    }

    @Test func positionBetweenTwoCrossingsMadeInTimeIsTheOnlyOneMoved() async throws {
        // Over to the north side in ten minutes and back in ten: both crossings fit their time. Between
        // them, a minute apart, a position on the north side, one on the south side and one on the
        // north side again: the one in the middle is moved and both crossings stay.
        let photos: [Photo] = [("A", 0, 0.00001, 0.000005, nil), ("B", 600, 0.00028, 0.003005, nil), ("C", 660, 0.00001, 0.003405, nil),
                               ("D", 720, 0.00028, 0.003805, nil), ("E", 1320, 0.00001, 0.004205, nil)]
        let scene = try await RoadSideCorrectionTests.scene(photos); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: Self.pair(south: [0, 0.0034, 0.0042], north: [0.003, 0.0038], link: Self.street), mode: .walking)
        try #require(proposal.points.count == 5)
        let option = try #require(proposal.options.first)
        #expect(proposal.positionAdjustments?.map(\.observationID) == [proposal.points[2].id])
        #expect(option.path.feasibleUnderProfile == true && option.snaps.map(\.wayID) == [20, 21, 21, 21, 20])
        #expect(option.path.wayIDs.filter { $0 == 22 }.count == 2)
    }

    // MARK: A car's single position on the other way

    /// A car on the southern street, one photo on the northern one, and back.
    static func stop(leg: Int) -> [Photo] {
        [("A", 0, 0.00001, 0.000005, nil), ("P", leg, 0.00028, 0.003005, 5), ("B", 2 * leg, 0.00001, -0.000005, nil)]
    }

    @Test func driversStopOnAParallelStreetReachedInTimeIsLeftThere() async throws {
        // The northern street is reached only by the link 1 km east. With 590 seconds each way the
        // 3.5 km there and back is an ordinary drive to a place on that street: nothing but the
        // length of the way says the position is wrong, and that is not enough to rewrite it.
        let streets = Self.pair(south: [0], north: [0.003], link: Self.street)
        let scene = try await RoadSideCorrectionTests.scene(Self.stop(leg: 590)); defer { scene.fixture.clean() }
        let proposal = try await scene.route(network: streets, mode: .driving)
        try #require(proposal.points.count == 3)
        let option = try #require(proposal.options.first)
        #expect(RoadSideCorrection.outAndBackPoints(points: proposal.points, path: option.path) == [1])
        #expect(proposal.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 3000 && option.snaps.map(\.wayID) == [20, 21, 20])
        // Forty seconds each way is no time for it: the position is moved, as before.
        let fast = try await RoadSideCorrectionTests.scene(Self.stop(leg: 40)); defer { fast.fixture.clean() }
        let moved = try await fast.route(network: streets, mode: .driving)
        try #require(moved.points.count == 3)
        #expect(moved.positionAdjustments?.map(\.observationID) == [moved.points[1].id])
        #expect(moved.options.first.map { $0.path.feasibleUnderProfile == true && $0.path.distanceMeters < 800 } == true)
    }

    @Test func driversLonePositionWithTimeIsMovedOnlyOntoTheOpposingCarriagewayOfItsRoad() async throws {
        // Two one-way ways side by side, eastbound and westbound, joined only 3.3 km east and west;
        // seven minutes a leg are time to drive round both ends. Under one name they are the two
        // carriageways of one road, and no car stops on the opposing one between two photos on its
        // own. Under two names they are two streets, and the car may have gone to the other.
        func tags(_ name: String) -> String {
            "<tag k='highway' v='trunk'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='100'/><tag k='name' v='\(name)'/>"
        }
        let photos: [Photo] = [("A", 0, 0.00001, 0.000005, nil), ("P", 420, 0.00028, 0.004005, 5), ("B", 840, 0.00001, 0.008005, nil)]
        func route(_ south: String, _ north: String) async throws -> RoadRouteProposal {
            let scene = try await RoadSideCorrectionTests.scene(photos); defer { scene.fixture.clean() }
            return try await scene.route(network: Self.pair(south: [0, 0.008], north: [0.004], southTags: tags(south), northTags: tags(north),
                northReversed: true, ring: tags("Synthetic Link")), mode: .driving)
        }
        let divided = try await route("Synthetic Road", "Synthetic Road")
        try #require(divided.points.count == 3)
        #expect(divided.positionAdjustments?.map(\.observationID) == [divided.points[1].id])
        #expect(divided.options.first.map { $0.path.feasibleUnderProfile == true && $0.path.distanceMeters < 1000 && Set($0.path.wayIDs) == [20] } == true)
        let streets = try await route("Synthetic East Street", "Synthetic West Street")
        try #require(streets.points.count == 3)
        let option = try #require(streets.options.first)
        #expect(streets.positionAdjustments == nil && option.path.feasibleUnderProfile == true)
        #expect(option.path.distanceMeters > 10_000 && option.snaps.map(\.wayID) == [20, 21, 20])
    }

    // MARK: Saved roads

    /// The signature a car's road of three or more positions was saved under before any position
    /// could be moved.
    static func signatureBeforeMoves(_ proposal: RoadRouteProposal) throws -> String {
        struct Request: Encodable {
            let version: String
            let analysisID: UUID; let movementID: UUID; let datasetDigest: String; let mode: RoadMode; let radius: Double; let pointIDs: [UUID]
            let supportPointIDs: [UUID]?
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let request = Request(version: "spherical-edge-layered-network-v4-permit-timed-alternatives-repeat-aware-time-budget-waypoint-guided-\(DrivingTimingProfile.version)",
            analysisID: proposal.analysisID, movementID: proposal.movementID, datasetDigest: proposal.datasetDigest, mode: proposal.mode,
            radius: proposal.maximumSnapDistance, pointIDs: proposal.points.map(\.id), supportPointIDs: nil)
        return SHA256.hash(data: try encoder.encode(request)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func roadSavedBeforePositionsCouldBeMovedIsMatchedAgainOnceWhenItShowsTheSign() async throws {
        // The divided road, the middle photo on the opposing carriageway, time for the detours.
        let scene = try await RoadSideCorrectionTests.scene([("A", 0, 0.00001, 0, nil), ("P", 420, 0.00028, 0.004, 5), ("B", 840, 0.00001, 0.008, nil)])
        defer { scene.fixture.clean() }
        let tripID = scene.trip.trip.id, middle = try #require(scene.photoIDs["P"])
        // The road as it was matched then: made with the photo held where it was recorded, and
        // stored under the signature of that time.
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: middle, choice: .recorded)
        let old = try await scene.route()
        try #require(old.points.count == 3)
        #expect(old.positionAdjustments == nil && old.options.first.map { $0.path.feasibleUnderProfile == true && $0.path.distanceMeters > 6000 } == true)
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: middle, choice: nil)
        var row = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        let earlier = try Self.signatureBeforeMoves(old)
        #expect(try LibrarySession.roadRequestSignatures(analysisID: old.analysisID, movementID: old.movementID, datasetDigest: old.datasetDigest,
            mode: .driving, radius: old.maximumSnapDistance, points: old.points, supportPointIDs: nil, trustedPhotoIDs: []).priorEndpoint == earlier)
        row["requestSignature"] = earlier
        let database = try Database(url: scene.fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE entities SET payload=? WHERE id=?", [.data(JSONSerialization.data(withJSONObject: row)), .text(old.id.uuidString)])
        let again = try await scene.library.proposeRoadRoute(tripID: tripID, movementID: old.movementID, datasetID: old.datasetID, mode: .driving)
        #expect(again.id != old.id && again.positionAdjustments?.map(\.observationID) == [again.points[1].id])
        #expect(again.options.first.map { $0.path.distanceMeters < 1000 } == true)
        // Once: the new road is the saved one from then on.
        #expect(try await scene.library.proposeRoadRoute(tripID: tripID, movementID: old.movementID, datasetID: old.datasetID, mode: .driving).id == again.id)
    }

    @Test func trustingAMovedPhotoAfterItsRoadWasSavedMatchesTheRoadAgainAsRecorded() async throws {
        let scene = try await RoadSideCorrectionTests.scene(RoadSideCorrectionTests.wrongSide); defer { scene.fixture.clean() }
        let tripID = scene.trip.trip.id, photo = try #require(scene.photoIDs["B"])
        let first = try await scene.route()
        #expect(first.positionAdjustments?.count == 1)
        func road() async throws -> RoadRouteProposal {
            try await scene.library.proposeRoadRoute(tripID: tripID, movementID: first.movementID, datasetID: first.datasetID, mode: .driving)
        }
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: photo, choice: .recorded)
        // Directions are asked from the recorded position at once, before the road is matched again.
        let plan = try await scene.library.prepareOnlineRecallRoadRouting(tripID: tripID)
        #expect(plan.requests.first { $0.movementID == first.movementID }?.points.map(\.basis) == [.sourceObservation, .sourceObservation])
        let held = try await road()
        #expect(held.id != first.id && held.positionAdjustments == nil && held.options.allSatisfy { $0.path.distanceMeters > 6000 })
        #expect(try await road().id == held.id)
        // Going back to the app's estimate brings the corrected road back.
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: photo, choice: nil)
        #expect(try await road().id == first.id)
        let after = try await scene.library.prepareOnlineRecallRoadRouting(tripID: tripID)
        #expect(after.requests.first { $0.movementID == first.movementID }?.points.map(\.basis) == [.sourceObservation, .inferredRoadPosition])
    }

    @Test func directionsUseOnlyTheMovesOfAHopsNewestRoad() async throws {
        let scene = try await RoadSideCorrectionTests.scene(RoadSideCorrectionTests.wrongSide); defer { scene.fixture.clean() }
        let tripID = scene.trip.trip.id
        let first = try await scene.route()
        #expect(first.positionAdjustments?.count == 1)
        // The same hop on another map of the road, its carriageways 78 m apart: the position is on
        // the eastbound one there, and nothing is moved.
        let url = scene.fixture.root.appendingPathComponent("Wider.osm")
        try Data(RoadSideCorrectionTests.roads(gap: 0.0007).utf8).write(to: url)
        let wider = try await scene.library.importNetwork(at: url, origin: .synthetic)
        let second = try await scene.library.proposeRoadRoute(tripID: tripID, movementID: first.movementID, datasetID: wider.id, mode: .driving)
        #expect(second.id != first.id && second.positionAdjustments == nil && second.options.first.map { $0.path.distanceMeters < 500 } == true)
        let plan = try await scene.library.prepareOnlineRecallRoadRouting(tripID: tripID)
        #expect(plan.requests.first { $0.movementID == first.movementID }?.points.map(\.basis) == [.sourceObservation, .sourceObservation])
    }

    @Test func directionsKeepTheMovesOfARoadSavedUnderAnEarlierVersionOfTheRule() async throws {
        let scene = try await RoadSideCorrectionTests.scene(RoadSideCorrectionTests.wrongSide); defer { scene.fixture.clean() }
        let tripID = scene.trip.trip.id, photo = try #require(scene.photoIDs["B"])
        let first = try await scene.route()
        #expect(first.positionAdjustments?.count == 1)
        // The road as an earlier build saved it: the same row under that build's signature. Nothing
        // matches roads again when a trip is opened, so directions go by this row until the next 동선 계산.
        let earlier = try #require(try LibrarySession.roadRequestSignatures(analysisID: first.analysisID, movementID: first.movementID,
            datasetDigest: first.datasetDigest, mode: .driving, radius: first.maximumSnapDistance, points: first.points,
            supportPointIDs: nil, trustedPhotoIDs: []).priorSide.last)
        try #require(earlier != first.requestSignature)
        var row = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
        row["requestSignature"] = earlier
        let database = try Database(url: scene.fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE entities SET payload=? WHERE id=?", [.data(JSONSerialization.data(withJSONObject: row)), .text(first.id.uuidString)])
        func bases() async throws -> [RecallRouteWaypoint.Basis]? {
            try await scene.library.prepareOnlineRecallRoadRouting(tripID: tripID).requests.first { $0.movementID == first.movementID }?.points.map(\.basis)
        }
        #expect(try await bases() == [.sourceObservation, .inferredRoadPosition])
        // Not for a photo the owner trusts as recorded.
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: photo, choice: .recorded)
        #expect(try await bases() == [.sourceObservation, .sourceObservation])
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: photo, choice: nil)
        #expect(try await bases() == [.sourceObservation, .inferredRoadPosition])
        // The next match saves the road under the current rule, and directions go by that one.
        let again = try await scene.library.proposeRoadRoute(tripID: tripID, movementID: first.movementID, datasetID: first.datasetID, mode: .driving)
        #expect(again.id != first.id && again.positionAdjustments?.count == 1)
        #expect(try await bases() == [.sourceObservation, .inferredRoadPosition])
    }

    @Test func roadWithAMoveOfAPhotoTrustedSinceIsNotCarriedToANewAnalysis() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", time: "2026:06:14 00:00:00", coordinate: (0.00001, 0))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:00:20", coordinate: (0.00028, 0.004))
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:15 00:00:00", coordinate: (0.00001, 0.01))
        _ = try helper.photo(fixture, "D.jpg", time: "2026:06:15 00:00:20", coordinate: (0.00001, 0.014))
        let library = try LibrarySession.create(at: fixture.library, title: "Two synthetic days")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        func photo(_ name: String) throws -> UUID { try #require(photos.first { $0.filename == name }).id }
        let trip = try await library.saveTrip(title: "Two days", start: TripTests.start, end: TripTests.start.addingTimeInterval(86_400 + 600),
            timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let id = trip.trip.id, days = try TripRecallDay.days(for: trip.trip)
        let url = fixture.root.appendingPathComponent("Divided.osm")
        try Data(RoadSideCorrectionTests.roads().utf8).write(to: url)
        let dataset = try await library.importNetwork(at: url, origin: .synthetic)
        let analysis = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections)
        let movement = try #require(analysis.movements.first { days[0].contains($0.start) && days[0].contains($0.end) && $0.pointIDs.count == 2 })
        let first = try await library.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: dataset.id, mode: .driving)
        #expect(first.positionAdjustments?.count == 1)
        // The second day changes: the first day's road goes with the new analysis, move and all.
        _ = try await library.setPhotoPlaceAnchor(photoID: try photo("D.jpg"), expectedRevisionID: nil, placeName: "Synthetic stop",
            coordinate: GeoCoordinate(latitude: 0.00001, longitude: 0.0141), radiusMeters: 10, reason: "Synthetic owner pin")
        let second = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, preservingUnchangedRoadsOutside: days[1])
        try #require(second.id != analysis.id)
        let carried = try #require(try await library.routingSnapshot().proposals.first { $0.carriedFromProposalID == first.id })
        #expect(carried.analysisID == second.id && carried.positionAdjustments?.map(\.placed) == first.positionAdjustments?.map(\.placed))
        // Each move is named by the position as the new analysis has it.
        #expect(carried.positionAdjustments?.allSatisfy { move in carried.points.contains { $0.id == move.observationID && $0.coordinate == move.recorded } } == true)
        // The owner now trusts the moved photo as recorded, and the second day changes again: the
        // road that moved it is not taken along; the hop is matched again from the recorded position.
        try await library.choosePhotoPlacement(tripID: id, photoID: try photo("B.jpg"), choice: .recorded)
        _ = try await library.setPhotoPlaceAnchor(photoID: try photo("C.jpg"), expectedRevisionID: nil, placeName: "Synthetic start",
            coordinate: GeoCoordinate(latitude: 0.00001, longitude: 0.0101), radiusMeters: 10, reason: "Synthetic owner pin")
        let third = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, preservingUnchangedRoadsOutside: days[1])
        try #require(third.id != second.id)
        let rows = try await library.routingSnapshot().proposals.filter { $0.analysisID == third.id }
        #expect(!rows.contains { $0.positionAdjustments != nil })
    }

    // MARK: A saved train stage

    static func xml(_ network: RoadNetwork) -> String {
        "<osm>" + network.nodes.values.sorted { $0.id < $1.id }.map {
            "<node id='\($0.id)' lat='\(String(format: "%.6f", $0.coordinate.latitude))' lon='\(String(format: "%.6f", $0.coordinate.longitude))'/>"
        }.joined() + network.ways.map { way in
            "<way id='\(way.id)'>" + way.nodeIDs.map { "<nd ref='\($0)'/>" }.joined()
                + way.tags.sorted { $0.key < $1.key }.map { "<tag k='\($0.key)' v='\($0.value)'/>" }.joined() + "</way>"
        }.joined() + "</osm>"
    }

    /// On the train: a photo on the line, one recorded beside the neighbouring line, one on the line
    /// again, `leg` seconds apart; the ride is saved as a stage along the line, the middle photo moved onto it.
    static func savedRide(on network: RoadNetwork, leg: Int) async throws
        -> (scene: RoadSideCorrectionTests.Scene, movementID: UUID, saved: TransportNetworkPath) {
        let scene = try await RoadSideCorrectionTests.scene([("A", 0, 0, 0.0001, nil), ("P", leg, 0.00014, 0.004005, nil), ("B", 2 * leg, 0, 0.008, nil)])
        let tripID = scene.trip.trip.id
        let analysis = try await scene.library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.max { $0.pointIDs.count < $1.pointIDs.count })
        try #require(movement.pointIDs.count == 3)
        let url = scene.fixture.root.appendingPathComponent("Lines.osm")
        try Data(Self.xml(network).utf8).write(to: url)
        let lines = try await scene.library.importNetwork(at: url, origin: .synthetic, includeTransportWays: true)
        let preview = try await scene.library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id, datasetID: lines.id,
            boundaries: [.init(endObservationID: try #require(movement.pointIDs.last), mode: .rail)], maximumSnapDistance: 50)
        let stage = try #require(preview.stages.first)
        let path = try #require(stage.transportPaths.first { $0.feasibleUnderProfile })
        #expect(path.positionAdjustments?.count == 1 && path.distanceMeters < 1000)
        _ = try await scene.library.acceptRecallRouteStages(preview, choices: [.init(stageID: stage.id, pathID: path.id)],
            reason: "Synthetic train ride", allowUnknownTransfers: true, allowWeakTransportGeometry: true)
        let saved = try await scene.library.recallRoutePartitionStates(tripID: tripID)
        #expect(saved.first?.stages.first?.transportPaths.first?.positionAdjustments?.count == 1)
        return (scene, movement.id, path)
    }

    @Test func savedTrainStageThatMovedAPhotoTrustedSinceIsShownAsRecordedInsteadOfFailing() async throws {
        // The line travelled (way 1) runs east along latitude 0. A neighbouring line (way 2) comes in
        // from the north, runs 17 m beside it past the middle photo, swings 200 m away before the
        // last one and joins the line 3.3 km east. Five minutes a leg are time enough for the
        // junction and back along the other line, were it travelled.
        let network = try TravelSideCorrectionTests.network(nodes: [(0, -0.01), (0, 0.03), (0.01, 0.002), (0.00015, 0.0035), (0.00015, 0.00398),
            (0.00015, 0.00399), (0.00015, 0.004), (0.00015, 0.00401), (0.00015, 0.00402), (0.00015, 0.006), (0.002, 0.007), (0.002, 0.028)],
            ways: [(1, [1, 2], ["railway": "rail"]), (2, [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 2], ["railway": "rail"])])
        let (scene, movementID, path) = try await Self.savedRide(on: network, leg: 300); defer { scene.fixture.clean() }
        let tripID = scene.trip.trip.id, photo = try #require(scene.photoIDs["P"])
        func state() async throws -> RecallRouteCoverage.State? {
            try await scene.library.recallRouteCoverage(tripID: tripID).records.first { $0.id == movementID }?.state
        }
        func lines() async throws -> [[GeoCoordinate]] {
            try await scene.library.recallMapSnapshot(tripID: tripID).map.layers.filter { $0.kind == .reviewedHypothesis }.map(\.geometry)
        }
        #expect(try await state() == .reviewed)
        #expect(try await lines() == [path.geometry])
        let saved = try #require(try await scene.library.recallRoutePartitionStates(tripID: tripID).first?.choices.first?.pathID)
        // The owner trusts the moved photo as recorded: the saved stage no longer stands as it was.
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: photo, choice: .recorded)
        let states = try await scene.library.recallRoutePartitionStates(tripID: tripID)
        let shown = try #require(states.first?.stages.first)
        let drawn = try #require(shown.transportPaths.first)
        #expect(shown.transportPaths.count == 1 && drawn.positionAdjustments == nil && shown.unknownReason == nil)
        #expect(drawn.feasibleUnderProfile && drawn.distanceMeters > 6000 && drawn.wayIDs.contains(2))
        #expect(states.first?.choices.first?.pathID == drawn.id && drawn.id != saved)
        // What is drawn is that line, not the saved one through the moved position; it is the same
        // choice on every read, and the stage counts as covered as before.
        let map = try await scene.library.recallMapSnapshot(tripID: tripID).map
        #expect(map.layers.filter { $0.kind == .reviewedHypothesis }.map(\.geometry) == [drawn.geometry] && map.unknownPartCount == 0)
        #expect(try await scene.library.recallRoutePartitionStates(tripID: tripID).first?.choices.first?.pathID == drawn.id)
        #expect(try await state() == .reviewed)
        // Going back on it shows the saved line again.
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: photo, choice: nil)
        #expect(try await lines() == [path.geometry])
        #expect(try await scene.library.recallRoutePartitionStates(tripID: tripID).first?.choices.first?.pathID == saved)
    }

    @Test func savedTrainStageWithNoWayThroughTheTrustedPositionIsDrawnAsUnknown() async throws {
        // Half a minute a leg is no time for the junction 3.3 km east and back: with the middle photo
        // held where it was recorded nothing fits, and the saved line through the moved position is
        // not drawn in its place.
        let (scene, movementID, path) = try await Self.savedRide(on: try TravelSideCorrectionTests.lines(), leg: 30); defer { scene.fixture.clean() }
        let tripID = scene.trip.trip.id
        #expect(try await scene.library.recallMapSnapshot(tripID: tripID).map.layers.filter { $0.kind == .reviewedHypothesis }.map(\.geometry) == [path.geometry])
        try await scene.library.choosePhotoPlacement(tripID: tripID, photoID: try #require(scene.photoIDs["P"]), choice: .recorded)
        let states = try await scene.library.recallRoutePartitionStates(tripID: tripID)
        #expect(states.first?.stages.first?.unknownReason != nil && states.first?.choices.first?.pathID == nil)
        let map = try await scene.library.recallMapSnapshot(tripID: tripID).map
        #expect(!map.layers.contains { $0.kind == .reviewedHypothesis } && map.unknownPartCount == 1)
        #expect(try await scene.library.recallRouteCoverage(tripID: tripID).records.first { $0.id == movementID }?.state == .userUnknown)
    }
}
