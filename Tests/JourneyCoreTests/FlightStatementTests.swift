import Foundation
import Testing
@testable import JourneyCore

struct FlightStatementTests {
    @Test func photoClueNeedsNoSceneAndRetainsOnlyAnExplicitVerifiedLine() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let original = try helper.photo(fixture, "AuthoredTicket.jpg", time: "2026:06:06 00:00:00", coordinate: nil)
        let digest = try FileDigest.sha256(of: original)
        let (library, trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).photos.isEmpty)
        let config = try NativeOCRConfiguration(revision: 3, languages: ["en-US"])
        let input = try await library.prepareNativeOCR(photoID: photo.id, configuration: config)
        #expect(input.scope.sourceResultID == nil && input.scope.originalSHA256 == digest)
        await #expect(throws: AIPrivacyError.disabled) { try await library.enqueueNativeOCR(input) }
        _ = try await library.setAIFeaturePolicy(feature: .ocr, policy: .ask, providerID: "apple-vision",
            model: "VNRecognizeTextRequest", maximumOperationMicros: 0, reason: "Authored flight clue fixture")
        await #expect(throws: AILedgerError.consentUnavailable) { try await library.enqueueNativeOCR(input) }
        let consent = try await library.grantAIConsent(for: input.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
        let job = try await library.enqueueNativeOCR(input, consentID: consent.id)
        let resources = AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: 512 * 1024 * 1024,
            physicalBytes: 8 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime)
        _ = try await library.claimNativeOCR(jobID: job.id, configuration: config, resources: resources)
        let line = try NativeOCRObservation(order: 0, text: "AUTHORED XY123", confidence: 0.9, x: 0.1, y: 0.1, width: 0.7, height: 0.1)
        let reading = try NativeOCRReading(imageSHA256: input.scope.imageSHA256, configuration: config, observations: [line], omittedCount: 0, failure: nil)
        let result = try await library.recordNativeOCR(jobID: job.id, reading: reading)
        let clue = FlightPhotoClue(photoID: photo.id, resultID: result.id, observationOrder: 0)
        let wrong = FlightPhotoClue(photoID: photo.id, resultID: result.id, observationOrder: 1)
        let fields = try annotation()
        let human = "Only a personally checked note, with a separate photo line reference."
        let unrelated = try await library.saveTrip(title: "Unrelated trip", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        await #expect(throws: NativeOCRError.invalidInput) {
            try await library.recordFlightStatement(tripID: unrelated.trip.id, expectedTripRevisionID: unrelated.id,
                annotation: fields, statement: human, photoClue: clue)
        }
        await #expect(throws: NativeOCRError.invalidInput) {
            try await library.recordFlightStatement(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
                annotation: fields, statement: human, photoClue: wrong)
        }
        #expect(try await library.flightRouteSnapshot().evidence.isEmpty)
        let saved = try await library.recordFlightStatement(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
            annotation: fields, statement: human, photoClue: clue)
        #expect(saved.sourceBasis == .humanStatement && saved.photoClue == clue)
        #expect(try FileDigest.sha256(of: original) == digest)
        try FileManager.default.moveItem(at: original, to: fixture.root.appendingPathComponent("OfflineFixture.jpg"))
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.flightRouteSnapshot().evidence.first?.photoClue == clue)
        #expect(try await reopened.flightPhotoClueText(clue) == line.text)
        #expect(try await reopened.rawFlightEvidence(evidenceID: saved.id) == Data(human.utf8))
        #expect(try await reopened.flightRouteSnapshot().proposals.isEmpty)
        #expect(try await reopened.aiLedgerSnapshot().claims.count == 1)
    }

    func annotation() throws -> FlightEvidenceAnnotation {
        try .init(label: "Authored personal flight statement", departure: TripTests.start,
            arrival: TripTests.start.addingTimeInterval(3600), from: .init(latitude: 0, longitude: 179),
            to: .init(latitude: 0, longitude: -179), attribution: "Synthetic personal statement, not a ticket or observed track")
    }
    @Test func personalStatementHasDistinctBasisSurvivesReopenAndExportsOnlyInferredGeometry() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Authored statement")
        let trip = try await library.saveTrip(title: "Synthetic statement trip", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let statement = "This is an authored fixture statement. No actual travel, ticket or sensor evidence."
        let source = try await library.recordFlightStatement(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
            annotation: annotation(), statement: statement)
        #expect(source.sourceBasis == .humanStatement && source.filename == "Human-Flight-Statement.txt")
        #expect(try await library.rawFlightEvidence(evidenceID: source.id) == Data(statement.utf8))
        #expect(try await library.recordFlightStatement(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
            annotation: annotation(), statement: statement).id == source.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.flightRouteSnapshot().evidence.first?.sourceBasis == .humanStatement)
        let proposal = try await reopened.proposeFlightRoute(tripID: trip.trip.id, evidenceID: source.id, kind: .greatCircleFallback)
        #expect(proposal.geometry.segments.allSatisfy { $0.state == .inferred } && proposal.geometry.observationIDs.isEmpty)
        await #expect(throws: (any Error).self) { try await reopened.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.root) }
        _ = try await reopened.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Keep only the explicit endpoint hypothesis")
        let export = try await reopened.exportReviewedFlightRoute(proposalID: proposal.id, to: fixture.root)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: export)) as? [String: Any])
        let features = try #require(object["features"] as? [[String: Any]])
        let properties = try #require(features.first?["properties"] as? [String: Any])
        #expect(properties["evidenceBasis"] as? String == "humanStatement")
        #expect(properties["annotationOrigin"] as? String == "humanStatement")
        #expect(properties["associationState"] as? String == "inferred")
    }
    @Test func finalRawWriteRollsBackAndChangedTripRejectsStalePersonalStatement() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Statement rollback")
        let trip = try await library.saveTrip(title: "Authored trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(7200),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER reject_statement_raw BEFORE INSERT ON evidence_raw BEGIN SELECT RAISE(ABORT,'authored raw retention failure'); END")
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws: (any Error).self) {
            try await library.recordFlightStatement(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
                annotation: annotation(), statement: "Authored source")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        try db.execute("DROP TRIGGER reject_statement_raw")
        _ = try await library.saveTrip(id: trip.trip.id, title: "Changed trip", start: trip.trip.start, end: trip.trip.end,
            timeZoneID: "Etc/GMT-9", photoIDs: [], evidenceSourceIDs: [])
        await #expect(throws: (any Error).self) {
            try await library.recordFlightStatement(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
                annotation: annotation(), statement: "Old editor cannot write against a newer trip")
        }
        #expect(try await library.flightRouteSnapshot().evidence.isEmpty)
    }
    @Test func worldwideAirportSearchUsesOnlySuppliedNamesAndCodes() throws {
        let airports = try [("TEST-A", "AAA", "Synthetic Élmora airport", "FR"),
            ("TEST-B", "BBB", "Synthetic Brightwater Bay airport", "BR"), ("TEST-C", "CCC", "Synthetic Ardenvale airport", "NZ")].map { id, iata, name, country in
            AirportPlace(id: id, iata: iata, name: name, coordinate: try .init(latitude: 0, longitude: 0), country: country,
                type: "large_airport", scheduledService: true)
        }
        let catalog = try AirportCatalog(data: JSONEncoder().encode(airports))
        #expect(try catalog.search("aaa").first?.id == "TEST-A")
        #expect(try catalog.search("elmora").first?.id == "TEST-A")
        #expect(try catalog.search("brightwater bay").first?.id == "TEST-B")
        #expect(try catalog.search("NZ").first?.id == "TEST-C")
        #expect(try catalog.search("unprovided airport name").isEmpty && catalog.search("").isEmpty)
    }
    @Test func airportCandidateEvidenceMatchingRejectsWrongDirectionTripAndTimeWithoutResolvingAmbiguity() throws {
        let a = try GeoCoordinate(latitude: 10, longitude: 130)
        let b = try GeoCoordinate(latitude: 20, longitude: -68)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(3600)
        let trip = UUID()
        func airport(_ id: String, _ coordinate: GeoCoordinate) -> AirportPlace {
            .init(id: id, iata: nil, name: id, coordinate: coordinate, country: "", type: "large_airport", scheduledService: true)
        }
        func document(_ tripID: UUID, _ from: GeoCoordinate, _ to: GeoCoordinate, _ departure: Date) -> FlightEvidence {
            .init(id: UUID(), tripID: tripID, filename: "generated", sourceDigest: "", bundleDigest: "",
                annotation: .init(label: "Generated", departure: departure, arrival: end, from: from, to: to, attribution: ""),
                createdAt: start)
        }
        let candidate = RecallAirLegCandidate(id: "generated", start: start, end: end, from: airport("A", a), to: airport("B", b),
            observationIDs: [], airportSourceDigest: "", minimumDisplacementMeters: 1, assumptions: [])
        let right = document(trip, a, b, start)
        let duplicate = document(trip, a, b, start)
        let wrong = [document(trip, b, a, start), document(UUID(), a, b, start), document(trip, a, b, start.addingTimeInterval(-1))]
        #expect(candidate.matchingEvidence(in: wrong, tripID: trip).isEmpty)
        #expect(candidate.matchingEvidence(in: wrong + [right], tripID: trip).map(\.id) == [right.id])
        #expect(candidate.matchingEvidence(in: [right, duplicate], tripID: trip).map(\.id) == [right.id, duplicate.id])
    }
}
