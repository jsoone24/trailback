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

/// "묶음 합치기" of a photo into a hotel block, through the store's block edit as the itinerary runs it:
/// the photo takes the block's place in the same undo step, and one ⌘Z gives back the grouping, the
/// place and the question asked under the block (이어서 묻기). Synthetic photos only; only the last test leaves the trip selected, so only it
/// works the route out again.
@Suite(.serialized) @MainActor struct BlockPlaceUndoTests {
    private struct Fixture {
        let store: ArchiveStore; let session: LibrarySession; let day: TripRecallDay; let root: URL; let tripID: UUID
        let hotel: [UUID]; let stray: UUID
    }
    private func photo(_ folder: URL, _ name: String, time: String, latitude: Double?, longitude: Double?) throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.4, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: time, "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"]]
        if let latitude, let longitude {
            metadata[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]
        }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }
    /// `strayGPS`: the stray photo has its bad fix; without it, it has no position at all.
    private func fixture(strayGPS: Bool = true, strayLongitude: Double = 0.0181) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-block-place-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Ten photos at a hotel within 30 m of its middle, then one 900 m away (a bad fix) ten minutes on.
        let offsets: [(Double, Double)] = [(0, 0), (0.0001, 0), (0, 0.0001), (0.0001, 0.0001), (0.0002, 0),
                                           (0, 0.0002), (0.00015, 0.00005), (0.00005, 0.00015), (0.0001, 0.0002), (0.0002, 0.0001)]
        for (index, offset) in offsets.enumerated() {
            try photo(folder, String(format: "H%02d.jpg", index), time: String(format: "2026:06:14 10:%02d:00", index * 3),
                      latitude: 0.01 + offset.0, longitude: 0.01 + offset.1)
        }
        try photo(folder, "S.jpg", time: "2026:06:14 10:40:00", latitude: strayGPS ? 0.01 : nil, longitude: strayGPS ? strayLongitude : nil)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "호텔")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos.sorted { $0.filename < $1.filename }
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(86_400 - 1), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        // The trip's route as the app has it when the owner edits its blocks: the map and the block's place
        // read the analysis' photo readings.
        _ = try await session.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let day = try #require(try TripRecallDay.days(for: trip.trip).first)
        return Fixture(store: store, session: session, day: day, root: root, tripID: trip.trip.id, hotel: Array(photos.prefix(10).map(\.id)), stray: photos[10].id)
    }
    private func waitUntil(_ condition: @MainActor () async throws -> Bool) async throws {
        for _ in 0..<400 { if try await condition() { return }; try await Task.sleep(for: .milliseconds(25)) }
    }
    private func anchor(_ f: Fixture, _ id: UUID) async throws -> ManualPhotoAnchor? {
        try await f.session.snapshot().temporal.locationRevision(for: id)?.manualAnchor
    }
    /// The day's record open in the itinerary, holding the hotel and the stray photo as two runs.
    /// `routes`: the trip stays selected, so a new place works the route out again.
    private func openRecord(_ f: Fixture, routes: Bool = false) async throws -> (JournalEditorDraft, JournalPhotoDay) {
        var opened: JournalEditorDraft?
        f.store.startInlineJournal(f.day, insert: nil, before: nil) { opened = $0 }
        try await waitUntil { opened != nil }
        let draft = try #require(opened)
        let workspace = try #require(f.store.tripWorkspace)
        let times = f.store.runTimes(for: f.day, in: workspace)
        let day = JournalPhotoDay(photoIDs: f.hotel + [f.stray], groups: [f.hotel, [f.stray]], times: times)
        // The record's own block of the day's photos, when it opened without one.
        if !Set(f.hotel + [f.stray]).isSubset(of: Set(draft.notebook?.photoIDs ?? [])) {
            try draft.editNotebook(undoManager: nil, name: "") { notebook in
                notebook = try JournalNotebook(cells: notebook.cells + [JournalCell(kind: .photoGroup, title: "사진", photoIDs: f.hotel + [f.stray], origin: .sourceDraft)])
            }
        }
        if !routes { f.store.selectedTripID = nil }
        return (draft, day)
    }
    /// 묶음 합치기 of the hotel and the stray photo after it, as the itinerary's menu and line run it.
    @discardableResult
    private func merge(_ f: Fixture, _ draft: JournalEditorDraft, _ day: JournalPhotoDay, undo: UndoManager?) -> Bool {
        f.store.blockEdit("묶음 합치기", in: draft, dayID: f.day.id, undoManager: undo, places: .merge(f.hotel, [f.stray])) {
            try $0.mergeRun(withNext: f.hotel[0], in: day)
        }
    }

    @Test func mergingAPhotoIntoAHotelBlockMovesItThereAndOneUndoTakesBackBoth() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (draft, day) = try await openRecord(f)
        let gps = try #require(f.store.snapshot?.photos.first { $0.id == f.stray }).metadata
        let hotelPlace = try #require(BlockPlace.place(of: f.store.blockPlacePhotos(f.hotel)))
        // Undo grouped by event, as in the app.
        let undo = UndoManager()
        #expect(undo.groupsByEvent)
        #expect(merge(f, draft, day, undo: undo))
        #expect(undo.undoActionName == "묶음 합치기")
        let asked = try #require(f.store.inPlaceEdits.followUp)
        #expect(asked.site == .block(f.stray) && asked.question == "합친 사진 1장을 묶음 위치로 옮겼습니다")
        // What was done stays unless the owner says otherwise: 그대로 is the first answer.
        #expect(asked.acceptTitle == "원래 위치로" && asked.declineTitle == "그대로" && !asked.recommendsAccept)
        try await waitUntil { try await anchor(f, f.stray) != nil }
        let placed = try #require(try await anchor(f, f.stray))
        #expect(placed.coordinate == hotelPlace && placed.reason == LibrarySession.BlockPlacement.reason)
        #expect(try await anchor(f, f.hotel[0]) == nil)   // the hotel's own photos are untouched
        #expect(draft.notebook.map { $0.runs(in: day).count } == 1)
        // The photo is now the owner's placement. (The app reads the trip again itself; with no trip
        // selected here, the test does.)
        f.store.tripWorkspace = try await f.session.tripWorkspace(tripID: f.tripID)
        #expect(f.store.blockPlacePhotos([f.stray]).first?.kind == .owner)
        // The map's stay of the merged block, once the route is worked out again (as the app does with the
        // trip selected), stands where the photo was put: the placed photo is out of the stay (the owner's
        // place) and the stay's centre is that same place.
        _ = try await f.session.analyzeTrip(tripID: f.tripID, photoEvidence: .exifGPSAndCorrections)
        let workspace = try await f.session.tripWorkspace(tripID: f.tripID)
        #expect(workspace.observations.first { $0.recallPhotoID == f.stray }?.origin == .humanPhotoPlace)
        let stays = LibrarySession.recallPhotoStays(observations: workspace.observations, cells: draft.notebook?.cells ?? [], trustedPhotoIDs: [])
        let stay = try #require(stays.first { $0.ownerCellID != nil })
        #expect(stay.centre == hotelPlace)
        #expect(!stay.photoIDs.contains { id in workspace.observations.first { $0.id == id }?.recallPhotoID == f.stray })

        // One ⌘Z: two runs again, the photo at its own GPS again, and the question gone.
        undo.undo()
        #expect(draft.notebook.map { $0.runs(in: day).count } == 2)
        #expect(f.store.inPlaceEdits.followUp == nil)
        try await waitUntil { try await anchor(f, f.stray) == nil }
        #expect(try await anchor(f, f.stray) == nil)
        // ⇧⌘Z does both again.
        undo.redo()
        #expect(draft.notebook.map { $0.runs(in: day).count } == 1)
        try await waitUntil { try await anchor(f, f.stray) != nil }
        #expect(try await anchor(f, f.stray)?.coordinate == hotelPlace)
        // The photo's recorded GPS is what it was.
        let after = try #require(try await f.session.snapshot().photos.first { $0.id == f.stray }).metadata
        #expect(after.latitude == gps.latitude && after.longitude == gps.longitude)
    }

    @Test func goingBackToTheOriginalPlaceTakesThePhotoBackOnce() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (draft, day) = try await openRecord(f)
        #expect(merge(f, draft, day, undo: UndoManager()))
        let asked = try #require(f.store.inPlaceEdits.followUp)
        try await waitUntil { try await anchor(f, f.stray) != nil }
        // 원래 위치로: the photo is at its own GPS again.
        f.store.inPlaceEdits.answer(accept: true, undoManager: UndoManager())
        try await waitUntil { try await anchor(f, f.stray) == nil }
        #expect(try await anchor(f, f.stray) == nil)
        // The same answer again writes nothing: the photo is no longer where the merge put it.
        let revision = try await f.session.snapshot().temporal.locationRevision(for: f.stray)?.id
        asked.accept(UndoManager())
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await f.session.snapshot().temporal.locationRevision(for: f.stray)?.id == revision)
    }

    @Test func goingBackToTheOriginalPlaceLeavesAPhotoPlacedAgainSince() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (draft, day) = try await openRecord(f)
        #expect(merge(f, draft, day, undo: UndoManager()))
        let asked = try #require(f.store.inPlaceEdits.followUp)
        try await waitUntil { try await anchor(f, f.stray) != nil }
        // The owner places the photo somewhere else before answering the question.
        let pin = try GeoCoordinate(latitude: 0.02, longitude: 0.02)
        let again = try ManualPhotoAnchor(placeName: "", coordinate: pin, radiusMeters: nil, reason: "Synthetic owner place",
            originalSHA256: f.store.photo(f.stray)?.contentDigest)
        _ = f.store.setPhotoPlaces([f.stray: PhotoPlaceSetting(anchor: again)], name: "위치 바꾸기", undoManager: UndoManager())
        try await waitUntil { try await anchor(f, f.stray)?.coordinate == pin }
        // 원래 위치로 then leaves the newer place as it is.
        asked.accept(UndoManager())
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await anchor(f, f.stray)?.coordinate == pin)
    }

    @Test func aBlockTheOwnerGatheredAtAPhotoGivesThatPhotosPlace() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (draft, day) = try await openRecord(f)
        // 지도에서 이 사진 자리로 묶음 모으기 on the hotel's last photo, before the merge.
        let chosen = f.hotel[9]
        #expect(f.store.blockEdit("지도 위치", in: draft, dayID: f.day.id, undoManager: nil) {
            try $0.setMapPlacement(.at(photoID: chosen), forRunHolding: chosen, in: day)
        })
        let undo = UndoManager()
        #expect(merge(f, draft, day, undo: undo))
        let photo = try #require(f.store.snapshot?.photos.first { $0.id == chosen }).metadata
        let place = try GeoCoordinate(latitude: try #require(photo.latitude), longitude: try #require(photo.longitude))
        try await waitUntil { try await anchor(f, f.stray) != nil }
        #expect(try await anchor(f, f.stray)?.coordinate == place)
        #expect(try await anchor(f, chosen) == nil)   // the owner's photo itself is never moved
        #expect(ArchiveStore.mapPlacement(of: f.hotel, in: draft.notebook) == .at(photoID: chosen))
    }

    @Test func aSpreadBlockOnlyOffersAndUndoingTheMergeTakesTheOfferAway() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (draft, day) = try await openRecord(f)
        // 지도에서 사진마다 따로 보기 on the hotel: nothing moves by itself.
        #expect(f.store.blockEdit("지도 위치", in: draft, dayID: f.day.id, undoManager: nil) {
            try $0.setMapPlacement(.spread, forRunHolding: f.hotel[0], in: day)
        })
        let undo = UndoManager()
        #expect(merge(f, draft, day, undo: undo))
        let offer = try #require(f.store.inPlaceEdits.followUp)
        #expect(offer.site == .block(f.stray) && offer.question == "이 사진 위치도 묶음에 맞출까요?")
        // The photo's own GPS is evidence: 그대로 comes first.
        #expect(offer.acceptTitle == "맞추기" && offer.declineTitle == "그대로" && !offer.recommendsAccept)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await anchor(f, f.stray) == nil)
        // ⌘Z of the merge: the photo is in a block of its own again, so the offer goes with it.
        undo.undo()
        #expect(draft.notebook.map { $0.runs(in: day).count } == 2)
        #expect(f.store.inPlaceEdits.followUp == nil)
        #expect(try await anchor(f, f.stray) == nil)
        // Merged again, 그대로 leaves it as it is.
        #expect(merge(f, draft, day, undo: nil))
        #expect(f.store.inPlaceEdits.followUp?.site == .block(f.stray))
        f.store.inPlaceEdits.answer(accept: false, undoManager: nil)
        #expect(f.store.inPlaceEdits.followUp == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await anchor(f, f.stray) == nil)
    }

    @Test func aPhotoTheOwnerPlacedOrNamedStaysAndIsOnlyOffered() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        // The stray photo the owner placed by hand somewhere else is not moved, only offered the hotel.
        let pin = try GeoCoordinate(latitude: 0.02, longitude: 0.02)
        _ = try await f.session.setPhotoPlaceAnchor(photoID: f.stray, expectedRevisionID: nil, placeName: "Synthetic cafe", coordinate: pin,
            radiusMeters: nil, reason: "Synthetic owner place")
        f.store.snapshot = try await f.session.snapshot()
        f.store.tripWorkspace = try await f.session.tripWorkspace(tripID: f.tripID)
        let (draft, day) = try await openRecord(f)
        #expect(merge(f, draft, day, undo: UndoManager()))
        let note = try #require(f.store.inPlaceEdits.followUp)
        #expect(note.question == "직접 정한 위치나 이름이 있는 사진 1장은 그대로 두었습니다. 묶음 위치로 옮길까요?")
        #expect(note.acceptTitle == "묶음 위치로" && !note.recommendsAccept)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await anchor(f, f.stray)?.coordinate == pin)
        // 묶음 위치로 is the owner's own answer, and an undoable step of its own that keeps the photo's name.
        let undo = UndoManager()
        f.store.inPlaceEdits.answer(accept: true, undoManager: undo)
        #expect(undo.undoActionName == "묶음 위치 맞추기")
        let hotelPlace = try #require(BlockPlace.place(of: f.store.blockPlacePhotos(f.hotel)))
        try await waitUntil { try await anchor(f, f.stray)?.coordinate == hotelPlace }
        #expect(try await anchor(f, f.stray)?.coordinate == hotelPlace)
        #expect(try await anchor(f, f.stray)?.placeName == "Synthetic cafe")
        undo.undo()
        try await waitUntil { try await anchor(f, f.stray)?.coordinate == pin }
        #expect(try await anchor(f, f.stray)?.coordinate == pin)

        // A name given without moving a photo, and a recorded position the owner trusts: the owner's too.
        let named = f.hotel[3]
        _ = try await f.session.setPhotoPlaceAnchor(photoID: named, expectedRevisionID: nil, placeName: "Synthetic lobby", coordinate: nil,
            radiusMeters: nil, reason: "Synthetic name")
        f.store.snapshot = try await f.session.snapshot()
        f.store.photoPlacementChoices[f.hotel[4]] = .recorded
        f.store.photoPlacementChoices[f.hotel[5]] = .confirmed
        #expect(f.store.blockPlacePhotos([named, f.hotel[4], f.hotel[5], f.hotel[6]]).map(\.kind) == [.named, .owner, .owner, .gps])
    }

    @Test func landingAPhotoInsideTheHotelBlockGivesItTheBlocksPlaceInTheSameStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        // The trip stays selected: a landing opens the day's record itself.
        let (_, day) = try await openRecord(f, routes: true)
        let hotelPlace = try #require(BlockPlace.place(of: f.store.blockPlacePhotos(f.hotel)))
        let workspace = try #require(f.store.tripWorkspace)
        func time(_ id: UUID) -> Date? { workspace.photos.first { $0.id == id }?.time }
        // 일정에서 옮기기: the stray photo let go between two of the hotel's photos, inside its group.
        let gap = ItineraryGap(dayID: f.day.id, before: f.hotel[4], beforeTime: time(f.hotel[4]), after: f.hotel[5], afterTime: time(f.hotel[5]),
            landing: .app(photoIDs: f.hotel))
        let undo = UndoManager()
        f.store.startItineraryMove([f.stray], on: f.day)
        f.store.landItineraryPhotos([f.stray], at: gap, in: f.day, photoDay: day, holders: [nil], undoManager: undo)
        try await waitUntil { f.store.inPlaceEdits.followUp != nil }
        // The same rule as 묶음 합치기: moved to the block's place, and asked about under the block.
        let asked = try #require(f.store.inPlaceEdits.followUp)
        #expect(asked.site == .block(f.stray) && asked.question == "넣은 사진 1장을 묶음 위치로 옮겼습니다")
        try await waitUntil { try await anchor(f, f.stray) != nil }
        #expect(try await anchor(f, f.stray)?.coordinate == hotelPlace)
        #expect(undo.undoActionName == "사진 옮기기")
        // One ⌘Z: its time and its place are what they were.
        undo.undo()
        #expect(f.store.inPlaceEdits.followUp == nil)
        try await waitUntil { try await anchor(f, f.stray) == nil }
        #expect(try await anchor(f, f.stray) == nil)
        try await waitUntil { f.store.snapshot?.temporal.clockParameters(for: f.stray)?.estimatedCaptureTime == nil }
        #expect(f.store.snapshot?.temporal.clockParameters(for: f.stray)?.estimatedCaptureTime == nil)
        await f.store.cancelAndWait()
    }

    @Test func movingAPhotoInsideItsOwnBlockPutsNothingIntoTheBlock() async throws {
        let f = try await fixture(strayGPS: false)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (_, opened) = try await openRecord(f, routes: true)
        // The photo without a position is one of the hotel group's own photos, its last.
        let day = JournalPhotoDay(photoIDs: opened.photoIDs, groups: [f.hotel + [f.stray]], times: opened.times)
        let workspace = try #require(f.store.tripWorkspace)
        func time(_ id: UUID) -> Date? { workspace.photos.first { $0.id == id }?.time }
        // 일정에서 옮기기 to another spot of the same group: the gap names the group by the photos that stay,
        // as the itinerary does.
        let gap = ItineraryGap(dayID: f.day.id, before: f.hotel[4], beforeTime: time(f.hotel[4]), after: f.hotel[5], afterTime: time(f.hotel[5]),
            landing: .app(photoIDs: f.hotel))
        #expect(ArchiveStore.landingBlock(gap.landing, in: nil, day: day) == f.hotel + [f.stray])
        let undo = UndoManager()
        f.store.startItineraryMove([f.stray], on: f.day)
        f.store.landItineraryPhotos([f.stray], at: gap, in: f.day, photoDay: day, holders: [nil], undoManager: undo)
        try await waitUntil { f.store.snapshot?.temporal.clockParameters(for: f.stray)?.estimatedCaptureTime != nil }
        #expect(f.store.snapshot?.temporal.clockParameters(for: f.stray)?.estimatedCaptureTime != nil)
        // Only reordered: no block place is written and the question asked is not the block's.
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await anchor(f, f.stray) == nil)
        if case .block? = f.store.inPlaceEdits.followUp?.site { Issue.record("a reorder inside the block asked the block's question") }
        await f.store.cancelAndWait()
    }

    @Test func anotherDayLetsGoOfAQuestionAskedUnderABlock() {
        let edits = InPlaceEditState()
        func question(_ site: EditFollowUp.Site) -> EditFollowUp {
            EditFollowUp(site: site, question: "?", acceptTitle: "맞추기", declineTitle: "그대로", recommendsAccept: false) { _ in }
        }
        let photo = question(.photo(UUID()))
        edits.offer(question(.block(UUID()))); edits.offer(photo); edits.offer(question(.block(UUID())))
        // The block's row is on the day left: its question goes, and the photo's question waiting shows.
        edits.dayChanged(to: DateInterval(start: Date(timeIntervalSince1970: 0), duration: 86_400))
        #expect(edits.followUp?.id == photo.id)
        edits.answer(accept: false, undoManager: nil)
        #expect(edits.followUp == nil)
    }

    @Test func aPlacementWithTheTripSelectedWorksTheRouteOutAgainForThatPhoto() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (draft, day) = try await openRecord(f, routes: true)
        let before = try #require(f.store.tripWorkspace?.analysis?.id)
        #expect(merge(f, draft, day, undo: UndoManager()))
        try await waitUntil { try await anchor(f, f.stray) != nil }
        // The route is worked out again behind the screen once the place is saved: a new analysis that
        // takes the moved photo in.
        try await waitUntil { f.store.tripWorkspace?.analysis.map { $0.id != before } == true }
        await f.store.cancelAndWait()
        let workspace = try await f.session.tripWorkspace(tripID: f.tripID)
        #expect(workspace.analysis.map { $0.id != before } == true && !workspace.isAnalysisStale)
        // The analysis took the photo at the block's place, as the owner's placement.
        let hotelPlace = try #require(BlockPlace.place(of: f.store.blockPlacePhotos(f.hotel)))
        let reading = try #require(workspace.observations.first { $0.recallPhotoID == f.stray && $0.origin != .timelineDerived })
        #expect(reading.origin == .humanPhotoPlace && reading.coordinate == hotelPlace)
    }

    /// The owner's block as an earlier version of the app left it: the hotel's photos and a stray one saved
    /// as one block of the record, with no place written for any (no merge call runs).
    private func saveOldMergedBlock(_ f: Fixture) async throws {
        var opened: JournalEditorDraft?
        f.store.startInlineJournal(f.day, insert: nil, before: nil) { opened = $0 }
        try await waitUntil { opened != nil }
        let draft = try #require(opened)
        var run = JournalCell(kind: .photoGroup, title: "묶음", photoIDs: f.hotel + [f.stray], coverPhotoID: f.hotel[0]); run.ownerRun = true
        let revision = try #require(try await f.session.journalSnapshot().revision(for: draft.day.id))
        _ = try await f.session.saveJournalNotebook(journalID: draft.day.id, expectedRevisionID: revision.id, title: revision.title, notebook: JournalNotebook(cells: [run]))
        f.store.journalState = try await f.session.journalSnapshot()
        f.store.snapshot = try await f.session.snapshot()
    }

    @Test func aBlockMergedBeforeTheRuleTakesItsPlaceWhenThePlacesAreReadAndItIsSettledOnlyOnce() async throws {
        let f = try await fixture(strayLongitude: 0.05)   // ~5 km from the hotel: the map reads no stay in the block
        defer { try? FileManager.default.removeItem(at: f.root) }
        try await saveOldMergedBlock(f)
        let gps = try #require(f.store.snapshot?.photos.first { $0.id == f.stray }).metadata
        #expect(try await anchor(f, f.stray) == nil)
        // The trip opens on another day: the block is settled, but nothing is asked where it cannot be seen.
        let other = DateInterval(start: f.day.interval.end, duration: 86_400)
        f.store.inPlaceEdits.dayChanged(to: other)
        // The trip's places are read in, as the app does on opening it: the block is settled by that.
        f.store.reloadPhotoPlacements()
        try await waitUntil { try await anchor(f, f.stray) != nil }
        #expect(f.store.inPlaceEdits.followUp == nil)
        // Going to the block's own day asks it, once; going away and back asks it again until it is answered.
        f.store.inPlaceEdits.dayChanged(to: f.day.interval)
        #expect(f.store.inPlaceEdits.followUp?.site == .block(f.stray))
        f.store.inPlaceEdits.dayChanged(to: other)
        #expect(f.store.inPlaceEdits.followUp == nil)
        f.store.inPlaceEdits.dayChanged(to: f.day.interval)
        // One held for a day not shown stays through an edit made meanwhile, and is asked on that day.
        f.store.inPlaceEdits.dayChanged(to: other)
        _ = f.store.inPlaceEdits.begin(photo: nil)
        #expect(f.store.inPlaceEdits.followUp == nil)
        f.store.inPlaceEdits.dayChanged(to: f.day.interval)
        let hotelPlace = try #require(BlockPlace.place(of: f.store.blockPlacePhotos(f.hotel)))
        let placed = try #require(try await anchor(f, f.stray))
        #expect(placed.coordinate == hotelPlace && placed.reason == LibrarySession.BlockPlacement.reason)
        #expect(try await anchor(f, f.hotel[0]) == nil)
        let asked = try #require(f.store.inPlaceEdits.followUp)
        #expect(asked.site == .block(f.stray) && asked.question == "묶음에서 멀리 찍힌 사진 1장을 묶음 위치로 옮겼습니다")
        #expect(asked.acceptTitle == "원래 위치로" && asked.declineTitle == "그대로")
        let after = try #require(try await f.session.snapshot().photos.first { $0.id == f.stray }).metadata
        #expect(after.latitude == gps.latitude && after.longitude == gps.longitude)
        // Reading the places again, or opening the trip again, places nothing twice.
        f.store.snapshot = try await f.session.snapshot()
        let revision = try await f.session.snapshot().temporal.locationRevision(for: f.stray)?.id
        f.store.settledBlockPhotoIDs = []
        f.store.settleOwnerBlockPlaces()
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await f.session.snapshot().temporal.locationRevision(for: f.stray)?.id == revision)
        // 원래 위치로 takes it back, and a later opening does not place it again.
        f.store.inPlaceEdits.answer(accept: true, undoManager: UndoManager())
        try await waitUntil { try await anchor(f, f.stray) == nil }
        #expect(try await anchor(f, f.stray) == nil)
        f.store.snapshot = try await f.session.snapshot()
        f.store.tripWorkspace = try await f.session.tripWorkspace(tripID: f.tripID)
        f.store.settledBlockPhotoIDs = []
        f.store.settleOwnerBlockPlaces()
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await anchor(f, f.stray) == nil && f.store.inPlaceEdits.followUp == nil)
        await f.store.cancelAndWait()
    }

    @Test func aStrayTheOwnerPlacedItselfIsNotSettled() async throws {
        let f = try await fixture(strayLongitude: 0.05)
        defer { try? FileManager.default.removeItem(at: f.root) }
        try await saveOldMergedBlock(f)
        // The owner's own placement of the stray is never touched.
        let pin = try GeoCoordinate(latitude: 0.02, longitude: 0.02)
        _ = try await f.session.setPhotoPlaceAnchor(photoID: f.stray, expectedRevisionID: nil, placeName: "Synthetic cafe", coordinate: pin,
            radiusMeters: nil, reason: "Synthetic owner place")
        f.store.snapshot = try await f.session.snapshot()
        f.store.tripWorkspace = try await f.session.tripWorkspace(tripID: f.tripID)
        f.store.reloadPhotoPlacements()
        try await waitUntil { f.store.placementsReadTripID == f.tripID }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await anchor(f, f.stray)?.coordinate == pin && f.store.inPlaceEdits.followUp == nil)
        await f.store.cancelAndWait()
    }

    /// "작업을 완료하지 못했습니다" after a manual place: working out only that photo's moves again must not
    /// raise an error when a later route step cannot run (no road data, a step that fails); the moves it
    /// could not find a road for stay faint "unconfirmed" lines, and the owner's place stays.
    @Test func aRouteStepThatFailsAfterAManualPlaceLeavesNoErrorAndKeepsThePlace() async throws {
        let f = try await fixture(strayLongitude: 0.05)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.store.selectedTripID = f.tripID
        f.store.navigation = "trips"
        let before = try #require(f.store.tripWorkspace?.analysis?.id)
        let pin = try GeoCoordinate(latitude: 0.02, longitude: 0.02)
        let place = try ManualPhotoAnchor(placeName: "", coordinate: pin, radiusMeters: nil, reason: "Synthetic owner place",
            originalSHA256: f.store.photo(f.stray)?.contentDigest)
        // The new analysis leaves a bus-label row nothing can read behind it, so the route steps after it fail.
        let db = try Database(url: f.root.appendingPathComponent("Test.journeylibrary/Archive.sqlite"), create: false)
        try db.execute("""
            CREATE TRIGGER synthetic_step_failure AFTER INSERT ON entities WHEN NEW.kind='tripAnalysis'
            BEGIN INSERT INTO entities(id, kind, payload) VALUES ('00000000-0000-0000-0000-00000000dead', 'recallTransitLabel', x'7b'); END
            """)
        _ = f.store.setPhotoPlaces([f.stray: PhotoPlaceSetting(anchor: place)], name: "위치 바꾸기", undoManager: UndoManager())
        try await waitUntil { f.store.tripWorkspace?.analysis.map { $0.id != before } == true }
        for _ in 0..<80 where f.store.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        await f.store.cancelAndWait()
        #expect(!f.store.showsError, "\(f.store.errorMessage)")
        #expect(f.store.errorMessage.isEmpty && !f.store.status.contains("작업을 완료하지 못했습니다"))
        #expect(try await anchor(f, f.stray)?.coordinate == pin)
    }

    /// An owner's place is the owner's: a whole-trip recalculation, then a day's, then the trip opened afresh
    /// leave it where it was put, in the saved anchor and on the shown photo alike.
    @Test func anOwnerPlacementSurvivesRecalculationsAndASwitchOfDay() async throws {
        let f = try await fixture(strayLongitude: 0.05)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.store.selectedTripID = f.tripID
        f.store.navigation = "trips"
        let pin = try GeoCoordinate(latitude: 0.02, longitude: 0.02)
        let place = try ManualPhotoAnchor(placeName: "", coordinate: pin, radiusMeters: nil, reason: "Synthetic owner place",
            originalSHA256: f.store.photo(f.stray)?.contentDigest)
        _ = f.store.setPhotoPlaces([f.stray: PhotoPlaceSetting(anchor: place)], name: "위치 바꾸기", undoManager: UndoManager())
        try await waitUntil { try await anchor(f, f.stray) != nil && !f.store.isBusy }
        func shown() -> GeoCoordinate? { f.store.tripWorkspace?.photos.first { $0.id == f.stray }?.coordinate }
        for round in 0..<2 {
            let before = f.store.tripWorkspace?.analysis?.id
            if round == 0 { f.store.analyzeSelectedTrip() } else { f.store.analyzeSelectedTrip(restrictingTo: f.day) }
            try await waitUntil { f.store.tripWorkspace?.analysis.map { $0.id != before } == true }
            for _ in 0..<120 where f.store.isBusy { try await Task.sleep(for: .milliseconds(50)) }
            #expect(try await anchor(f, f.stray)?.coordinate == pin, "after recalculation \(round + 1)")
            #expect(shown() == pin, "shown after recalculation \(round + 1)")
        }
        await f.store.cancelAndWait()
        // Opening the trip again (a switch of day or trip reads it afresh).
        f.store.tripWorkspace = nil
        f.store.loadTripWorkspace()
        try await waitUntil { f.store.tripWorkspace != nil }
        #expect(shown() == pin && f.store.errorMessage.isEmpty)
        await f.store.cancelAndWait()
    }
}
