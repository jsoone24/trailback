import Foundation
import Testing
@testable import JourneyCore

struct PhotoSubjectTests {
    @Test func depictedLandmarkSurvivesReopenWithoutChangingCameraOrRoute() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let urls = try [helper.photo(fixture, "Riverbank.jpg", coordinate: (2, 3)),
                        helper.photo(fixture, "View.jpg", coordinate: nil)]
        let originals = try urls.map { try FileDigest.sha256(of: $0) }
        let (session, trip) = try await helper.trip(fixture)
        let route = try await session.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let observations = try await session.tripWorkspace(tripID: trip.trip.id).observations
        let before = try await session.snapshot()
        let photo = try #require(before.photos.first { $0.filename == "View.jpg" })
        let other = try #require(before.photos.first { $0.filename == "Riverbank.jpg" })
        let first = try await session.recordPhotoSubject(photo: photo, name: "맞은편 전망대")
        let second = try await session.recordPhotoSubject(photo: other, name: "맞은편 전망대")
        await #expect(throws: (any Error).self) { try await session.recordPhotoSubject(photo: photo, name: first.name) }
        await #expect(throws: (any Error).self) { try await session.recordPhotoSubject(photo: photo, name: "Invalid", aiReviewID: UUID()) }
        let reopened = try LibrarySession.open(at: fixture.library)
        let after = try await reopened.snapshot()
        #expect(after.subjectsByPhoto == [photo.id:[first], other.id:[second]])
        #expect(after.photos == before.photos && after.temporal.locationRevisions.isEmpty)
        #expect(try await reopened.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true).id == route.id)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).observations == observations)
        try await reopened.removePhotoSubject(first)
        #expect(try await LibrarySession.open(at: fixture.library).snapshot().subjectsByPhoto == [other.id:[second]])
        #expect(try urls.map { try FileDigest.sha256(of: $0) } == originals)
    }
}
