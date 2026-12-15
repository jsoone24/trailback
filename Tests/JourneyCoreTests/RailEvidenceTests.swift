import Foundation
import Testing

@testable import JourneyCore

/// A train is opened by a matched railway or the owner, never by what one photo's scene label says.
struct RailEvidenceTests {
    @Test func aStationLabelNeverOpensATrainAndTheHopFallsBackToTheRoad() {
        // 20 km in 20 minutes with a station photo at one end and a train photo on the way.
        let labels = ["train_or_station", "train_or_station"]
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: labels, meters: 20_000, seconds: 1_200,
            walkable: false, gap: false) == .road)
        // At a walking pace the same labels leave a walk.
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: labels, meters: 600, seconds: 600,
            walkable: true, gap: false) == .walking)
        // A railway matched to the hop is the evidence that opens a train.
        #expect(RecallOnlineRoadPlan.openingMode(railLine: true, scenes: [], meters: 20_000, seconds: 1_200,
            walkable: false, gap: false) == .rail)
    }

    @Test func aShortSlowUnknownIntervalOpensAsAWalkAndALongOneAsADrive() {
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 1_500, seconds: 1_800, walkable: false, gap: true) == .walking)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 9_000, seconds: 9_000, walkable: false, gap: true) == .road)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: [], meters: 1_500, seconds: 120, walkable: false, gap: true) == .road)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, scenes: ["vehicle"], meters: 1_500, seconds: 300, walkable: true, gap: false) == .road)
    }

    @Test func anInferredTrainWithoutARailwayIsTriedAsARoadButAnOwnersTrainIsNot() {
        #expect(RecallDirectionsQueue.fallbackMode(after: .rail, cause: .noRailway, chosen: false) == .road)
        #expect(RecallDirectionsQueue.fallbackMode(after: .rail, cause: .noRailway, chosen: true) == nil)
        #expect(RecallDirectionsQueue.fallbackMode(after: .flight, cause: .noPosition, chosen: false) == nil)
        #expect(RecallDirectionsQueue.fallbackMode(after: .road, cause: .noRoute, chosen: false) == nil)
    }

    @Test func aMoveTheSpeedBandsCallOffRoadIsStillTriedAsADriveWhenARoadFitsItsTime() throws {
        let source = UUID(), start = Date(timeIntervalSince1970: 1_700_000_000)
        func point(_ seconds: Double, _ longitude: Double) throws -> TrackObservation {
            TrackObservation(sourceID: source, segmentID: "camera", timestamp: start.addingTimeInterval(seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: nil, origin: .photoGPS, sourcePath: "p\(seconds)")
        }
        // 1.1 km in 10 s: no vehicle, but a road reaches it within the slack left for a late position.
        let near = [try point(0, 0), try point(10, 0.01)]
        let jump = MovementCandidate(id: UUID(), sourceID: source, start: near[0].timestamp, end: near[1].timestamp,
            pointIDs: near.map(\.id), kind: .movement, minimumDistanceMeters: 1_100, modeAlternatives: [.unknown, .flight], method: "fixture")
        guard case .tasks(let tasks) = RecallRoadRoutingPlan.outcome(jump, points: near, selected: nil, taxiing: false) else {
            Issue.record("left out"); return
        }
        #expect(tasks.map(\.mode) == [.driving])
        // The aircraft's own taxi run stays off the roads, and a jump no road fits stays a time conflict.
        guard case .skipped(.nonRoadOnly) = RecallRoadRoutingPlan.outcome(jump, points: near, selected: nil, taxiing: true) else {
            Issue.record("taxi routed"); return
        }
        let far = [try point(0, 0), try point(10, 0.4)]
        let leap = MovementCandidate(id: UUID(), sourceID: source, start: far[0].timestamp, end: far[1].timestamp,
            pointIDs: far.map(\.id), kind: .movement, minimumDistanceMeters: 44_000, modeAlternatives: [.unknown, .flight], method: "fixture")
        guard case .skipped(.roadTimeConflict) = RecallRoadRoutingPlan.outcome(leap, points: far, selected: nil, taxiing: false) else {
            Issue.record("leap routed"); return
        }
    }

    @Test func aTripWhosePhotosAreLabelledAsAStationPlansItsHopsAsRoads() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        // A drive of about 2 km a step, three minutes apart.
        for (index, minute) in ["00", "03", "06", "09"].enumerated() {
            _ = try helper.photo(fixture, "P\(index).jpg", time: "2026:06:14 00:\(minute):00", coordinate: (0, Double(index) * 0.02))
        }
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        for photo in try await library.snapshot().photos {
            try await library.recordPhotoScene(photoID: photo.id, setting: "train_or_station", model: "fixture")
        }
        let plan = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(!plan.requests.isEmpty)
        #expect(plan.requests.allSatisfy { $0.mode == .road && !$0.humanSelectedMode })
        #expect(plan.unrouted.isEmpty)
    }

    @Test func oneTrainPhotoIsNeverWorseForATrainThanNoReadingAtAll() {
        // One photo from inside the carriage, the others read as something else: too few to say so.
        #expect(!LibrarySession.railSceneDecision(trainAtStart: false, trainAtEnd: false, trainDuring: true, trains: 1, cars: 0))
        // No reading and both ends by the railway: a train. The same hop with that one photo still is.
        #expect(LibrarySession.railBasis(owner: false, sawTrain: false, judged: false, trains: 0, cars: 0, nearMeters: 200) == .nearRailway)
        #expect(LibrarySession.railBasis(owner: false, sawTrain: false, judged: true, trains: 1, cars: 0, nearMeters: 200) == .nearRailway)
        // One label does not make a train away from the railway, nor against as many photos from a car.
        #expect(LibrarySession.railBasis(owner: false, sawTrain: false, judged: true, trains: 1, cars: 0, nearMeters: 400) == nil)
        #expect(LibrarySession.railBasis(owner: false, sawTrain: false, judged: true, trains: 1, cars: 1, nearMeters: 200) == nil)
        // Photos that were read and show no train still rule the nearness out.
        #expect(LibrarySession.railBasis(owner: false, sawTrain: false, judged: true, trains: 0, cars: 0, nearMeters: 200) == nil)
        #expect(LibrarySession.railBasis(owner: false, sawTrain: true, judged: true, trains: 2, cars: 0, nearMeters: 500) == .photoScene)
        // A long ride by the railway at both ends is a train only when the photos show one.
        #expect(LibrarySession.railBasis(owner: false, sawTrain: false, judged: false, trains: 0, cars: 0, nearMeters: 200, rideMeters: 250_000) == nil)
        #expect(LibrarySession.railBasis(owner: false, sawTrain: true, judged: true, trains: 2, cars: 0, nearMeters: 200, rideMeters: 250_000) == .photoScene)
    }

    @Test func aCoarsePositionMayLieAsFarFromTheRailwayAsItsErrorSays() throws {
        func point(_ accuracy: Double?) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "photo:fixture:camera", timestamp: Date(timeIntervalSince1970: 0),
                coordinate: try GeoCoordinate(latitude: 10, longitude: 20), accuracyMeters: accuracy, origin: .photoGPS, sourcePath: "", id: UUID())
        }
        #expect(LibrarySession.railReach(try point(5), base: 600) == 600)
        #expect(LibrarySession.railReach(try point(nil), base: 600) == 600)
        #expect(LibrarySession.railReach(try point(500), base: 600) == 750)
        // Never past what the railway router joins a point over: a farther reach finds no railway at all.
        #expect(LibrarySession.railReach(try point(2_000), base: 600) == TransportNetworkRouter.longestSnapMeters)
    }

    @Test func aCoarseEndIsGivenToTheRailwaySearchWithoutItsError() throws {
        func point(_ accuracy: Double?) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "photo:fixture:camera", timestamp: Date(timeIntervalSince1970: 0),
                coordinate: try GeoCoordinate(latitude: 10, longitude: 20), accuracyMeters: accuracy, origin: .photoGPS, sourcePath: "", id: UUID())
        }
        let coarse = try point(2_000), fine = try point(30)
        #expect(LibrarySession.railEnd(coarse).accuracyMeters == nil)
        #expect(LibrarySession.railEnd(coarse).id == coarse.id && LibrarySession.railEnd(coarse).coordinate == coarse.coordinate)
        #expect(LibrarySession.railEnd(fine).accuracyMeters == 30)
        // The router takes it as a point to join to the track: a coarse one as recorded is refused.
        let later = try TrackObservation(sourceID: UUID(), segmentID: "photo:fixture:camera", timestamp: Date(timeIntervalSince1970: 600),
            coordinate: GeoCoordinate(latitude: 10, longitude: 20.1), accuracyMeters: 10, origin: .photoGPS, sourcePath: "", id: UUID())
        #expect(throws: (any Error).self) { try RecallRouteStageInput(points: [coarse, later]) }
        #expect(throws: Never.self) { try RecallRouteStageInput(points: [LibrarySession.railEnd(coarse), later]) }
    }

    @Test func aRideGoesOnTheTrainOnlyFromWhereTheTrainEndedWithNoCarSeen() {
        #expect(LibrarySession.continuesTrain(startsWhereTrainEnded: true, trainAtStart: true, cars: 0))
        // A stop between them, no train in its first photo, or a car seen: its own ride.
        #expect(!LibrarySession.continuesTrain(startsWhereTrainEnded: false, trainAtStart: true, cars: 0))
        #expect(!LibrarySession.continuesTrain(startsWhereTrainEnded: true, trainAtStart: false, cars: 0))
        #expect(!LibrarySession.continuesTrain(startsWhereTrainEnded: true, trainAtStart: true, cars: 1))
        #expect(LibrarySession.railBasis(owner: true, sawTrain: false, judged: false, trains: 0, cars: 0, nearMeters: 900) == .owner)
    }

    @Test func aCabinSeenOnARideAtGroundSpeedByARailwayIsATrainCar() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        // About 2 km a step, three minutes apart, some 450 m from a railway: too far for nearness alone.
        for (index, minute) in ["00", "03", "06", "09"].enumerated() {
            _ = try helper.photo(fixture, "P\(index).jpg", time: "2026:06:14 00:\(minute):00", coordinate: (0, Double(index) * 0.02))
        }
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let nodes = (0...10).map { "<node id='\($0 + 1)' lat='0.004' lon='\(-0.01 + Double($0) * 0.008)'/>" }.joined()
        let refs = (0...10).map { "<nd ref='\($0 + 1)'/>" }.joined()
        let osm = fixture.root.appendingPathComponent("rail.osm")
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
        _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
        // The local model saw a station at the start and an aircraft cabin after it: the cabin of a train.
        let photos = try await library.snapshot().photos.sorted { $0.filename < $1.filename }
        for (index, photo) in photos.enumerated() {
            try await library.recordPhotoScene(photoID: photo.id, setting: index == 0 ? "train_or_station" : "aircraft_cabin_in_flight", model: "fixture")
        }
        let lines = try await library.inferRecallRailLines(tripID: trip.trip.id)
        #expect(lines.contains { $0.basis == .photoScene })
    }
}
