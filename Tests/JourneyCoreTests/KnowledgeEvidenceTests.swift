import Foundation
import Testing
@testable import JourneyCore

/// A synthetic trip with one researched knowledge item, shared by the journal tests.
struct KnowledgeEvidenceTests {
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID, UUID, UUID, TripAnalysis) {
        _ = try fixture.photo("Related.jpg")
        let session = try LibrarySession.create(at: fixture.library, title: "Knowledge evidence")
        _ = try await session.reference(folder: fixture.source)
        let photo = try #require(try await session.snapshot().photos.first)
        let formatter = ISO8601DateFormatter()
        let samples = try TripTests.points(source: UUID()).map { "<trkpt lat='\($0.coordinate.latitude)' lon='\($0.coordinate.longitude)'><time>\(formatter.string(from: $0.timestamp))</time></trkpt>" }.joined()
        let path = fixture.root.appendingPathComponent("Authored-stays.gpx")
        try Data("<gpx><trk><trkseg>\(samples)</trkseg></trk></gpx>".utf8).write(to: path)
        let source = try await session.importEvidence(at: path)
        let trip = try await session.saveTrip(title: "Synthetic associated trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [source.id])
        let analysis = try await session.analyzeTrip(tripID: trip.trip.id)
        let item = try await session.captureKnowledge(title: "찾아둔 전시", text: "관련될 수도 있는 조사 자료", sourceURL: "https://example.org/exhibition")
        let revision = try #require(try await session.knowledgeSnapshot().items().first?.revision)
        _ = try await session.reviseKnowledge(itemID: item.id, expectedRevisionID: revision.id, title: revision.title, notes: "", classification: .researched, tripID: trip.trip.id, reason: "Manual trip association")
        return (session, item.id, trip.trip.id, photo.id, analysis)
    }
}
