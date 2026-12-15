import Foundation
import Testing
@testable import JourneyCore

struct TripTests {
    static let start = Date(timeIntervalSince1970: 1_781_395_200)

    static func points(source: UUID) throws -> [TrackObservation] {
        let samples: [(Double, Double)] = [(0, 0), (300, 0.0001), (600, 0), (660, 0.001), (720, 0.002), (780, 0.012), (840, 0.022), (1140, 0.0221), (1200, 0.022), (3600, 0.04)]
        return try samples.enumerated().map { index, sample in
            TrackObservation(sourceID: source, segmentID: "one", timestamp: start.addingTimeInterval(sample.0), coordinate: try GeoCoordinate(latitude: 0, longitude: sample.1), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "fixture/\(index)")
        }
    }

    @Test func stayMovementAndUnknownIntervalsPreserveEvidenceAndAlternatives() throws {
        let source = UUID()
        let points = try Self.points(source: source)
        let trip = TravelTrip(id: UUID(), title: "Fixture", start: Self.start, end: Self.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: Self.start, supersedesID: nil)
        let analysis = try TripAnalyzer.analyze(revision: revision, points: points.reversed(), photos: [])
        #expect(analysis.visits.count == 2)
        #expect(analysis.visits.first?.pointIDs.count == 3)
        #expect(analysis.visits.first?.start == Self.start)
        #expect(analysis.movements.contains { $0.kind == .gap && $0.minimumDistanceMeters == nil && $0.modeAlternatives == [.unknown] })
        #expect(analysis.movements.contains { $0.modeAlternatives.contains(.walking) })
        #expect(analysis.movements.contains { $0.modeAlternatives.contains(.rail) && !$0.modeAlternatives.contains(.walking) })
        #expect(analysis.movements.allSatisfy { $0.modeAlternatives.first == .unknown })
        #expect(Set(analysis.visits.flatMap(\.pointIDs)).isSubset(of: Set(points.map(\.id))))
        #expect(try TripAnalyzer.signature(revision: revision, points: points, photos: []) == analysis.inputSignature)
    }

    @Test func inferredPathsCannotBecomeObservedVisitsAndIndexHandlesDateline() throws {
        let source = UUID()
        let coordinate = try GeoCoordinate(latitude: 0, longitude: 179.999)
        let other = try GeoCoordinate(latitude: 0, longitude: -179.999)
        let points = [TrackObservation(sourceID: source, segmentID: "one", timestamp: Self.start, coordinate: coordinate, accuracyMeters: nil, origin: .timelineDerived, sourcePath: "derived"),
            TrackObservation(sourceID: source, segmentID: "one", timestamp: Self.start.addingTimeInterval(600), coordinate: other, accuracyMeters: nil, origin: .timelineDerived, sourcePath: "derived2")]
        let trip = TravelTrip(id: UUID(), title: "Derived", start: Self.start, end: Self.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        let analysis = try TripAnalyzer.analyze(revision: TripRevision(id: UUID(), trip: trip, createdAt: Self.start, supersedesID: nil), points: points, photos: [])
        #expect(analysis.visits.isEmpty && analysis.movements.isEmpty)
        #expect(!analysis.warnings.isEmpty)
        let index = ObservationIndex(points: points)
        #expect(index.near(coordinate, radiusMeters: 300).count == 2)
        #expect(index.near(coordinate, radiusMeters: 50).count == 1)
        #expect(index.near(coordinate, radiusMeters: 300, during: DateInterval(start: Self.start, duration: 60)).count == 1)
    }

    @Test func largeIndexMatchesBruteForceAndSourcesNeverJoinIntoVisits() throws {
        let source = UUID(), otherSource = UUID()
        let points = try (0..<20_000).map { index in
            TrackObservation(sourceID: source, segmentID: "fixture", timestamp: Self.start.addingTimeInterval(Double(index)),
                coordinate: try GeoCoordinate(latitude: 35 + Double(index % 100) / 1000, longitude: 130 + Double(index / 100) / 1000), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "large/\(index)")
        }
        let center = try GeoCoordinate(latitude: 35.05, longitude: 130.1)
        let index = ObservationIndex(points: points)
        #expect(Set(index.near(center, radiusMeters: 500).map(\.id)) == Set(points.filter { GeoMath.distance(center, $0.coordinate) <= 500 }.map(\.id)))
        let first = TrackObservation(sourceID: source, segmentID: "a", timestamp: Self.start, coordinate: center, accuracyMeters: 5, origin: .recordedTrack, sourcePath: "a")
        let last = TrackObservation(sourceID: otherSource, segmentID: "a", timestamp: Self.start.addingTimeInterval(600), coordinate: center, accuracyMeters: 5, origin: .recordedTrack, sourcePath: "b")
        let trip = TravelTrip(id: UUID(), title: "Separate sources", start: Self.start, end: last.timestamp, timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source, otherSource])
        let analysis = try TripAnalyzer.analyze(revision: TripRevision(id: UUID(), trip: trip, createdAt: Self.start, supersedesID: nil), points: [first, last], photos: [])
        #expect(analysis.visits.isEmpty && analysis.movements.isEmpty)
    }

    @Test func analysisReviewAndStalenessRemainReversible() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try fixture.photo("Trip.jpg")
        let session = try LibrarySession.create(at: fixture.library, title: "Review")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await session.snapshot().photos.first)
        let track = fixture.root.appendingPathComponent("Stays.gpx")
        let formatter = ISO8601DateFormatter()
        let samples = try Self.points(source: UUID()).map { "<trkpt lat='\($0.coordinate.latitude)' lon='\($0.coordinate.longitude)'><time>\(formatter.string(from: $0.timestamp))</time></trkpt>" }.joined()
        try Data("<gpx><trk><trkseg>\(samples)</trkseg></trk></gpx>".utf8).write(to: track)
        let evidence = try await session.importEvidence(at: track)
        let revision = try await session.saveTrip(title: "Review", start: Self.start, end: Self.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [evidence.id])
        let analysis = try await session.analyzeTrip(tripID: revision.trip.id)
        #expect(analysis.photos.count == 1)
        #expect(try await session.analyzeTrip(tripID: revision.trip.id).id == analysis.id)
        let visit = try #require(analysis.visits.first)
        let accepted = try await session.reviewTripCandidate(tripID: revision.trip.id, analysisID: analysis.id, candidateID: visit.id, decision: .accepted, title: "Fixture stop", reason: "Synthetic ground truth")
        let dismissed = try await session.reviewTripCandidate(tripID: revision.trip.id, analysisID: analysis.id, candidateID: visit.id, decision: .dismissed, title: "Revised", reason: "Changed interpretation")
        #expect(dismissed.supersedesID == accepted.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.snapshot().trips.review(for: visit.id, analysisID: analysis.id) == dismissed)
        _ = try await session.correctClock(photoIDs: [photo.id], parameters: ClockParameters(offsetSeconds: 120), reason: "New paired reference")
        #expect(try await session.tripWorkspace(tripID: revision.trip.id).isAnalysisStale)
        await #expect(throws: (any Error).self) { try await session.reviewTripCandidate(tripID: revision.trip.id, analysisID: analysis.id, candidateID: visit.id, decision: .accepted, title: "Stale", reason: "Should reject") }
        let revised = try await session.analyzeTrip(tripID: revision.trip.id)
        #expect(revised.id != analysis.id)
        #expect(try await session.snapshot().trips.reviews.count == 2)
        #expect(try await session.snapshot().trips.analyses.count == 2)
        #expect(try await session.tripWorkspace(tripID: revision.trip.id).isAnalysisStale == false)
        let historical = try await session.tripWorkspace(tripID: revision.trip.id, analysisID: analysis.id)
        #expect(historical.isHistorical)
        #expect(historical.analysis?.id == analysis.id)
        #expect(historical.photos == analysis.photos)
        #expect(Set(historical.observations.map(\.id)) == Set(try #require(analysis.observationIDs)))
        #expect(historical.photos != revised.photos)
        await #expect(throws: (any Error).self) { try await session.tripWorkspace(tripID: revision.trip.id, analysisID: UUID()) }
    }

    @Test func tripMembershipAndRevisionsSurviveReopen() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try fixture.photo("Trip.jpg")
        let session = try LibrarySession.create(at: fixture.library, title: "Trips")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await session.snapshot().photos.first)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let first = try await session.saveTrip(title: "Synthetic trip", start: start, end: start.addingTimeInterval(86400), timeZoneID: "Asia/Seoul", photoIDs: [photo.id], evidenceSourceIDs: [])
        let second = try await session.saveTrip(id: first.trip.id, title: "Renamed trip", start: start, end: first.trip.end, timeZoneID: "Asia/Seoul", photoIDs: [photo.id], evidenceSourceIDs: [])
        let reopened = try LibrarySession.open(at: fixture.library)
        let snapshot = try await reopened.snapshot()
        #expect(snapshot.trips.revisions.count == 2)
        #expect(snapshot.trips.trips == [second])
        #expect(second.supersedesID == first.id)
        #expect(snapshot.trips.trips[0].trip.photoIDs == [photo.id])
        await #expect(throws: (any Error).self) { try await session.saveTrip(title: "Bad membership", start: start, end: start, timeZoneID: "Asia/Seoul", photoIDs: [UUID()], evidenceSourceIDs: []) }
        await #expect(throws: (any Error).self) { try await session.saveTrip(title: "Backwards", start: start, end: start.addingTimeInterval(-1), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: []) }
    }
}
