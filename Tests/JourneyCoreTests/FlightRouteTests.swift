import Foundation
import Testing
@testable import JourneyCore

struct FlightRouteTests {
    @Test func retainedTicketFallbackReviewIsReversibleOfflineAndStaleSafe() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Flight review")
        let trip = try await library.saveTrip(title: "Synthetic flight", start: TripTests.start, end: TripTests.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let ticket = fixture.root.appendingPathComponent("Ticket.txt")
        let raw = Data("Authored fixture only: TEST100, A to B, not an actual booking".utf8)
        try raw.write(to: ticket)
        let annotation = FlightEvidenceAnnotation(label: "TEST100", departure: TripTests.start, arrival: TripTests.start.addingTimeInterval(3600), from: try GeoCoordinate(latitude: 0, longitude: 179), to: try GeoCoordinate(latitude: 0, longitude: -179), attribution: "Authored synthetic ticket; times and coordinates manually transcribed")
        let evidence = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: annotation)
        #expect(try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: annotation).id == evidence.id)
        #expect(try await library.rawFlightEvidence(evidenceID: evidence.id) == raw)
        let recovered = try await library.exportFlightEvidence(evidenceID: evidence.id, to: fixture.root)
        #expect(try Data(contentsOf: recovered) == raw)
        await #expect(throws: (any Error).self) { try await library.exportFlightEvidence(evidenceID: evidence.id, to: fixture.root) }
        let proposal = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .greatCircleFallback)
        #expect(proposal.geometry.segments.count == 1 && proposal.geometry.segments.first?.state == .inferred)
        #expect(proposal.geometry.observationIDs.isEmpty && proposal.fitsEvidenceBounds)
        #expect(try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .greatCircleFallback).id == proposal.id)
        let impossibleTime = FlightEvidenceAnnotation(label: "Impossible one-second crossing", departure: annotation.departure, arrival: annotation.departure.addingTimeInterval(1), from: annotation.from, to: annotation.to, attribution: annotation.attribution)
        let impossibleEvidence = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: impossibleTime)
        let impossible = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: impossibleEvidence.id, kind: .greatCircleFallback)
        #expect(!impossible.fitsEvidenceBounds)
        await #expect(throws: (any Error).self) { try await library.reviewFlightRoute(proposalID: impossible.id, keep: true, reason: "Impossible under declared speed bound") }
        let kept = try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Keep explicitly inferred endpoint alternative")
        let unknown = try await library.reviewFlightRoute(proposalID: proposal.id, keep: false, reason: "Actual flown path remains unknown")
        #expect(unknown.supersedesID == kept.id)
        await #expect(throws: (any Error).self) { try await library.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.root) }
        let restored = try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Restore fallback, not an actual flight track")
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let frozenRoute = try #require(journal.revision.sources.routes?.first)
        #expect(frozenRoute.reviewID == restored.id && frozenRoute.associationState == .inferred && frozenRoute.parts.first?.state == .inferred)
        #expect(frozenRoute.parts.first?.geometry?.count == 129 && frozenRoute.sourceDigests[evidence.id.uuidString] == evidence.bundleDigest)
        let output = try await library.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.root)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
        let features = try #require(json["features"] as? [[String: Any]])
        let properties = try #require(features.first?["properties"] as? [String: Any])
        #expect(properties["associationState"] as? String == "inferred")
        #expect(properties["geometryKind"] as? String == "greatCircleFallback")
        #expect(properties["sourceSHA256"] as? String == evidence.sourceDigest)
        let exported = try #require(features.first?["geometry"] as? [String: Any])
        let parts = try #require(exported["coordinates"] as? [[[Double]]])
        #expect(parts.count == 2)
        #expect(parts.allSatisfy { part in zip(part, part.dropFirst()).allSatisfy { abs($0[0] - $1[0]) <= 180 } })
        #expect(try Data(contentsOf: ticket) == raw)
        await #expect(throws: (any Error).self) { try await library.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.root) }
        try FileManager.default.removeItem(at: ticket)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.rawFlightEvidence(evidenceID: evidence.id) == raw)
        #expect(try await reopened.flightRouteSnapshot().review(for: proposal.id)?.id == restored.id)
        _ = try await library.saveTrip(id: trip.trip.id, title: "Changed trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(7201), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let staleJournal = try await library.journalWorkspace(journalID: journal.day.id)
        #expect(staleJournal.isSourceStale && staleJournal.revision.sources.routes == [frozenRoute])
        await #expect(throws: (any Error).self) { try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Reject stale result") }
        await #expect(throws: (any Error).self) { try await library.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.source) }
    }

    @Test func sampledFlightKeepsGapsAndRejectsContradictionsAndTampering() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Sample flight")
        let track = fixture.root.appendingPathComponent("Flight.gpx")
        let gpx = Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.001'><time>2026-06-14T00:01:00Z</time></trkpt><trkpt lat='0' lon='0.002'><time>2026-06-14T00:10:00Z</time></trkpt><trkpt lat='0' lon='0.003'><time>2026-06-14T00:11:00Z</time></trkpt></trkseg></trk></gpx>".utf8)
        try gpx.write(to: track)
        let source = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Sample association", start: TripTests.start, end: TripTests.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let ticket = fixture.root.appendingPathComponent("Synthetic.txt")
        let raw = Data("Synthetic ticket declaration, not an operational flight".utf8); try raw.write(to: ticket)
        let annotation = FlightEvidenceAnnotation(label: "TEST200", departure: TripTests.start, arrival: TripTests.start.addingTimeInterval(660), from: try GeoCoordinate(latitude: 0, longitude: 0), to: try GeoCoordinate(latitude: 0, longitude: 0.003), attribution: "Authored fixture; manual transcription")
        let evidence = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: annotation)
        let proposal = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .recordedTrackSamples)
        #expect(proposal.geometry.segments.count == 2 && proposal.geometry.gaps.count == 1 && proposal.fitsEvidenceBounds)
        #expect(proposal.sourceDigests[source.id.uuidString] == source.contentDigest)
        #expect(try await library.preferredReviewedFlightProposal(tripID: trip.trip.id, evidenceID: evidence.id) == nil)
        _ = try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Keep association as inferred with gap visible")
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.preferredReviewedFlightProposal(tripID: trip.trip.id, evidenceID: evidence.id)?.id == proposal.id)
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let route = try #require(journal.revision.sources.routes?.first)
        #expect(route.associationState == .inferred && route.parts.count == 3)
        #expect(route.parts.filter { $0.geometry != nil }.allSatisfy { $0.state == .observed && $0.geometry?.count == 2 })
        #expect(route.parts.last?.geometry == nil && route.parts.last?.state == .unknown)
        let output = try await library.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.root)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
        let features = try #require(json["features"] as? [[String: Any]])
        #expect(features.count == 3)
        #expect(features.filter { $0["geometry"] is NSNull }.count == 1)
        for feature in features where !(feature["geometry"] is NSNull) {
            let geometry = try #require(feature["geometry"] as? [String: Any])
            let parts = try #require(geometry["coordinates"] as? [[[Double]]])
            #expect(parts.count == 1 && parts.first?.count == 2)
            let props = try #require(feature["properties"] as? [String: Any])
            #expect(props["sampleCoordinateState"] as? String == "observed" && props["associationState"] as? String == "inferred")
        }
        let wrong = FlightEvidenceAnnotation(label: "Wrong endpoint", departure: TripTests.start, arrival: TripTests.start.addingTimeInterval(660), from: try GeoCoordinate(latitude: 30, longitude: 0), to: annotation.to, attribution: "Contradictory authored fixture")
        let other = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: wrong)
        let incompatible = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: other.id, kind: .recordedTrackSamples)
        #expect(!incompatible.fitsEvidenceBounds)
        await #expect(throws: (any Error).self) { try await library.reviewFlightRoute(proposalID: incompatible.id, keep: true, reason: "Endpoint contradicts") }
        _ = try await library.reviewFlightRoute(proposalID: incompatible.id, keep: false, reason: "Explicit unknown")
        #expect(try Data(contentsOf: ticket) == raw && Data(contentsOf: track) == gpx)
        let independent = FlightEvidenceAnnotation(label: "Independent route",
            departure: TripTests.start.addingTimeInterval(1800), arrival: TripTests.start.addingTimeInterval(5400),
            from: try GeoCoordinate(latitude: 0, longitude: 179), to: try GeoCoordinate(latitude: 0, longitude: -179),
            attribution: "Independent synthetic endpoints")
        let independentEvidence = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: independent)
        let independentRoute = try await library.proposeFlightRoute(tripID: trip.trip.id,
            evidenceID: independentEvidence.id, kind: .greatCircleFallback)
        _ = try await library.reviewFlightRoute(proposalID: independentRoute.id, keep: true, reason: "Independent candidate")
        #expect(try await reopened.preferredReviewedFlightProposal(tripID: trip.trip.id, evidenceID: independentEvidence.id)?.id == independentRoute.id)
        let sameFlightEstimate = try await library.proposeFlightRoute(tripID: trip.trip.id,
            evidenceID: evidence.id, kind: .greatCircleFallback)
        _ = try await library.reviewFlightRoute(proposalID: sameFlightEstimate.id, keep: true, reason: "Explicit endpoint comparison")
        #expect(try await reopened.preferredReviewedFlightProposal(tripID: trip.trip.id, evidenceID: evidence.id)?.id == proposal.id)
        let competingTrack = try await library.proposeFlightRoute(tripID: trip.trip.id,
            evidenceID: evidence.id, kind: .recordedTrackSamples, maximumGap: 121)
        _ = try await library.reviewFlightRoute(proposalID: competingTrack.id, keep: true, reason: "Competing profile")
        #expect(try await reopened.preferredReviewedFlightProposal(tripID: trip.trip.id, evidenceID: evidence.id) == nil)
        _ = try await library.reviewFlightRoute(proposalID: competingTrack.id, keep: false, reason: "Keep original profile")
        let beforeDamage = try await library.recallMapSnapshot(tripID: trip.trip.id)
        #expect(beforeDamage.map.layers.contains { $0.title == annotation.label })
        #expect(beforeDamage.map.layers.contains { $0.title == independent.label })
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(evidence.id.uuidString)])
        let afterDamage = try await library.recallMapSnapshot(tripID: trip.trip.id)
        #expect(!afterDamage.map.layers.contains { $0.title == annotation.label })
        #expect(afterDamage.map.layers.contains { $0.title == independent.label })
        #expect(afterDamage.map.warnings.contains { $0.contains("항공 경로 출처") })
        await #expect(throws: (any Error).self) {
            try await reopened.preferredReviewedFlightProposal(tripID: trip.trip.id, evidenceID: evidence.id)
        }
        await #expect(throws: (any Error).self) { try await library.rawFlightEvidence(evidenceID: evidence.id) }
        await #expect(throws: (any Error).self) { try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Reject corrupted source") }
        await #expect(throws: (any Error).self) { try await library.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.source) }
        #expect(try await library.flightRouteSnapshot().review(for: proposal.id)?.keep == true)
        let retained = try await library.journalWorkspace(journalID: journal.day.id)
        #expect(retained.isSourceStale && retained.revision.sources.routes == [route])
        await #expect(throws: (any Error).self) { try await library.journalSources(tripID: trip.trip.id, day: "2026-06-14", zoneID: "UTC") }
    }
}
