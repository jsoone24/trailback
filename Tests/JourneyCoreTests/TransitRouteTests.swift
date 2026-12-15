import Foundation
import Testing
@testable import JourneyCore

struct TransitRouteTests {
    @Test func tripBoundMixedModeReviewPersistsAndExportsSeparateLegGeometry() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let folder = fixture.root.appendingPathComponent("GTFS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name, bytes) in GTFSTests.files { try bytes.write(to: folder.appendingPathComponent(name)) }
        let library = try LibrarySession.create(at: fixture.library, title: "Transport review")
        let dataset = try await library.importTransit(folder: folder, attribution: "Authored synthetic feed")
        let gpx = "<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.002'><time>2026-06-14T00:10:00Z</time></trkpt><trkpt lat='0' lon='0.002'><time>2026-06-14T00:15:00Z</time></trkpt><trkpt lat='0.002' lon='0.002'><time>2026-06-14T00:25:00Z</time></trkpt></trkseg></trk></gpx>"
        let track = fixture.root.appendingPathComponent("Observations.gpx")
        try Data(gpx.utf8).write(to: track)
        let source = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Rail then bus", start: TripTests.start, end: TripTests.start.addingTimeInterval(1800), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let proposal = try await library.proposeTransitRoute(tripID: trip.trip.id, datasetID: dataset.id, from: "A", via: "B", to: "C", serviceDay: "20260614")
        let option = try #require(proposal.options.first)
        #expect(option.legs.map(\.mode) == [.rail, .bus] && option.fitsEndpointConstraints)
        #expect(proposal.observations.count == 4)
        #expect(try await library.proposeTransitRoute(tripID: trip.trip.id, datasetID: dataset.id, from: "A", via: "B", to: "C", serviceDay: "20260614").id == proposal.id)
        let noService = try await library.proposeTransitRoute(tripID: trip.trip.id, datasetID: dataset.id, from: "A", to: "C", serviceDay: "20260615")
        #expect(noService.options.isEmpty && noService.unknownReason != nil)
        let wrongInterval = try await library.proposeTransitRoute(tripID: trip.trip.id, datasetID: dataset.id, from: "A", to: "B", serviceDay: "20260614")
        let mismatched = try #require(wrongInterval.options.first)
        #expect(!mismatched.fitsEndpointConstraints)
        await #expect(throws: (any Error).self) { try await library.reviewTransitRoute(proposalID: wrongInterval.id, optionID: mismatched.id, reason: "Endpoint time contradicts") }
        let kept = try await library.reviewTransitRoute(proposalID: proposal.id, optionID: option.id, reason: "Synthetic endpoint times and stop selection agree")
        let reset = try await library.reviewTransitRoute(proposalID: proposal.id, optionID: nil, reason: "Return to unknown")
        #expect(reset.supersedesID == kept.id)
        await #expect(throws: (any Error).self) { try await library.exportReviewedTransitRoute(proposalID: proposal.id, to: fixture.root) }
        let restored = try await library.reviewTransitRoute(proposalID: proposal.id, optionID: option.id, reason: "Restore inferred schedule candidate")
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let journalRoute = try #require(journal.revision.sources.routes?.first)
        #expect(journalRoute.reviewID == restored.id && journalRoute.parts.count == 2)
        #expect(journalRoute.parts.map(\.mode) == ["rail", "bus"] && journalRoute.parts.allSatisfy { $0.state == .inferred && $0.geometry?.count == 3 })
        #expect(journalRoute.sourceDigests[dataset.id.uuidString] == dataset.contentDigest && journalRoute.attribution == dataset.attribution)
        let export = try await library.exportReviewedTransitRoute(proposalID: proposal.id, to: fixture.root)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: export)) as? [String: Any])
        let features = try #require(json["features"] as? [[String: Any]])
        let geometry = try #require(features[0]["geometry"] as? [String: Any])
        let parts = try #require(geometry["coordinates"] as? [[[Double]]])
        #expect(geometry["type"] as? String == "MultiLineString" && parts.count == 2 && parts.allSatisfy { $0.count == 3 })
        let properties = try #require(features[0]["properties"] as? [String: Any])
        #expect(properties["evidenceState"] as? String == "inferred")
        #expect(properties["datasetSHA256"] as? String == dataset.contentDigest)
        #expect(properties["maximumStopDistanceMeters"] as? Double == 500)
        #expect(properties["endpointTimeToleranceSeconds"] as? Double == 600)
        await #expect(throws: (any Error).self) { try await library.exportReviewedTransitRoute(proposalID: proposal.id, to: fixture.root) }
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.transitRouteSnapshot().review(for: proposal.id)?.id == restored.id)
        #expect(try await reopened.transitRouteSnapshot().proposals.count == 3)
        _ = try await library.saveTrip(id: trip.trip.id, title: trip.trip.title, start: trip.trip.start, end: trip.trip.end.addingTimeInterval(60), timeZoneID: trip.trip.timeZoneID, photoIDs: [], evidenceSourceIDs: [source.id])
        let staleJournal = try await library.journalWorkspace(journalID: journal.day.id)
        #expect(staleJournal.isSourceStale && staleJournal.revision.sources.routes == [journalRoute])
        await #expect(throws: (any Error).self) { try await library.reviewTransitRoute(proposalID: proposal.id, optionID: option.id, reason: "Old inputs") }
        await #expect(throws: (any Error).self) { try await library.exportReviewedTransitRoute(proposalID: proposal.id, to: fixture.source) }
        #expect(try Data(contentsOf: track) == Data(gpx.utf8))
        for (name, bytes) in GTFSTests.files { #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == bytes) }
    }
    @Test func reviewedTimetableWithoutShapeCannotExportInventedRoute() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let folder = fixture.root.appendingPathComponent("GTFS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var files = GTFSTests.files
        files["trips.txt"] = Data("route_id,service_id,trip_id,shape_id\nr,s,rail,rs\nb,s,bus,\n".utf8)
        for (name, bytes) in files { try bytes.write(to: folder.appendingPathComponent(name)) }
        let library = try LibrarySession.create(at: fixture.library, title: "Unknown geometry")
        let dataset = try await library.importTransit(folder: folder, attribution: "Authored no-shape fixture")
        let gpx = "<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.002' lon='0.002'><time>2026-06-14T00:25:00Z</time></trkpt></trkseg></trk></gpx>"
        let track = fixture.root.appendingPathComponent("Track.gpx")
        try Data(gpx.utf8).write(to: track)
        let source = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Timetable only", start: TripTests.start, end: TripTests.start.addingTimeInterval(1800), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let proposal = try await library.proposeTransitRoute(tripID: trip.trip.id, datasetID: dataset.id, from: "A", via: "B", to: "C", serviceDay: "20260614")
        let option = try #require(proposal.options.first)
        #expect(option.fitsEndpointConstraints && option.legs.count == 2 && option.legs.first?.geometry?.count == 3 && option.legs.last?.geometry == nil)
        _ = try await library.reviewTransitRoute(proposalID: proposal.id, optionID: option.id, reason: "Keep schedule hypothesis, shape still unknown")
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let route = try #require(journal.revision.sources.routes?.first)
        #expect(route.parts.count == 2 && route.parts[0].state == .inferred && route.parts[0].geometry?.count == 3)
        #expect(route.parts[1].state == .unknown && route.parts[1].geometry == nil)
        await #expect(throws: (any Error).self) { try await library.exportReviewedTransitRoute(proposalID: proposal.id, to: fixture.root) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).allSatisfy { !$0.hasSuffix(".geojson") })
        #expect(try Data(contentsOf: track) == Data(gpx.utf8))
    }
}
