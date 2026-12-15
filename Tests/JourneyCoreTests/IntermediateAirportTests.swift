import Foundation
import Testing
@testable import JourneyCore

struct IntermediateAirportTests {
    @Test func sparseCabinSamplesDoNotHideFlightAndTransferStopsSplitLegs() throws {
        let c = try catalog([("AAA", 0), ("BBB", 5), ("CCC", 10)])
        let w = try workspace([(0, 0), (900, 1.5), (1800, 3), (3000, 5),
                               (4500, 5), (5400, 6.5), (6300, 8), (7500, 10)])
        let legs = try RecallAirLegCandidate.candidates(workspace: w, catalog: c)
        #expect(legs.map { $0.from.id + $0.to.id } == ["AAABBB","BBBCCC"])
        #expect(legs.map { $0.observationIDs.count } == [4, 4])
        let changed = try #require(w.observations[1].recallPhotoID)
        let remaining = try RecallAirLegCandidate.scan(workspace: w, catalog: c, excludingChangedPhotos: [changed])
        #expect(remaining.legs.map { $0.from.id + $0.to.id } == ["BBBCCC"])
        let movement = try #require(w.analysis?.movements.first)
        let review = TripReviewRevision(id: UUID(), analysisID: try #require(w.analysis?.id), candidateID: movement.id,
            decision: .accepted, title: "Train", mode: .rail, reason: "Reviewed synthetic journey",
            createdAt: Date(), supersedesID: nil)
        #expect(try RecallAirLegCandidate.candidates(workspace: w, catalog: c, reviews: [review]).map(\.from.id) == ["BBB"])
    }

    @Test func trainSpeedGPSJumpAndAmbiguousMidpointDoNotBecomeFlightSuggestions() throws {
        let c = try catalog([("AAA",0),("BBB",6)])
        // The endpoint average clears the old air threshold but each interval is plausible fast rail.
        for input: [(Int, Double)] in [[(0,0),(2200,2),(4400,4),(6600,6)],
                                        [(0,0),(20,3),(3300,6)]] {
            #expect(try RecallAirLegCandidate.candidates(workspace: workspace(input), catalog: c).isEmpty)
        }
        let ambiguous = try catalog([("AAA",0),("X",3.001),("Y",2.999),("BBB",6)])
        #expect(try RecallAirLegCandidate.candidates(workspace: workspace([(0,0),(1600,3),(3200,6)]),
                                                     catalog: ambiguous).isEmpty)
    }

    @Test func inconsistentPhotoTimesCanOnlyPromptReviewWithIndependentFastSpans() throws {
        let c = try catalog([("AAA",0),("BBB",6)])
        let w = try workspace([(0,0),(4,1.5),(1000,3),(2000,4.5),(3000,6)])
        let leg = try #require(try RecallAirLegCandidate.candidates(workspace: w, catalog: c).first)
        #expect(leg.conflictingSamples.map(\.earlier.id) == [w.observations[0].id])
        let annotation = FlightEvidenceAnnotation(label: "Matched airports", departure: leg.start, arrival: leg.end,
            from: leg.from.coordinate, to: leg.to.coordinate, attribution: "synthetic")
        let doc = FlightEvidence(id: UUID(), tripID: w.revision.trip.id, filename: "", sourceDigest: "", bundleDigest: "",
                                 annotation: annotation, createdAt: leg.start)
        #expect(leg.matchingEvidence(in: [doc], tripID: w.revision.trip.id).isEmpty)
    }

    @Test func impossibleAirportTransitionCollectsExactPhotosWithoutCreatingAFlight() throws {
        let c = try catalog([("AAA",0),("BBB",80)])
        let w = try workspace([(0,0),(200,0),(400,20),(600,80),(900,80)])
        let scan = try RecallAirLegCandidate.scan(workspace: w, catalog: c)
        #expect(scan.legs.isEmpty)
        let issue = try #require(scan.clockComparisons.first)
        #expect(issue.first.photos.map(\.id) == Array(w.revision.trip.photoIDs.prefix(2)))
        #expect(issue.second.photos.map(\.id) == Array(w.revision.trip.photoIDs.suffix(2)))
        #expect(issue.recordedSeconds == 400 && issue.separationMeters > 8_000_000)
        #expect(try RecallAirLegCandidate.scan(workspace: w, catalog: c,
            excludingChangedPhotos: [w.revision.trip.photoIDs[0]]).clockComparisons.isEmpty)
        let withTransfer = try catalog([("AAA",0),("MID",20),("BBB",80)])
        #expect(try RecallAirLegCandidate.scan(workspace: w, catalog: withTransfer).clockComparisons.isEmpty)
    }

    @Test func choosingEarlierAirportPhotoChangesOnlyTheComparison() throws {
        let c = try catalog([("AAA",0),("BBB",7)])
        let w = try workspace([(0,0),(6000,0),(6300,7),(6500,7)])
        let scan = try RecallAirLegCandidate.scan(workspace: w, catalog: c)
        let issue = try #require(scan.clockComparisons.first)
        let initial = try #require(issue.compare(firstPhotoID: nil, secondPhotoID: nil))
        #expect(initial.conflictsWithDistance && initial.seconds == 300)
        let earlier = try #require(issue.compare(firstPhotoID: issue.first.photos[0].id, secondPhotoID: nil))
        #expect(!earlier.conflictsWithDistance && earlier.seconds == 6300)
        #expect(issue.compare(firstPhotoID: issue.second.photos[0].id, secondPhotoID: nil) == nil)
        #expect(scan.legs.isEmpty && issue.recordedSeconds == 300)
    }

    @Test func manyPositionsLookedUpInRunsGiveTheOneLegInOrder() throws {
        let c = try catalog([("AAA", 0), ("BBB", 5)])
        let rows = (0..<600).map { ($0 * 5, 0.0) } + (0..<600).map { (4500 + $0 * 5, 5.0) }
        let w = try workspace(rows)
        let legs = try RecallAirLegCandidate.candidates(workspace: w, catalog: c)
        #expect(legs.map { $0.from.id + $0.to.id } == ["AAABBB"])
        #expect(legs.map(\.observationIDs) == [[w.observations[599].id, w.observations[600].id]])
        let changed = try #require(w.observations[599].recallPhotoID)
        #expect(try RecallAirLegCandidate.scan(workspace: w, catalog: c, excludingChangedPhotos: [changed]).legs.isEmpty)
    }

    @Test func independentCivilTimeRequiresUnambiguousTypedLocalDate() throws {
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        for invalid in ["", "2026-11-01 01:30", "2026-03-08 02:30", "2026/06/14 11:00", "2026-04-31 12:00"] {
            #expect(FlightTicketAirportComparison.resolveCivilTime(invalid, in: ny) == nil)
        }
        let local = try #require(FlightTicketAirportComparison.resolveCivilTime("2026-06-14 11:00", in: ny))
        #expect(ISO8601DateFormatter().string(from: local) == "2026-06-14T15:00:00Z")
    }

    private func catalog(_ rows: [(String, Double)]) throws -> AirportCatalog {
        let airports = try rows.map { name, lon in AirportPlace(id: name, iata: nil, name: name,
            coordinate: try GeoCoordinate(latitude: 0, longitude: lon), country: "", type: "large_airport", scheduledService: true) }
        return try AirportCatalog(data: JSONEncoder().encode(airports))
    }

    private func workspace(_ rows: [(Int, Double)]) throws -> TripWorkspace {
        let date = TripTests.start, source = UUID()
        let ids = rows.map { _ in UUID() }
        let points = try zip(rows, ids).map { row, id in
            let (sec, lon) = row
            return TrackObservation(sourceID: source, segmentID: "A",
            timestamp: date.addingTimeInterval(Double(sec)), coordinate: try GeoCoordinate(latitude: 0, longitude: lon),
            accuracyMeters: 10, origin: .photoGPS, sourcePath: "photos/\(id.uuidString)/embeddedGPS") }
        let trip = TravelTrip(id: UUID(), title: "Synthetic", start: date, end: date.addingTimeInterval(9000),
                              timeZoneID: "UTC", photoIDs: ids, evidenceSourceIDs: [])
        let rev = TripRevision(id: UUID(), trip: trip, createdAt: date, supersedesID: nil)
        let movement = MovementCandidate(id: UUID(), sourceID: source, start: points[0].timestamp, end: points[1].timestamp,
            pointIDs: [points[0].id, points[1].id], kind: .movement, minimumDistanceMeters: nil, modeAlternatives: [], method: "test")
        let analysis = TripAnalysis(id: UUID(), tripRevisionID: rev.id, inputSignature: "", generatedAt: date, algorithm: "test", visits: [],
            movements: [movement], photos: [], warnings: [], observationIDs: nil, providerIntervals: [])
        return TripWorkspace(revision: rev, analysis: analysis, isAnalysisStale: false, observations: points, photos: [],
                             photoNeighborIDs: [:], intervals: [], isHistorical: false)
    }
}
