import Foundation
import Testing
@testable import JourneyCore

struct SemanticIntervalTests {
    static let modern = #"{"semanticSegments":[{"startTime":"2026-06-14T09:00:00+09:00","endTime":"2026-06-14T09:15:00+09:00","visit":{"topCandidate":{"semanticType":"SYNTHETIC_PLACE","probability":"0.83","placeLocation":{"latLng":"geo:10,20"}}}},{"startTime":"2026-06-14T09:15:00+09:00","endTime":"2026-06-14T09:30:00+09:00","activity":{"start":{"latLng":"geo:10,20"},"end":{"latLng":"geo:10.01,20.01"},"topCandidate":{"type":"IN_PASSENGER_VEHICLE","probability":0.7}}}]}"#

    @Test func modernProviderIntervalsAreSeparateFromRawGPS() throws {
        let parsed = try EvidenceImporter.parse(Data(Self.modern.utf8), kind: .googleTimeline, title: "Synthetic semantic export")
        #expect(parsed.points.isEmpty)
        #expect(parsed.intervals.count == 2)
        #expect(parsed.intervals[0].kind == .visit)
        #expect(parsed.intervals[0].providerProbabilityRaw == "0.83")
        #expect(parsed.intervals[0].start == TripTests.start)
        #expect(parsed.intervals[0].startCoordinate?.latitude == 10)
        #expect(parsed.intervals[1].kind == .activity)
        #expect(parsed.intervals[1].endCoordinate?.longitude == 20.01)
        #expect(parsed.intervals.allSatisfy { $0.provenance.contains("not raw GPS") })
        #expect(parsed.rawData == Data(Self.modern.utf8))
    }

    @Test func legacyIntervalsRetainProviderUncertaintyAndRejectInvalidTimes() throws {
        let json = #"{"timelineObjects":[{"placeVisit":{"location":{"latitudeE7":100000000,"longitudeE7":200000000,"name":"Synthetic stop"},"duration":{"startTimestampMs":"1781395200000","endTimestampMs":"1781395500000"},"confidence":"LOW"}},{"activitySegment":{"startLocation":{"latitudeE7":100000000,"longitudeE7":200000000},"endLocation":{"latitudeE7":100100000,"longitudeE7":200100000},"activityType":"IN_BUS","duration":{"startTimestamp":"2026-06-14T00:05:00Z","endTimestamp":"2026-06-14T00:20:00Z"}}},{"placeVisit":{"duration":{"startTimestamp":"2026-06-15T00:00:00Z","endTimestamp":"2026-06-14T00:00:00Z"}}}]}"#
        let parsed = try EvidenceImporter.parse(Data(json.utf8), kind: .googleTimeline, title: "Legacy fixture")
        #expect(parsed.intervals.count == 2)
        #expect(parsed.points.isEmpty)
        #expect(parsed.intervals.first?.label == "Synthetic stop")
        #expect(parsed.intervals.first?.providerProbabilityRaw == "LOW")
        #expect(parsed.intervals.last?.providerType == "IN_BUS")
        #expect(parsed.source.warnings.contains { $0.contains("reversed") })
    }

    @Test func semanticPersistenceAndExplicitRawReprocessingPreservePointIdentity() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Semantic")
        let file = fixture.root.appendingPathComponent("Semantic.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(Self.modern.utf8)) as? [String: Any])
        object["locations"] = [["timestampMs": "1781395200000", "latitudeE7": 100000000, "longitudeE7": 200000000, "accuracy": 5]]
        let original = try JSONSerialization.data(withJSONObject: object)
        try original.write(to: file)
        let source = try await session.importEvidence(at: file)
        let pointIDs = try await session.snapshot().temporal.points.map(\.id)
        #expect(pointIDs.count == 1)
        #expect(try await session.snapshot().temporal.intervals.count == 2)
        #expect(try await session.readSemanticIntervals(sourceID: source.id) == 0)
        let reopened = try LibrarySession.open(at: fixture.library)
        let snapshot = try await reopened.snapshot()
        #expect(snapshot.temporal.intervals.count == 2)
        #expect(snapshot.temporal.points.map(\.id) == pointIDs)
        #expect(try await reopened.rawEvidence(sourceID: source.id) == original)
        // Simulate an older parser's raw-only catalog; no point/source replacement is needed.
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("DELETE FROM entities WHERE kind='semanticInterval'")
        #expect(try await session.readSemanticIntervals(sourceID: source.id) == 2)
        #expect(try await session.snapshot().temporal.sources.first?.id == source.id)
        #expect(try await session.snapshot().temporal.points.map(\.id) == pointIDs)
        let trip = try await session.saveTrip(title: "Provider interpretations", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [source.id])
        let analysis = try await session.analyzeTrip(tripID: trip.trip.id)
        #expect(analysis.visits.isEmpty && analysis.movements.isEmpty)
        #expect(analysis.providerIntervals?.count == 2)
        let interval = try #require(analysis.providerIntervals?.first)
        _ = try await session.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: interval.id, decision: .dismissed, title: "Unproven provider claim", reason: "No independent evidence")
        #expect(try await session.snapshot().trips.review(for: interval.id, analysisID: analysis.id)?.decision == .dismissed)
        let preservedIntervals = try await session.snapshot().temporal.intervals.map(\.id)
        let changed = Data(Self.modern.replacingOccurrences(of: "SYNTHETIC_PLACE", with: "ALTERED_PLACE").utf8)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(changed), .text(source.id.uuidString)])
        await #expect(throws: (any Error).self) { try await session.readSemanticIntervals(sourceID: source.id) }
        await #expect(throws: (any Error).self) { try await session.rawEvidence(sourceID: source.id) }
        #expect(try await session.snapshot().temporal.intervals.map(\.id) == preservedIntervals)
    }
}
