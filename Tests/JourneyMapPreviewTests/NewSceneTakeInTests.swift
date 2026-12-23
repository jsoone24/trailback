#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import Journey
@testable import JourneyCore

/// A photo scene the model reads while the app is idle reaches its hop at once, without 경로 다시 찾기:
/// the hop is looked at again for a train and the map is drawn again. Synthetic photos and a synthetic
/// railway only; nothing is sent to a model.
@Suite(.serialized) @MainActor struct NewSceneTakeInTests {
    private func photo(_ folder: URL, _ name: String, time: String, longitude: Double) throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: time, "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func aCarSeenInTheHopsPhotosTakesItsTrainAwayWithoutARecalculation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-new-scenes-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A 3.3 km hop in six minutes beside a railway: with no photo read, it is drawn as a train.
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:06:00", longitude: 0.03)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "읽은 사진")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.0005' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
        let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
        let osm = root.appendingPathComponent("rail.osm")
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
        _ = try await session.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let photos = try await session.snapshot().photos.map(\.id)
        let trip = try await session.saveTrip(title: "기차?", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: photos, evidenceSourceIDs: [])
        let tripID = trip.trip.id
        _ = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        #expect(try await session.inferRecallRailLines(tripID: tripID).count == 1)

        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        store.readPlaceStore = { .init(store: nil) }
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        store.recallMapState = try await session.recallPresentation(tripID: tripID).map
        store.loadRecallRailLines()
        for _ in 0..<200 where store.recallRailLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.recallRailLines.count == 1)

        // Nothing read since the analysis: nothing is worked out again and the map is not drawn again.
        let generation = store.recallMapGeneration
        await store.applyNewScenes(session, tripID: tripID, force: true)
        #expect(store.recallMapGeneration == generation && store.recallRailLines.count == 1)

        // The model reads both ends as inside a car: the hop loses its train once the scenes are taken in.
        for id in photos { try await session.recordPhotoScene(photoID: id, setting: "vehicle", model: "test") }
        // Not yet within the interval of the last look, unless the reading ended.
        await store.applyNewScenes(session, tripID: tripID, force: false)
        #expect(try await session.recallRailLines(tripID: tripID).count == 1)
        await store.applyNewScenes(session, tripID: tripID, force: true)
        #expect(try await session.recallRailLines(tripID: tripID).isEmpty)
        for _ in 0..<200 where !store.recallRailLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.recallRailLines.isEmpty && store.recallMapGeneration != generation)

        // Taken in once, and kept so across launches: the same scenes are not worked out again.
        #expect(ArchiveStore.scenesTakenIn(tripID: tripID) != nil)
        let after = store.recallMapGeneration
        await store.applyNewScenes(session, tripID: tripID, force: true)
        #expect(store.recallMapGeneration == after)

        // A mode being saved goes first: the next scenes wait for its save to end.
        for id in photos { try await session.recordPhotoScene(photoID: id, setting: "train_or_station", model: "test") }
        let saving = UUID()
        let token = store.hopModeSaves.begin(movementID: saving, mode: .walking)
        let waiting = Task { await store.applyNewScenes(session, tripID: tripID, force: true) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await session.recallRailLines(tripID: tripID).isEmpty)
        store.hopModeSaves.end(movementID: saving, token: token)
        await waiting.value
        #expect(try await session.recallRailLines(tripID: tripID).first?.basis == .photoScene)
    }

    /// A hop the owner saved as a walk keeps no train: a scene read on it afterwards takes away the ride
    /// it had, as a whole 경로 다시 찾기 would.
    @Test func aSceneOnASavedHopTakesAwayTheRideItHadBefore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-new-scenes-saved-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:06:00", longitude: 0.03)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "저장한 구간")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.0005' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
        let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
        let osm = root.appendingPathComponent("rail.osm")
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
        _ = try await session.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let photos = try await session.snapshot().photos.map(\.id)
        let trip = try await session.saveTrip(title: "걸어서", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: photos, evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let line = try #require(try await session.inferRecallRailLines(tripID: tripID).first)
        // Saved as a walk without the follow-up that would have looked at the hop again.
        _ = try await session.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: line.movementID,
            decision: .accepted, title: "도보", mode: .walking, reason: "test")
        #expect(try await session.recallRailLines(tripID: tripID).count == 1)

        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        store.readPlaceStore = { .init(store: nil) }
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        store.recallMapState = try await session.recallPresentation(tripID: tripID).map
        try await session.recordPhotoScene(photoID: photos[0], setting: "street", model: "test")
        await store.applyNewScenes(session, tripID: tripID, force: true)
        #expect(try await session.recallRailLines(tripID: tripID).isEmpty)
    }
}
