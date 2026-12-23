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

/// Photos taken out of a trip while other work runs wait for it, and ⌘Z pressed meanwhile takes back the
/// newest change the owner made, not one saved before it. Synthetic photos only.
@Suite(.serialized) @MainActor struct MembershipQueueUndoTests {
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

    /// A (10:00), B (10:10), C (10:20) and D (10:30), all the trip's.
    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-membership-queue-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos"), library = root.appendingPathComponent("Test.journeylibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, minute) in [("A", 0), ("B", 10), ("C", 20), ("D", 30)] { try photo(folder, name + ".jpg", minute: minute) }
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
        return Fixture(store: store, ids: ids, root: root, tripID: trip.trip.id)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The condition did not come true in time", sourceLocation: sourceLocation)
    }
    private func inTrip(_ store: ArchiveStore, _ id: UUID) -> Bool { store.tripWorkspace?.revision.trip.photoIDs.contains(id) == true }
    /// Waits for the change to be saved. The days' recalculation after each change is not what these tests look at.
    private func settle(_ store: ArchiveStore, _ undo: UndoManager) async throws {
        try await waitUntil { !store.isBusy && store.itinerary.waitingMembership == nil }
        store.itinerary.recalculation?.cancel(); store.itinerary.daysToRecalculate = [:]
    }
    /// Taken out with nothing else running: its undo comes once it is saved, in the group of the click.
    private func takeOutNow(_ store: ArchiveStore, _ id: UUID, _ undo: UndoManager) async throws {
        undo.beginUndoGrouping()
        store.removeFromTrip([id], day: nil, undoManager: undo)
        try await settle(store, undo)
        undo.endUndoGrouping()
    }
    private func takeOut(_ store: ArchiveStore, _ id: UUID, _ undo: UndoManager) {
        undo.beginUndoGrouping()
        store.removeFromTrip([id], day: nil, undoManager: undo)
        undo.endUndoGrouping()
    }

    @Test func undoWhileARemovalWaitsTakesBackThatRemovalNotTheOneBeforeIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), c = try #require(f.ids["C"])
        try await takeOutNow(store, a, undo)
        #expect(!inTrip(store, a))
        // Other work runs: B and C wait, each one undo step of its own, at once.
        store.isBusy = true
        takeOut(store, b, undo)
        takeOut(store, c, undo)
        #expect(store.itinerary.leaving.isSuperset(of: [b, c]))
        #expect(undo.undoActionName == "여행에서 사진 빼기")
        undo.undo()
        // C, the newest, shows again and no longer waits; B still waits, and A stays out.
        #expect(!store.itinerary.leaving.contains(c) && store.itinerary.leaving.contains(b))
        #expect(store.itinerary.waitingMembership?.changes.map(\.removed) == [[b]])
        // Redo takes C out again, still waiting; ⌘Z takes it back once more.
        undo.redo()
        #expect(store.itinerary.waitingMembership?.changes.map(\.removed) == [[b], [c]] && store.itinerary.leaving.contains(c))
        undo.undo()
        #expect(store.itinerary.waitingMembership?.changes.map(\.removed) == [[b]] && !store.itinerary.leaving.contains(c))
        store.isBusy = false
        try await settle(store, undo)
        #expect(!inTrip(store, a) && !inTrip(store, b) && inTrip(store, c))
        // B, saved since, is the next step back; A comes after it.
        undo.undo()
        try await settle(store, undo)
        #expect(!inTrip(store, a) && inTrip(store, b) && inTrip(store, c))
        // Redo takes B out again; the next ⌘Z puts it back rather than taking anything else out.
        undo.redo()
        try await settle(store, undo)
        #expect(!inTrip(store, b))
        undo.undo()
        try await settle(store, undo)
        #expect(!inTrip(store, a) && inTrip(store, b))
    }

    @Test func removalsSavedTogetherAreTakenBackOneAtATime() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"]), c = try #require(f.ids["C"])
        store.isBusy = true
        takeOut(store, b, undo)
        takeOut(store, c, undo)
        store.isBusy = false
        // Both are saved in one change; ⌘Z then takes back C alone, and B stays out.
        try await settle(store, undo)
        #expect(!inTrip(store, b) && !inTrip(store, c))
        undo.undo()
        try await settle(store, undo)
        #expect(!inTrip(store, b) && inTrip(store, c))
    }

    /// B taken out while A is still being saved: ⌘Z puts back B first, then A.
    @Test func aPhotoTakenOutWhileTheOneBeforeIsSavedIsTheFirstUndone() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"])
        takeOut(store, a, undo)
        #expect(store.isBusy)
        takeOut(store, b, undo)
        try await settle(store, undo)
        #expect(!inTrip(store, a) && !inTrip(store, b))
        undo.undo()
        try await settle(store, undo)
        #expect(!inTrip(store, a) && inTrip(store, b))
        undo.undo()
        try await settle(store, undo)
        #expect(inTrip(store, a) && inTrip(store, b))
    }

    /// ⌘Z while the photo is still being saved out of the trip puts it back once it is, and redo is ready at
    /// once; redo pressed before it went back keeps it out, with ⌘Z still there to put it back.
    @Test func undoWhileTheRemovalIsBeingSavedPutsThePhotoBackOnceItIs() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"])
        takeOut(store, a, undo)
        undo.undo()
        #expect(undo.canRedo)
        try await waitUntil { inTrip(store, a) && !store.isBusy }
        undo.redo()
        try await settle(store, undo)
        #expect(!inTrip(store, a))
        // Redo before the photo went back: it stays out, and ⌘Z puts it back.
        takeOut(store, b, undo)
        undo.undo()
        undo.redo()
        try await settle(store, undo)
        try await Task.sleep(for: .milliseconds(200))
        try await settle(store, undo)
        #expect(!inTrip(store, b))
        undo.undo()
        try await waitUntil { inTrip(store, b) && !store.isBusy }
        #expect(!inTrip(store, a))
    }

    /// ⌘Z while the photo is still being saved out, then other changes waiting when that save ends: the photo's
    /// way back waits with them, and redo pressed meanwhile takes it out of the queue rather than adding a change
    /// that cancels it; ⌘Z then puts the photo back.
    @Test func redoWhileTheDelayedPutBackWaitsTakesItOutOfTheQueue() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"])
        let workspace = try #require(store.tripWorkspace)
        let day = try #require(try store.recallDays(for: workspace).first)
        takeOut(store, a, undo)
        #expect(store.isBusy)
        undo.undo()
        // B, with no ⌘Z of its own, waits behind A's save; a trip being read in keeps the queue waiting.
        store.changeTripMembership(removing: [b], adding: [], days: [day], restoring: [], undoManager: nil)
        let opening = store.ownerWork.begin(.tripOpening)
        try await waitUntil { store.itinerary.waitingMembership?.changes.count == 2 }
        #expect(store.itinerary.waitingMembership?.changes.map(\.added) == [[], [a]])
        undo.redo()
        #expect(store.itinerary.waitingMembership?.changes.map(\.removed) == [[b]])
        store.ownerWork.end(opening)
        try await settle(store, undo)
        #expect(!inTrip(store, a) && !inTrip(store, b))
        undo.undo()
        try await settle(store, undo)
        #expect(inTrip(store, a) && !inTrip(store, b))
    }

    /// An in-place edit waiting out its pause has queued no pass yet, but one is coming: a choice on a move
    /// made then waits for it (`movementAfterRouteWork`) rather than finding the analysis stale with nothing to come.
    @Test func anEditWaitingForItsPassCountsAsAPassComing() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        let d = try #require(f.ids["D"])
        #expect(!store.routePassComing(for: f.tripID))
        store.scheduleEditRecalculation(retimed: [d], replaced: [], previousTimes: [])
        #expect(store.itinerary.daysToRecalculate.isEmpty && store.itinerary.photosToRecalculate == nil)
        #expect(store.routePassComing(for: f.tripID))
        #expect(!store.routePassComing(for: UUID()))
        try await waitUntil { !store.inPlaceEdits.queuesPass }
        try await settle(store, undo)
    }

    /// A photo taken out while another photo's new time still waits for its pass: the trip is worked out
    /// again at once, and the undo brings roads back from the analysis that was stale then.
    @Test func aRemovalOnAStaleAnalysisIsWorkedOutAndItsUndoNamesThatAnalysis() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager(), session = try #require(store.session)
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"]), d = try #require(f.ids["D"])
        let old = try await session.analyzeTrip(tripID: f.tripID, photoEvidence: .exifGPSAndCorrections)
        _ = try await session.correctClock(photoIDs: [d], parameters: ClockParameters(timeZoneID: nil, offsetSeconds: 60), reason: "Synthetic retime")
        store.tripWorkspace = try await session.tripWorkspace(tripID: f.tripID)
        #expect(store.tripWorkspace?.isAnalysisStale == true)
        try await takeOutNow(store, c, undo)
        #expect(!inTrip(store, c))
        #expect(store.tripWorkspace?.isAnalysisStale == false && store.tripWorkspace?.analysis?.id != old.id)
        store.isBusy = true
        undo.undo()
        #expect(store.itinerary.waitingMembership?.changes.first?.roadsFrom?.id == old.id)
        store.isBusy = false
        try await settle(store, undo)
        #expect(inTrip(store, c))
    }

    /// Two undos pressed while other work runs wait together and are saved as one change; redo then takes
    /// out again the photo of the last undo.
    @Test func undosWhileOtherWorkRunsAreSavedTogether() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"])
        try await takeOutNow(store, a, undo)
        try await takeOutNow(store, b, undo)
        store.isBusy = true
        undo.undo()
        undo.undo()
        #expect(store.itinerary.waitingMembership?.changes.map(\.added) == [[b], [a]])
        store.isBusy = false
        try await settle(store, undo)
        #expect(inTrip(store, a) && inTrip(store, b))
        undo.redo()
        try await settle(store, undo)
        #expect(!inTrip(store, a) && inTrip(store, b))
        // The redo is itself one step back, and A comes back with it.
        #expect(undo.canUndo)
        undo.undo()
        try await settle(store, undo)
        #expect(inTrip(store, a) && inTrip(store, b))
        #expect(undo.canRedo)
    }

    /// A photo put in while other work runs and one taken out wait together; each caller hears it landed.
    @Test func changesThatWaitToLandHearItWhenSavedTogether() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let c = try #require(f.ids["C"]), d = try #require(f.ids["D"])
        let workspace = try #require(store.tripWorkspace)
        let day = try #require(try store.recallDays(for: workspace).first)
        store.changeTripMembership(removing: [d], adding: [], days: [day], restoring: [], undoManager: nil)
        try await waitUntil { !store.isBusy }
        store.isBusy = true
        let heard = HeardLandings()
        store.changeTripMembership(removing: [c], adding: [], days: [day], restoring: [], undoManager: nil,
            landed: MembershipLanding { landed in Task { @MainActor in heard.values.append(landed) } })
        store.changeTripMembership(removing: [], adding: [d], days: [day], restoring: [], undoManager: nil,
            landed: MembershipLanding { landed in Task { @MainActor in heard.values.append(landed) } })
        #expect(store.itinerary.waitingMembership?.changes.count == 2)
        store.isBusy = false
        try await waitUntil { heard.values.count == 2 }
        #expect(heard.values == [true, true])
        #expect(!inTrip(store, c) && inTrip(store, d))
        store.itinerary.recalculation?.cancel(); store.itinerary.daysToRecalculate = [:]
    }

    @Test func theOldestAnalysisAnUndoWasMadeFromIsTheOneRoadsComeFrom() {
        let old = AnalysisMark(id: UUID(), made: Date(timeIntervalSince1970: 100))
        let newer = AnalysisMark(id: UUID(), made: Date(timeIntervalSince1970: 200))
        let x = UUID(), y = UUID()
        let waiting = WaitingMembership(tripID: UUID(), changes: [
            MembershipChange(removed: [], added: [y], days: [], roadsFrom: newer),
            MembershipChange(removed: [x], added: [], days: []),
            MembershipChange(removed: [], added: [x], days: [], roadsFrom: old)])
        #expect(waiting.roadsFrom == old)
        // Taken out and put back while waiting: the trip keeps it.
        #expect(waiting.photos(from: [x]) == [x, y])
    }
}

@MainActor private final class HeardLandings { var values: [Bool] = [] }
