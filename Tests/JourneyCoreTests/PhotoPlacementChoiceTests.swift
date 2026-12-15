import Foundation
import Testing
@testable import JourneyCore

struct PhotoPlacementChoiceTests {
  @Test func theLatestDecisionWinsAndOnlyTripPhotosCanBeDecided() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    _ = try f.photo("a.jpg", camera: "Phone", wallTime: "2026:06:14 10:00:00")
    _ = try f.photo("b.jpg", camera: "Phone", wallTime: "2026:06:14 11:00:00")
    let session = try LibrarySession.create(at: f.library, title: "Choices")
    _ = try await session.reference(folder: f.source, minimumAge: 0)
    let photos = try await session.snapshot().photos
    let trip = try await session.saveTrip(title: "T", start: Date(timeIntervalSince1970: 1781308800), end: Date(timeIntervalSince1970: 1781568000),
      timeZoneID: "UTC", photoIDs: [photos[0].id], evidenceSourceIDs: [])
    try await session.choosePhotoPlacement(tripID: trip.trip.id, photoID: photos[0].id, choice: .recorded)
    #expect(try await session.photoPlacementChoices(tripID: trip.trip.id) == [photos[0].id: .recorded])
    try await Task.sleep(for: .milliseconds(5))
    try await session.choosePhotoPlacement(tripID: trip.trip.id, photoID: photos[0].id, choice: nil)
    #expect(try await session.photoPlacementChoices(tripID: trip.trip.id) == [photos[0].id: .estimate])
    await #expect(throws: LibraryError.self) { try await session.choosePhotoPlacement(tripID: trip.trip.id, photoID: photos[1].id, choice: .recorded) }
  }

  @Test func aTrustedPhotoKeepsItsOwnPosition() throws {
    let base = Date(timeIntervalSince1970: 3_000_000)
    func moment(_ minutes: Double, _ lat: Double) throws -> TripPhotoMoment {
      .init(photoID: UUID(), time: base.addingTimeInterval(minutes * 60), coordinate: try GeoCoordinate(latitude: lat, longitude: 20.05),
        locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }
    let a = try moment(0, 10.0000), spike = try moment(1, 10.0270), c = try moment(2, 10.0002)
    #expect(PhotoFixFusion.placements([a, spike, c]) { _ in nil }[spike.id] != nil)
    #expect(PhotoFixFusion.placements([a, spike, c], trusted: [spike.id]) { _ in nil }[spike.id] == nil)
  }
}
