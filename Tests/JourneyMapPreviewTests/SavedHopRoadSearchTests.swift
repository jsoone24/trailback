#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(MapKit)
import MapKit
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import Journey
@testable import JourneyCore

/// Choosing again, in a hop's row, the walk already saved for it searches for its road once more when
/// none is saved (an area added after the save), and does nothing once the road is there. Synthetic
/// photos and a synthetic road area only.
@Suite(.serialized) @MainActor struct SavedHopRoadSearchTests {
    private func photo(_ folder: URL, _ name: String, time: String, longitude: Double) throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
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

    /// A trip's day map opens with its hops planned and draws no road the Mac has not saved.
    @Test func aTripsDayOpensWithItsHopsPlannedAndNoRoadAsked() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-unapproved-trip-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:30:00", longitude: 0.02)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "묻지 않는 여행")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "승인 없음", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let directions = AppleRecallDirections()
        await directions.activate(session: session, workspace: try await session.tripWorkspace(tripID: trip.trip.id), generation: 0,
            pane: AppleRecallDirections.dayPane, intervals: [DateInterval(start: start, duration: 86400)])
        for _ in 0..<200 where directions.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(directions.plan?.requests.isEmpty == false)
        #expect(directions.lines.isEmpty)
    }

    /// A hop with only a saved mode offers no 자동 경로로 되돌리기 beside 모름으로 두기, which takes the mode back as
    /// one ⌘Z step under its own name and says so: ⌘Z saves the mode again, ⇧⌘Z takes it back again, and the
    /// move's history keeps every choice.
    @Test func leavingAHopUnknownIsOneUndoStepAndRedoTakesItBackAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-hop-revert-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:05:00", longitude: 0.002)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "되돌리기")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "걸어서", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        _ = try await session.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "도보", mode: .walking, reason: "직접 고름")
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        #expect(store.hopModeHistory(movementID: movement.id)?.current == .walking)
        #expect(store.hopRevert(movementID: movement.id, request: nil, start: movement.start, end: movement.end) == nil)
        // A mode, 기타 and 모름으로 두기 each say what ⌘Z takes back.
        #expect(ArchiveStore.hopModeActionName(.walking) == "이동 수단 변경" && ArchiveStore.hopModeActionName(.unknown) == "기타 이동 수단"
            && ArchiveStore.hopModeActionName(nil) == "모름으로 두기")
        func current() -> TravelMode? { store.hopModeHistory(movementID: movement.id)?.current }
        // The row shows the choice at once; the save behind it can wait for other library work when the whole
        // suite runs, so the wait is long and ends only once the save is done.
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<12000 where !done() || store.hopModeSaves.saving(movement.id) != nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        store.chooseHopMode(nil, movementID: movement.id, request: nil, undoManager: undo)
        undo.endUndoGrouping()
        #expect(undo.canUndo && undo.undoActionName == "모름으로 두기")
        // The line can be replaced by another message a moment later when the suite runs in parallel, so the
        // first time it says the move was left unknown is what counts.
        var sawStatus = false
        try await settle { if store.status == "이 이동을 모름으로 두었습니다" { sawStatus = true }; return current() == nil && sawStatus }
        #expect(current() == nil)
        #expect(sawStatus, "status line: \(store.status)")
        undo.undo()
        #expect(undo.canRedo && undo.redoActionName == "모름으로 두기" && !undo.canUndo)
        try await settle { current() == .walking }
        #expect(current() == .walking)
        undo.redo()
        #expect(undo.canUndo && !undo.canRedo)
        try await settle { current() == nil }
        #expect(current() == nil)
        // Every choice stays in the move's history: the walk, its revert, the walk again and the revert again.
        #expect(try await session.snapshot().trips.reviews.filter { $0.candidateID == movement.id }.count == 4)
    }

    @Test func choosingTheSavedWalkAgainFindsTheRoadOfAnAreaAddedLater() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-saved-hop-road-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:05:00", longitude: 0.002)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "다시 찾는 길")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "걸어서", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        // The walk is saved while the library keeps no road area, so no road is saved with it.
        _ = try await session.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "도보", mode: .walking, reason: "직접 고름")
        #expect(try await session.proposeOwnerRoad(tripID: tripID, movementID: movement.id) == nil)
        let area = root.appendingPathComponent("Area.osm")
        try Data(("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/>"
            + "<way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>").utf8).write(to: area)
        _ = try await session.importNetwork(at: area, origin: .synthetic)

        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        store.recallMapState = try await session.recallPresentation(tripID: tripID).map
        store.appleRecallDirections.load(try await session.prepareOnlineRecallRoadRouting(tripID: tripID))
        let request = try #require(store.appleRecallDirections.plan?.requests.first { $0.movementID == movement.id && $0.stageID == nil })
        #expect(request.humanSelectedMode && request.mode == .walking)
        // A saved walk alone is taken back by 모름으로 두기: the row offers no second item doing the same.
        #expect(store.hopRevert(movementID: movement.id, request: request, start: request.start, end: request.end) == nil)
        #expect(ArchiveStore.hopRevert(drawnRoute: false, savedMode: true) == nil)
        // Everything the owner set on the move goes back at once.
        #expect(ArchiveStore.hopRevert(drawnRoute: true, savedMode: true) == [.drawnRoute, .mode])
        #expect(ArchiveStore.hopRevert(drawnRoute: false, savedMode: false) == nil)
        #expect(ArchiveStore.hopRevert(drawnRoute: true, savedStages: true, savedMode: true) == [.drawnRoute, .stages, .mode])
        #expect(ArchiveStore.hopRevert(drawnRoute: false, savedStages: true, savedMode: false) == .stages)
        #expect(store.savedRoadMode(request) == nil && store.searchesRoadAgain(.walking, request))
        #expect(!store.searchesRoadAgain(.road, request))

        store.choosePlannedHopMode(.walking, request: request)
        for _ in 0..<400 where store.savedRoadMode(request) == nil { try await Task.sleep(for: .milliseconds(25)) }
        store.backgroundMatching.running?.cancel()
        #expect(store.savedRoadMode(request) == .walking)
        #expect(!store.searchesRoadAgain(.walking, request))
        let line = try #require(try await LibrarySession.open(at: root.appendingPathComponent("Test.journeylibrary"))
            .recallPresentation(tripID: tripID).map.map.layers.first { $0.movementID == movement.id && $0.roadProposalID != nil })
        #expect(line.roadMode == .walking && line.geometry.count >= 2)
        // The mode itself was not saved again: the hop keeps the one review the owner made.
        #expect(store.hopModeHistory(movementID: movement.id)?.current == .walking)
        #expect(try await session.snapshot().trips.reviews.filter { $0.candidateID == movement.id }.count == 1)
    }

    /// A drive saved while another 동선 계산 ran, whose road search was then dropped, gets its road on the
    /// next open of the trip, after the matching still running there.
    @Test func openingATripFindsTheRoadOfAModeSavedWithoutIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-missing-owner-road-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:05:00", longitude: 0.002)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "다음에 찾는 길")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let area = root.appendingPathComponent("Area.osm")
        try Data(("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/>"
            + "<way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>").utf8).write(to: area)
        _ = try await session.importNetwork(at: area, origin: .synthetic)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "차로", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        // The drive is saved; its road search never ran.
        _ = try await session.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        #expect(try await session.movesMissingOwnerRoad(tripID: tripID) == [movement.id])

        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        // Other matching is still running when the trip opens: the search waits for it, not in its place.
        let running = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(200)) }
        store.backgroundMatching.running = running
        store.followMissingOwnerRoads(tripID: tripID)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.backgroundMatching.running == running && !running.isCancelled)
        store.backgroundMatching.running = nil
        await running.value
        for _ in 0..<400 where !store.ownerRoadSearches.contains(movement.id) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(store.ownerRoadSearches.contains(movement.id))
        #expect(try await session.movesMissingOwnerRoad(tripID: tripID).isEmpty)
        let line = try #require(try await session.recallPresentation(tripID: tripID).map.map.layers
            .first { $0.movementID == movement.id && $0.roadProposalID != nil })
        #expect(line.roadMode == .driving && line.ownerChoseMode)
    }
    /// A planned walk, drive or ride the app only guessed from its speed and has no road saved for shows no
    /// mode in its row: the map draws no road for it, so the row says "?" as the line does. For a flight or a
    /// ferry the guess still shows.
    @Test func anUnsavedRoadGuessWithoutASavedRoadShowsNoMode() throws {
        func request(_ mode: TravelMode) throws -> RecallOnlineRoadPlan.Request {
            let start = Date(timeIntervalSince1970: 1_781_395_200)
            return RecallOnlineRoadPlan.Request(id: "r-\(mode.rawValue)", movementID: UUID(), stageID: nil, mode: mode,
                points: [RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: 0, longitude: 0), time: start, basis: .sourceObservation),
                    RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: 0, longitude: 0.09), time: start.addingTimeInterval(900), basis: .sourceObservation)],
                exclusions: [], humanSelectedMode: false, start: start, end: start.addingTimeInterval(900))
        }
        let off = AppleRecallDirections()
        for mode in [TravelMode.road, .walking, .cycling] { #expect(off.rowGuess(try request(mode)) == nil) }
        #expect(off.rowGuess(try request(.flight)) == .flight)
        #expect(off.rowGuess(try request(.unknown)) == nil)
    }
    /// A hop the app guessed as a walk says "?" beside a faint line while the map draws
    /// nothing over it, and "walk" beside a dashed line once a road is drawn for it: the row says what the
    /// map draws. A hop the plan left open follows the same rule for its guess.
    @Test func aGuessedHopsRowSaysWhatTheMapDraws() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-guessed-hop-row-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:05:00", longitude: 0.002)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "추정한 걸음")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "걸어서", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC",
            photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        func row(_ request: RecallOnlineRoadPlan.Request) -> (mode: TravelMode, look: RecallHopLook) {
            // As the row reads a planned hop: the mode of the road saved and drawn, else the guess.
            let drawn = store.savedRoadMode(request)
            return ArchiveStore.hopRow(current: drawn, drawn: drawn, shown: store.drawnHop(movementID: request.movementID, start: request.start, end: request.end),
                guess: store.appleRecallDirections.rowGuess(request), unconnected: false)
        }
        store.recallMapState = try await session.recallPresentation(tripID: tripID).map
        store.appleRecallDirections.load(try await session.prepareOnlineRecallRoadRouting(tripID: tripID))
        let request = try #require(store.appleRecallDirections.plan?.requests.first { $0.movementID == movement.id && $0.stageID == nil })
        #expect(!request.humanSelectedMode && request.mode == .walking)
        let bare = row(request)
        #expect(bare.mode == .unknown && bare.look == .unknown)
        // A hop the plan left open: its guess from the move's alternatives gives way to "?" too.
        #expect(store.appleRecallDirections.rowGuess(.walking) == nil && store.appleRecallDirections.rowGuess(.flight) == .flight)

        let area = root.appendingPathComponent("Area.osm")
        try Data(("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/>"
            + "<way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>").utf8).write(to: area)
        let network = try await session.importNetwork(at: area, origin: .synthetic)
        try await session.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: network.id, mode: .walking)
        store.recallMapState = try await session.recallPresentation(tripID: tripID).map
        store.appleRecallDirections.load(try await session.prepareOnlineRecallRoadRouting(tripID: tripID))
        let planned = try #require(store.appleRecallDirections.plan?.requests.first { $0.movementID == movement.id && $0.stageID == nil })
        let drawn = row(planned)
        #expect(drawn.mode == .walking && drawn.look == .inferred)
    }
}
