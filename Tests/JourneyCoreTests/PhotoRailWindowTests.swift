import Foundation
import Testing
@testable import JourneyCore

struct PhotoRailWindowTests {
    @Test func stationPhotosBracketATrainButDoNotPinItsDepartureOrArrival() throws {
        let feed = try GTFSReader.parse(GTFSTests.files)
        let leg = try #require(try feed.scheduledLegs(from:"A",to:"B",day:.init("20260614")).first)
        func point(_ date: Date, _ lat: Double, _ lon: Double) throws -> TrackObservation {
            .init(sourceID:UUID(),segmentID:"fixture",timestamp:date,coordinate:try GeoCoordinate(latitude:lat,longitude:lon),accuracyMeters:0,origin:.photoGPS,sourcePath:"fixture")
        }
        let a = try point(leg.departure.addingTimeInterval(-900),0,0)
        let b = try point(leg.arrival.addingTimeInterval(1200),0,0.002)
        let found = try PhotoRailWindow.search(feed:feed,points:[a,b],source:"fixture")
        let c = try #require(found.candidates.first)
        #expect(c.leg.geometry == leg.geometry && c.before == 900 && c.after == 1200)
        let off = try point(leg.departure.addingTimeInterval(60),3,3)
        #expect(try PhotoRailWindow.search(feed:feed,points:[a,off,b],source:"fixture").candidates.isEmpty)
        let tooLate = try point(leg.departure.addingTimeInterval(60),0,0)
        #expect(try PhotoRailWindow.search(feed:feed,points:[tooLate,b],source:"fixture").candidates.isEmpty)
        let noAccessTime = try point(leg.departure,0.003,0)
        #expect(try PhotoRailWindow.search(feed:feed,points:[noAccessTime,b],source:"fixture").candidates.isEmpty)
        let nearButTooLate = try point(leg.departure.addingTimeInterval(-1), 0.005, 0)
        #expect(try PhotoRailWindow.search(feed:feed,points:[a,nearButTooLate,b],source:"fixture").candidates.isEmpty)
        let tooFarAfterExit = try point(leg.arrival.addingTimeInterval(1), 0.005, 0.002)
        #expect(try PhotoRailWindow.search(feed:feed,points:[a,tooFarAfterExit,b],source:"fixture").candidates.isEmpty)
        var files = GTFSTests.files
        files["shapes.txt"] = nil
        files["trips.txt"] = Data("route_id,service_id,trip_id\nr,s,rail\nb,s,bus\n".utf8)
        #expect(try PhotoRailWindow.search(feed:GTFSReader.parse(files),points:[a,b],source:"fixture").candidates.isEmpty)
    }
}

extension PhotoRailWindowTests {
    @Test func onlyTheChosenRunReturnsAfterReopenWithoutInventingItsAccessLegs() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, w, movement) = try await RecallTransitStageTests().setup(fixture, importsTimetable: false)
        let folder = fixture.root.appendingPathComponent("Authored-GTFS")
        let trips = "route_id,service_id,trip_id,shape_id\nr,s,one,rs\nr,s,two,rs\n"
        let calls = "trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\none,09:01:00,09:01:00,A,1,0\none,09:05:00,09:05:00,B,2,2\ntwo,09:03:00,09:03:00,A,1,0\ntwo,09:07:00,09:07:00,B,2,2\n"
        try Data(trips.utf8).write(to: folder.appendingPathComponent("trips.txt"))
        try Data(calls.utf8).write(to: folder.appendingPathComponent("stop_times.txt"))
        let trip = w.revision.trip.id, revision = w.revision.id, analysis = try #require(w.analysis?.id)
        let trial = try await session.previewPhotoRailWindow(folder: folder, tripID: trip, revisionID: revision, analysisID: analysis, movementID: movement.id)
        let digest = try #require(trial.digest)
        #expect(trial.candidates.map(\.leg.tripID) == ["one", "two"])
        await #expect(throws: (any Error).self) { try await session.importTransit(folder: folder, attribution: "Fixture", expectedDigest: "different") }
        #expect(try await session.transitDatasets().isEmpty)
        let source = try await session.importTransit(folder: folder, attribution: "Fixture", expectedDigest: digest)
        let retained = try await session.previewPhotoRailWindow(datasetID: source.id, tripID: trip, revisionID: revision, analysisID: analysis, movementID: movement.id)
        #expect(retained.candidates.map(\.id) == trial.candidates.map(\.id))
        let scope = [DateInterval(start: movement.start, end: movement.end)]
        let auto = try await session.discoverPhotoRail(tripID: trip, revisionID: revision, analysisID: analysis, intervals: scope)
        #expect(auto.sourceCount == 1 && auto.nearStationPairCount == 1 && auto.matches.map(\.id.movement) == [movement.id] && auto.matches[0].optionCount == 2)
        let common = try await session.discoverPhotoRail(tripID: trip, revisionID: revision, analysisID: analysis,
            intervals: scope, referenceFolders: [folder], comparingCorridors: true)
        #expect(common.sourceCount == 1)
        let corridor = try #require(common.commonDirectRoutes.first?.corridor)
        #expect(corridor.runs.map(\.departure) == trial.candidates.map(\.leg.departure))
        #expect(corridor.shape == trial.candidates[0].leg.geometry)
        let selected = try await session.discoverPhotoRail(tripID: trip, revisionID: revision, analysisID: analysis,
            intervals: scope, movementID: movement.id)
        #expect(selected.considered == 1 && selected.matches.map(\.id) == auto.matches.map(\.id))
        let unrelated = try await session.discoverPhotoRail(tripID: trip, revisionID: revision, analysisID: analysis,
            intervals: scope, movementID: UUID())
        #expect(unrelated.considered == 0 && unrelated.matches.isEmpty)
        let otherDay = [DateInterval(start: movement.end.addingTimeInterval(86400), duration: 86400)]
        #expect(try await session.discoverPhotoRail(tripID: trip, revisionID: revision, analysisID: analysis, intervals: otherDay).matches.isEmpty)
        let betweenDepartures = [DateInterval(start: movement.start.addingTimeInterval(60), duration: 60)]
        let early = try await session.discoverPhotoRail(tripID: trip, revisionID: revision, analysisID: analysis, intervals: betweenDepartures, input: .folder(folder))
        #expect(early.matches.first?.optionCount == 1 && early.matches.first?.id.digest == digest)
        #expect(try await session.transitRouteSnapshot().proposals.isEmpty)
        func keep(_ id: String) async throws -> TransitRouteProposal {
            try await session.keepPhotoRailCandidate(tripID: trip, revisionID: revision, analysisID: analysis, movementID: movement.id,
                datasetID: source.id, expectedDigest: digest, candidateID: id, reason: "Two stop photos bracket this train.")
        }
        let before = try await keep(retained.candidates[0].id)
        let previousMap = try await session.recallMapSnapshot(tripID: trip)
        let after = try await keep(retained.candidates[1].id)
        let changed = try #require(try await session.refreshingPhotoRailMovement(previousMap, tripID: trip, movementID: movement.id))
        let reopened = try LibrarySession.open(at: fixture.library)
        let state = try await reopened.transitRouteSnapshot()
        #expect(state.review(for: before.id)?.optionID == nil && state.review(for: after.id)?.optionID == after.options.first?.id)
        let map = try await reopened.recallMapSnapshot(tripID: trip).map
        #expect(changed.map.layers.map(\.id) == map.layers.map(\.id) && changed.map.unknownPartCount == map.unknownPartCount)
        #expect(changed.map.unknownSpans.map(\.start) == map.unknownSpans.map(\.start))
        let displayed = map.layers.filter { $0.kind == .reviewedHypothesis }
        #expect(displayed.count == 1 && displayed.first?.geometry == retained.candidates[1].leg.geometry)
        let leg = retained.candidates[1].leg
        #expect(map.unknownSpans.contains { $0.start == movement.start && $0.end == leg.departure && $0.count == 1 })
        #expect(map.unknownSpans.contains { $0.start == leg.arrival && $0.end == movement.end && $0.count == 1 })
        #expect(displayed.first?.start == leg.departure && displayed.first?.end == leg.arrival)
        let url = try await reopened.exportReviewedTransitRoute(proposalID: after.id, to: fixture.root)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let feature = try #require((json["features"] as? [[String: Any]])?.first)
        let props = try #require(feature["properties"] as? [String: Any])
        #expect(props["timingBasis"] as? String == "scheduledServiceInsidePhotoInterval" && props["serviceDay"] as? String == "20260614")
        #expect(props["secondsBeforeDeparture"] as? Double == 180 && props["secondsAfterArrival"] as? Double == 180)
        #expect(props["unrepresentedConnections"] as? [String] == ["approach","egress"])
        _ = try await reopened.reviewTransitRoute(proposalID: after.id, optionID: nil, reason: "Unknown")
        let cleared = try #require(try await reopened.refreshingPhotoRailMovement(changed, tripID: trip, movementID: movement.id))
        #expect(cleared.map.layers.allSatisfy { $0.photoRailMovementID != movement.id } && !cleared.map.unknownSpans.contains { $0.photoRailMovementID == movement.id })
        #expect(try await reopened.recallMapSnapshot(tripID: trip).map.layers.allSatisfy { $0.kind != .reviewedHypothesis })
    }
}
