import Foundation
import Testing

@testable import JourneyCore

struct ImpossibleExcursionSuggestionTests {
  /// One camera records a place 2,000 km away between two photos an hour apart at the same spot.
  /// The far photo is offered the neighbours' place, and accepting it moves that photo only.
  @Test func sameCameraFarPhotoIsOfferedTheNeighboursPlaceAndCanBeApplied() async throws {
    let fixture = try ArchiveFixture()
    defer { fixture.clean() }
    let maker = PhotoGPSEvidenceTests()
    _ = try maker.photo(fixture, "Before.jpg", time: "2026:06:14 01:00:00", coordinate: (10, 10), camera: "Phone")
    _ = try maker.photo(fixture, "Far.jpg", time: "2026:06:14 02:00:00", coordinate: (10, 30), camera: "Phone")
    _ = try maker.photo(fixture, "After.jpg", time: "2026:06:14 03:00:00", coordinate: (10.001, 10), camera: "Phone")
    let (library, trip) = try await maker.trip(fixture)
    let records = try await library.snapshot().photos
    let far = try #require(records.first { $0.filename == "Far.jpg" })
    let neighbours = Set(records.filter { $0.filename != "Far.jpg" }.map(\.id))

    let suggestions = try await library.photoMetadataSuggestions(tripID: trip.trip.id)
    let item = try #require(suggestions.first { $0.target.photoID == far.id })
    #expect(item.issue == .suspectLocation && item.method == "impossible-excursion-v1")
    #expect(Set(item.references.map(\.photoID)) == neighbours)
    #expect(item.proposedCoordinate == (try GeoCoordinate(latitude: 10, longitude: 10)))
    #expect(!suggestions.contains { neighbours.contains($0.target.photoID) && $0.method == "impossible-excursion-v1" })
    #expect(try await library.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: far.id) == item)

    let review = try await library.reviewPhotoMetadataSuggestion(item, decision: .apply, placeName: "앞뒤 사진의 장소",
      applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "같은 폰의 앞뒤 사진과 맞춤")
    #expect(review.locationRevisionID != nil && review.clockRevisionID == nil)
    let moved = try await library.tripWorkspace(tripID: trip.trip.id).photos.first { $0.id == far.id }
    #expect(moved?.manualAnchor?.coordinate == item.proposedCoordinate)
    // With the photo moved, nothing is left to suggest for it.
    let after = try await library.photoMetadataSuggestions(tripID: trip.trip.id)
    #expect(!after.contains { $0.target.photoID == far.id && $0.method == "impossible-excursion-v1" })
  }

  /// Another camera far away is shown for the owner to decide, without a proposal to move it.
  @Test func otherCameraFarPhotoIsShownWithoutAMoveProposal() async throws {
    let fixture = try ArchiveFixture()
    defer { fixture.clean() }
    let maker = PhotoGPSEvidenceTests()
    _ = try maker.photo(fixture, "Before.jpg", time: "2026:06:14 01:00:00", coordinate: (10, 10), camera: "Phone")
    _ = try maker.photo(fixture, "Shared.jpg", time: "2026:06:14 02:00:00", coordinate: (10, 30), camera: "Someone else's phone")
    _ = try maker.photo(fixture, "After.jpg", time: "2026:06:14 03:00:00", coordinate: (10.001, 10), camera: "Phone")
    let (library, trip) = try await maker.trip(fixture)
    let shared = try #require(try await library.snapshot().photos.first { $0.filename == "Shared.jpg" })
    let item = try #require(try await library.photoMetadataSuggestions(tripID: trip.trip.id).first { $0.target.photoID == shared.id })
    #expect(item.method == "impossible-excursion-v1" && item.proposedCoordinate == nil && item.radiusMeters == nil)
    #expect(item.reasons.contains { $0.contains("Someone else's phone") })
  }
}
