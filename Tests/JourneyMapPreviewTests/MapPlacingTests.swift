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

/// 옮기기 상태 on the day map: which photos move, where a photo without a place first stands, a move
/// saved at once as one undo step, the time question after it, Delete back to the photo's own place,
/// and a drop from the itinerary. Synthetic photos and coordinates only.
@Suite(.serialized) @MainActor struct MapPlacingTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private struct Fixture { let store: ArchiveStore; let ids: [String: UUID]; let root: URL }

    private func photo(_ folder: URL, _ name: String, minute: Int, longitude: Double?) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.3, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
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

    /// A at 10:00, B at 10:10, C at 10:20 and D at 10:30 walk east; N at 10:15 has no GPS.
    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-map-placing-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try photo(folder, "A.jpg", minute: 0, longitude: 20)
        try photo(folder, "B.jpg", minute: 10, longitude: 20.001)
        try photo(folder, "N.jpg", minute: 15, longitude: nil)
        try photo(folder, "C.jpg", minute: 20, longitude: 20.002)
        try photo(folder, "D.jpg", minute: 30, longitude: 20.003)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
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
        return Fixture(store: store, ids: ids, root: root)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The condition did not come true in time", sourceLocation: sourceLocation)
    }
    private func moment(_ store: ArchiveStore, _ id: UUID) -> TripPhotoMoment? { store.tripWorkspace?.photos.first { $0.id == id } }
    private func undoing(_ undo: UndoManager, _ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }
    private func point(_ longitude: Double, _ latitude: Double = 10) throws -> GeoCoordinate { try GeoCoordinate(latitude: latitude, longitude: longitude) }

    // MARK: Geometry

    @Test func theArrowsStepTwoPointsAndTenWithShift() {
        #expect(RecallMapPlacing.nudgeStep((dx: 1, dy: 0), large: false) == CGSize(width: 2, height: 0))
        #expect(RecallMapPlacing.nudgeStep((dx: 0, dy: -1), large: true) == CGSize(width: 0, height: -10))
    }

    @Test func aBundleMovesAsAWholeAndKeepsItsShape() throws {
        let a = UUID(), b = UUID()
        let moved = RecallMapPlacing.moved([a: try point(20, 10), b: try point(20.002, 10.001)], from: try point(20.001, 10.0005), to: try point(21.001, 11.0005))
        #expect(abs((moved[a]?.longitude ?? 0) - 21) < 1e-9 && abs((moved[a]?.latitude ?? 0) - 11) < 1e-9)
        #expect(abs((moved[b]?.longitude ?? 0) - 21.002) < 1e-9 && abs((moved[b]?.latitude ?? 0) - 11.001) < 1e-9)
        // Across the date line the shorter way is taken, and longitudes stay on the globe.
        let wrapped = RecallMapPlacing.moved([a: try point(179.9)], from: try point(179.9), to: try point(-179.9))
        #expect(abs((wrapped[a]?.longitude ?? 0) + 179.9) < 1e-9)
    }

    @Test func aPhotoWithoutAPlaceStartsBetweenItsNeighboursAndNeverAtZeroZero() throws {
        let start = try #require(RecallMapPlacing.start([try point(20), try point(20.002)]))
        #expect(abs(start.longitude - 20.001) < 1e-6)
        #expect(RecallMapPlacing.start([try point(20)])?.longitude == 20)
        #expect(RecallMapPlacing.start([try GeoCoordinate(latitude: 0, longitude: 0)]) == nil)
        #expect(RecallMapPlacing.start([]) == nil)
    }

    @Test func theModeKeepsWherePhotosWereJustPutUntilTheLibraryHasThem() throws {
        let placing = RecallMapPlacing(), a = UUID(), b = UUID()
        placing.begin(.photos([a]), dayKey: "d", frame: [], starts: [:], picked: [a])
        #expect(placing.moves(a) && !placing.moves(b) && placing.armed)
        let before = placing.signature
        placing.put([a: try point(20.5)])
        #expect(placing.placed[a] != nil && placing.movedCount == 1 && !placing.armed && placing.signature != before)
        placing.settled([a])
        #expect(placing.placed.isEmpty)
        placing.addNudge(CGSize(width: 2, height: 0)); placing.addNudge(CGSize(width: 10, height: 2))
        #expect(placing.takeNudge() == CGSize(width: 12, height: 2) && placing.nudge == .zero)
        placing.end()
        #expect(!placing.isActive && placing.picked.isEmpty && placing.signature == "none")
    }

    @Test func aClickOnAnIconOfEveryPhotoOnlyPicksItAndAKeyBurstStaysWithItsPhotos() throws {
        let placing = RecallMapPlacing(), a = UUID(), b = UUID(), burst = UUID()
        // 사진 위치 옮기기: picking an icon arms nothing, so a click on empty map still ends the mode.
        placing.begin(.all, dayKey: nil, frame: [], starts: [:], picked: [])
        placing.pick([a])
        #expect(placing.picked == [a] && !placing.armed)
        placing.begin(.photos([a, b]), dayKey: "d", frame: [], starts: [:], picked: [a])
        placing.pick([b])
        #expect(placing.armed)
        // The keys' move is drawn on the photos of its burst only, and ⌘Z of another burst leaves it.
        placing.startNudge(burst, ids: [a], undo: nil)
        placing.addNudge(CGSize(width: 4, height: 0))
        #expect(placing.nudge(for: [a]) == CGSize(width: 4, height: 0) && placing.nudge(for: [b]) == .zero)
        placing.cancelNudge(UUID())
        #expect(placing.nudge(for: [a]) != .zero)
        placing.cancelNudge(burst)
        #expect(placing.nudge(for: [a]) == .zero && placing.takeBurst() == nil)
    }

    // MARK: In the store

    @Test func choosingPhotosStartsTheModeOnTheirDayWithTheClickedOneFirst() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let n = try #require(f.ids["N"]), c = try #require(f.ids["C"])
        store.beginMapPlacing([n, c])
        #expect(store.mapEditMode.placingScope == .photos([n, c]))
        #expect(store.mapPlacing.picked == [n] && store.selectedPhotoID == n && store.mapPlacing.dayKey != nil)
        // N has no GPS: it starts between B (10:10) and C (10:20), never over the whole world.
        let start = try #require(store.mapPlacing.starts[n])
        #expect(abs(start.longitude - 20.0015) < 1e-6 && abs(start.latitude - 10) < 1e-6)
        store.endMapPlacing()
        if case .none = store.mapEditMode {} else { Issue.record("The mode did not end") }
        store.beginMapPlacingAll()
        #expect(store.mapEditMode.placingScope == .all && store.mapEditMode.isActive && !store.mapEditMode.isDrawingRoute)
    }

    /// 사진 위치 옮기기 in 여행 편집 is on offer whenever a trip is open and its places can be changed, and
    /// the same switch ends the wobble; it is off only with no open trip.
    @Test func theAllPinsSwitchStartsAndEndsTheModeWhileATripIsOpen() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        #expect(store.canPlacePhotosOnMap && !store.isPlacingAllPhotos)
        store.toggleMapPlacingAll()
        #expect(store.isPlacingAllPhotos && store.mapEditMode.placingScope == .all)
        store.toggleMapPlacingAll()
        #expect(!store.isPlacingAllPhotos && !store.mapEditMode.isActive)
        store.navigation = "library"
        #expect(!store.canPlacePhotosOnMap)
        store.toggleMapPlacingAll()
        #expect(!store.isPlacingAllPhotos)
    }

    @Test func aMoveIsOneUndoStepAndAsksAboutTheTimeTheRoutePassedThere() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"])
        store.beginMapPlacing([b])
        // B (10:10) is put where D was at 10:30: twenty minutes off the route's time there.
        undoing(undo) { store.movePhotosOnMap([b: try! point(20.003)], undoManager: undo) }
        #expect(undo.undoActionName == "위치 옮기기" && store.mapPlacing.movedCount == 1)
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let moved = try #require(moment(store, b))
        #expect(moved.locationBasis == .humanAnchor && abs((moved.coordinate?.longitude ?? 0) - 20.003) < 1e-9)
        #expect(moved.manualAnchor?.isEstimate == false && store.mapPlacing.placed[b] == nil)
        let offer = try #require(store.inPlaceEdits.followUp(at: .map))
        #expect(offer.question == "이 자리를 지난 때는 10:30쯤입니다. 일정에서 시간도 수정할까요?")
        // B's time is its camera's own: leaving it is the first answer.
        #expect(offer.acceptTitle == "시간 맞추기" && offer.declineTitle == "그대로 두기" && !offer.recommendsAccept)
        undoing(undo) { store.inPlaceEdits.answer(accept: true, undoManager: undo) }
        try await waitUntil { moment(store, b)?.time == Self.start.addingTimeInterval(10 * 3600 + 30 * 60) }
        #expect(store.snapshot?.temporal.clockParameters(for: b)?.estimatedCaptureTime != nil)
        // ⌘Z takes back the time first, then the move.
        undo.undo()
        try await waitUntil { moment(store, b)?.time == Self.start.addingTimeInterval(10 * 3600 + 10 * 60) }
        undo.undo()
        try await waitUntil { moment(store, b)?.locationBasis == .embedded }
        #expect(abs((moment(store, b)?.coordinate?.longitude ?? 0) - 20.001) < 1e-9)
    }

    @Test func aPlaceChosenInTheMapsSearchTakesTheOnePhotoBeingMovedThere() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"]), d = try #require(f.ids["D"])
        // A result of the trip screen's one place search (`PlaceSearch`), as the map's field lists it.
        let found = PlaceSearchCandidate(id: "place:4", names: ["Synthetic square"], title: "Synthetic square", kind: .landmark,
            coordinate: try point(20.0022), importance: 50)
        // With no photo being moved, or with two, the map only goes there.
        #expect(!store.placeFromSearch(found, undoManager: undo))
        store.beginMapPlacing([c, d])
        #expect(!store.placeFromSearch(found, undoManager: undo))
        store.beginMapPlacing([c])
        undoing(undo) { #expect(store.placeFromSearch(found, undoManager: undo)) }
        try await waitUntil { moment(store, c)?.locationBasis == .humanAnchor }
        #expect(moment(store, c)?.manualAnchor?.placeName == "Synthetic square")
        #expect(abs((moment(store, c)?.coordinate?.longitude ?? 0) - 20.0022) < 1e-9)
        undo.undo()
        try await waitUntil { moment(store, c)?.locationBasis == .embedded }
    }

    @Test func aPlaceStopsNameIsSearchedByTheTripScreensPlaceSearch() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        // The trip's own names answer the 위치 field through the same search as the map's field: a landmark
        // visit of the trip, found by its name, stands where the visit was.
        let spot = try point(20.0015)
        let photos = try ["B", "C"].map { try #require(f.ids[$0]) }
        let place = PlaceSearchCandidate(id: "visit:synthetic", names: ["Synthetic gate"], title: "Synthetic gate", kind: .visit,
            coordinate: spot, importance: 60, photoIDs: photos)
        let search = store.placeSearch(tripPlaces: [place], region: nil)
        let response = try await search.results(for: PlaceSearchQuery("synthetic", context: PlaceSearchContext(viewCenter: spot)))
        #expect(response.results.first?.place.id == "visit:synthetic")
        // Typed text with nothing matching still offers the point itself, under that name.
        let candidates = await store.placeStopCandidates("zzqx", near: spot, byFlight: false)
        #expect(candidates.last?.origin == .mapPoint && candidates.last?.name == "zzqx")
    }

    @Test func deleteTakesThePickedPhotoBackToItsOwnPlace() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"])
        store.beginMapPlacing([c])
        // Moved where the route passed at about its own time: no question follows.
        undoing(undo) { store.movePhotosOnMap([c: try! point(20.0021)], undoManager: undo) }
        try await waitUntil { moment(store, c)?.locationBasis == .humanAnchor }
        #expect(store.inPlaceEdits.followUp == nil)
        undoing(undo) { store.restorePickedPhotosOnMap(undoManager: undo) }
        #expect(undo.undoActionName == "원래 위치로")
        try await waitUntil { moment(store, c)?.locationBasis == .embedded }
        undo.undo()
        try await waitUntil { moment(store, c)?.locationBasis == .humanAnchor }
        // Delete right after a move of a photo without a place, before the library has it: still taken back.
        let b = try #require(f.ids["B"])
        store.beginMapPlacing([b])
        undoing(undo) { store.movePhotosOnMap([b: try! point(20.0011)], undoManager: undo) }
        undoing(undo) { store.restorePickedPhotosOnMap(undoManager: undo) }
        #expect(undo.undoActionName == "원래 위치로" && store.status != "이미 원래 위치에 있습니다")
        try await Task.sleep(for: .milliseconds(300))
        try await waitUntil { store.mapPlacing.placed.isEmpty && moment(store, b)?.locationBasis == .embedded }
    }

    @Test func photosDroppedOnTheMapStandWhereTheyWereLetGo() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let n = try #require(f.ids["N"])
        var accepted = false
        undoing(undo) { accepted = store.dropPhotosOnMap([n, UUID()], at: try! point(20.0016), undoManager: undo) }
        #expect(accepted && !store.mapPlacing.isActive)
        try await waitUntil { moment(store, n)?.coordinate != nil }
        #expect(abs((moment(store, n)?.coordinate?.longitude ?? 0) - 20.0016) < 1e-9 && moment(store, n)?.locationBasis == .humanAnchor)
        #expect(!store.dropPhotosOnMap([UUID()], at: try point(20), undoManager: undo))
    }

    // MARK: The arrow keys

    /// Stands in for the day map: a point on screen is 0.00001° east, so 2 points are 0.00002°.
    private func convertOnStubMap(_ store: ArchiveStore) {
        store.mapPlacing.convert = { [weak store] id, offset in
            guard let store, let base = store.mapPlacing.placed[id] ?? store.tripWorkspace?.photos.first(where: { $0.id == id })?.coordinate else { return nil }
            return try? GeoCoordinate(latitude: base.latitude - offset.height * 1e-5, longitude: base.longitude + offset.width * 1e-5)
        }
    }
    private func longitude(_ store: ArchiveStore, _ id: UUID) -> Double { moment(store, id)?.coordinate?.longitude ?? 0 }
    private static let right = CGSize(width: 2, height: 0)

    @Test func aBurstOfArrowKeysIsOneUndoStepOnThePhotoItMoved() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"])
        store.beginMapPlacing([b]); convertOnStubMap(store)
        // Each key is an event of its own; only the first registers the burst's undo step.
        undoing(undo) { store.nudgePickedPhotosOnMap(Self.right, undoManager: undo) }
        store.nudgePickedPhotosOnMap(Self.right, undoManager: undo)
        store.nudgePickedPhotosOnMap(Self.right, undoManager: undo)
        #expect(store.mapPlacing.nudge(for: [b]) == CGSize(width: 4, height: 0))
        try await waitUntil { abs(longitude(store, b) - 20.00106) < 1e-9 && store.mapPlacing.nudgeIDs.isEmpty }
        #expect(moment(store, b)?.locationBasis == .humanAnchor && undo.undoActionName == "위치 옮기기")
        undo.undo()
        try await waitUntil { moment(store, b)?.locationBasis == .embedded }
        #expect(abs(longitude(store, b) - 20.001) < 1e-9 && !undo.canUndo)
    }

    @Test func deleteOrAnotherPickBeforeTheKeysRestEndsWhereTheOwnerLeftIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"]), d = try #require(f.ids["D"])
        store.beginMapPlacing([c, d]); convertOnStubMap(store)
        // Arrows on C, then Delete at once: C ends at its own GPS, and the burst never comes back.
        undoing(undo) { store.nudgePickedPhotosOnMap(Self.right, undoManager: undo) }
        store.nudgePickedPhotosOnMap(Self.right, undoManager: undo)
        undoing(undo) { store.restorePickedPhotosOnMap(undoManager: undo) }
        #expect(undo.undoActionName == "원래 위치로")
        try await waitUntil { moment(store, c)?.locationBasis == .embedded }
        try await Task.sleep(for: .milliseconds(900))
        #expect(moment(store, c)?.locationBasis == .embedded && abs(longitude(store, c) - 20.002) < 1e-9)
        // ⌘Z takes back Delete, to where the keys had moved C.
        undo.undo()
        try await waitUntil { moment(store, c)?.locationBasis == .humanAnchor }
        #expect(abs(longitude(store, c) - 20.00204) < 1e-9)
        // Arrows on C, then a click on D: the keys' move stays C's, and D does not move.
        undoing(undo) { store.nudgePickedPhotosOnMap(Self.right, undoManager: undo) }
        store.nudgePickedPhotosOnMap(Self.right, undoManager: undo)
        store.pickPhotosOnMap([d])
        try await waitUntil { abs(longitude(store, c) - 20.00208) < 1e-9 }
        try await Task.sleep(for: .milliseconds(900))
        #expect(moment(store, d)?.locationBasis == .embedded && abs(longitude(store, d) - 20.003) < 1e-9)
        #expect(abs(longitude(store, c) - 20.00208) < 1e-9)
    }

    @Test func undoWhileTheKeysStillMoveTakesTheWholeBurstBack() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let d = try #require(f.ids["D"])
        store.beginMapPlacing([d]); convertOnStubMap(store)
        undoing(undo) { store.nudgePickedPhotosOnMap(Self.right, undoManager: undo) }
        store.nudgePickedPhotosOnMap(Self.right, undoManager: undo)
        undo.undo()
        #expect(store.mapPlacing.nudge(for: [d]) == .zero)
        try await Task.sleep(for: .milliseconds(900))
        try await waitUntil { store.inPlaceEdits.followUp == nil && moment(store, d)?.locationBasis == .embedded }
        #expect(abs(longitude(store, d) - 20.003) < 1e-9)
    }

    @Test func aNameTheOwnerGaveStaysOverAShortMoveAndNotAFarOne() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"])
        store.beginMapPlacing([b]); convertOnStubMap(store)
        undoing(undo) { store.movePhotosOnMap([b: try! point(20.0012)], placeName: "Synthetic cafe", undoManager: undo) }
        try await waitUntil { moment(store, b)?.manualAnchor?.placeName == "Synthetic cafe" }
        // One arrow key to fine-tune it keeps the name.
        undoing(undo) { store.nudgePickedPhotosOnMap(Self.right, undoManager: undo) }
        try await waitUntil { abs(longitude(store, b) - 20.00122) < 1e-9 && store.mapPlacing.nudgeIDs.isEmpty }
        #expect(moment(store, b)?.manualAnchor?.placeName == "Synthetic cafe")
        // About 380 m east is another place: the name stays behind.
        undoing(undo) { store.movePhotosOnMap([b: try! point(20.0047)], undoManager: undo) }
        try await waitUntil { abs(longitude(store, b) - 20.0047) < 1e-9 }
        #expect(moment(store, b)?.manualAnchor?.placeName.isEmpty == true)
    }

    /// A lit move's end photo is dragged with no mode on: the same one undo step, its pin held where it
    /// was let go of until the library has it there, and nothing of the mode started.
    @Test func anEndPinDraggedWithNoModeOnMovesThePhotoAsOneUndoStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let c = try #require(f.ids["C"])
        undoing(undo) { store.movePhotosOnMap([c: try! point(20.0025)], asksTime: false, undoManager: undo) }
        #expect(undo.undoActionName == "위치 옮기기" && !store.mapPlacing.isActive && store.mapPlacing.placed[c] != nil)
        try await waitUntil { moment(store, c)?.locationBasis == .humanAnchor && store.mapPlacing.placed[c] == nil }
        #expect(abs(longitude(store, c) - 20.0025) < 1e-9 && store.mapPlacing.movedCount == 0)
        undo.undo()
        try await waitUntil { moment(store, c)?.locationBasis == .embedded }
        #expect(abs(longitude(store, c) - 20.002) < 1e-9)
    }

    /// A move's ends are the last usable photo at or before it leaves and the first usable one at or
    /// after it arrives; with none before, the first after it starts it, and the end is another photo.
    @Test func aMovesEndPhotosAreTheUsablePhotosAroundItsTimes() {
        let ids = (0..<5).map { _ in UUID() }
        let timed = ids.enumerated().map { (id: $1, time: Self.start.addingTimeInterval(Double($0) * 600)) }
        let all: (UUID) -> Bool = { _ in true }
        let leave = Self.start.addingTimeInterval(700), arrive = Self.start.addingTimeInterval(1500)
        #expect(ArchiveStore.hopEnds(timed, start: leave, end: arrive, usable: all) == (ids[1], ids[3]))
        #expect(ArchiveStore.hopEnds(timed, start: leave, end: arrive, usable: { $0 != ids[1] && $0 != ids[3] }) == (ids[0], ids[4]))
        #expect(ArchiveStore.hopEnds(timed, start: Self.start.addingTimeInterval(-60), end: arrive, usable: all) == (ids[0], ids[3]))
        #expect(ArchiveStore.hopEnds(timed, start: leave, end: Self.start.addingTimeInterval(9000), usable: all) == (ids[1], nil))
        #expect(ArchiveStore.hopEnds([], start: leave, end: arrive, usable: all) == (nil, nil))
    }
}
