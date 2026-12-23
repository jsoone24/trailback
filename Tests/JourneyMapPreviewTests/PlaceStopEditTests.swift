#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// A 위치 made, named, renamed, taken back and placed in the open trip: every ⌘Z brings back the step
/// before, a stop never named stays out of the library, and placing ends with its day. Synthetic
/// trip with no photos; positions are made-up points.
@MainActor @Suite struct PlaceStopEditTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private static let a = try! GeoCoordinate(latitude: 10, longitude: 20)
    private static let b = try! GeoCoordinate(latitude: 10.02, longitude: 20.02)
    private static let slot = RecallPlaceStopSlot(after: start.addingTimeInterval(3_600), afterCoordinate: a,
                                                  before: start.addingTimeInterval(7_200), beforeCoordinate: b)

    private func openTrip() async throws -> (store: ArchiveStore, session: LibrarySession, tripID: UUID, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-place-stops-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "위치")
        let trip = try await session.saveTrip(title: "위치 여행", start: Self.start, end: Self.start.addingTimeInterval(86_400),
                                              timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        store.placeStopState.reset(tripID: trip.trip.id, revisions: [])
        return (store, session, trip.trip.id, root)
    }
    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping(); body(); undo.endUndoGrouping()
    }
    private func candidate(_ name: String) -> RecallPlaceStopCandidate {
        .init(id: "map", name: name, detail: "지도에서 찍은 자리", coordinate: Self.a, kind: .place, source: .mapPoint, origin: .mapPoint)
    }

    @Test func twoEditsAndTwoUndosLeaveNoStop() async throws {
        let (store, session, tripID, root) = try await openTrip()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = UndoManager(); undo.groupsByEvent = false

        // Made in a gap: on screen with its name field, not yet in the library, the route or the undo list.
        let id = try #require(store.beginPlaceStop(in: Self.slot, undoManager: undo))
        #expect(store.placeStops.map(\.id) == [id] && store.placeStopState.unsaved.contains(id) && !undo.canUndo)
        #expect(store.placeStopConnectorPoints.isEmpty)
        #expect(try await session.tripPlaceStops(tripID: tripID).isEmpty)

        // Named: kept, as 위치 추가; then renamed.
        step(undo) { store.choosePlaceStopCandidate(candidate("카페"), for: id, undoManager: undo) }
        #expect(undo.undoActionName == "위치 추가" && store.placeStopConnectorPoints.count == 1)
        step(undo) { store.renamePlaceStop(id, to: "찻집", undoManager: undo) }
        #expect(store.placeStops.map(\.name) == ["찻집"])

        undo.undo()
        #expect(store.placeStops.map(\.name) == ["카페"])
        undo.undo()
        #expect(store.placeStops.isEmpty)
        await store.placeStopState.writes?.value
        #expect(try await session.tripPlaceStops(tripID: tripID).isEmpty)

        // ⇧⌘Z twice: back as it was.
        undo.redo(); undo.redo()
        #expect(store.placeStops.map(\.name) == ["찻집"])
        await store.placeStopState.writes?.value
        #expect(try await session.tripPlaceStops(tripID: tripID).map(\.name) == ["찻집"])

        // A time typed, then taken out: two undos bring it back with its time before.
        let time = try #require(store.placeStops.first?.time)
        step(undo) { store.setPlaceStopTime(id, Self.start.addingTimeInterval(5_000), undoManager: undo) }
        step(undo) { store.removePlaceStop(id, undoManager: undo) }
        #expect(store.placeStops.isEmpty)
        undo.undo()
        #expect(store.placeStops.first?.timeIsEstimate == false)
        undo.undo()
        #expect(store.placeStops.map(\.name) == ["찻집"] && store.placeStops.first?.time == time && store.placeStops.first?.timeIsEstimate == true)
        await store.placeStopState.writes?.value
        #expect(try await session.tripPlaceStops(tripID: tripID).map(\.name) == ["찻집"])
    }

    @Test func escOnAStopNeverNamedLeavesNothingBehind() async throws {
        let (store, session, tripID, root) = try await openTrip()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = UndoManager(); undo.groupsByEvent = false

        let id = try #require(store.beginPlaceStop(in: Self.slot, undoManager: undo))
        #expect(store.placeStopState.placing == .stop(id))
        store.cancelPlacingStop(undoManager: undo)
        #expect(store.placeStops.isEmpty && store.placeStopState.placing == nil && store.placeStopState.naming == nil && !undo.canUndo)
        #expect(try await session.tripPlaceStopRevisions(tripID: tripID).isEmpty)

        // The same from its name field, and when the field closes another way.
        let other = try #require(store.beginPlaceStop(in: Self.slot, undoManager: undo))
        store.cancelNamingPlaceStop(other, undoManager: undo)
        let third = try #require(store.beginPlaceStop(in: Self.slot, undoManager: undo))
        store.placeStopState.naming = nil
        store.discardUnsavedPlaceStop(third)
        #expect(store.placeStops.isEmpty && !undo.canUndo)
        #expect(try await session.tripPlaceStopRevisions(tripID: tripID).isEmpty)
    }

    @Test func placingEndsWithItsDayAndMovesAStopOnItsOwnDayOnly() async throws {
        let (store, _, _, root) = try await openTrip()
        defer { try? FileManager.default.removeItem(at: root) }
        let undo = UndoManager(); undo.groupsByEvent = false
        let today = TripRecallDay(id: "day-1", number: 1, interval: DateInterval(start: Self.start, duration: 86_400))
        let tomorrow = TripRecallDay(id: "day-2", number: 2, interval: DateInterval(start: Self.start.addingTimeInterval(86_400), duration: 86_400))

        // A gap with no located neighbour waits for a click; another day ends that.
        store.beginPlacingStop(.new(RecallPlaceStopSlot(after: Self.start.addingTimeInterval(60))))
        store.placeStopDayChanged()
        #expect(store.placeStopState.placing == nil && !store.status.hasPrefix("지도를 클릭해"))

        let id = try #require(store.beginPlaceStop(in: Self.slot, undoManager: undo))
        // Placed with a click on its own day's map: kept, as 위치 추가.
        step(undo) { store.placeStopTapped(at: Self.b, on: today, undoManager: undo) }
        #expect(store.placeStops.first?.coordinate == Self.b && !store.placeStopState.unsaved.contains(id) && undo.undoActionName == "위치 추가")

        // Moving it from another day's map does nothing, and ends placing.
        store.beginPlacingStop(.stop(id))
        store.placeStopTapped(at: Self.a, on: tomorrow, undoManager: undo)
        #expect(store.placeStops.first?.coordinate == Self.b && store.placeStopState.placing == nil && undo.undoActionName == "위치 추가")

        // Esc in its name field now undoes its 위치 추가: nothing is left to undo.
        store.cancelNamingPlaceStop(id, undoManager: undo)
        #expect(store.placeStops.isEmpty && !undo.canUndo)
    }
}
