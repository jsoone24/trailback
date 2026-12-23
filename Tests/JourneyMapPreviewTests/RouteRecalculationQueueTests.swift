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

/// Edits made while the trip's route is worked out wait in one queue and run as one pass after that work,
/// and a saved hop's follow-up stopped by newer work keeps what it still has to do. Synthetic data only.
@Suite(.serialized) @MainActor struct RouteRecalculationQueueTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private static let first = TripRecallDay(id: "2026-06-14", number: 1, interval: DateInterval(start: start, duration: 86_400))
    private static let second = TripRecallDay(id: "2026-06-15", number: 2, interval: DateInterval(start: start.addingTimeInterval(86_400), duration: 86_400))
    private static let third = TripRecallDay(id: "2026-06-16", number: 3, interval: DateInterval(start: start.addingTimeInterval(2 * 86_400), duration: 86_400))
    private static let days = [first, second, third]

    @Test func photosAloneKeepTheirOwnPass() {
        let a = UUID(), b = UUID()
        let pass = QueuedRoutePass.merging(days: [], photos: [a, b], previousTimes: [Self.start.addingTimeInterval(3600)], addsPositions: true,
            photoTimes: [a: Self.start.addingTimeInterval(7200), b: Self.start.addingTimeInterval(90_000)], tripDays: Self.days)
        #expect(pass == .photos([a, b], previousTimes: [Self.start.addingTimeInterval(3600)]))
    }

    @Test func photosQueuedWithDaysJoinAsTheDaysTheyAreOnAndCameFrom() {
        let a = UUID()
        // A taken out on day 1, and photo a retimed from day 2 to day 3 meanwhile: one pass over all three days.
        let pass = QueuedRoutePass.merging(days: [Self.first], photos: [a], previousTimes: [Self.start.addingTimeInterval(90_000)],
            addsPositions: true, photoTimes: [a: Self.start.addingTimeInterval(2 * 86_400 + 60)], tripDays: Self.days)
        #expect(pass == .days([Self.first, Self.second, Self.third], keepsAirports: false))
        // Only photos taken out: the airports collected for the trip hold.
        #expect(QueuedRoutePass.merging(days: [Self.second], photos: [], previousTimes: [], addsPositions: false,
            photoTimes: [:], tripDays: Self.days) == .days([Self.second], keepsAirports: true))
    }

    @Test func aPhotoNoLongerOnTheRouteLeavesOnlyTheDayItCameFrom() {
        let gone = UUID()
        #expect(QueuedRoutePass.merging(days: [], photos: [gone], previousTimes: [Self.start.addingTimeInterval(90_000)], addsPositions: true,
            photoTimes: [:], tripDays: Self.days) == .days([Self.second], keepsAirports: false))
        #expect(QueuedRoutePass.merging(days: [], photos: [gone], previousTimes: [], addsPositions: true, photoTimes: [:], tripDays: Self.days) == nil)
    }

    @Test func aStoppedFollowUpKeepsTheRoadsItHadNotFoundAndEachMovesAnalysis() {
        let tripID = UUID(), analysis = UUID(), later = UUID(), walk = UUID(), drive = UUID(), train = UUID()
        var follow = HopModeSaves.Follow(tripID: tripID)
        follow.add(walk, road: .walking, analysisID: analysis)
        follow.add(drive, road: .road, analysisID: later)
        follow.add(train, road: nil, analysisID: later)
        follow.roadsFound(1)
        #expect(follow.roads.map(\.0) == [drive])
        #expect(follow.moves == [walk, drive, train])
        #expect(follow.analyses == [walk: analysis, drive: later, train: later])
    }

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

    /// Place edits of two photos made while other work runs wait together for one pass, none started meanwhile.
    @Test func editsMadeWhileWorkRunsWaitForOnePass() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-route-queue-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Photos"), library = root.appendingPathComponent("Test.journeylibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, minute) in [("A", 0), ("B", 10), ("C", 20)] { try photo(folder, name + ".jpg", minute: minute) }
        let session = try LibrarySession.create(at: library, title: "기록")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let ids = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename.replacingOccurrences(of: ".jpg", with: ""), $0.id) })
        let trip = try await session.saveTrip(title: "여행", start: Self.start, end: Self.start.addingTimeInterval(86400 - 1), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let a = try #require(ids["A"]), b = try #require(ids["B"])

        store.isBusy = true
        defer { store.itinerary.recalculation?.cancel(); store.isBusy = false }
        store.recalculateRoutes(of: [a])
        store.recalculateRoutes(of: [b])
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.itinerary.photosToRecalculate?.photos == [a, b])
        #expect(store.itinerary.photosToRecalculate?.tripID == trip.trip.id)
        #expect(store.itinerary.queuedPassAddsPositions)
        #expect(store.itinerary.recalculatingDays == nil)
    }
}
