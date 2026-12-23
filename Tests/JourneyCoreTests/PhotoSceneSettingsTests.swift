import Foundation
import Testing
@testable import JourneyCore

struct PhotoSceneSettingsTests {
    /// SQLite's reading of each scene record's photo and setting is what decoding the records gives.
    @Test func sceneSettingsReadBySQLiteEqualDecodedRecords() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("a.jpg", camera: "Phone", wallTime: "2026:06:14 10:00:00")
        _ = try f.photo("b.jpg", camera: "Phone", wallTime: "2026:06:14 10:30:00")
        _ = try f.photo("c.jpg", camera: "Phone", wallTime: "2026:06:14 11:00:00")
        let session = try LibrarySession.create(at: f.library, title: "Scenes")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let ids = try await session.snapshot().photos.map(\.id)
        try await session.recordPhotoScene(photoID: ids[0], reading: .init(setting: "train_or_station", model: "m", answer: "기차 \"안\" ünï", confidence: 0.8))
        try await session.recordPhotoScene(photoID: ids[1], setting: "vehicle", model: "m")
        try await session.recordPhotoScene(photoID: ids[1], setting: "street", model: "m")
        try await session.recordPhotoScene(photoID: ids[2], setting: "airport", model: "m")
        let database = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let fast = try database.photoSceneSettings()
        let decoded = try database.entities("photoScene", as: PhotoScene.self)
        #expect(fast.count == decoded.count)
        #expect(fast.map(\.photoID) == decoded.map(\.photoID))
        #expect(fast.map(\.setting) == decoded.map(\.setting))
        #expect(try await session.photoScenes() == [ids[0]: "train_or_station", ids[1]: "street", ids[2]: "airport"])
    }

    /// A newly saved analysis takes the remembered one's place.
    @Test func aNewlySavedAnalysisReplacesTheRememberedOne() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (i, time) in ["10:00:00", "10:20:00", "10:40:00"].enumerated() {
            _ = try helper.photo(f, "P-\(i).jpg", time: "2026:06:14 " + time, coordinate: (1, 1 + Double(i) * 0.01))
        }
        let (s, rev) = try await helper.trip(f), id = rev.trip.id
        let first = try await s.analyzeTrip(tripID: id, includePhotoGPS: true)
        let file = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let revisions = try file.tripRevisionIDs(tripID: id)
        #expect(try await s.keptLatestTripAnalysis(revisionIDs: revisions)?.id == first.id)
        #expect(try await s.keptLatestTripAnalysis(revisionIDs: revisions)?.id == first.id)
        // A pin the owner puts on a photo changes what the trip is worked out from: the next analysis is a new one.
        let photo = try #require(try await s.snapshot().photos.first)
        _ = try await s.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil, placeName: "Generated pin",
            coordinate: try GeoCoordinate(latitude: 1.002, longitude: 1.003), radiusMeters: 50, reason: "Generated human record")
        #expect(try await s.tripWorkspace(tripID: id).isAnalysisStale)
        let second = try await s.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndHumanPlaces)
        #expect(second.id != first.id)
        let revisionsAfter = try file.tripRevisionIDs(tripID: id)
        #expect(try await s.keptLatestTripAnalysis(revisionIDs: revisionsAfter)?.id == second.id)
        #expect(try file.latestTripAnalysis(revisionIDs: revisionsAfter)?.id == second.id)
    }
}
