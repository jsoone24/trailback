import Foundation
import Testing
@testable import JourneyCore
@testable import Journey

/// Drawing a route on the day map: each click routes only the legs it touches, undo puts back the
/// lines already found, and a leg no road joins stays a faint link while the drawing stays editable.
/// A stub router stands in for the stored road areas.
@MainActor
struct RecallOwnerRouteDraftTests {
    /// Answers each leg with a bend halfway, counting the legs asked for.
    final class StubRouter: RecallRouteLegRouting, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let fails: Bool
        /// Legs whose start lies west of this longitude wait this long first.
        let slowWestOf: Double?
        init(fails: Bool = false, slowWestOf: Double? = nil) { self.fails = fails; self.slowWestOf = slowWestOf }
        var calls: Int { lock.withLock { count } }
        func leg(from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode) async throws -> RecallOwnerRoute.Leg {
            lock.withLock { count += 1 }
            if let slowWestOf, from.longitude < slowWestOf { try await Task.sleep(for: .milliseconds(300)) }
            if fails { throw URLError(.cannotFindHost) }
            let bend = try GeoCoordinate(latitude: (from.latitude + to.latitude) / 2 + 0.0001, longitude: (from.longitude + to.longitude) / 2)
            return .init(mode: mode, basis: .roads, geometry: [from, bend, to], datasetID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA"), datasetDigest: "synthetic")
        }
    }

    private let base = Date(timeIntervalSince1970: 1_781_400_000)
    private func point(_ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: 10, longitude: longitude) }
    private func endpoint(_ minutes: Double, _ longitude: Double) -> RecallOwnerRouteDraft.Endpoint {
        .init(photoID: UUID(), time: base.addingTimeInterval(minutes * 60), coordinate: point(longitude))
    }
    /// A drawing from a photo at 0 to one at 0.01, both ends set, walking.
    private func drawing(router: StubRouter) -> (RecallOwnerRouteDraft, UndoManager) {
        let draft = RecallOwnerRouteDraft(), undo = UndoManager()
        draft.undoManager = undo
        draft.router = router
        let start = endpoint(0, 0), last = endpoint(60, 0.01)
        let nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: start.coordinate, role: .start),
                     .init(id: UUID(), coordinate: last.coordinate, role: .end)]
        draft.begin(.init(tripID: UUID(), dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.walking], selected: nodes[0].id, mode: .walking, editingRouteID: nil))
        return (draft, undo)
    }
    private func settle(_ draft: RecallOwnerRouteDraft) async { await draft.settle(timeout: .seconds(5)) }
    /// Runs one undo or redo step; the manager groups by event, so each step is its own group here.
    private func step(_ undo: UndoManager, _ action: () -> Void) {
        undo.groupsByEvent = false
        undo.beginUndoGrouping(); action(); undo.endUndoGrouping()
    }

    @Test func aClickGoesAfterTheSelectedPointAndRoutesOnlyItsTwoLegs() async {
        let router = StubRouter()
        let (draft, _) = drawing(router: router)
        await settle(draft)
        #expect(router.calls == 1)
        draft.add(point(0.005))
        let session = draft.session!
        #expect(session.nodes.map(\.role) == [.start, .via, .end])
        #expect(session.selected == session.nodes[1].id)
        await settle(draft)
        #expect(router.calls == 3)
        #expect(draft.shownLegs.allSatisfy { $0.state == .roads })
        // The next click follows the new point, still before the end.
        draft.add(point(0.007))
        #expect(draft.session!.nodes.map(\.coordinate) == [point(0), point(0.005), point(0.007), point(0.01)])
        // Every leg starts and ends exactly at its points.
        await settle(draft)
        let legs = draft.legs(), nodes = draft.session!.nodes
        for (index, leg) in legs.enumerated() {
            #expect(leg.geometry.first == nodes[index].coordinate && leg.geometry.last == nodes[index + 1].coordinate)
        }
    }

    @Test func aPointAfterTheEndIsChosenStillGoesBeforeTheEnd() async {
        let (draft, _) = drawing(router: StubRouter())
        draft.select(draft.session!.nodes[1].id)
        draft.add(point(0.004))
        #expect(draft.session!.nodes.map(\.role) == [.start, .via, .end])
        #expect(draft.session!.nodes[1].coordinate == point(0.004))
    }

    @Test func deletingAPointJoinsItsLegsWithOneRouteAndTheEndsStay() async {
        let router = StubRouter()
        let (draft, _) = drawing(router: router)
        draft.add(point(0.003))
        await settle(draft)
        let before = router.calls
        draft.removeSelectedOrLast()
        #expect(draft.session!.nodes.map(\.role) == [.start, .end])
        await settle(draft)
        // The start-to-end leg was found before the point was added: no search at all.
        #expect(router.calls == before)
        draft.add(point(0.006)); await settle(draft)
        draft.add(point(0.008)); await settle(draft)
        let calls = router.calls
        draft.remove(draft.session!.nodes[1].id)
        await settle(draft)
        #expect(router.calls == calls + 1)
        let ends = draft.session!.nodes.filter { $0.role != .via }
        for node in ends { draft.remove(node.id) }
        #expect(draft.session!.nodes.filter { $0.role != .via }.count == 2)
    }

    @Test func movingAPointRoutesItsTwoLegsAgain() async {
        let router = StubRouter()
        let (draft, _) = drawing(router: router)
        draft.add(point(0.005)); await settle(draft)
        let calls = router.calls
        draft.move(draft.session!.nodes[1].id, to: point(0.004))
        await settle(draft)
        #expect(router.calls == calls + 2)
    }

    @Test func aModeChangeRoutesOnlyFromTheSelectedPointOn() async {
        let router = StubRouter()
        let (draft, _) = drawing(router: router)
        draft.add(point(0.003)); draft.add(point(0.006)); await settle(draft)
        let calls = router.calls
        draft.select(draft.session!.nodes[2].id)
        draft.setMode(.road)
        #expect(draft.session!.modes == [.walking, .walking, .road])
        await settle(draft)
        #expect(router.calls == calls + 1)
        // A straight stretch never asks the router.
        draft.select(draft.session!.nodes[0].id)
        draft.setMode(.unknown)
        await settle(draft)
        #expect(router.calls == calls + 1)
        #expect(draft.shownLegs.allSatisfy { $0.state == .straight })
        #expect(draft.legs().allSatisfy { $0.basis == .straight && $0.geometry.count == 2 })
    }

    @Test func undoAndRedoPutTheLinesBackWithoutRouting() async {
        let router = StubRouter()
        let (draft, undo) = drawing(router: router)
        await settle(draft)
        step(undo) { draft.add(point(0.004)) }
        await settle(draft)
        let added = draft.session!.nodes.map(\.coordinate), calls = router.calls
        step(undo) { draft.setMode(.road) }
        await settle(draft)
        let afterMode = router.calls
        #expect(undo.undoActionName == "이동 수단 바꾸기")
        undo.undo()
        #expect(draft.session!.modes == [.walking, .walking])
        undo.undo()
        #expect(draft.session!.nodes.count == 2)
        undo.redo()
        #expect(draft.session!.nodes.map(\.coordinate) == added)
        undo.redo()
        await settle(draft)
        #expect(router.calls == afterMode && afterMode == calls + 1)
        #expect(draft.shownLegs.allSatisfy { $0.state == .roads })
    }

    @Test func aLineThatArrivesForAPointMovedAwayIsNotShown() async {
        // Legs leaving west of 0.002 take a while; the point moves on before its first line returns.
        let router = StubRouter(slowWestOf: 0.002)
        let (draft, _) = drawing(router: router)
        await settle(draft)
        draft.add(point(0.001))
        let via = draft.session!.nodes[1].id
        draft.move(via, to: point(0.008))
        await settle(draft)
        try? await Task.sleep(for: .milliseconds(400))
        let nodes = draft.session!.nodes
        #expect(nodes[1].coordinate == point(0.008))
        for (index, leg) in draft.shownLegs.enumerated() {
            #expect(leg.geometry.first == nodes[index].coordinate && leg.geometry.last == nodes[index + 1].coordinate)
        }
    }

    @Test func aRouterThatFailsLeavesAFaintLinkAndTheDrawingEditable() async {
        let (draft, _) = drawing(router: StubRouter(fails: true))
        await settle(draft)
        #expect(draft.shownLegs.map(\.state) == [.unrouted])
        #expect(draft.legs().first?.basis == .unrouted && draft.legs().first?.mode == .walking)
        draft.add(point(0.004)); await settle(draft)
        #expect(draft.shownLegs.map(\.state) == [.unrouted, .unrouted])
        #expect(draft.statusText.contains("점 1개"))
    }

    @Test func aFaintLegIsRoutedAgainOnceTheRoadAreasChangeAndAskedAboutOnce() async {
        let (draft, _) = drawing(router: StubRouter(fails: true))
        var asked = 0
        draft.onUnroutedLegs = { asked += 1 }
        await settle(draft)
        #expect(draft.shownLegs.map(\.state) == [.unrouted])
        #expect(draft.unroutedRoadLegs().map(\.mode) == [.walking])
        #expect(asked >= 1)
        // The same areas again: the faint link stands, nothing is routed anew.
        let sameAreas = StubRouter(fails: true)
        draft.router = sameAreas
        await settle(draft)
        #expect(sameAreas.calls == 0)
        // Areas taken from the offline map: the router over them joins the leg.
        let widened = AreaRouter(keys: ["00000000-0000-0000-0000-0000000000BB|now"])
        draft.router = widened
        await settle(draft)
        #expect(widened.calls == 1)
        #expect(draft.shownLegs.map(\.state) == [.roads])
        #expect(draft.unroutedRoadLegs().isEmpty)
    }

    /// A road along latitude 10, as the leg router answers: an end off the road is left off, and the
    /// leg starts or ends where it meets the road.
    final class ShoreRouter: RecallRouteLegRouting, @unchecked Sendable {
        func leg(from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode) async throws -> RecallOwnerRoute.Leg {
            let geometry = [try GeoCoordinate(latitude: 10, longitude: from.longitude), try GeoCoordinate(latitude: 10, longitude: to.longitude)]
            return .init(mode: mode, basis: .roads, geometry: geometry, datasetID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA"), datasetDigest: "synthetic")
        }
    }

    @Test func aPointDroppedInTheWaterIsSetOnTheRoadItsLegsMeet() async throws {
        let draft = RecallOwnerRouteDraft(), undo = UndoManager()
        draft.undoManager = undo
        draft.router = ShoreRouter()
        // The arrival photo was taken out on the water.
        let start = endpoint(0, 0)
        let last = RecallOwnerRouteDraft.Endpoint(photoID: UUID(), time: base.addingTimeInterval(3600), coordinate: try GeoCoordinate(latitude: 10.004, longitude: 0.01))
        let nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: start.coordinate, role: .start),
                     .init(id: UUID(), coordinate: last.coordinate, role: .end)]
        draft.begin(.init(tripID: UUID(), dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.walking], selected: nodes[0].id, mode: .walking, editingRouteID: nil))
        await settle(draft)
        // About 390 m off the road, within the reach a clicked point is moved.
        draft.add(try GeoCoordinate(latitude: 10.0035, longitude: 0.005))
        await settle(draft); await settle(draft)
        let session = draft.session!
        #expect(session.nodes[1].coordinate == (try GeoCoordinate(latitude: 10, longitude: 0.005)))
        // The photos stay where they are; only the arrival photo's own piece leaves the road, drawn as an unknown link.
        #expect(session.nodes.first?.coordinate == start.coordinate && session.nodes.last?.coordinate == last.coordinate)
        #expect(draft.shownLegs.map(\.state) == [.roads, .roads, .unrouted])
        #expect(draft.shownLegs.last?.geometry == [try GeoCoordinate(latitude: 10, longitude: 0.01), last.coordinate])
        #expect(Set(draft.shownLegs.map(\.id)).count == 3)
        let legs = draft.legs()
        #expect(legs[0].geometry.allSatisfy { $0.latitude == 10 } && legs[0].offRoadStart == nil && legs[0].offRoadEnd == nil)
        #expect(legs[1].geometry.dropLast().allSatisfy { $0.latitude == 10 } && legs[1].geometry.last == last.coordinate && legs[1].offRoadEnd == true)
        for (index, leg) in legs.enumerated() {
            #expect(leg.geometry.first == session.nodes[index].coordinate && leg.geometry.last == session.nodes[index + 1].coordinate)
        }
        // It took no step of its own: one undo takes the point away.
        undo.undo()
        #expect(draft.session!.nodes.count == 2)
    }

    @Test func aPointClickedFarFromAnyRoadStaysAndItsPiecesToTheRoadAreFaint() async throws {
        let draft = RecallOwnerRouteDraft(), undo = UndoManager()
        draft.undoManager = undo
        draft.router = ShoreRouter()
        let start = endpoint(0, 0), last = endpoint(60, 0.01)
        let nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: start.coordinate, role: .start),
                     .init(id: UUID(), coordinate: last.coordinate, role: .end)]
        draft.begin(.init(tripID: UUID(), dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.walking], selected: nodes[0].id, mode: .walking, editingRouteID: nil))
        await settle(draft)
        // About 900 m off the road: farther than a click is moved, so the point stays where it was clicked.
        let clicked = try GeoCoordinate(latitude: 10.0081, longitude: 0.005)
        draft.add(clicked)
        await settle(draft); await settle(draft)
        #expect(draft.session!.nodes[1].coordinate == clicked)
        #expect(draft.shownLegs.map(\.state) == [.roads, .unrouted, .unrouted, .roads])
        let legs = draft.legs()
        #expect(legs[0].offRoadEnd == true && legs[0].geometry.last == clicked && legs[1].offRoadStart == true && legs[1].geometry.first == clicked)
    }

    @Test func cancellingKeepsTheDraftForUndo() async {
        let store = ArchiveStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        let draft = store.routeDrawing
        draft.undoManager = undo
        draft.router = StubRouter()
        let start = endpoint(0, 0), last = endpoint(60, 0.01)
        let tripID = UUID()
        store.selectedTripID = tripID
        let nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: start.coordinate, role: .start),
                     .init(id: UUID(), coordinate: last.coordinate, role: .end)]
        draft.begin(.init(tripID: tripID, dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.walking], selected: nodes[0].id, mode: .walking, editingRouteID: nil))
        undo.beginUndoGrouping(); draft.add(point(0.005)); undo.endUndoGrouping()
        let drawn = draft.session!.nodes.map(\.coordinate)
        undo.beginUndoGrouping(); store.cancelRouteDrawing(); undo.endUndoGrouping()
        #expect(draft.session == nil && !draft.isActive)
        #expect(undo.undoActionName == "경로 그리기 취소")
        undo.undo()
        #expect(draft.session?.nodes.map(\.coordinate) == drawn)
        #expect(draft.isActive)
        // A drawing nothing was changed in closes without leaving anything to undo.
        let fresh = RecallOwnerRouteDraft.Snapshot(tripID: tripID, dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.walking], selected: nodes[0].id, mode: .walking, editingRouteID: nil)
        undo.removeAllActions()
        draft.begin(fresh)
        store.cancelRouteDrawing()
        #expect(!undo.canUndo)
    }

    /// Holds the stored areas as one with a known digest: a road leg found elsewhere is old.
    final class AreaRouter: RecallRouteLegRouting, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let areaKeys: Set<String>?
        init(keys: Set<String>) { areaKeys = keys }
        var calls: Int { lock.withLock { count } }
        func leg(from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode) async throws -> RecallOwnerRoute.Leg {
            lock.withLock { count += 1 }
            return .init(mode: mode, basis: .roads, geometry: [from, to], datasetID: UUID(uuidString: "00000000-0000-0000-0000-0000000000BB"), datasetDigest: "now")
        }
    }

    @Test func aRoadLegFoundInAnOlderCopyOfTheRoadsIsFoundAgain() async {
        let draft = RecallOwnerRouteDraft()
        let start = endpoint(0, 0), last = endpoint(60, 0.01)
        let nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: start.coordinate, role: .start),
                     .init(id: UUID(), coordinate: last.coordinate, role: .end)]
        let old = RecallOwnerRoute.Leg(mode: .walking, basis: .roads, geometry: [start.coordinate, last.coordinate],
            datasetID: UUID(uuidString: "00000000-0000-0000-0000-0000000000BB"), datasetDigest: "before")
        draft.begin(.init(tripID: UUID(), dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.walking], selected: nodes[0].id, mode: .walking, editingRouteID: nil),
            preloaded: [.init(start.coordinate, last.coordinate, .walking): old])
        #expect(draft.legs().first?.datasetDigest == "before")
        let router = AreaRouter(keys: ["00000000-0000-0000-0000-0000000000BB|now"])
        draft.router = router
        await settle(draft)
        #expect(router.calls == 1)
        #expect(draft.legs().first?.datasetDigest == "now")
    }

    @Test func thePickerShowsTheModeOfTheStretchLeavingTheSelectedPoint() async {
        let (draft, _) = drawing(router: StubRouter())
        draft.add(point(0.003)); draft.add(point(0.006))
        // Traced to the last point and switched to 자동차: only the last stretch changes.
        draft.setMode(.road)
        #expect(draft.session!.modes == [.walking, .walking, .road])
        draft.select(draft.session!.nodes[0].id)
        #expect(draft.pickerMode == .walking && draft.session!.mode == .walking)
        draft.select(draft.session!.nodes[2].id)
        #expect(draft.pickerMode == .road)
        // The end selected: the stretch arriving at it.
        draft.select(draft.session!.nodes[3].id)
        #expect(draft.pickerMode == .road)
        // A point added after the start takes the mode of the stretch it splits, and the picker shows it.
        draft.select(draft.session!.nodes[0].id)
        draft.add(point(0.001))
        #expect(draft.pickerMode == .walking)
    }

    @Test func aSecondClickOnTheSamePlaceAddsNoPoint() {
        let (draft, _) = drawing(router: StubRouter())
        draft.add(point(0.004)); draft.add(point(0.004))
        #expect(draft.session!.nodes.count == 3)
    }

    @Test func nothingChangesWhileTheDrawingIsBeingSaved() async {
        let (draft, undo) = drawing(router: StubRouter())
        step(undo) { draft.add(point(0.004)) }
        let drawn = draft.session!
        draft.setSaving(true)
        undo.undo()
        draft.add(point(0.006))
        #expect(draft.session == drawn)
        draft.setSaving(false)
    }

    @Test func aHopsModeChoosesTheDrawingModeOrLeavesItToTheLastOne() {
        #expect(RecallOwnerRouteDraft.drawingMode(for: .walking) == .walking)
        #expect(RecallOwnerRouteDraft.drawingMode(for: .road) == .road)
        #expect(RecallOwnerRouteDraft.drawingMode(for: .cycling) == .cycling)
        #expect(RecallOwnerRouteDraft.drawingMode(for: .rail) == .unknown)
        #expect(RecallOwnerRouteDraft.drawingMode(for: .unknown) == nil)
        #expect(RecallOwnerRouteDraft.drawingMode(for: nil) == nil)
    }

    @Test func theStatusLineSaysWhatAClickDoesNext() {
        // A drawing opens with both photos set: its two times, then what a click on the map adds.
        let (ended, _) = drawing(router: StubRouter())
        #expect(ended.statusText.contains(" → "))
        #expect(ended.statusText.hasSuffix("지도를 누르면 지나간 점이 더해집니다"))
        ended.add(point(0.004))
        #expect(!ended.statusText.contains("지나간 점이 더해집니다") && ended.statusText.contains("점 1개"))
    }

    @Test func closingADrawingTakesItsStepsOffTheEditMenuAndGivesTheTimeFilterBack() {
        let store = ArchiveStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        let draft = store.routeDrawing
        draft.undoManager = undo
        let start = endpoint(0, 0), last = endpoint(60, 0.01)
        let nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: start.coordinate, role: .start),
                     .init(id: UUID(), coordinate: last.coordinate, role: .end)]
        draft.begin(.init(tripID: UUID(), dayKey: "day", zoneID: "UTC", start: start, end: last, nodes: nodes,
            modes: [.unknown], selected: nodes[0].id, mode: .unknown, editingRouteID: nil))
        store.routeDrawingTimeFilter = true
        undo.beginUndoGrouping(); draft.add(point(0.005)); undo.endUndoGrouping()
        #expect(undo.canUndo)
        store.closeRouteDrawing()
        #expect(!undo.canUndo && !draft.isActive)
        #expect(store.recallDayPresentation.timeFilter && store.routeDrawingTimeFilter == nil)
    }
}
