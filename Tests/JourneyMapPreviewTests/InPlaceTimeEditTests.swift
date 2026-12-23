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

/// 시간 바꾸기 in place: a typed time is saved at once as one undo step, the follow-up questions come
/// after it, accepting one is its own step, and an edit is accepted while a 동선 계산 runs. Synthetic
/// photos only.
@Suite(.serialized) @MainActor struct InPlaceTimeEditTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private struct Fixture { let store: ArchiveStore; let session: LibrarySession; let ids: [String: UUID]; let root: URL }
    private struct Extra { let name: String; let minute: Int; let longitude: Double; let camera: String; var inTrip = true }

    private func photo(_ folder: URL, _ name: String, minute: Int, longitude: Double?, camera: String = "Synthetic camera") throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: String(format: "2026:06:14 10:%02d:00", minute),
                                             "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: camera]]
        if let longitude {
            metadata[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]
        }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func fixture(_ extras: [Extra] = []) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-inplace-time-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try photo(folder, "A.jpg", minute: 0, longitude: 20)
        try photo(folder, "B.jpg", minute: 10, longitude: 20.001)
        try photo(folder, "C.jpg", minute: 20, longitude: 20.002)
        try photo(folder, "D.jpg", minute: 30, longitude: 20.003, camera: "Another camera")
        for extra in extras { try photo(folder, extra.name + ".jpg", minute: extra.minute, longitude: extra.longitude, camera: extra.camera) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let outside = Set(extras.filter { !$0.inTrip }.map { $0.name + ".jpg" })
        let trip = try await session.saveTrip(title: "여행", start: Self.start, end: Self.start.addingTimeInterval(86400 - 1), timeZoneID: "UTC",
            photoIDs: photos.filter { !outside.contains($0.filename) }.map(\.id), evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let ids = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename.replacingOccurrences(of: ".jpg", with: ""), $0.id) })
        return Fixture(store: store, session: session, ids: ids, root: root)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The condition did not come true in time", sourceLocation: sourceLocation)
    }
    private func moment(_ store: ArchiveStore, _ id: UUID?) -> TripPhotoMoment? { store.tripWorkspace?.photos.first { $0.id == id } }
    private func position(_ store: ArchiveStore, _ id: UUID) -> PhotoMapPosition? {
        store.photo(id).flatMap { store.snapshot?.temporal.mapPosition(for: $0) }
    }
    private func time(_ store: ArchiveStore, _ id: UUID?) -> Date? { store.tripWorkspace?.photos.first { $0.id == id }?.time }
    private func minute(_ value: Double) -> Date { Self.start.addingTimeInterval(10 * 3600 + value * 60) }
    private func undoing(_ undo: UndoManager, _ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }

    @Test func aTypedTimeMovesThePhotoAndTheCameraOfferUnwindsInOrder() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let b = try #require(f.ids["B"])
        undoing(undo) { store.changeCaptureTime(of: b, to: minute(15), zoneID: "UTC", undoManager: undo) }
        #expect(undo.undoActionName == "시간 바꾸기")
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        #expect(time(store, b) == minute(15))
        #expect(store.snapshot?.temporal.clockParameters(for: b)?.reportedCaptureTime == minute(15))
        #expect(store.selectedPhotoID == b)
        // A and C share B's camera and folder; D is another camera. B's own GPS lies near its new slot, so
        // only the camera is asked about.
        let offer = try #require(store.inPlaceEdits.followUp)
        #expect(offer.site == .photo(b) && offer.question == "같은 카메라 사진 2장도 5분 늦출까요?" && offer.recommendsAccept)
        undoing(undo) { store.inPlaceEdits.answer(accept: true, undoManager: undo) }
        #expect(store.inPlaceEdits.followUp == nil && undo.undoActionName == "같은 카메라 시간 바꾸기")
        try await waitUntil { time(store, f.ids["A"]) == minute(5) }
        #expect(time(store, f.ids["C"]) == minute(25) && time(store, f.ids["D"]) == minute(30))
        // ⌘Z takes the follow-up back first, then the typed time.
        undo.undo()
        try await waitUntil { time(store, f.ids["A"]) == minute(0) }
        #expect(time(store, b) == minute(15) && time(store, f.ids["C"]) == minute(20))
        undo.undo()
        try await waitUntil { time(store, b) == minute(10) }
        #expect(store.snapshot?.temporal.clockParameters(for: b) == nil)
        // ⇧⌘Z brings it back.
        undo.redo()
        try await waitUntil { time(store, b) == minute(15) }
        #expect(store.inPlaceEdits.followUp == nil)
    }

    @Test func aGroupStartShiftsEveryPhotoAndAnEditDuringARunIsTaken() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        // Work holding the library's task line, as a 동선 계산 does.
        store.perform(blocksWindow: false) { try await Task.sleep(for: .milliseconds(600)) }
        #expect(store.isBusy)
        let group = try [#require(f.ids["A"]), #require(f.ids["B"])]
        undoing(undo) { store.shiftCaptureTimes(of: group, from: minute(0), to: minute(-60), undoManager: undo) }
        try await waitUntil { time(store, group[1]) == minute(-50) }
        #expect(time(store, group[0]) == minute(-60))
        // Shifted clocks stay camera clocks, read with the offset.
        #expect(store.snapshot?.temporal.clockParameters(for: group[0])?.offsetSeconds == -3600)
        #expect(store.snapshot?.temporal.clockParameters(for: group[0])?.reportedCaptureTime == nil)
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        #expect(store.inPlaceEdits.followUp?.question == "같은 카메라 사진 1장도 1시간 앞당길까요?")
        #expect(store.inPlaceEdits.followUp?.declineTitle == "이 묶음만")
        // Choosing another photo answers it with 그대로.
        store.selectedPhotoID = f.ids["D"]
        #expect(store.inPlaceEdits.followUp == nil)
        undo.undo()
        try await waitUntil { time(store, group[0]) == minute(0) }
        #expect(time(store, group[1]) == minute(10))
    }

    @Test func anEstimatedPlaceIsOfferedToFollowItsNewTime() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let d = try #require(f.ids["D"])
        // D was placed by an estimate the owner accepted; typed to 10:05 it belongs between A and C's
        // neighbours, far from where it stands.
        let anchor = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10.05, longitude: 20.05), radiusMeters: nil,
            reason: "Synthetic estimate", originalSHA256: nil, estimated: true)
        undoing(undo) { store.setPhotoPlaces([d: PhotoPlaceSetting(anchor: anchor)], name: "위치 옮기기", undoManager: undo) }
        try await waitUntil { store.tripWorkspace?.photos.first { $0.id == d }?.manualAnchor?.isEstimate == true }
        undoing(undo) { store.changeCaptureTime(of: d, to: minute(5), zoneID: "UTC", undoManager: undo) }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let offer = try #require(store.inPlaceEdits.followUp)
        #expect(offer.question == "위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요?" && offer.acceptTitle == "맞추기" && offer.recommendsAccept)
        undoing(undo) { store.inPlaceEdits.answer(accept: true, undoManager: undo) }
        try await waitUntil { store.tripWorkspace?.photos.first { $0.id == d }?.coordinate.map { abs($0.latitude - 10) < 1e-6 } == true }
        let placed = try #require(store.tripWorkspace?.photos.first { $0.id == d })
        // Halfway between A (0) and B (0.001) at 10:05, and still an estimate.
        #expect(abs((placed.coordinate?.longitude ?? 0) - 20.0005) < 1e-6 && placed.manualAnchor?.isEstimate == true)
        undo.undo()
        try await waitUntil { store.tripWorkspace?.photos.first { $0.id == d }?.coordinate?.latitude == 10.05 }
        #expect(time(store, d) == minute(5))
    }

    @Test func aPlaceOfItsOwnKeepsThePhotoWhereItIsByDefault() async throws {
        // E's own GPS lies about 2 km from where the traveller was at 10:05.
        let f = try await fixture([Extra(name: "E", minute: 40, longitude: 20.02, camera: "Third camera")])
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let e = try #require(f.ids["E"])
        undoing(undo) { store.changeCaptureTime(of: e, to: minute(5), zoneID: "UTC", undoManager: undo) }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let gps = try #require(store.inPlaceEdits.followUp)
        #expect(gps.acceptTitle == "맞추기" && gps.declineTitle == "그대로" && !gps.recommendsAccept)
        store.inPlaceEdits.answer(accept: false, undoManager: undo)
        // A place the owner picked, about 2 km off, is evidence the same way: 그대로 comes first.
        let d = try #require(f.ids["D"])
        let pin = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10.02, longitude: 20.0005), radiusMeters: nil,
            reason: "Synthetic owner pin", originalSHA256: nil)
        undoing(undo) { store.setPhotoPlaces([d: PhotoPlaceSetting(anchor: pin)], name: "위치 옮기기", undoManager: undo) }
        try await waitUntil { moment(store, d)?.locationBasis == .humanAnchor }
        undoing(undo) { store.changeCaptureTime(of: d, to: minute(5), zoneID: "UTC", undoManager: undo) }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let owner = try #require(store.inPlaceEdits.followUp)
        #expect(owner.question == "위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요?" && !owner.recommendsAccept)
    }

    @Test func undoingATimeBringsBackTheEstimateMadeForIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let d = try #require(f.ids["D"])
        // D stands where a reviewed estimate for its camera time put it.
        let estimate = LocationEstimate(coordinate: try GeoCoordinate(latitude: 10.001, longitude: 20.003), kind: .interpolated, sourceID: UUID(),
            evidencePointIDs: [], radiusMeters: 30, method: "synthetic", assumptions: nil)
        let reviewed = PhotoLocationRevision(id: UUID(), photoID: d, estimate: estimate, correctedTime: minute(30), clockRevisionID: nil,
            createdAt: Date(), reason: "Synthetic review", supersedesID: nil)
        try await f.session.setPhotoPlaces([d: PhotoPlaceSetting(revision: reviewed)], reason: "Synthetic review")
        store.snapshot = try await f.session.snapshot()
        store.tripWorkspace = try await f.session.tripWorkspace(tripID: try #require(store.selectedTripID))
        #expect(position(store, d)?.basis == .reviewedEstimate && moment(store, d)?.locationBasis == .reviewedEstimate)
        undoing(undo) { store.changeCaptureTime(of: d, to: minute(5), zoneID: "UTC", undoManager: undo) }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        // The estimate no longer holds for the new time, and the question says so, 맞추기 first.
        #expect(position(store, d)?.basis == .embedded)
        let offer = try #require(store.inPlaceEdits.followUp)
        #expect(offer.acceptTitle == "맞추기" && offer.recommendsAccept)
        undo.undo()
        // Waits for both the place and the time, which are not refreshed in one step.
        try await waitUntil { position(store, d)?.basis == .reviewedEstimate && time(store, d) == minute(30) }
        #expect(time(store, d) == minute(30) && position(store, d)?.coordinate?.latitude == 10.001)
        #expect(store.inPlaceEdits.followUp == nil)
    }

    @Test func undoingAPlaceUnderANameBringsBackTheRouteAndTheName() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let d = try #require(f.ids["D"])
        // The route goes by the owner's pin; a name without a pin stands over it.
        let pin = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10.02, longitude: 20.003), radiusMeters: nil,
            reason: "Synthetic owner pin", originalSHA256: nil)
        let name = try ManualPhotoAnchor(placeName: "광장", coordinate: nil, radiusMeters: nil, reason: "Synthetic name", originalSHA256: nil)
        try await f.session.setPhotoPlaces([d: PhotoPlaceSetting(anchor: pin)], reason: "Synthetic pin")
        try await f.session.setPhotoPlaces([d: PhotoPlaceSetting(anchor: name)], reason: "Synthetic name")
        store.snapshot = try await f.session.snapshot()
        store.tripWorkspace = try await f.session.tripWorkspace(tripID: try #require(store.selectedTripID))
        #expect(position(store, d)?.coordinate?.latitude == 10.02)
        let slot = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10, longitude: 20.0005), radiusMeters: nil,
            reason: "Synthetic estimate", originalSHA256: nil, estimated: true)
        undoing(undo) { store.setPhotoPlaces([d: PhotoPlaceSetting(anchor: slot)], name: "위치 맞추기", undoManager: undo) }
        try await waitUntil { position(store, d)?.coordinate?.latitude == 10 }
        undo.undo()
        try await waitUntil { store.snapshot?.temporal.locationRevision(for: d)?.manualAnchor?.placeName == "광장" }
        #expect(store.snapshot?.temporal.locationRevision(for: d)?.placeAssociationOnly == true)
        #expect(position(store, d)?.coordinate?.latitude == 10.02 && position(store, d)?.basis == .humanAnchor)
    }

    @Test func aZoneQuestionStaysWithinTheTrip() async throws {
        // F shares A's camera and folder but belongs to no open trip.
        let f = try await fixture([Extra(name: "F", minute: 50, longitude: 20.004, camera: "Synthetic camera", inTrip: false)])
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(f.ids["A"])
        undoing(undo) { store.changeClockZone(of: a, to: "Asia/Seoul", undoManager: undo) }
        try await waitUntil { store.inPlaceEdits.followUp != nil }
        let offer = try #require(store.inPlaceEdits.followUp)
        #expect(offer.site == .inspector(a) && offer.question.hasPrefix("같은 카메라 사진 2장도 "))
    }

    @Test func anAcceptedEstimateReadsAndRoutesAsAnEstimate() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let d = try #require(f.ids["D"])
        let slot = try ManualPhotoAnchor(placeName: "", coordinate: try GeoCoordinate(latitude: 10, longitude: 20.0025), radiusMeters: nil,
            reason: "Synthetic estimate", originalSHA256: nil, estimated: true)
        try await f.session.setPhotoPlaces([d: PhotoPlaceSetting(anchor: slot)], reason: "Synthetic estimate")
        store.snapshot = try await f.session.snapshot()
        let workspace = try await f.session.tripWorkspace(tripID: try #require(store.selectedTripID))
        let placed = try #require(workspace.photos.first { $0.id == d })
        // Shown where the estimate puts it, never labelled as the owner's record.
        #expect(placed.coordinate?.longitude == 20.0025 && placed.locationBasis == .reviewedEstimate)
        #expect(placed.locationBasis.displayName != TripPhotoMoment.LocationBasis.humanAnchor.displayName)
        #expect(position(store, d)?.basis == .reviewedEstimate)
        // No route position for it: neither the estimate, as an owner's pin, nor the GPS it replaced.
        let snapshot = try #require(store.snapshot)
        let evidence = try #require(try PhotoLocationEvidence.make(trip: workspace.revision.trip, photos: snapshot.photos, temporal: snapshot.temporal))
        #expect(!evidence.points.contains { $0.recallPhotoID == d } && !evidence.points.contains { $0.origin == .humanPhotoPlace })
        #expect(evidence.points.count == 3)
    }

    @Test func aShiftIsSaidInTheOwnersWords() {
        #expect(RecallShiftText.text(7200) == "2시간 늦출까요")
        #expect(RecallShiftText.text(-1800) == "30분 앞당길까요")
        #expect(RecallShiftText.text(86400 + 3600 + 60) == "1일 1시간 1분 늦출까요")
        #expect(RecallShiftText.text(20) == "20초 늦출까요")
    }

    @Test func thePhotoLineSplitsAroundItsTime() {
        let pieces = RecallPhotoLine.pieces(place: "광장", time: "07:02", groupStart: "06:45", note: "직접 고친 시각")
        #expect(pieces.lead == "광장" && pieces.time == "07:02" && pieces.trail == "직접 고친 시각")
        let unknown = RecallPhotoLine.pieces(place: nil, time: nil, groupStart: "06:45", note: "추정 시각")
        #expect(unknown.time == "시각 미확인" && unknown.trail == "추정 시각")
        #expect(RecallPhotoLine.pieces(place: nil, time: "06:45", groupStart: "06:45", note: nil).time == nil)
    }
}
