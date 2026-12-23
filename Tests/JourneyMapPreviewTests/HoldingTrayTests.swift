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

/// 임시 보관함: photos put in leave the maps and the route, each drop out of it (a gap, the map, its own
/// placeholder) is one undo step, and the tray is read back after a relaunch. Synthetic photos only.
@Suite(.serialized) @MainActor struct HoldingTrayTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private struct Fixture { let store: ArchiveStore; let ids: [String: UUID]; let root: URL; let library: URL; let tripID: UUID }

    private func photo(_ folder: URL, _ name: String, minute: Int, longitude: Double?) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: String(format: "2026:06:14 10:%02d:00", minute),
                                             "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"]]
        if let longitude {
            metadata[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]
        }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A at 10:00, B at 10:10, C at 10:20 and D at 10:30, walking east (`longitudes`); `unlocated`, a
    /// photo without GPS at that minute, named E.
    private func fixture(longitudes: [Double] = [20, 20.001, 20.002, 20.003], unlocated: Int? = nil) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-holding-tray-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos"), library = root.appendingPathComponent("Test.journeylibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, name) in ["A", "B", "C", "D"].enumerated() {
            try photo(folder, name + ".jpg", minute: index * 10, longitude: longitudes[index])
        }
        if let unlocated { try photo(folder, "E.jpg", minute: unlocated, longitude: nil) }
        let session = try LibrarySession.create(at: library, title: "기록")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "여행", start: Self.start, end: Self.start.addingTimeInterval(86400 - 1), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let ids = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename.replacingOccurrences(of: ".jpg", with: ""), $0.id) })
        return Fixture(store: store, ids: ids, root: root, library: library, tripID: trip.trip.id)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The condition did not come true in time", sourceLocation: sourceLocation)
    }
    private func undoing(_ undo: UndoManager, _ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }
    private func moment(_ store: ArchiveStore, _ id: UUID?) -> TripPhotoMoment? { store.tripWorkspace?.photos.first { $0.id == id } }
    private func minute(_ value: Double) -> Date { Self.start.addingTimeInterval(10 * 3600 + value * 60) }
    private func day(_ store: ArchiveStore) throws -> TripRecallDay {
        let workspace = try #require(store.tripWorkspace)
        return try #require(try store.recallDays(for: workspace).first)
    }
    private func photoDay(_ store: ArchiveStore, _ f: Fixture) throws -> JournalPhotoDay {
        let all = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        let workspace = try #require(store.tripWorkspace)
        return JournalPhotoDay(photoIDs: all, groups: [all], times: store.runTimes(for: try day(store), in: workspace))
    }
    private func gap(_ store: ArchiveStore, before: UUID?, after: UUID?) throws -> ItineraryGap {
        ItineraryGap(dayID: try day(store).id, before: before, beforeTime: moment(store, before)?.time, after: after,
                     afterTime: moment(store, after)?.time, landing: .between)
    }
    /// What the library holds in the tray now, as a relaunch would read it.
    private func stored(_ f: Fixture) async throws -> [UUID] {
        try await LibrarySession.open(at: f.library).trayPhotoIDs(tripID: f.tripID)
    }

    @Test func photosPutInLeaveTheMapsAsOneUndoStepAndARelaunchReadsTheTrayBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"]), c = try #require(f.ids["C"]), d = try #require(f.ids["D"])
        undoing(undo) { store.putInTray([b, c, d], undoManager: undo) }
        #expect(undo.undoActionName == "임시 보관함에 넣기")
        #expect(store.trayPhotoIDs == [b, c, d] && store.showsInspector)
        // Off the maps (and so out of the lines they draw) at once; still in the trip and its itinerary.
        #expect(store.mapAwayPhotoIDs.isSuperset(of: [b, c, d]) && store.tripPhotoIDs.contains(b))
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(try await stored(f) == [b, c, d])
        // Put in again: nothing changes and no step is added (outside a group, a step would not be allowed).
        store.putInTray([c], undoManager: undo)
        #expect(store.trayPhotoIDs == [b, c, d])
        undo.undo()
        #expect(store.trayPhotoIDs.isEmpty)
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(try await stored(f).isEmpty)
        undo.redo()
        #expect(Set(store.trayPhotoIDs) == [b, c, d])
        try await waitUntil { store.trayWritesPending == 0 }
        // A new window on the same library reads the tray with the photos' places.
        let again = ArchiveStore()
        again.session = try LibrarySession.open(at: f.library)
        again.snapshot = store.snapshot
        again.navigation = "trips"
        again.tripWorkspace = store.tripWorkspace
        again.reloadPhotoPlacements()
        try await waitUntil { Set(again.trayPhotoIDs) == [b, c, d] }
    }

    @Test func aPhotoPutBackOnItsPlaceholderOnlyLeavesTheTray() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), c = try #require(f.ids["C"])
        undoing(undo) { store.putInTray([b], undoManager: undo) }
        // Let go where it stands (between A and C): back as it was, its time its camera's own.
        undoing(undo) {
            store.landItineraryPhotos([b], at: try! gap(store, before: a, after: c), in: try! day(store), photoDay: try! photoDay(store, f),
                                      holders: [nil], undoManager: undo)
        }
        #expect(store.trayPhotoIDs.isEmpty && undo.undoActionName == "그대로 되돌리기")
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(store.snapshot?.temporal.clockParameters(for: b) == nil && moment(store, b)?.time == minute(10))
        undo.undo()
        #expect(store.trayPhotoIDs == [b])
        // 그대로 되돌리기 from the tray itself.
        undoing(undo) { store.takeOutOfTray([b], undoManager: undo) }
        #expect(store.trayPhotoIDs.isEmpty && undo.undoActionName == "그대로 되돌리기")
    }

    @Test func aPhotoLandedInAGapTakesItsTimeAndLeavesTheTrayInOneStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), d = try #require(f.ids["D"])
        undoing(undo) { store.putInTray([d], undoManager: undo) }
        store.startItineraryMove([d], on: try day(store), byDrag: true)
        undoing(undo) {
            store.landItineraryPhotos([d], at: try! gap(store, before: a, after: b), in: try! day(store), photoDay: try! photoDay(store, f),
                                      holders: [nil], undoManager: undo)
        }
        #expect(store.trayPhotoIDs.isEmpty && undo.undoActionName == "사진 옮기기")
        try await waitUntil { moment(store, d)?.time == minute(5) }
        #expect(store.snapshot?.temporal.clockParameters(for: d)?.estimatedCaptureTime == minute(5))
        // One ⌘Z: back in the tray at its own time.
        undo.undo()
        #expect(store.trayPhotoIDs == [d])
        try await waitUntil { moment(store, d)?.time == minute(30) }
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(try await stored(f) == [d])
    }

    @Test func aPhotoDroppedOnTheMapStandsThereAndLeavesTheTrayInOneStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"])
        undoing(undo) { store.putInTray([c], undoManager: undo) }
        var accepted = false
        undoing(undo) { accepted = store.dropPhotosOnMap([c], at: try! GeoCoordinate(latitude: 10, longitude: 20.0025), undoManager: undo) }
        #expect(accepted && store.trayPhotoIDs.isEmpty && undo.undoActionName == "위치 옮기기")
        try await waitUntil { moment(store, c)?.locationBasis == .humanAnchor }
        #expect(abs((moment(store, c)?.coordinate?.longitude ?? 0) - 20.0025) < 1e-9)
        undo.undo()
        #expect(store.trayPhotoIDs == [c])
        try await waitUntil { moment(store, c)?.locationBasis == .embedded }
    }

    @Test func aDropOnTheTrayPutsTheDraggedPhotosInAndEndsTheirMove() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"])
        store.startItineraryMove([a, b], on: try day(store), byDrag: true)
        var accepted = false
        undoing(undo) { accepted = store.dropOnTray(["journey-photos:\(a.uuidString),\(b.uuidString)"], undoManager: undo) }
        #expect(accepted && store.trayPhotoIDs == [a, b] && !store.itinerary.moving.isMoving)
        #expect(!store.dropOnTray(["journey-photos:\(UUID().uuidString)"], undoManager: undo))
        // An earlier record of the trip cannot be changed: nothing goes in.
        store.navigation = "photos"
        #expect(!store.dropOnTray(["journey-photos:\(a.uuidString)"], undoManager: undo))
        try await waitUntil { store.trayWritesPending == 0 }
    }

    @Test func heldPhotosDrawNoLineAndNoEstimateIsMadeFromThem() async throws {
        // C's reading is 2 km off the walk; E, without GPS at 10:15, is estimated between its neighbours.
        let f = try await fixture(longitudes: [20, 20.001, 20.02, 20.021], unlocated: 15)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"]), c = try #require(f.ids["C"]), e = try #require(f.ids["E"])
        store.reloadPhotoPlacements()
        try await waitUntil { store.photoEstimates[e] != nil }
        // Between B (10:10) and C (10:20), halfway.
        #expect(abs((store.photoEstimates[e]?.longitude ?? 0) - 20.0105) < 1e-4)
        let workspace = try #require(store.tripWorkspace)
        #expect(store.placeStopLinkPoints(workspace).contains { $0.time == minute(20) })
        undoing(undo) { store.putInTray([c], undoManager: undo) }
        // The line the day's links pass leaves C out at once.
        #expect(!store.placeStopLinkPoints(workspace).contains { $0.time == minute(20) })
        #expect(store.placeStopLinkPoints(workspace).contains { $0.time == minute(10) })
        // Once written, E is estimated again without C: between B and D (10:30), a quarter of the way.
        try await waitUntil { store.trayWritesPending == 0 && abs((store.photoEstimates[e]?.longitude ?? 0) - 20.006) < 1e-4 }
        #expect(!store.impossiblePhotoIDs.contains(c))
        // The itinerary's estimates agree: where E's slot stands, and the photos that witness a place.
        #expect(!store.offRouteWitnesses().contains { $0.id == c })
        #expect(store.offRouteWitnesses().contains { $0.id == b })
        let slot = try #require(store.slotCoordinate(at: minute(15), excluding: [e]))
        #expect(abs(slot.longitude - 20.006) < 1e-4)
        // Taken out, C is evidence again.
        undoing(undo) { store.takeOutOfTray([c], undoManager: undo) }
        try await waitUntil { store.trayWritesPending == 0 && abs((store.photoEstimates[e]?.longitude ?? 0) - 20.0105) < 1e-4 }
    }

    @Test func aRecalculationAfterAHoldLeavesTheHeldPhotoOutOfTheRoute() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let session = try #require(store.session)
        let c = try #require(f.ids["C"])
        _ = try await session.analyzeTrip(tripID: f.tripID, includePhotoGPS: true)
        store.tripWorkspace = try await session.tripWorkspace(tripID: f.tripID)
        let first = try #require(store.tripWorkspace?.analysis?.id)
        #expect(store.tripWorkspace?.observations.contains { $0.recallPhotoID == c } == true)
        undoing(undo) { store.putInTray([c], undoManager: undo) }
        // The touched day is worked out again once the owner pauses, without C.
        try await Task.sleep(for: ArchiveStore.editRecalculationDelay)
        try await waitUntil {
            guard let workspace = store.tripWorkspace, let analysis = workspace.analysis else { return false }
            return analysis.id != first && !workspace.isAnalysisStale && !store.isBusy
        }
        let workspace = try #require(store.tripWorkspace)
        #expect(!workspace.observations.contains { $0.recallPhotoID == c })
        #expect(workspace.observations.contains { $0.recallPhotoID == f.ids["B"] })
    }

    @Test func aLandingInABlockTakesTheTrayTheTimeAndTheBlockBackInOneStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let ids = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        let target = try day(store), photos = try photoDay(store, f)
        store.startInlineJournal(target, insert: nil, before: nil)
        try await waitUntil { store.journalEditorDraft != nil }
        let draft = try #require(store.journalEditorDraft), before = draft.notebookEditingCells
        undoing(undo) { store.putInTray([ids[3]], undoManager: undo) }
        try await waitUntil { store.trayWritesPending == 0 }
        let inside = ItineraryGap(dayID: target.id, before: ids[0], beforeTime: minute(0), after: ids[1], afterTime: minute(10),
                                  landing: .app(photoIDs: Array(ids.prefix(3))))
        undoing(undo) { store.landItineraryPhotos([ids[3]], at: inside, in: target, photoDay: photos, holders: [nil], undoManager: undo) }
        #expect(store.trayPhotoIDs.isEmpty && undo.undoActionName == "사진 옮기기")
        try await waitUntil { moment(store, ids[3])?.time == minute(5) }
        #expect(draft.notebookEditingCells.filter(JournalPhotoRuns.isRun).map(\.photoIDs) == [[ids[0], ids[3], ids[1], ids[2]]])
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(try await stored(f).isEmpty)
        // One ⌘Z: in the tray again, at its own time, and the block as it was.
        undo.undo()
        #expect(store.trayPhotoIDs == [ids[3]])
        try await waitUntil { moment(store, ids[3])?.time == minute(30) }
        #expect(draft.notebookEditingCells == before)
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(try await stored(f) == [ids[3]])
    }

    /// A saved memo stands in front of A, the day's first photo, and the day's record is closed. D, in the
    /// 임시 보관함, let go on the line under the memo stands after it and before A once the day is saved
    /// and the library opened again; on the line above it, before it.
    @Test func aPhotoLetGoUnderASavedMemoStandsAfterItOnceSavedAndReopened() async throws {
        for underMemo in [true, false] {
            let f = try await fixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let store = f.store, undo = UndoManager()
            let a = try #require(f.ids["A"]), d = try #require(f.ids["D"])
            let target = try day(store), photos = try photoDay(store, f)
            store.startInlineJournal(target, insert: .note, before: a)
            try await waitUntil { store.journalEditorDraft?.notebookEditingCells.contains { $0.kind == .note } == true }
            let writing = try #require(store.journalEditorDraft)
            var memo = try #require(writing.notebookEditingCells.first { $0.kind == .note })
            memo.text = "메모"
            try writing.updateNotebookCell(memo, undoManager: nil)
            store.saveJournalEditor(close: true)
            try await waitUntil { store.journalEditorDraft == nil && !store.journalSaving }
            undoing(undo) { store.putInTray([d], undoManager: undo) }
            try await waitUntil { store.trayWritesPending == 0 }
            let base = try gap(store, before: nil, after: a)
            let line = underMemo ? base.lined(follows: [memo.id]) : base.lined(follows: [], precedes: [memo.id])
            undoing(undo) { store.landItineraryPhotos([d], at: line, in: target, photoDay: photos, holders: [nil], undoManager: undo) }
            try await waitUntil { store.journalEditorDraft != nil && (moment(store, d)?.time).map { $0 < minute(0) } == true }
            #expect(store.journalError.isEmpty && store.trayPhotoIDs.isEmpty)
            store.saveJournalEditor(close: true)
            try await waitUntil { store.journalEditorDraft == nil && !store.journalSaving && store.trayWritesPending == 0 }
            let reopened = try LibrarySession.open(at: f.library)
            let state = try await reopened.journalSnapshot()
            let record = try #require(state.days.first { $0.tripID == f.tripID && $0.day == target.id })
            let cells = try #require(state.revision(for: record.id)?.cells)
            // D now comes first in time; the memo stands in front of the photo the record puts after it.
            let layout = JournalItineraryLayout(cells: cells)
            let slot = try #require(layout.slots.first { $0.cells.contains { $0.id == memo.id } })
            #expect(layout.itineraryPhotoIDs[slot.photoOffset] == (underMemo ? d : a))
            #expect(try await reopened.snapshot().temporal.clockParameters(for: d)?.estimatedCaptureTime.map { $0 < minute(0) } == true)
        }
    }

    /// The day's record is open. D, in the 임시 보관함, let go before A stands at its new time in the
    /// itinerary at once, before the library has read the write back, so the record and the rows agree;
    /// once read back nothing is held over, and ⌘Z shows the camera's time at once too.
    @Test func aLandedPhotoShowsItsNewTimeBeforeTheLibraryReadsItBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), d = try #require(f.ids["D"])
        let target = try day(store), photos = try photoDay(store, f)
        undoing(undo) { store.putInTray([d], undoManager: undo) }
        try await waitUntil { store.trayWritesPending == 0 }
        store.startInlineJournal(target, insert: nil, before: nil)
        try await waitUntil { store.journalEditorDraft != nil }
        let landing = try gap(store, before: nil, after: a)
        undoing(undo) { store.landItineraryPhotos([d], at: landing, in: target, photoDay: photos, holders: [nil], undoManager: undo) }
        // Nothing awaited: the library has not read the time back yet.
        #expect(moment(store, d)?.time == minute(30))
        let workspace = try #require(store.tripWorkspace)
        #expect(store.runTimes(for: target, in: workspace)[d].map { $0 < minute(0) } == true)
        #expect(store.itineraryPhotos(of: target, in: workspace).sorted { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }.first?.id == d)
        #expect(store.itineraryPhotoTimes[d].map { $0 < minute(0) } == true)
        try await waitUntil { (moment(store, d)?.time).map { $0 < minute(0) } == true && store.trayWritesPending == 0 }
        #expect(store.inPlaceEdits.shownTimes.isEmpty)
        undo.undo()
        #expect(store.itineraryPhotoTimes[d] == minute(30))
        try await waitUntil { moment(store, d)?.time == minute(30) && store.inPlaceEdits.shownTimes.isEmpty }
    }

    @Test func aDropOnTheMapAsksAboutTheTime() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"])
        undoing(undo) { store.putInTray([c], undoManager: undo) }
        // Where the walk passed at 10:00, twenty minutes before C was taken.
        undoing(undo) { _ = store.dropPhotosOnMap([c], at: try! GeoCoordinate(latitude: 10, longitude: 20), undoManager: undo) }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let offer = try #require(store.inPlaceEdits.followUp)
        #expect(offer.site == .map && offer.acceptTitle == "시간 맞추기")
        try await waitUntil { store.trayWritesPending == 0 }
        #expect(try await stored(f).isEmpty)
    }

    @Test func photosPutInTogetherGoInInTheItinerarysOrderAndAnotherTripsTrayNeverShows() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), d = try #require(f.ids["D"])
        undoing(undo) { store.putInTray([d, a, b], undoManager: undo) }
        #expect(store.trayPhotoIDs == [a, b, d])
        // Another trip opens while the write is on its way: its tray starts empty and stays its own.
        let session = try #require(store.session)
        let other = try await session.saveTrip(title: "다른 여행", start: Self.start, end: Self.start.addingTimeInterval(86400 - 1),
            timeZoneID: "UTC", photoIDs: [a], evidenceSourceIDs: [])
        store.selectedTripID = other.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: other.trip.id)
        store.reloadPhotoPlacements()
        #expect(store.trayPhotoIDs.isEmpty)
        try await waitUntil { store.trayWritesPending == 0 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.trayPhotoIDs.isEmpty)
        #expect(try await stored(f) == [a, b, d])
    }

    /// A gap's sides as a photo let go in it sees them: its own placeholder gives way to the next photo out.
    @Test func aGapBesideAHeldPhotosPlaceholderSeesTheNextPhotoOut() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let times = [a: minute(0), b: minute(10), c: minute(20), d: minute(30)]
        let day = JournalPhotoDay(photoIDs: [a, b, c, d], groups: [[a, b, c, d]], times: times)
        func gap(_ before: UUID?, _ after: UUID?) -> ItineraryGap {
            ItineraryGap(dayID: "1", before: before, beforeTime: before.flatMap { times[$0] }, after: after,
                         afterTime: after.flatMap { times[$0] }, landing: .between).lined(follows: [a])
        }
        let inFront = gap(b, c).leavingOut([c], in: day)
        #expect(inFront.before == b && inFront.after == d && inFront.afterTime == minute(30) && inFront.follows == [a])
        let behind = gap(c, d).leavingOut([c], in: day)
        #expect(behind.before == b && behind.beforeTime == minute(10) && behind.after == d)
        #expect(gap(nil, a).leavingOut([a], in: day).after == b)
        let end = gap(c, d).leavingOut([c, d], in: day)
        #expect(end.before == b && end.after == nil && end.afterTime == nil)
        #expect(gap(a, b).leavingOut([c], in: day) == gap(a, b))
    }

    /// The gap's 사진 strip lands a held photo as a drop there does, with no move started: on the line in
    /// front of its own placeholder it only leaves the tray; elsewhere it takes the gap's time. Each is one ⌘Z.
    @Test func aHeldPhotoClickedInAGapsStripLandsAsADropThere() async throws {
        for beside in [true, false] {
            let f = try await fixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let store = f.store, undo = UndoManager()
            undo.groupsByEvent = false
            let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), c = try #require(f.ids["C"])
            undoing(undo) { store.putInTray([c], undoManager: undo) }
            try await waitUntil { store.trayWritesPending == 0 }
            let photos = try photoDay(store, f)
            let line = try (beside ? gap(store, before: b, after: c) : gap(store, before: a, after: b)).leavingOut([c], in: photos)
            #expect(store.landingText([c], at: line).time != "≈")
            undoing(undo) { store.landItineraryPhotos([c], at: line, in: try! day(store), photoDay: photos, holders: [nil], undoManager: undo) }
            #expect(store.trayPhotoIDs.isEmpty && !store.itinerary.moving.isMoving)
            #expect(undo.undoActionName == (beside ? "그대로 되돌리기" : "사진 옮기기"))
            try await waitUntil { store.trayWritesPending == 0 && moment(store, c)?.time == minute(beside ? 20 : 5) }
            undo.undo()
            #expect(store.trayPhotoIDs == [c])
            try await waitUntil { store.trayWritesPending == 0 && moment(store, c)?.time == minute(20) }
        }
    }
}
