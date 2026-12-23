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

/// 일정에서 옮기기: a landing gives the photos the gap's time as an estimate and its block, as one undo
/// step, asks about the place afterwards, and is what the library reads back after a relaunch.
/// Synthetic photos only.
@Suite(.serialized) @MainActor struct ItineraryMoveTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private struct Fixture { let store: ArchiveStore; let ids: [String: UUID]; let root: URL; let library: URL; let tripID: UUID }

    private func photo(_ folder: URL, _ name: String, minute: Int, second: Int = 0, longitude: Double) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: String(format: "2026:06:14 10:%02d:%02d", minute, second),
                                             "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func fixture(_ shots: [(String, Int, Int)] = [("A", 0, 0), ("B", 10, 0), ("C", 20, 0), ("D", 30, 0)]) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-itinerary-move-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos"), library = root.appendingPathComponent("Test.journeylibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, minute, second) in shots {
            try photo(folder, name + ".jpg", minute: minute, second: second, longitude: 20 + Double(minute) / 10_000)
        }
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
    private func time(_ store: ArchiveStore, _ id: UUID?) -> Date? { store.tripWorkspace?.photos.first { $0.id == id }?.time }
    private func minute(_ value: Double) -> Date { Self.start.addingTimeInterval(10 * 3600 + value * 60) }
    private func undoing(_ undo: UndoManager, _ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }
    private func day(_ store: ArchiveStore) throws -> TripRecallDay {
        let workspace = try #require(store.tripWorkspace)
        return try #require(try store.recallDays(for: workspace).first)
    }
    private func photoDay(_ store: ArchiveStore, _ f: Fixture) throws -> JournalPhotoDay {
        let all = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        let workspace = try #require(store.tripWorkspace)
        return JournalPhotoDay(photoIDs: all, groups: [all], times: store.runTimes(for: try day(store), in: workspace))
    }
    private func gap(_ store: ArchiveStore, before: UUID?, after: UUID?, landing: JournalLanding = .between) throws -> ItineraryGap {
        ItineraryGap(dayID: try day(store).id, before: before, beforeTime: time(store, before), after: after, afterTime: time(store, after), landing: landing)
    }

    @Test func aLandingGivesAnEstimatedTimeAsOneUndoStepThatARelaunchReadsBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), d = try #require(f.ids["D"])
        store.startItineraryMove([d], on: try day(store))
        #expect(store.itinerary.moving.photoIDs == [d])
        let between = try gap(store, before: a, after: b)
        #expect(store.landingText([d], at: between) == ("≈10:05", "묶음 사이에 놓기"))
        undoing(undo) {
            store.landItineraryPhotos([d], at: between, in: try! day(store), photoDay: try! photoDay(store, f), holders: [nil], undoManager: undo)
        }
        #expect(!store.itinerary.moving.isMoving)
        #expect(undo.undoActionName == "사진 옮기기")
        try await waitUntil { time(store, d) == minute(5) }
        // An estimate, never the owner's own time or the camera's.
        let clock = store.snapshot?.temporal.clockParameters(for: d)
        #expect(clock?.estimatedCaptureTime == minute(5) && clock?.reportedCaptureTime == nil)
        #expect(store.photoCaptureDisplayIndex.value(for: d)?.basis == .inferred)
        let shown = store.tripWorkspace?.photos.sorted { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }.map(\.id)
        #expect(shown == [a, d, b, try #require(f.ids["C"])])
        undo.undo()
        try await waitUntil { time(store, d) == minute(30) }
        #expect(store.snapshot?.temporal.clockParameters(for: d) == nil)
        undo.redo()
        try await waitUntil { time(store, d) == minute(5) }
        // After a relaunch the library reads the same order.
        try await waitUntil { store.inPlaceEdits.followUp == nil }
        let reopened = try LibrarySession.open(at: f.library)
        let workspace = try await reopened.tripWorkspace(tripID: f.tripID)
        let order = workspace.photos.sorted { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }.map(\.id)
        #expect(order == [a, d, b, try #require(f.ids["C"])])
        #expect(try await reopened.snapshot().temporal.clockParameters(for: d)?.estimatedCaptureTime == minute(5))
    }

    @Test func anEstimatedPlaceIsAskedAboutAfterTheLanding() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), d = try #require(f.ids["D"])
        let anchor = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10.05, longitude: 20.05), radiusMeters: nil,
            reason: "Synthetic estimate", originalSHA256: nil, estimated: true)
        undoing(undo) { store.setPhotoPlaces([d: PhotoPlaceSetting(anchor: anchor)], name: "위치 옮기기", undoManager: undo) }
        try await waitUntil { store.tripWorkspace?.photos.first { $0.id == d }?.manualAnchor?.isEstimate == true }
        let between = try gap(store, before: a, after: b)
        undoing(undo) {
            store.landItineraryPhotos([d], at: between, in: try! day(store), photoDay: try! photoDay(store, f), holders: [nil], undoManager: undo)
        }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let offer = try #require(store.inPlaceEdits.followUp)
        #expect(offer.site == .photo(d) && offer.question == "위치도 인접 사진과 맞게 수정할까요?" && offer.recommendsAccept)
        // Accepting is its own step: ⌘Z takes the place back first, then the landing.
        undoing(undo) { store.inPlaceEdits.answer(accept: true, undoManager: undo) }
        try await waitUntil { store.tripWorkspace?.photos.first { $0.id == d }?.coordinate.map { abs($0.longitude - 20.05) > 0.01 } == true }
        undo.undo()
        try await waitUntil { store.tripWorkspace?.photos.first { $0.id == d }?.coordinate.map { abs($0.longitude - 20.05) < 1e-6 } == true }
        #expect(time(store, d) == minute(5))
        undo.undo()
        try await waitUntil { time(store, d) == minute(30) }
    }

    @Test func aLandingInsideAnAppGroupMakesAnOwnersBlockThatIsSavedAndReadBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        let ids = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        let target = try day(store), photos = try photoDay(store, f)
        let inside = try gap(store, before: ids[0], after: ids[1], landing: .app(photoIDs: Array(ids.prefix(3))))
        #expect(store.landingText([ids[3]], at: inside).outcome == "묶음에 넣기 · 내 묶음이 됩니다")
        store.landItineraryPhotos([ids[3]], at: inside, in: target, photoDay: photos, holders: [nil], undoManager: undo)
        try await waitUntil { time(store, ids[3]) == minute(5) && store.journalEditorDraft != nil }
        let draft = try #require(store.journalEditorDraft)
        let runs = draft.notebookEditingCells.filter(JournalPhotoRuns.isRun)
        // The app's group A–C, with D let go between A and B, is now the owner's block.
        #expect(runs.map(\.photoIDs) == [[ids[0], ids[3], ids[1], ids[2]]])
        store.saveJournalEditor()
        try await waitUntil { !store.journalSaving && !draft.isDirty }
        let reopened = try LibrarySession.open(at: f.library)
        let state = try await reopened.journalSnapshot()
        let record = try #require(state.days.first { $0.tripID == f.tripID && $0.day == target.id })
        let cells = try #require(state.revision(for: record.id)?.cells)
        #expect(cells.filter(JournalPhotoRuns.isRun).map(\.photoIDs) == [[ids[0], ids[3], ids[1], ids[2]]])
        #expect(try await reopened.snapshot().temporal.clockParameters(for: ids[3])?.estimatedCaptureTime == minute(5))
    }

    @Test func landingTimesStayInsideTheDay() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, d = try #require(f.ids["D"]), a = try #require(f.ids["A"])
        let end = try gap(store, before: d, after: nil)
        #expect(store.landingTimes(2, at: end) == [minute(31), minute(32)])
        #expect(store.landingText([a, d], at: end) == ("≈10:31–10:32", "이날 끝에 놓기"))
        let day = try day(store)
        let early = ItineraryGap(dayID: day.id, before: nil, beforeTime: nil, after: a, afterTime: day.interval.start.addingTimeInterval(30), landing: .between)
        let times = store.landingTimes(3, at: early)
        #expect(times.count == 3 && times.allSatisfy(day.contains) && times == times.sorted())
        let empty = ItineraryGap(dayID: day.id, before: nil, beforeTime: nil, after: nil, afterTime: nil, landing: .between)
        #expect(store.landingTimes(1, at: empty).allSatisfy(day.contains))
    }

    @Test func aGapSaysWhatLettingGoThereDoes() {
        let a = UUID(), b = UUID(), block = UUID()
        func gap(_ before: UUID?, _ after: UUID?, _ landing: JournalLanding, _ name: String? = nil) -> ItineraryGap {
            ItineraryGap(dayID: "d", before: before, beforeTime: nil, after: after, afterTime: nil, landing: landing, blockName: name)
        }
        #expect(gap(a, b, .owner(block), "시험 전망탑").outcome == "시험 전망탑 묶음에 넣기")
        #expect(gap(a, b, .owner(block)).outcome == "이 묶음에 넣기")
        #expect(gap(a, b, .app(photoIDs: [a, b]), "해변").outcome == "해변 묶음에 넣기 · 내 묶음이 됩니다")
        #expect(gap(a, b, .between).outcome == "묶음 사이에 놓기")
        #expect(gap(nil, a, .between).outcome == "이날 처음에 놓기")
        #expect(gap(a, nil, .between).outcome == "이날 끝에 놓기")
        #expect(gap(nil, nil, .between).outcome == "이날에 놓기")
        #expect(Set([gap(a, b, .between).id, gap(nil, a, .between).id, gap(a, nil, .between).id]).count == 3)
    }

    @Test func aLandingInABlockIsOneStepThatUndoAndRedoTakeBackExactly() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        let ids = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        let target = try day(store), photos = try photoDay(store, f)
        store.startInlineJournal(target, insert: nil, before: nil)
        try await waitUntil { store.journalEditorDraft != nil }
        let draft = try #require(store.journalEditorDraft), before = draft.notebookEditingCells
        let inside = try gap(store, before: ids[0], after: ids[1], landing: .app(photoIDs: Array(ids.prefix(3))))
        store.landItineraryPhotos([ids[3]], at: inside, in: target, photoDay: photos, holders: [nil], undoManager: undo)
        let landed = [[ids[0], ids[3], ids[1], ids[2]]]
        try await waitUntil { time(store, ids[3]) == minute(5) }
        #expect(draft.notebookEditingCells.filter(JournalPhotoRuns.isRun).map(\.photoIDs) == landed)
        #expect(undo.undoActionName == "사진 옮기기")
        undo.undo()
        try await waitUntil { time(store, ids[3]) == minute(30) }
        #expect(draft.notebookEditingCells == before)
        #expect(store.snapshot?.temporal.clockParameters(for: ids[3]) == nil)
        undo.redo()
        try await waitUntil { time(store, ids[3]) == minute(5) }
        #expect(draft.notebookEditingCells.filter(JournalPhotoRuns.isRun).map(\.photoIDs) == landed)
        #expect(store.snapshot?.temporal.clockParameters(for: ids[3])?.estimatedCaptureTime == minute(5))
    }

    @Test func aLandingTheRecordRefusesWritesNoTimeAndKeepsThePhotosMoving() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), d = try #require(f.ids["D"])
        store.startItineraryMove([d], on: try day(store))
        let gone = try gap(store, before: a, after: b, landing: .owner(UUID()))
        store.landItineraryPhotos([d], at: gone, in: try day(store), photoDay: try photoDay(store, f), holders: [nil], undoManager: undo)
        try await waitUntil { !store.journalError.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(time(store, d) == minute(30) && store.snapshot?.temporal.clockParameters(for: d) == nil)
        #expect(store.itinerary.moving.photoIDs == [d])
        #expect(!undo.canUndo)
    }

    @Test func photosTakenInTheSameSecondLeaveNoGapBetweenThem() async throws {
        let f = try await fixture([("A", 0, 0), ("B", 10, 0), ("C", 10, 0), ("D", 30, 0), ("E", 40, 0), ("F", 40, 1)])
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let named = try ["A", "B", "C", "D", "E", "F"].map { try #require(f.ids[$0]) }
        let times = store.itineraryPhotoTimes
        // Capture order: time, then id. B and C share a second; E and F are one second apart.
        let ids = named.sorted { (times[$0]!, $0.uuidString) < (times[$1]!, $1.uuidString) }
        let burst = try gap(store, before: ids[1], after: ids[2]), second = try gap(store, before: ids[4], after: ids[5])
        let wide = try gap(store, before: ids[0], after: ids[1])
        #expect(!burst.fits(1) && !second.fits(1) && wide.fits(2))
        #expect(store.landingTimes(1, at: burst).isEmpty && store.landingTimes(1, at: second).isEmpty)
        #expect(store.landingTimes(2, at: wide).count == 2)
        let all = JournalPhotoDay(photoIDs: ids, groups: [ids], times: store.runTimes(for: try day(store), in: try #require(store.tripWorkspace)))
        store.startItineraryMove([ids[3]], on: try day(store))
        store.landItineraryPhotos([ids[3]], at: burst, in: try day(store), photoDay: all, holders: [nil], undoManager: UndoManager())
        try await Task.sleep(for: .milliseconds(300))
        #expect(time(store, ids[3]) == minute(30) && store.snapshot?.temporal.clockParameters(for: ids[3]) == nil)
        #expect(store.itinerary.moving.photoIDs == [ids[3]])
    }

    @Test func lettingGoWherePhotosAlreadyStandKeepsTheirCameraTime() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        let ids = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        let photos = try photoDay(store, f)
        for landing in [JournalLanding.app(photoIDs: [ids[0], ids[1], ids[3]]), .between] {
            let own = try gap(store, before: ids[1], after: ids[3], landing: landing)
            #expect(ArchiveStore.standsAt([ids[2]], gap: own, in: photos))
            store.startItineraryMove([ids[2]], on: try day(store))
            store.landItineraryPhotos([ids[2]], at: own, in: try day(store), photoDay: photos, holders: [nil], undoManager: undo)
            #expect(!store.itinerary.moving.isMoving)
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(time(store, ids[2]) == minute(20) && store.snapshot?.temporal.clockParameters(for: ids[2]) == nil)
        #expect(store.journalEditorDraft == nil && !undo.canUndo)
        // One place along is a move.
        #expect(!ArchiveStore.standsAt([ids[2]], gap: try gap(store, before: ids[0], after: ids[1]), in: photos))
    }

    @Test func aPhotoHeldByABlockOfAnotherDayStaysThere() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let ids = try ["A", "B", "C", "D"].map { try #require(f.ids[$0]) }
        // A day showing A–C only, with D held by a block of the owner's in its own day's record.
        let others = JournalPhotoDay(photoIDs: Array(ids.prefix(3)), groups: [Array(ids.prefix(3))],
            times: try photoDay(store, f).times.filter { $0.key != ids[3] })
        store.itinerary.moving.start([ids[3]], day: try day(store).id, held: [ids[3]])
        store.landItineraryPhotos([ids[3]], at: try gap(store, before: ids[0], after: ids[1]), in: try day(store), photoDay: others,
            holders: [], undoManager: UndoManager())
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.status.hasPrefix("묶음에 넣은 사진 1장은 그 날에 둡니다"))
        #expect(time(store, ids[3]) == minute(30) && store.snapshot?.temporal.clockParameters(for: ids[3]) == nil)
    }

    @Test func returnLandsInTheChosenGapAndEscLeaves() {
        let state = ItineraryMoveState(), photo = UUID()
        state.start([photo], day: "d1")
        state.register(["g1", "g2"], day: "d1")
        #expect(state.press(36) && !state.isMoving)
        state.start([photo], day: "d1")
        state.step(1)
        #expect(state.press(36) && state.commitToken == 1 && state.isMoving && state.active == "g1")
        #expect(!state.press(0) && state.isMoving)
        #expect(state.press(53) && !state.isMoving)
    }

    @Test func arrowsWalkTheDaysGapsAndLeavingChangesNothing() {
        let state = ItineraryMoveState(), photo = UUID()
        state.start([photo], day: "d1")
        state.register(["g1", "g2", "g3"], day: "d1")
        state.step(1); #expect(state.active == "g1")
        state.step(1); state.step(1); state.step(1); #expect(state.active == "g3")
        state.step(-1); #expect(state.active == "g2")
        let other = ItineraryGap(dayID: "d2", before: nil, beforeTime: nil, after: nil, afterTime: nil, landing: .between)
        state.hover(other, inside: true)
        #expect(state.active == other.id && state.dayID == "d2")
        state.hover(other, inside: false)
        #expect(state.active == nil)
        state.end()
        #expect(!state.isMoving && state.active == nil && state.dayID == nil)
        state.step(1); #expect(state.active == nil)
    }
}

extension ItineraryMoveTests {
    /// A block's gap can be narrower than its neighbours' times (a minute after a place's last photo): the
    /// photo right after it in order, taken outside that time, still takes a time in it.
    @Test func aPhotoNextInOrderButOutsideABlocksNarrowGapTakesATimeInIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"]), b = try #require(f.ids["B"]), c = try #require(f.ids["C"])
        let narrow = ItineraryGap(dayID: try day(store).id, before: a, beforeTime: minute(0), after: c, afterTime: minute(2), landing: .between)
        #expect(ArchiveStore.standsAt([b], gap: narrow, in: try photoDay(store, f)))
        #expect(!ArchiveStore.timeStands(minute(10), in: narrow) && ArchiveStore.timeStands(minute(1), in: narrow))
        undoing(undo) {
            store.landItineraryPhotos([b], at: narrow, in: try! day(store), photoDay: try! photoDay(store, f), holders: [nil], undoManager: undo)
        }
        try await waitUntil { time(store, b) == minute(1) }
    }
}
