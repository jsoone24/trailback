#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// 출발/도착 위치 바꾸기 from a move's header: which photo is the end changed, the step's name, and what
/// happens to an end no photo stands at. Synthetic trip with no photos; positions are made-up points.
@MainActor @Suite struct HopEndEditTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private static let a = try! GeoCoordinate(latitude: 10, longitude: 20)
    private static let b = try! GeoCoordinate(latitude: 10.5, longitude: 20.5)
    private static let photoA = UUID(), photoB = UUID()

    private func target(_ end: RecallHopEnd, photo: UUID?, at coordinate: GeoCoordinate?, other: GeoCoordinate? = nil) -> RecallHopEndTarget {
        RecallHopEndTarget(rowKey: "hop:x@day", end: end, photoID: photo, coordinate: coordinate, otherCoordinate: other,
                           time: Self.start.addingTimeInterval(end == .start ? 0 : 3_600), name: coordinate == nil ? nil : "강변")
    }

    @Test func eachEndIsItsOwnPhotoAndStep() {
        let ends = (start: Optional(Self.photoA), end: Optional(Self.photoB))
        #expect(RecallHopEnd.start.photo(of: ends) == Self.photoA)
        #expect(RecallHopEnd.end.photo(of: ends) == Self.photoB)
        #expect(RecallHopEnd.end.photo(of: (start: Self.photoA, end: nil)) == nil)
        #expect(RecallHopEnd.start.actionName == "출발 위치 바꾸기")
        #expect(RecallHopEnd.end.actionName == "도착 위치 바꾸기")
        #expect(RecallHopEnd.end.placingHint.hasPrefix("지도를 클릭해 도착 위치를"))
    }

    @Test func aChosenPlaceMovesTheEndPhoto() {
        let change = target(.start, photo: Self.photoA, at: Self.a).change(choosing: Self.b, name: "중앙역")
        #expect(change == .movePhoto(Self.photoA, to: Self.b, name: "중앙역"))
        // A click on the map names nothing: the photo keeps the owner's name only over a short move.
        #expect(target(.end, photo: Self.photoB, at: Self.a).change(choosing: Self.b, name: nil) == .movePhoto(Self.photoB, to: Self.b, name: nil))
    }

    @Test func anEndWithoutAPhotoGetsAStopAtTheMovesTime() {
        let end = target(.end, photo: nil, at: nil, other: Self.a)
        #expect(end.searchPoint == Self.a)
        #expect(end.change(choosing: Self.b, name: "공항") == .addStop(at: Self.start.addingTimeInterval(3_600), coordinate: Self.b, name: "공항"))
        #expect(end.change(choosing: Self.b, name: nil) == .addStop(at: Self.start.addingTimeInterval(3_600), coordinate: Self.b,
                                                                   name: RecallHopEndTarget.mapPointName))
        // A typed name with no place found is not guessed at: nothing changes and the field stays.
        #expect(end.change(naming: "어딘가") == .none)
    }

    @Test func aTypedNameRenamesTheEndsPlaceBlockNotItsPhoto() {
        let named = RecallHopEndTarget.Block(namerID: UUID(), start: Self.start, coordinate: Self.a)
        let start = RecallHopEndTarget(rowKey: "hop:x@day", end: .start, photoID: Self.photoA, block: named, coordinate: Self.a,
                                       otherCoordinate: Self.b, time: Self.start, name: "숙소")
        #expect(start.searchPoint == Self.a)
        // The block's 위치 takes the name, as its header's 이름 바꾸기 does; the photo is not moved or anchored.
        #expect(start.change(naming: "  찻집 ") == .rename(named, name: "찻집"))
        #expect(start.change(naming: "  ") == .none)
        // An end that is no place block of the day (장소 미확인, 전날, 다음 날) is not renamed.
        #expect(target(.start, photo: Self.photoA, at: Self.a).change(naming: "찻집") == .none)
    }

    @Test func theEndsAreTheGroupsTheHeaderNames() {
        let p0 = UUID(), p1 = UUID(), p2 = UUID(), unplaced = UUID()
        let times = [p0: Self.start.addingTimeInterval(-600), unplaced: Self.start.addingTimeInterval(-60),
                     p1: Self.start.addingTimeInterval(3_600), p2: Self.start.addingTimeInterval(7_200)]
        func ends(_ leaving: [UUID]?, _ arriving: [UUID]?) -> (start: UUID?, end: UUID?) {
            RecallHopEndTarget.endPhotos(leaving: leaving, arriving: arriving, start: Self.start, end: Self.start.addingTimeInterval(3_600),
                                         time: { times[$0] }, placed: { $0 != unplaced })
        }
        // The last placed photo of the group left, the first placed one of the group reached.
        #expect(ends([p0, unplaced], [unplaced, p1, p2]) == (p0, p1))
        // A departure group with no placed photo has no start photo: the arrival's photo is never taken
        // for it, and 도착 stays the arrival group's first photo, not a later one.
        #expect(ends([unplaced], [p1, p2]) == (nil, p1))
        // 장소 미확인 / 다음 날: no group of the day, no photo.
        #expect(ends(nil, [p2]) == (nil, p2))
        // A move inside one place reads both ends from one block: before it leaves, after it arrives.
        #expect(ends([p0, p1, p2], [p0, p1, p2]) == (p0, p1))
    }

    @Test func thePointSearchedAroundIsNoPlaceOfTheEnd() {
        let placed = target(.start, photo: Self.photoA, at: Self.a)
        #expect(!placed.lists(.mapPoint, query: "") && !placed.lists(.mapPoint, query: "카페"))
        #expect(placed.lists(.airport, query: "") && placed.lists(.offline, query: "") && placed.lists(.apple, query: "카페"))
        // An end that stands nowhere searches around the other end: nothing is offered before a name is
        // typed, so Return on the empty field never puts it on the other end.
        let unknown = target(.end, photo: nil, at: nil, other: Self.a)
        #expect(!unknown.lists(.airport, query: "") && !unknown.lists(.offline, query: " "))
        #expect(unknown.lists(.airport, query: "QXA") && !unknown.lists(.mapPoint, query: "QXA"))
    }

    @Test func theHeaderSplitsItsEndsWhenItsWordsAreThePlaces() {
        #expect(RecallHopEnd.showsEnds(from: "강변", to: "중앙역", wordsArePlaces: true, changing: false))
        #expect(RecallHopEnd.showsEnds(from: nil, to: nil, wordsArePlaces: true, changing: false))
        // A stay in one place, a ride's line or a flight's airports read whole...
        #expect(!RecallHopEnd.showsEnds(from: "강변", to: "강변", wordsArePlaces: true, changing: false))
        #expect(!RecallHopEnd.showsEnds(from: "강변", to: "중앙역", wordsArePlaces: false, changing: false))
        // ...until one end is changed from the right-click menu: then the field has its place.
        #expect(RecallHopEnd.showsEnds(from: "강변", to: "강변", wordsArePlaces: false, changing: true))
    }

    @Test func anEndWithoutAPhotoIsOneUndoableStep() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-hop-ends-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "끝")
        let trip = try await session.saveTrip(title: "끝 여행", start: Self.start, end: Self.start.addingTimeInterval(86_400),
                                              timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        store.placeStopState.reset(tripID: trip.trip.id, revisions: [])
        let undo = UndoManager(); undo.groupsByEvent = false

        // No photo at either end of a move in a trip without photos.
        let end = store.hopEndTarget(.end, rowKey: "hop:x@day", leaving: nil, arriving: nil, block: nil, start: Self.start,
                                     endTime: Self.start.addingTimeInterval(3_600), name: nil)
        #expect(end.photoID == nil && end.time == Self.start.addingTimeInterval(3_600))

        // A typed name keeps the field open and leaves no step.
        store.beginEditingHopEnd(end)
        #expect(!store.nameHopEnd(end, "어딘가", undoManager: undo))
        #expect(store.itinerary.editingHopEnd == end && !undo.canUndo && store.status.contains("어딘가"))

        let airport = RecallPlaceStopCandidate(id: "airport:x", name: "공항", detail: "공항", coordinate: Self.b, kind: .airportTerminal,
                                               source: .airport(id: "x"), origin: .airport)
        undo.beginUndoGrouping(); store.chooseHopEnd(end, airport, undoManager: undo); undo.endUndoGrouping()
        #expect(store.itinerary.editingHopEnd == nil)
        #expect(undo.undoActionName == "도착 위치 바꾸기")
        #expect(store.placeStops.map(\.name) == ["공항"] && store.placeStops.first?.time == end.time && store.placeStops.first?.kind == .airportTerminal)
        undo.undo()
        #expect(store.placeStops.isEmpty)
        await store.placeStopState.writes?.value

        // 지도에서 고르기: one click on the map puts the end there, as the same step.
        store.pickHopEndOnMap(end)
        #expect(store.placeStopState.placing == .hopEnd(end))
        undo.beginUndoGrouping(); store.placeStopTapped(at: Self.a, on: nil, undoManager: undo); undo.endUndoGrouping()
        #expect(store.placeStopState.placing == nil && undo.undoActionName == "도착 위치 바꾸기")
        #expect(store.placeStops.first?.coordinate == Self.a)
        await store.placeStopState.writes?.value
    }

    @Test func aTypedNameWritesTheBlocksOwnRecord() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-hop-end-names-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "이름")
        let trip = try await session.saveTrip(title: "이름 여행", start: Self.start, end: Self.start.addingTimeInterval(86_400),
                                              timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        store.placeStopState.reset(tripID: trip.trip.id, revisions: [])
        let undo = UndoManager(); undo.groupsByEvent = false

        // A block named by its photos only: the name becomes a 위치 at its start, where its first photo is.
        let unnamed = RecallHopEndTarget(rowKey: "hop:x@day", end: .end, photoID: nil,
                                         block: .init(namerID: nil, start: Self.start, coordinate: Self.a), coordinate: nil,
                                         otherCoordinate: nil, time: Self.start, name: "강변")
        undo.beginUndoGrouping(); #expect(store.nameHopEnd(unnamed, "호텔", undoManager: undo)); undo.endUndoGrouping()
        #expect(undo.undoActionName == "도착 위치 바꾸기")
        let namer = try #require(store.placeStops.first)
        #expect(namer.name == "호텔" && namer.time == Self.start && namer.coordinate == Self.a)
        await store.placeStopState.writes?.value

        // A block its 위치 names: that 위치 is renamed, the same record the header's 이름 바꾸기 writes.
        let named = RecallHopEndTarget(rowKey: "hop:x@day", end: .end, photoID: nil,
                                       block: .init(namerID: namer.id, start: Self.start, coordinate: Self.a), coordinate: nil,
                                       otherCoordinate: nil, time: Self.start, name: "호텔")
        undo.beginUndoGrouping(); #expect(store.nameHopEnd(named, "숙소", undoManager: undo)); undo.endUndoGrouping()
        #expect(store.placeStops.map(\.name) == ["숙소"] && store.placeStops.first?.id == namer.id)
        undo.undo()
        #expect(store.placeStops.map(\.name) == ["호텔"])
        await store.placeStopState.writes?.value
    }

    @Test func aChosenPlaceTakesTheBlocksNameAlongInOneStep() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-hop-end-choice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "고르기")
        let trip = try await session.saveTrip(title: "고르기 여행", start: Self.start, end: Self.start.addingTimeInterval(86_400),
                                              timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        store.placeStopState.reset(tripID: trip.trip.id, revisions: [])
        let undo = UndoManager(); undo.groupsByEvent = false
        let slot = RecallPlaceStopSlot(after: Self.start, afterCoordinate: Self.a, before: Self.start, beforeCoordinate: Self.a)
        undo.beginUndoGrouping()
        let namer = try #require(store.addPlaceStop(after: slot, name: "숙소", coordinate: Self.a, time: Self.start, undoManager: undo))
        undo.endUndoGrouping()
        await store.placeStopState.writes?.value
        let station = RecallPlaceStopCandidate(id: "offline:x", name: "중앙역", detail: "역", coordinate: Self.b, kind: .place,
                                               source: .mapPoint, origin: .offline)
        func target(_ end: RecallHopEnd) -> RecallHopEndTarget {
            RecallHopEndTarget(rowKey: "hop:x@day", end: end, photoID: UUID(), block: .init(namerID: namer, start: Self.start, coordinate: Self.a),
                               coordinate: Self.a, otherCoordinate: nil, time: Self.start, name: "숙소")
        }

        // 도착: the block's first photo and its 위치 go to the place, renamed, as one step.
        undo.beginUndoGrouping(); store.chooseHopEnd(target(.end), station, undoManager: undo); undo.endUndoGrouping()
        #expect(undo.undoActionName == "도착 위치 바꾸기")
        #expect(store.placeStopState.stop(namer)?.name == "중앙역" && store.placeStopState.stop(namer)?.coordinate == Self.b)
        undo.undo()
        #expect(store.placeStopState.stop(namer)?.name == "숙소" && store.placeStopState.stop(namer)?.coordinate == Self.a)
        await store.placeStopState.writes?.value

        // 출발 moves the block's last photo: its 위치 at the block's start is renamed and stays where it is.
        undo.beginUndoGrouping(); store.chooseHopEnd(target(.start), station, undoManager: undo); undo.endUndoGrouping()
        #expect(store.placeStopState.stop(namer)?.name == "중앙역" && store.placeStopState.stop(namer)?.coordinate == Self.a)
        await store.placeStopState.writes?.value
    }
}
