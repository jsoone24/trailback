import Foundation
import Testing
@testable import JourneyCore

struct MovingPhotoGPSConflictTests {
    @Test func movingReferencesOfferComparisonOnlyAndInterveningPhotoInvalidatesReview() async throws {
        let fix = try ArchiveFixture(); defer { fix.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (name, sec, lon, model) in [("before", "01", 0.0, "Model A"), ("outside", "12", 0.03, "Model B"),
            ("after", "39", 0.002, "Model A"), ("later", "55", 0.0021, "Model C")] {
            _ = try helper.photo(fix, name + ".jpg", time: "2026:06:14 00:00:" + sec, coordinate: (0.5, lon), camera: model)
        }
        let (library, trip) = try await helper.trip(fix)
        let photos = try await library.snapshot().photos
        func id(_ name: String) throws -> UUID { try #require(photos.first { $0.filename == name + ".jpg" }).id }
        let all = try await library.photoMetadataSuggestions(tripID: trip.trip.id)
        let candidate = try #require(all.first(where: { $0.isMovingGPSConflict }))
        #expect(candidate.target.photoID == (try id("outside")))
        #expect(Set(candidate.references.map(\.photoID)) == (try Set([id("before"), id("after")])))
        #expect(candidate.proposedCoordinate == nil && candidate.radiusMeters == nil)
        #expect(try await library.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: candidate.target.photoID) == candidate)
        let review = try await library.reviewPhotoMetadataSuggestion(candidate, decision: .deferReview, placeName: "",
            applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Compare clocks first")
        #expect(review.locationRevisionID == nil && review.clockRevisionID == nil)
        _ = try await library.correctClock(photoIDs: [id("later")], parameters: .init(timeZoneID: "UTC",
            reportedCaptureTime: try #require(candidate.target.time).addingTimeInterval(3)), reason: "Synthetic clock")
        await #expect(throws: AIPhotoError.staleInput) {
            try await library.reviewPhotoMetadataSuggestion(candidate, decision: .dismiss, placeName: "",
                applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Outdated")
        }
        #expect(try await library.photoMetadataReviewHistory(tripID: trip.trip.id) == [review])
        #expect(try await library.snapshot().photos == photos)
    }
}
