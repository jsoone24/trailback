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

/// The gap's 사진: the strip offers a photo taken out of the trip near the gap and a library photo taken
/// in it; one click puts a photo in, with the gap's time as an estimate when its own lies outside, as
/// one undo step. Synthetic photos only.
@Suite(.serialized) @MainActor struct GapPhotoInsertTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private struct Fixture { let store: ArchiveStore; let ids: [String: UUID]; let root: URL; let tripID: UUID }

    private func photo(_ folder: URL, _ name: String, minute: Int) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: String(format: "2026:06:14 10:%02d:00", minute),
                                             "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 20 + Double(minute) / 10_000, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A (10:00), B (10:10) and C (10:20) are the trip's; X (10:05) is only in the library; Y (10:40) was
    /// the trip's and the owner took it out.
    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-gap-photos-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos"), library = root.appendingPathComponent("Test.journeylibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, minute) in [("A", 0), ("B", 10), ("C", 20), ("X", 5), ("Y", 40)] { try photo(folder, name + ".jpg", minute: minute) }
        let session = try LibrarySession.create(at: library, title: "기록")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let ids = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename.replacingOccurrences(of: ".jpg", with: ""), $0.id) })
        let members = try ["A", "B", "C"].map { try #require(ids[$0]) }
        let first = try await session.saveTrip(title: "여행", start: Self.start, end: Self.start.addingTimeInterval(86400 - 1), timeZoneID: "UTC",
            photoIDs: members + [try #require(ids["Y"])], evidenceSourceIDs: [])
        let trip = try await session.saveTrip(id: first.trip.id, title: "여행", start: Self.start, end: Self.start.addingTimeInterval(86400 - 1),
            timeZoneID: "UTC", photoIDs: members, evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        return Fixture(store: store, ids: ids, root: root, tripID: trip.trip.id)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The condition did not come true in time", sourceLocation: sourceLocation)
    }
    private func minute(_ value: Double) -> Date { Self.start.addingTimeInterval(10 * 3600 + value * 60) }
    private func inTrip(_ store: ArchiveStore, _ id: UUID) -> Bool { store.tripWorkspace?.revision.trip.photoIDs.contains(id) == true }
    private func time(_ store: ArchiveStore, _ id: UUID) -> Date? { store.tripWorkspace?.photos.first { $0.id == id }?.time }
    private func day(_ store: ArchiveStore) throws -> TripRecallDay {
        let workspace = try #require(store.tripWorkspace)
        return try #require(try store.recallDays(for: workspace).first)
    }
    private func gapAB(_ store: ArchiveStore, _ f: Fixture) throws -> (gap: ItineraryGap, window: DateInterval) {
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"])
        return (ItineraryGap(dayID: try day(store).id, before: a, beforeTime: minute(0), after: b, afterTime: minute(10), landing: .between),
                DateInterval(start: minute(0), end: minute(10)))
    }

    @Test func theStripOffersTheTakenOutPhotoFirstThenTheLibraryPhotoTakenInTheGap() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let found = await f.store.gapPhotoCandidates(window: try gapAB(f.store, f).window)
        #expect(found.map(\.id) == [try #require(f.ids["Y"]), try #require(f.ids["X"])])
        #expect(found.map(\.origin) == [.takenOut, .library])
    }

    @Test func aPhotoTakenInTheGapJoinsTheTripByItsOwnTimeAsOneUndoStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager(), x = try #require(f.ids["X"])
        undo.groupsByEvent = false
        let (gap, window) = try gapAB(store, f)
        undo.beginUndoGrouping()
        #expect(store.insertGapPhoto(.init(id: x, time: minute(5), origin: .library), at: gap, window: window, in: try day(store), undoManager: undo))
        undo.endUndoGrouping()
        #expect(undo.undoActionName == "사진 넣기")
        try await waitUntil { inTrip(store, x) && time(store, x) == minute(5) }
        #expect(store.snapshot?.temporal.clockParameters(for: x) == nil)
        try await waitUntil { !store.isBusy }
        undo.undo()
        try await waitUntil { !inTrip(store, x) }
        try await waitUntil { !store.isBusy }
        undo.redo()
        try await waitUntil { inTrip(store, x) }
    }

    @Test func aTakenOutPhotoFromOutsideTheGapTakesItsTimeAsAnEstimateAndOneUndoTakesBothBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager(), y = try #require(f.ids["Y"])
        undo.groupsByEvent = false
        let (gap, window) = try gapAB(store, f)
        undo.beginUndoGrouping()
        #expect(store.insertGapPhoto(.init(id: y, time: minute(40), origin: .takenOut), at: gap, window: window, in: try day(store), undoManager: undo))
        undo.endUndoGrouping()
        try await waitUntil { inTrip(store, y) && time(store, y) == minute(5) }
        let clock = store.snapshot?.temporal.clockParameters(for: y)
        #expect(clock?.estimatedCaptureTime == minute(5) && clock?.reportedCaptureTime == nil)
        try await waitUntil { !store.isBusy }
        undo.undo()
        try await waitUntil { !inTrip(store, y) && store.snapshot?.temporal.clockParameters(for: y) == nil }
    }

    @Test func undoPressedWhileThePhotoIsStillBeingSavedTakesItOutAndItsTimeBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager(), x = try #require(f.ids["X"]), y = try #require(f.ids["Y"])
        undo.groupsByEvent = false
        let (gap, window) = try gapAB(store, f)
        undo.beginUndoGrouping()
        #expect(store.insertGapPhoto(.init(id: x, time: minute(5), origin: .library), at: gap, window: window, in: try day(store), undoManager: undo))
        undo.endUndoGrouping()
        // ⌘Z at once, before the save has landed.
        undo.undo()
        #expect(undo.canRedo)
        try await Task.sleep(for: .milliseconds(300))
        try await waitUntil { !store.isBusy && !inTrip(store, x) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!inTrip(store, x))
        // The same for a photo that takes the gap's time as an estimate: out, and its camera's time back.
        undo.beginUndoGrouping()
        #expect(store.insertGapPhoto(.init(id: y, time: minute(40), origin: .takenOut), at: gap, window: window, in: try day(store), undoManager: undo))
        undo.endUndoGrouping()
        undo.undo()
        try await Task.sleep(for: .milliseconds(300))
        try await waitUntil { !store.isBusy && !inTrip(store, y) }
        try await waitUntil { store.snapshot?.temporal.clockParameters(for: y) == nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!inTrip(store, y) && store.snapshot?.temporal.clockParameters(for: y) == nil)
        // Redo puts it in again at the estimate.
        undo.redo()
        try await waitUntil { inTrip(store, y) && time(store, y) == minute(5) }
    }

    @Test func aLibraryPhotoPutInAndTakenBackIsALibraryPhotoAgain() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager(), x = try #require(f.ids["X"]), y = try #require(f.ids["Y"])
        undo.groupsByEvent = false
        let (gap, window) = try gapAB(store, f)
        for (id, time, origin) in [(x, minute(5), TripGapPhotos.Origin.library), (y, minute(40), .takenOut)] {
            undo.beginUndoGrouping()
            #expect(store.insertGapPhoto(.init(id: id, time: time, origin: origin), at: gap, window: window, in: try day(store), undoManager: undo))
            undo.endUndoGrouping()
            try await waitUntil { inTrip(store, id) }
            try await waitUntil { !store.isBusy }
            undo.undo()
            try await waitUntil { !inTrip(store, id) && !store.isBusy }
        }
        try await waitUntil { store.snapshot?.temporal.clockParameters(for: y) == nil }
        let found = await store.gapPhotoCandidates(window: window)
        #expect(found.first { $0.id == x }?.origin == .library)
        #expect(found.first { $0.id == y }?.origin == .takenOut)
    }

    @Test func aPhotoWhosePlaceIsAnAcceptedEstimateIsAskedAboutItsPlace() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager(), y = try #require(f.ids["Y"])
        undo.groupsByEvent = false
        // Y's place is an estimate the owner accepted, a few hundred metres from the gap's place: as raw
        // GPS it would be evidence close enough to keep, and nothing would be asked.
        let anchor = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10, longitude: 20.002), radiusMeters: nil,
            reason: "합성 짐작", originalSHA256: nil, estimated: true)
        _ = try await f.store.session!.setPhotoPlaces([y: PhotoPlaceSetting(anchor: anchor)], reason: "합성")
        store.snapshot = try await f.store.session!.snapshot()
        let (gap, window) = try gapAB(store, f)
        undo.beginUndoGrouping()
        #expect(store.insertGapPhoto(.init(id: y, time: minute(40), origin: .takenOut), at: gap, window: window, in: try day(store), undoManager: undo))
        undo.endUndoGrouping()
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        #expect(store.inPlaceEdits.followUp?.question.contains("위치도 인접 사진과 맞게 수정할까요?") == true)
        #expect(store.inPlaceEdits.followUp?.recommendsAccept == true)
    }

    @Test func aPhotoAlreadyInTheTripIsNotPutInAgain() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (gap, window) = try gapAB(f.store, f)
        let c = try #require(f.ids["C"])
        #expect(!f.store.insertGapPhoto(.init(id: c, time: minute(20), origin: .library), at: gap, window: window, in: try day(f.store), undoManager: nil))
    }
}
