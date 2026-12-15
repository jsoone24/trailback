import Foundation
import Testing
@testable import JourneyCore

struct PhotoSceneStoreTests {
  @Test func aSceneIsReadOncePerPhotoAndTheLatestReadingIsKept() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    _ = try f.photo("a.jpg", camera: "Phone", wallTime: "2026:06:14 10:00:00")
    _ = try f.photo("b.jpg", camera: "Phone", wallTime: "2026:06:14 10:30:00")
    let session = try LibrarySession.create(at: f.library, title: "Scenes")
    _ = try await session.reference(folder: f.source, minimumAge: 0)
    let ids = try await session.snapshot().photos.map(\.id)
    let read = try await session.readPhotoScenes(ids, model: "test") { _ in "train_or_station" }
    #expect(read == 2)
    #expect(try await session.photoScenes() == [ids[0]: "train_or_station", ids[1]: "train_or_station"])
    try await session.recordPhotoScene(photoID: ids[0], setting: "vehicle", model: "test")
    #expect(try await session.photoScenes(ids: [ids[0]]) == [ids[0]: "vehicle"])
  }
}
