import Foundation
import CoreGraphics
import Observation
import JourneyCore

/// A route the owner is drawing on the day map, from one photo to a later one: the points they click,
/// how each leg between two points was travelled, and the line found for each leg. Every click routes
/// only the legs it touches; a leg's line is kept by its two ends and mode, so undo, redo and a mode
/// changed back show the earlier line again without routing it anew.
@MainActor @Observable
final class RecallOwnerRouteDraft {
    struct Endpoint: Equatable {
        let photoID: UUID
        let time: Date
        let coordinate: GeoCoordinate
    }
    enum Role: Equatable { case start, via, end }
    struct Node: Identifiable, Equatable {
        let id: UUID
        var coordinate: GeoCoordinate
        let role: Role
    }
    /// What a leg's line depends on: its two ends and the mode asked for.
    struct LegKey: Hashable {
        let fromLatitude, fromLongitude, toLatitude, toLongitude: Double
        let mode: TravelMode
        init(_ from: GeoCoordinate, _ to: GeoCoordinate, _ mode: TravelMode) {
            fromLatitude = from.latitude; fromLongitude = from.longitude
            toLatitude = to.latitude; toLongitude = to.longitude
            self.mode = mode
        }
    }
    /// One leg as the map draws it.
    struct ShownLeg: Identifiable {
        enum State: Equatable { case pending, roads, straight, unrouted }
        let id: String
        let state: State
        let geometry: [GeoCoordinate]
    }
    /// Everything undo needs to put the drawing back.
    struct Snapshot: Equatable {
        let tripID: UUID
        /// The trip day the route is drawn on (`TripRecallDay.id`).
        let dayKey: String
        let zoneID: String
        var start: Endpoint
        var end: Endpoint
        var nodes: [Node]
        /// The mode of each leg, `nodes.count - 1` of them; `.unknown` is a straight leg.
        var modes: [TravelMode]
        var selected: UUID?
        var mode: TravelMode
        let editingRouteID: UUID?
        var edited = false
    }
    /// 걷기, 차량, 자전거, 직선: the app's own names and symbols of the modes, and 직선 for a straight leg.
    static let modes: [TravelMode] = [.walking, .road, .cycling, .unknown]
    static func title(_ mode: TravelMode) -> String {
        mode == .unknown ? String(localized: "직선") : RecallUnknownHopText.choiceTitle(mode)
    }
    static func symbol(_ mode: TravelMode) -> String {
        mode == .unknown ? "line.diagonal" : RecallStageText.symbol(mode)
    }
    /// The drawing mode a hop's mode starts with: a train, a flight or a ferry is drawn straight; an
    /// unknown mode leaves the choice to the mode used last (nil).
    static func drawingMode(for mode: TravelMode?) -> TravelMode? {
        switch mode {
        case .walking: .walking
        case .road: .road
        case .cycling: .cycling
        case .rail, .flight, .ferry: .unknown
        case .unknown, nil: nil
        }
    }

    private(set) var session: Snapshot?
    /// Changes only when a drawing opens or closes, so the map's other content does not follow every click.
    private(set) var isActive = false
    /// A new drawing opened (the map frames it).
    private(set) var startToken: UUID?
    /// Asks the panel to take the keyboard again after a click on the map, which takes no focus.
    private(set) var focusToken = UUID()
    /// The mode chosen in the panel's picker; applied by `applyPickerMode`.
    var pickerMode: TravelMode = .walking
    /// Some leg has waited for its line for a moment.
    private(set) var showsProgress = false
    private(set) var isSaving = false
    /// The start and end photos' times while drawing, for the automatic lines the map dims.
    private(set) var span: DateInterval?
    /// The mode the next drawing starts with when no hop gives one.
    @ObservationIgnored var lastMode: TravelMode = .walking
    /// Where the day map stands a photo's icon (an estimate or a road move included), so a drawing
    /// starts and ends where the owner sees the photo. Set by the day map while it is shown.
    @ObservationIgnored var photoPosition: ((UUID) -> GeoCoordinate?)?
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Called for each leg routed, for tests.
    @ObservationIgnored var routeCount = 0

    private var results: [LegKey: RecallOwnerRoute.Leg] = [:]
    @ObservationIgnored private var resultOrder: [LegKey] = []
    @ObservationIgnored private var inflight: [LegKey: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var dragStart: Snapshot?
    @ObservationIgnored private var lastDragRoute = Date.distantPast
    @ObservationIgnored private var dragRouteTask: Task<Void, Never>?
    @ObservationIgnored var router: (any RecallRouteLegRouting)? {
        didSet {
            guard let router else { return }
            // A router over other areas (the ones just taken from the offline map among them) may join
            // a leg the last one could not: its faint link is asked again.
            if oldValue == nil || oldValue?.areaKeys != router.areaKeys { retryUnrouted() }
            dropStaleRoads(); ensureRouting()
        }
    }
    /// Called when a walk, drive or ride leg of the drawing is left a faint link, so the store can take
    /// the road areas it lacks from the offline map. Not while a point is dragged: only where it lands.
    @ObservationIgnored var onUnroutedLegs: (() -> Void)?
    static let cacheLimit = 256

    var hasUnsavedChanges: Bool { session?.edited == true }
    var selectedVia: Node? {
        guard let session, let id = session.selected else { return nil }
        return session.nodes.first { $0.id == id && $0.role == .via }
    }
    var viaCount: Int { session?.nodes.count { $0.role == .via } ?? 0 }

    // MARK: Opening and closing

    func begin(_ snapshot: Snapshot, preloaded: [LegKey: RecallOwnerRoute.Leg] = [:]) {
        cancelAll()
        for (key, leg) in preloaded { store(key, leg) }
        dropStaleRoads()
        session = snapshot
        pickerMode = snapshot.mode
        isActive = true; isSaving = false
        startToken = UUID(); focusToken = UUID()
        updateSpan()
        ensureRouting()
    }
    func end() {
        cancelAll()
        session = nil; isActive = false; isSaving = false; span = nil
        showsProgress = false
    }
    func setSaving(_ saving: Bool) { isSaving = saving }
    private func cancelAll() {
        for entry in inflight.values { entry.task.cancel() }
        inflight = [:]
        dragRouteTask?.cancel(); dragRouteTask = nil
        progressTask?.cancel(); progressTask = nil
        dragStart = nil
    }
    func snapshot() -> Snapshot? { session }
    /// Puts back what undo kept; every line it needs is already kept, so nothing is routed again.
    func restore(_ snapshot: Snapshot) {
        // A save under way keeps what it is saving.
        guard !isSaving else { return }
        session = snapshot
        pickerMode = snapshot.mode
        if !isActive { isActive = true; startToken = UUID() }
        updateSpan()
        ensureRouting()
    }

    // MARK: Editing

    private func edit(_ name: String, _ change: (inout Snapshot) -> Bool) {
        guard var next = session, !isSaving else { return }
        let before = next
        guard change(&next) else { return }
        next.edited = true
        Self.followSelection(&next)
        session = next
        pickerMode = next.mode
        register(before, name: name)
        updateSpan()
        ensureRouting()
        focusToken = UUID()
    }
    private func register(_ snapshot: Snapshot, name: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { draft in
            guard let current = draft.session, !draft.isSaving else { return }
            draft.restore(snapshot)
            draft.register(current, name: name)
        }
        undoManager.setActionName(name)
    }

    func select(_ id: UUID) {
        guard var next = session, next.nodes.contains(where: { $0.id == id }) else { return }
        next.selected = id
        Self.followSelection(&next)
        session = next
        pickerMode = next.mode
        focusToken = UUID()
    }
    /// The picker shows the mode of the stretch leaving the selected point (the last one when the end
    /// is selected): the stretch the next mode change starts from.
    private static func followSelection(_ draft: inout Snapshot) {
        guard !draft.modes.isEmpty, let index = draft.nodes.firstIndex(where: { $0.id == draft.selected }) else { return }
        draft.mode = draft.modes[min(index, draft.modes.count - 1)]
    }

    /// A point clicked on the map, put right after the selected one (before the end when the end is
    /// selected) and selected, so clicking in order traces the way. It takes the mode of the leg it splits.
    func add(_ coordinate: GeoCoordinate) {
        edit(String(localized: "경로 점 추가")) { draft in
            guard draft.nodes.count < RecallOwnerRoute.maximumWaypoints else { return false }
            var at = draft.nodes.firstIndex { $0.id == draft.selected } ?? (draft.nodes.count - 1)
            // A second click of a double click lands on the point the first one made.
            guard GeoMath.distance(draft.nodes[at].coordinate, coordinate) >= 1 else { return false }
            if draft.nodes[at].role == .end { at -= 1 }
            let node = Node(id: UUID(), coordinate: coordinate, role: .via)
            let mode = at < draft.modes.count ? draft.modes[at] : draft.mode
            draft.nodes.insert(node, at: at + 1)
            if at < draft.modes.count { draft.modes.insert(mode, at: at) } else { draft.modes.append(mode) }
            draft.selected = node.id
            return true
        }
    }

    func move(_ id: UUID, to coordinate: GeoCoordinate) {
        edit(String(localized: "경로 점 옮기기")) { draft in
            guard let index = draft.nodes.firstIndex(where: { $0.id == id && $0.role == .via }) else { return false }
            draft.nodes[index].coordinate = coordinate
            draft.selected = id
            return true
        }
    }

    /// While a point is dragged: its two legs are drawn straight and routed again at most every 200 ms.
    func drag(_ id: UUID, to coordinate: GeoCoordinate) {
        guard var next = session, !isSaving, let index = next.nodes.firstIndex(where: { $0.id == id && $0.role == .via }) else { return }
        if dragStart == nil { dragStart = next }
        next.nodes[index].coordinate = coordinate
        next.selected = id
        session = next
        let wait = 0.2 - Date().timeIntervalSince(lastDragRoute)
        guard wait > 0 else { lastDragRoute = Date(); ensureRouting(); return }
        guard dragRouteTask == nil else { return }
        dragRouteTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            guard let self, !Task.isCancelled else { return }
            self.dragRouteTask = nil
            self.lastDragRoute = Date()
            self.ensureRouting()
        }
    }
    func endDrag() {
        dragRouteTask?.cancel(); dragRouteTask = nil
        guard let before = dragStart, var next = session else { return }
        dragStart = nil
        next.edited = true
        session = next
        if before.nodes != next.nodes { register(before, name: String(localized: "경로 점 옮기기")) }
        ensureRouting()
        focusToken = UUID()
    }

    /// Takes a clicked point out; its two legs become one, routed once. The start and end photos stay.
    func remove(_ id: UUID) {
        edit(String(localized: "경로 점 지우기")) { draft in
            guard let index = draft.nodes.firstIndex(where: { $0.id == id && $0.role == .via }) else { return false }
            draft.nodes.remove(at: index)
            if index < draft.modes.count { draft.modes.remove(at: index) } else { draft.modes.removeLast() }
            draft.selected = draft.nodes[index - 1].id
            return true
        }
    }
    /// Delete: the selected point, or the last one clicked when none is selected.
    func removeSelectedOrLast() {
        if let via = selectedVia { remove(via.id) }
        else if let last = session?.nodes.last(where: { $0.role == .via }) { remove(last.id) }
    }

    /// The mode from the selected point to the end; with the start selected, of the whole route.
    func setMode(_ mode: TravelMode) {
        lastMode = mode
        edit(String(localized: "이동 수단 바꾸기")) { draft in
            let from = draft.nodes.firstIndex { $0.id == draft.selected } ?? 0
            let changed = draft.mode != mode || draft.modes[min(from, draft.modes.count)...].contains { $0 != mode }
            draft.mode = mode
            for index in draft.modes.indices where index >= from { draft.modes[index] = mode }
            return changed
        }
        pickerMode = session?.mode ?? mode
    }
    func applyPickerMode() {
        guard let session, pickerMode != session.mode else { return }
        setMode(pickerMode)
    }

    // MARK: Lines

    private func keys(_ snapshot: Snapshot) -> [LegKey] {
        zip(snapshot.nodes, snapshot.nodes.dropFirst()).enumerated().map { index, pair in
            LegKey(pair.0.coordinate, pair.1.coordinate, snapshot.modes[index])
        }
    }
    /// Each leg as the map draws it; a road leg's off-road end is its own faint piece.
    var shownLegs: [ShownLeg] {
        guard let session else { return [] }
        return zip(session.nodes, session.nodes.dropFirst()).enumerated().flatMap { index, pair -> [ShownLeg] in
            let key = LegKey(pair.0.coordinate, pair.1.coordinate, session.modes[index])
            let id = "\(pair.0.id):\(pair.1.id)"
            guard let leg = results[key] else { return [ShownLeg(id: id, state: .pending, geometry: [pair.0.coordinate, pair.1.coordinate])] }
            let state: ShownLeg.State = switch leg.basis { case .roads: .roads; case .straight: .straight; case .unrouted: .unrouted }
            return leg.pieces.enumerated().map { number, piece in
                ShownLeg(id: number == 0 ? id : "\(id):\(number)", state: piece.onRoad || leg.basis != .roads ? state : .unrouted, geometry: piece.geometry)
            }
        }
    }
    /// The legs as they would be saved now; one still routing is an unknown link.
    func legs() -> [RecallOwnerRoute.Leg] {
        guard let session else { return [] }
        return keys(session).enumerated().map { index, key in
            results[key] ?? .unrouted(session.nodes[index].coordinate, session.nodes[index + 1].coordinate, mode: key.mode)
        }
    }
    /// The walk, drive and ride legs of the drawing no road joined: those the road areas are missing for.
    func unroutedRoadLegs() -> [(key: LegKey, from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode)] {
        guard let session else { return [] }
        return keys(session).enumerated().compactMap { index, key in
            guard results[key]?.basis == .unrouted, Self.roadModes.contains(key.mode) else { return nil }
            return (key, session.nodes[index].coordinate, session.nodes[index + 1].coordinate, key.mode)
        }
    }
    private static let roadModes: Set<TravelMode> = [.walking, .road, .cycling]
    /// A road leg whose clicked end lay beyond the reach of any road (in the water, in a field, inside an
    /// airport) comes back starting or ending where it met the nearest one. A clicked point up to
    /// `OwnerRouteLegRouter.farReach` from it is set on that road, so the route runs along it instead of
    /// out to the point and back. A photo at an end, or a point clicked farther off, stays where it is,
    /// joined to the road by a straight piece drawn as an unknown link, never as road. The point is set
    /// as no step of its own (it is where the click lands), and not while it is dragged or saved.
    private func joined(_ leg: RecallOwnerRoute.Leg, from: GeoCoordinate, to: GeoCoordinate) -> RecallOwnerRoute.Leg {
        guard leg.basis == .roads, let first = leg.geometry.first, let last = leg.geometry.last, first != from || last != to else { return leg }
        if dragStart == nil, !isSaving, var next = session {
            var changed = false
            let reach = OwnerRouteLegRouter.farReach + 1
            for index in next.nodes.indices where next.nodes[index].role == .via {
                if first != from, next.nodes[index].coordinate == from, GeoMath.distance(from, first) <= reach {
                    next.nodes[index].coordinate = first; changed = true
                }
                if last != to, next.nodes[index].coordinate == to, GeoMath.distance(to, last) <= reach {
                    next.nodes[index].coordinate = last; changed = true
                }
            }
            if changed { session = next }
        }
        // Kept by the leg's two ends as clicked: undo may put a moved point back there.
        let geometry = (first == from ? [] : [from]) + leg.geometry + (last == to ? [] : [to])
        return RecallOwnerRoute.Leg(mode: leg.mode, basis: leg.basis, geometry: geometry, datasetID: leg.datasetID, datasetDigest: leg.datasetDigest,
            offRoadStart: first != from, offRoadEnd: last != to)
    }
    private func noteUnrouted() {
        guard dragStart == nil, !isSaving, let onUnroutedLegs, !unroutedRoadLegs().isEmpty else { return }
        onUnroutedLegs()
    }
    /// Forgets the faint links of walk, drive and ride legs and stops the legs being routed, so each is
    /// routed again by the router now set.
    private func retryUnrouted() {
        for entry in inflight.values { entry.task.cancel() }
        inflight = [:]
        let faint = results.filter { $0.value.basis == .unrouted && Self.roadModes.contains($0.key.mode) }.map(\.key)
        guard !faint.isEmpty else { return }
        for key in faint { results[key] = nil }
        resultOrder.removeAll { results[$0] == nil }
    }
    var isRouting: Bool {
        guard let session else { return false }
        return keys(session).contains { results[$0] == nil }
    }
    var lengthMeters: Double { legs().reduce(0) { $0 + $1.lengthMeters } }

    /// "14:02 → 15:40 · 점 3개 · 2.4 km".
    var statusText: String {
        guard let session else { return "" }
        let times = "\(RecallText.time(session.start.time, zoneID: session.zoneID)) → \(RecallText.time(session.end.time, zoneID: session.zoneID))"
        return [times, viaCount > 0 ? String(localized: "점 \(String(describing: viaCount))개") : nil, PlannedRouteText.distance(lengthMeters),
                viaCount == 0 ? String(localized: "지도를 누르면 지나간 점이 더해집니다") : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// Starts the lines every leg still needs and drops the requests no leg needs any more.
    func ensureRouting() {
        guard let session else { return }
        let needed = keys(session)
        let wanted = Set(needed)
        for (key, entry) in inflight where !wanted.contains(key) { entry.task.cancel(); inflight[key] = nil }
        for (index, key) in needed.enumerated() where results[key] == nil && inflight[key] == nil {
            let from = session.nodes[index].coordinate, to = session.nodes[index + 1].coordinate
            if !Self.roadModes.contains(key.mode) {
                store(key, .straight(from, to)); continue
            }
            guard let router else { continue }
            let id = UUID()
            routeCount += 1
            let task = Task(priority: .userInitiated) { [weak self] in
                let leg: RecallOwnerRoute.Leg?
                do { leg = try await router.leg(from: from, to: to, mode: key.mode) }
                catch is CancellationError { leg = nil }
                catch { leg = .unrouted(from, to, mode: key.mode) }
                guard let self else { return }
                if self.inflight[key]?.id == id { self.inflight[key] = nil }
                // A line that came back is kept even when its leg changed meanwhile: undo may want it.
                // A leg that met its road away from a clicked point sets the point there and is routed again from it.
                let before = self.session?.nodes
                if let leg, !Task.isCancelled || leg.basis != .unrouted { self.store(key, self.joined(leg, from: from, to: to)) }
                if self.session?.nodes != before { self.ensureRouting() }
                self.updateProgress()
                if leg?.basis == .unrouted, !Task.isCancelled { self.noteUnrouted() }
            }
            inflight[key] = (id, task)
        }
        updateProgress()
        noteUnrouted()
    }
    /// Waits for the legs still routing, up to `timeout`, also while the router is still being made.
    func settle(timeout: Duration = .seconds(15)) async {
        let clock = ContinuousClock(), deadline = clock.now + timeout
        while isRouting, router == nil || !inflight.isEmpty, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    /// Road legs found in an area the router no longer holds as it is now (its roads were stored again)
    /// are found again rather than kept: saving checks each road leg's area.
    private func dropStaleRoads() {
        guard let keys = router?.areaKeys else { return }
        let stale = results.filter { $0.value.basis == .roads && !($0.value.areaKey.map(keys.contains) ?? false) }.map(\.key)
        guard !stale.isEmpty else { return }
        for key in stale { results[key] = nil }
        resultOrder.removeAll { results[$0] == nil }
    }
    private func store(_ key: LegKey, _ leg: RecallOwnerRoute.Leg) {
        if results[key] == nil { resultOrder.append(key) }
        results[key] = leg
        guard resultOrder.count > Self.cacheLimit else { return }
        let needed = session.map { Set(keys($0)) } ?? []
        if let index = resultOrder.firstIndex(where: { !needed.contains($0) }) {
            results[resultOrder.remove(at: index)] = nil
        }
    }
    private func updateProgress() {
        guard isRouting else { progressTask?.cancel(); progressTask = nil; if showsProgress { showsProgress = false }; return }
        guard progressTask == nil, !showsProgress else { return }
        progressTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.progressTask = nil
            self.showsProgress = self.isRouting
        }
    }
    private func updateSpan() {
        guard let session, session.end.time > session.start.time else { if span != nil { span = nil }; return }
        let next = DateInterval(start: session.start.time, end: session.end.time)
        if span != next { span = next }
    }
}

/// The pointer over the day map while a route is drawn, for the thin line from the selected point to
/// it. Kept apart from the drawing, so a mouse move redraws only that line.
@MainActor @Observable
final class RecallRouteDrawingPointer {
    private(set) var location: CGPoint?
    @ObservationIgnored private var last = Date.distantPast
    /// At most 30 times a second.
    func move(to point: CGPoint) {
        let now = Date()
        guard now.timeIntervalSince(last) >= 1.0 / 30 else { return }
        last = now
        location = point
    }
    func end() { if location != nil { location = nil } }
}
