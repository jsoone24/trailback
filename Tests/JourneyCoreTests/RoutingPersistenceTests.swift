import Foundation
import Testing
@testable import JourneyCore

struct RoutingPersistenceTests {
    static let xml = "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/><way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>"
    @Test func timeInfeasibleCandidateCannotBeReviewedOrExported() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Impossible time")
        let networkFile = fixture.root.appendingPathComponent("Network.osm")
        try Data(Self.xml.utf8).write(to: networkFile)
        let network = try await library.importNetwork(at: networkFile, origin: .synthetic)
        let gpx = "<gpx><trk><trkseg><trkpt lat='0' lon='0.001'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.001' lon='0.002'><time>2026-06-14T00:00:12Z</time></trkpt></trkseg></trk></gpx>"
        let trackFile = fixture.root.appendingPathComponent("Fast.gpx")
        try Data(gpx.utf8).write(to: trackFile)
        let evidence = try await library.importEvidence(at: trackFile)
        let trip = try await library.saveTrip(title: "Short interval", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        let interval = try #require(analysis.movements.first)
        let proposal = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: interval.id, datasetID: network.id, mode: .walking, maximumSnapDistance: 10)
        let option = try #require(proposal.options.first)
        #expect(option.path.feasibleUnderProfile == false)
        let coverage = try await library.recallRouteCoverage(tripID: trip.trip.id)
        let record = try #require(coverage.records.first { $0.id == interval.id })
        #expect(record.state == .calculatedTimeConflict)
        #expect(record.proposalID == proposal.id)
        #expect(record.calculationNote?.mode == .walking)
        let timing = try #require(record.timingConflict)
        #expect(timing.recordedSeconds == 12 && timing.minimumSeconds > 12)
        #expect(timing.earlier.id == proposal.points.first?.id && timing.later.id == proposal.points.last?.id)
        #expect(timing.earlier.photoID == nil && timing.later.photoID == nil)
        #expect(timing.earlier.origin == .recordedTrack && timing.later.origin == .recordedTrack)
        #expect((157...158).contains(timing.observedSeparationMeters))
        #expect(timing.conflictingPairCount == 1)
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(interval.start) })
        let retry = try await library.previewRecallRoadSource(at: networkFile, tripID: trip.trip.id,
            analysisID: analysis.id, day: day, retrying: interval.id)
        #expect(retry.intervalCount == 1)
        #expect(retry.candidateGeometry[interval.id]?[.walking] == nil)
        #expect(try await library.routingSnapshot().proposals.map(\.id) == [proposal.id])

        let vehicleFile = fixture.root.appendingPathComponent("Vehicle-blocked.osm")
        try Data(Self.xml.replacingOccurrences(of: "</way>", with: "<tag k='motor_vehicle' v='no'/></way>").utf8).write(to: vehicleFile)
        let vehicleSource = try await library.importNetwork(at: vehicleFile, origin: .synthetic)
        let vehicle = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: interval.id,
            datasetID: vehicleSource.id, mode: .driving, maximumSnapDistance: 10)
        #expect(vehicle.options.isEmpty && vehicle.unknownReason != nil)
        let mixed = try await library.recallRouteCoverage(tripID: trip.trip.id, restrictingTo: day)
        let combined = try #require(mixed.records.first { $0.id == interval.id })
        #expect(combined.state == .calculationFailed)
        #expect(combined.calculationNotes.map(\.id) == [proposal.id, vehicle.id])
        #expect(combined.calculationNotes.first?.timingConflict?.recordedSeconds == 12)
        #expect(combined.calculationNotes.last?.reason == vehicle.unknownReason)
        #expect(combined.calculationNotes.last?.isTimeConflict == false)
        let map = try await library.recallMapSnapshot(tripID: trip.trip.id, includeRoadCandidates: true)
        #expect(!map.map.layers.contains { $0.roadProposalID == vehicle.id || $0.roadProposalID == proposal.id })

        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt".utf8)), .text(vehicleSource.id.uuidString)])
        let verified = try await library.recallRouteCoverage(tripID: trip.trip.id)
        let stillSupported = try #require(verified.records.first { $0.id == interval.id })
        #expect(stillSupported.state == .calculatedTimeConflict)
        #expect(stillSupported.calculationNotes.map(\.id) == [proposal.id])

        await #expect(throws: (any Error).self) { try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Too little time") }
        _ = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: nil, reason: "Keep unknown")
        await #expect(throws: (any Error).self) { try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.root) }
        #expect(try await library.routingSnapshot().reviews.count == 1)
    }
    @Test func networkRouteReviewExportAndUnknownSubsetPersistWithoutSourceWrites() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let photoURL = try fixture.photo("Original.jpg")
        let original = try FileDigest.sha256(of: photoURL)
        let library = try LibrarySession.create(at: fixture.library, title: "Route review")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let file = fixture.root.appendingPathComponent("Synthetic.osm")
        try Data(Self.xml.utf8).write(to: file)
        let source = try await library.importNetwork(at: file, origin: .synthetic)
        #expect(try await library.importNetwork(at: file, origin: .synthetic).id == source.id)
        #expect(try await library.rawNetwork(datasetID: source.id) == Data(Self.xml.utf8))
        let gpx = "<gpx><trk><trkseg><trkpt lat='0' lon='0.001'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.002' lon='0.004'><time>2026-06-14T00:01:00Z</time></trkpt><trkpt lat='0.001' lon='0.002'><time>2026-06-14T00:02:00Z</time></trkpt></trkseg></trk></gpx>"
        let track = fixture.root.appendingPathComponent("Track.gpx")
        try Data(gpx.utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Network fixture", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [evidence.id])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        let movement = try #require(analysis.movements.first)
        #expect(movement.pointIDs.count == 3)
        let unmatched = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: source.id, mode: .walking, maximumSnapDistance: 10)
        #expect(unmatched.options.isEmpty && unmatched.unknownReason != nil)
        let subset = [movement.pointIDs[0], movement.pointIDs[2]]
        let proposal = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: source.id, mode: .walking, maximumSnapDistance: 10, includedPointIDs: subset)
        #expect(proposal.isPartial)
        let option = try #require(proposal.options.first)
        #expect(option.path.geometry.count == 3)
        #expect(option.path.feasibleUnderProfile == true)
        #expect(try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: source.id, mode: .walking, maximumSnapDistance: 10, includedPointIDs: subset).id == proposal.id)
        let accepted = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Fixture subset, middle point deliberately invalid")
        let reset = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: nil, reason: "Return to unknown")
        #expect(reset.supersedesID == accepted.id)
        let restored = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Restore reviewed hypothesis")
        #expect(restored.supersedesID == reset.id)
        let output = try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.root)
        let exported = try Data(contentsOf: output)
        let json = try #require(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        #expect(json["type"] as? String == "FeatureCollection")
        let features = try #require(json["features"] as? [[String: Any]])
        let properties = try #require(features[0]["properties"] as? [String: Any])
        #expect(properties["evidenceState"] as? String == "inferred")
        #expect(properties["partialObservationSelection"] as? Bool == true)
        await #expect(throws: (any Error).self) { try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.root) }
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.routingSnapshot().review(for: proposal.id)?.id == restored.id)
        #expect(try await reopened.routingSnapshot().proposals.count == 2)
        _ = try await library.correctClock(photoIDs: [photo.id], parameters: ClockParameters(offsetSeconds: 120), reason: "New time evidence")
        await #expect(throws: (any Error).self) { try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Stale route should reject") }
        await #expect(throws: (any Error).self) { try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.source) }
        #expect(try FileDigest.sha256(of: photoURL) == original)
        #expect(try Data(contentsOf: track) == Data(gpx.utf8))
        #expect(try Data(contentsOf: file) == Data(Self.xml.utf8))
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data(Self.xml.replacingOccurrences(of: "residential", with: "steps").utf8)), .text(source.id.uuidString)])
        await #expect(throws: (any Error).self) { try await library.network(datasetID: source.id) }
        #expect(try Data(contentsOf: output) == exported)
    }
}
