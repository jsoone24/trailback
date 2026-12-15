import Foundation
import Testing
@testable import JourneyCore

struct JournalRouteTests {
    @Test func sampledFlightCurationRefreshAndRestoreRetainFrozenGapsAndHumanStory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Journal sampled flight")
        let track = fixture.root.appendingPathComponent("Synthetic-flight.gpx")
        let trackBytes = Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.001'><time>2026-06-14T00:01:00Z</time></trkpt><trkpt lat='0' lon='0.002'><time>2026-06-14T00:10:00Z</time></trkpt><trkpt lat='0' lon='0.003'><time>2026-06-14T00:11:00Z</time></trkpt></trkseg></trk></gpx>".utf8)
        try trackBytes.write(to: track)
        let source = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Synthetic sample journal", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let ticket = fixture.root.appendingPathComponent("Synthetic-ticket.txt")
        let ticketBytes = Data("Generated test declaration; no actual flight or booking".utf8)
        try ticketBytes.write(to: ticket)
        let evidence = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id,
            annotation: FlightEvidenceAnnotation(label: "TEST-JOURNAL", departure: TripTests.start,
                arrival: TripTests.start.addingTimeInterval(660), from: try GeoCoordinate(latitude: 0, longitude: 0),
                to: try GeoCoordinate(latitude: 0, longitude: 0.003), attribution: "Authored synthetic fixture"))
        let proposal = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .recordedTrackSamples)
        let review = try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Retain sample gaps as unknown")
        let day = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let frozen = try #require(day.revision.sources.routes?.first)
        #expect(frozen.parts.filter { $0.state == .observed }.map { $0.geometry?.count } == [2, 2])
        #expect(frozen.parts.filter { $0.state == .unknown }.count == 1 && frozen.parts.last?.geometry == nil)
        #expect(frozen.associationState == .inferred && frozen.sourceDigests[source.id.uuidString] == source.contentDigest)
        let saved = try await library.saveJournalDay(journalID: day.day.id, expectedRevisionID: day.revision.id,
            title: "내가 쓴 항공 기록", narrative: "샘플 사이의 이동은 아직 알 수 없다.", photoIDs: [], knowledgeIDs: [], visitIDs: [], routeIDs: [review.id])
        _ = try await library.reviewFlightRoute(proposalID: proposal.id, keep: false, reason: "Withdraw association without rewriting the day")
        let stale = try await library.journalWorkspace(journalID: day.day.id)
        #expect(stale.isSourceStale && stale.revision.id == saved.id && stale.revision.sources.routes == [frozen])
        let preview = try await library.previewJournalSourceRefresh(journalID: day.day.id)
        #expect(preview.currentSources.routes?.isEmpty == true && preview.retainedReferenceCount == 1)
        let refreshed = try await library.refreshJournalSources(journalID: day.day.id, expectedRevisionID: saved.id, expectedSourceSignature: preview.sourceSignature)
        #expect(refreshed.sources.routes == [frozen] && refreshed.routeIDs == [review.id] && refreshed.narrative == saved.narrative)
        let deselected = try await library.saveJournalDay(journalID: day.day.id, expectedRevisionID: refreshed.id,
            title: saved.title, narrative: saved.narrative, photoIDs: [], knowledgeIDs: [], visitIDs: [], routeIDs: [])
        let next = try await library.previewJournalSourceRefresh(journalID: day.day.id)
        let cleared = try await library.refreshJournalSources(journalID: day.day.id, expectedRevisionID: deselected.id, expectedSourceSignature: next.sourceSignature)
        #expect(cleared.routeIDs?.isEmpty == true && cleared.sources.routes?.isEmpty == true && cleared.narrative == saved.narrative)
        _ = try await library.restoreJournalRevision(revisionID: saved.id, expectedRevisionID: cleared.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        let restored = try await reopened.journalWorkspace(journalID: day.day.id)
        #expect(restored.revision.sources.routes == [frozen] && restored.revision.routeIDs == [review.id])
        #expect(restored.revision.narrative == saved.narrative)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(restored.history.first { $0.id == saved.id }) == encoder.encode(saved))
        #expect(try encoder.encode(restored.history.first { $0.id == cleared.id }) == encoder.encode(cleared))
        #expect(try Data(contentsOf: track) == trackBytes && Data(contentsOf: ticket) == ticketBytes)
    }

    @Test func reviewedRoadGeometryFreezesAndWithdrawalDoesNotRewriteSavedDay() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Journal road")
        let networkFile = fixture.root.appendingPathComponent("Synthetic.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: networkFile)
        let network = try await library.importNetwork(at: networkFile, origin: .synthetic)
        let trackFile = fixture.root.appendingPathComponent("Synthetic.gpx")
        let bytes = Data("<gpx><trk><trkseg><trkpt lat='0' lon='0.001'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.001' lon='0.002'><time>2026-06-14T00:02:00Z</time></trkpt></trkseg></trk></gpx>".utf8)
        try bytes.write(to: trackFile)
        let evidence = try await library.importEvidence(at: trackFile)
        let trip = try await library.saveTrip(title: "도보 기록", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        let movement = try #require(analysis.movements.first)
        let proposal = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: network.id, mode: .walking, maximumSnapDistance: 10)
        let option = try #require(proposal.options.first)
        #expect(try await library.journalSources(tripID: trip.trip.id, day: "2026-06-14", zoneID: "UTC").routes?.isEmpty == true)
        let review = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Authored matching path")
        let map = try await library.recallMapSnapshot(tripID: trip.trip.id)
        let mappedRoute = try #require(map.map.layers.first { $0.kind == .reviewedHypothesis })
        #expect(mappedRoute.geometry == option.path.geometry && mappedRoute.dayKey == "2026-06-14")
        #expect(mappedRoute.attribution == network.attribution)
        let day = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let route = try #require(day.revision.sources.routes?.first)
        #expect(route.reviewID == review.id && route.proposalID == proposal.id && route.parts.first?.geometry == option.path.geometry)
        #expect(route.parts.first?.state == .inferred && route.sourceDigests[network.id.uuidString] == network.contentDigest)
        #expect(route.sourceDigests[evidence.id.uuidString] == evidence.contentDigest && route.observationIDs == proposal.points.map(\.id))
        #expect(day.revision.routeIDs == [review.id])
        let saved = try await library.saveJournalDay(journalID: day.day.id, expectedRevisionID: day.revision.id, title: "내 도보 기록", narrative: "직접 남긴 길 이야기", photoIDs: [], knowledgeIDs: [], visitIDs: [], routeIDs: [review.id])
        _ = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: nil, reason: "Withdraw route fixture")
        #expect(try await library.recallMapSnapshot(tripID: trip.trip.id).map.layers.allSatisfy { $0.kind != .reviewedHypothesis })
        let reopened = try LibrarySession.open(at: fixture.library)
        let stale = try await reopened.journalWorkspace(journalID: day.day.id)
        #expect(stale.isSourceStale && stale.revision.sources.routes == [route] && stale.revision.narrative == saved.narrative)
        await #expect(throws: (any Error).self) { try await reopened.saveJournalDay(journalID: day.day.id, expectedRevisionID: saved.id, title: "Foreign route", narrative: "", photoIDs: [], knowledgeIDs: [], visitIDs: [], routeIDs: [UUID()]) }
        let refresh = try await reopened.previewJournalSourceRefresh(journalID: day.day.id)
        _ = try await reopened.refreshJournalSources(journalID: day.day.id, expectedRevisionID: saved.id, expectedSourceSignature: refresh.sourceSignature)
        let retained = try await reopened.journalWorkspace(journalID: day.day.id)
        #expect(!retained.isSourceStale && retained.retainedReferenceCount == 1 && retained.revision.routeIDs == [review.id])
        #expect(retained.revision.sources.routes == [route])
        #expect(try Data(contentsOf: trackFile) == bytes)
    }
    @Test func oldJournalPayloadWithoutRouteFieldsStillDecodes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, _, _, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(journal.revision)) as? [String: Any])
        json.removeValue(forKey: "routeIDs")
        json.removeValue(forKey: "sourceSignature")
        var sources = try #require(json["sources"] as? [String: Any]); sources.removeValue(forKey: "routes"); sources["version"] = "journal-sources-v1"; json["sources"] = sources
        let decoded = try JSONDecoder().decode(JournalRevision.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.routeIDs == nil && decoded.sources.routes == nil && decoded.sources.photos == journal.revision.sources.photos)
    }
    @Test func textSearchFindsCurrentHumanWordsAndFrozenSourcesWithoutSearchingSupersededWords() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, _, _, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        let first = try await session.saveJournalDay(journalID: journal.day.id, expectedRevisionID: journal.revision.id, title: "Old title", narrative: "삭제한 문장", photoIDs: [], knowledgeIDs: [], visitIDs: [])
        _ = try await session.saveJournalDay(journalID: journal.day.id, expectedRevisionID: first.id, title: "Café 산책", narrative: "직접 남긴 기억", photoIDs: [], knowledgeIDs: journal.revision.knowledgeIDs, visitIDs: journal.revision.visitIDs)
        let snapshot = try await session.journalSnapshot()
        #expect(snapshot.matching("CAFE").count == 1 && snapshot.matching("직접 남긴").count == 1)
        #expect(snapshot.matching("합성 머문 곳").count == 1 && snapshot.matching("삭제한 문장").isEmpty)
        #expect(snapshot.matching("", tripID: UUID()).isEmpty && snapshot.matching("   ", tripID: trip).count == 1)
    }
}
