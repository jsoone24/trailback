import Foundation
import Testing
@testable import JourneyCore

struct PhotoRouteUsageTests {
    @Test(arguments: [25.0, 250.0]) func reviewedLocationChangesOnlyCurrentMembership(radius: Double) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (i, x) in [1.0, 1.001, 1.002].enumerated() {
            _ = try helper.photo(f, "Frame\(i).jpg", time: "2026:06:14 00:0\(i):00", coordinate: (0, x))
        }
        _ = try helper.photo(f, "Unlocated.jpg", time: "2026:06:14 00:01:00", coordinate: nil)
        let (session, rev) = try await helper.trip(f), trip = rev.trip.id
        let all = try await session.snapshot().photos
        let target = try #require(all.first { $0.filename == "Frame1.jpg" })
        let nearby = try #require(all.first { $0.filename == "Unlocated.jpg" })
        let original = try FileDigest.sha256(of: f.source.appendingPathComponent(target.filename))
        #expect(PhotoRouteUsage(photoID: target.id, in: try await session.tripWorkspace(tripID: trip)).state == .missingAnalysis)
        let old = try await session.analyzeTrip(tripID: trip, photoEvidence: .exifGPSAndCorrections)
        let before = try await session.tripWorkspace(tripID: trip)
        let connected = PhotoRouteUsage(photoID: target.id, in: before)
        #expect(connected.intervals.count == 1 && connected.intervals.first?.position == .middle)
        #expect(PhotoRouteUsage(photoID: nearby.id, in: before).intervals.isEmpty)
        _ = try await session.setPhotoPlaceAnchor(photoID: target.id, expectedRevisionID: nil, placeName: "비교용 장소",
            coordinate: GeoCoordinate(latitude: 0, longitude: 1.00105), radiusMeters: radius, reason: "합성 입력")
        #expect(PhotoRouteUsage(photoID: target.id, in: try await session.tripWorkspace(tripID: trip)).state == .outdated)
        _ = try await session.analyzeTrip(tripID: trip, photoEvidence: .exifGPSAndCorrections)
        let reopened = try LibrarySession.open(at: f.library)
        let usage = PhotoRouteUsage(photoID: target.id, in: try await reopened.tripWorkspace(tripID: trip))
        #expect(usage.state == .current)
        if radius == 250 {
            #expect(usage.intervals.map(\.kind) == [.gap, .gap])
            #expect(usage.intervals.map(\.position) == [.last, .first])
        } else { #expect(usage.intervals.map(\.kind) == [.movement] && usage.intervals.first?.position == .middle) }
        let historical = try await reopened.tripWorkspace(tripID: trip, analysisID: old.id)
        #expect(historical.analysis == old && PhotoRouteUsage(photoID: target.id, in: historical).state == .outdated)
        #expect(try FileDigest.sha256(of: f.source.appendingPathComponent(target.filename)) == original)
    }
}
