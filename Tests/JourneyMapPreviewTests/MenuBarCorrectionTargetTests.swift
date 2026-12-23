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

/// What the 여행 menu's 선택한 이동 and 선택한 사진 items act on: a hop clicked on the map stays the
/// selected hop after its row's light fades, and a photo picked with others takes them along.
/// Synthetic values only.
@MainActor @Suite struct MenuBarCorrectionTargetTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)

    private func request(_ id: String, movementID: UUID, stageID: UUID? = nil) throws -> RecallOnlineRoadPlan.Request {
        let points = try [0.0, 0.01].enumerated().map { index, step in
            RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: 10, longitude: 20 + step),
                time: Self.start.addingTimeInterval(Double(index) * 600), basis: .sourceObservation)
        }
        return RecallOnlineRoadPlan.Request(id: id, movementID: movementID, stageID: stageID, mode: .road, points: points,
            exclusions: [], humanSelectedMode: false, start: Self.start, end: Self.start.addingTimeInterval(600))
    }

    @Test func aHopRowNamesItsMoveStageAndKind() throws {
        let move = UUID(), stage = UUID()
        let plain = try request("r1", movementID: move), staged = try request("r2", movementID: move, stageID: stage)
        let requests = [plain, staged]

        let hop = try #require(RecallSelectedHop(row: "hop:r1@day-1", requests: requests))
        #expect(hop.movementID == move && hop.day == "day-1" && hop.stageID == nil && hop.keepsModeInReview)
        let stageHop = try #require(RecallSelectedHop(row: "hop:r2@day-1", requests: requests))
        #expect(stageHop.stageID == stage && !stageHop.keepsModeInReview)

        // A move the plan leaves out is named by its id alone.
        let open = UUID()
        let openHop = try #require(RecallSelectedHop(row: "hop:open:\(open.uuidString)@day-3", requests: []))
        #expect(openHop.movementID == open && openHop.keepsModeInReview && openHop.request(in: requests) == nil)

        // Photo rows, unknown requests and broken keys select no hop.
        #expect(RecallSelectedHop(row: "group-7", requests: requests) == nil)
        #expect(RecallSelectedHop(row: "hop:gone@day-1", requests: requests) == nil)
        #expect(RecallSelectedHop(row: "hop:r1", requests: requests) == nil)
        #expect(RecallSelectedHop(row: "hop:open:not-a-uuid@day-1", requests: []) == nil)
    }

    @Test func theSelectionOutlivesItsRequestBeingMadeAgain() throws {
        let move = UUID()
        let hop = try #require(RecallSelectedHop(row: "hop:old@day-1", requests: [try request("old", movementID: move)]))
        // Saving a mode makes the hop's request again under another key: the selection finds the new one.
        let remade = try request("new", movementID: move)
        #expect(hop.request(in: [try request("other", movementID: UUID()), remade])?.id == "new")
        // A stage of the same move is another hop.
        #expect(hop.request(in: [try request("stage", movementID: move, stageID: UUID())]) == nil)
    }

    @Test func aLitHopStaysSelectedAfterItsLightFades() async throws {
        let state = RecallItineraryState()
        let move = UUID()
        let requests = [try request("r1", movementID: move)]
        state.resolveHop = { RecallSelectedHop(row: $0, requests: requests) }
        state.light("hop:r1@day-1")
        #expect(state.litRow == "hop:r1@day-1" && state.selectedHop?.movementID == move)
        for _ in 0..<80 where state.litRow != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(state.litRow == nil && state.selectedHop?.movementID == move)
        // A photo group lit by the map is no hop: the hop is no longer selected.
        state.light("group-2")
        #expect(state.selectedHop == nil)
    }

    @Test func choosingAPhotoEndsTheHopSelection() throws {
        let store = ArchiveStore()
        store.itinerary.selectedHop = RecallSelectedHop(row: "hop:open:\(UUID().uuidString)@day-1", requests: [])
        #expect(store.itinerary.selectedHop != nil)
        store.selectedPhotoID = nil
        #expect(store.itinerary.selectedHop != nil)
        store.selectedPhotoID = UUID()
        #expect(store.itinerary.selectedHop == nil)
    }

    @Test func aSavedModeCanBeUndoneByNameOnItsOwnTripOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-hop-undo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "되돌리기")
        let trip = try await session.saveTrip(title: "빈 여행", start: Self.start, end: Self.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let store = ArchiveStore(), unchanged = UndoManager(), undo = UndoManager(), orphan = UndoManager()
        // With no trip open there is nothing an undo could save.
        orphan.groupsByEvent = false
        store.registerHopModeUndo(movementID: UUID(), before: nil, after: .road, previewID: nil, undoManager: orphan)
        #expect(!orphan.canUndo)

        store.session = session
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        #expect(store.tripWorkspace?.analysis != nil)
        // Choosing the mode already in force changes nothing and leaves nothing to undo.
        unchanged.groupsByEvent = false
        store.registerHopModeUndo(movementID: UUID(), before: .walking, after: .walking, previewID: nil, undoManager: unchanged)
        #expect(unchanged.groupingLevel == 0 && !unchanged.canUndo)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        store.registerHopModeUndo(movementID: UUID(), before: nil, after: .road, previewID: nil, undoManager: undo)
        undo.endUndoGrouping()
        #expect(undo.canUndo && undo.undoActionName == "이동 수단 변경")

        // With another trip open the undo is used up without saving anything or leaving a redo.
        store.selectedTripID = UUID()
        let status = store.status
        undo.undo()
        #expect(!undo.canRedo && store.status == status)
    }

    @Test func aPickedPhotoTakesTheOtherPickedOnesAlong() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(RecallPhotoMenuTarget.acting(selected: a, picked: [a, b]) == [a, b])
        #expect(RecallPhotoMenuTarget.acting(selected: c, picked: [a, b]) == [c])
        #expect(RecallPhotoMenuTarget.acting(selected: a, picked: []) == [a])
        #expect(RecallPhotoMenuTarget.prefix(1) == "" && RecallPhotoMenuTarget.prefix(3) == "사진 3장 ")
    }
}

extension MenuBarCorrectionTargetTests {
    private func photo(_ folder: URL, _ name: String, time: String, latitude: Double, longitude: Double) throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.4, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: time, "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A photo taken out works the trip out again and gives every move a new id: the hop kept selected and
    /// the move whose 기타 name is being typed follow the same move there, with the text typed so far.
    @Test func theSelectedHopAndTheNameBeingTypedFollowTheirMoveIntoANewAnalysis() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-hop-follow-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A→B, a stay at B, and B2→C→D.
        try photo(folder, "A.jpg", time: "2026:06:14 00:00:00", latitude: 0, longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:14 00:05:00", latitude: 0, longitude: 0.002)
        try photo(folder, "B2.jpg", time: "2026:06:14 00:45:00", latitude: 0, longitude: 0.002)
        try photo(folder, "C.jpg", time: "2026:06:14 00:50:00", latitude: 0.002, longitude: 0.002)
        try photo(folder, "D.jpg", time: "2026:06:14 00:55:00", latitude: 0, longitude: 0.00002)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "따라가기")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "하루", start: Self.start, end: Self.start.addingTimeInterval(86_400 - 1),
            timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let old = try await session.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        let moves = old.movements.filter { $0.kind == .movement }.sorted { $0.start < $1.start }
        try #require(moves.count == 2)

        let store = ArchiveStore()
        store.session = session
        store.selectedTripID = tripID
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        store.itinerary.selectedHop = RecallSelectedHop(row: "hop:open:\(moves[0].id.uuidString)@day-1", requests: [])
        store.itinerary.namingOther = moves[0].id
        store.itinerary.otherDraft = (moves[0].id, "케이블")

        // C taken out: the trip is saved, its analysis stale until worked out again; nothing moves yet.
        let c = try #require(photos.first { $0.filename == "C.jpg" }).id
        _ = try await session.saveTrip(id: tripID, title: trip.trip.title, start: trip.trip.start, end: trip.trip.end,
            timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs.filter { $0 != c }, evidenceSourceIDs: [])
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        #expect(store.tripWorkspace?.isAnalysisStale == true)
        #expect(store.itinerary.selectedHop?.movementID == moves[0].id && store.itinerary.namingOther == moves[0].id)
        let next = try await session.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let kept = try #require(next.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        #expect(kept.id != moves[0].id)
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        #expect(store.itinerary.selectedHop?.movementID == kept.id)
        #expect(store.itinerary.selectedHop?.row == "hop:open:\(kept.id.uuidString)@day-1")
        #expect(store.itinerary.namingOther == kept.id && store.itinerary.otherDraft?.movementID == kept.id
            && store.itinerary.otherDraft?.text == "케이블")
        // Closing the field lets its text go.
        store.itinerary.namingOther = nil
        #expect(store.itinerary.otherDraft == nil)
    }
}
