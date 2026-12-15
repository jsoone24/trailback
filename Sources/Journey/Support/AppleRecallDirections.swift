import AppKit
import Foundation
import MapKit
import Observation
import JourneyCore

/// The open trip's hops, as the itinerary's rows and the "?" hops read them, and the lines this Mac
/// draws for them: a train along the retained railway, a flight as an arc, a ferry over the water through
/// its photos, and a 기타 move straight between its ends. Nothing is sent anywhere, and nothing it draws
/// is saved. A walk, drive or ride is drawn only by a road 동선 계산 saved on this Mac from
/// OpenStreetMap; without one the map falls through to the photo-order, flight or 미확인 line.
@MainActor @Observable
final class AppleRecallDirections {
    /// Who drew a line here: this Mac along the retained OpenStreetMap railway.
    enum Provider: String {
        case openStreetMap
        /// The name a "?" on the map gives it.
        var shortName: String { "OSM" }
    }
    /// The app's own first guess a planned hop's row shows when nothing chosen, saved or drawn says how
    /// the hop was travelled. A walk, drive or ride is drawn only by a road saved on this Mac; without one
    /// the map has no road for the hop, so its row shows "?" rather than a mode that reads as set.
    /// Choosing the mode in the row still saves it and searches for its road.
    func rowGuess(_ request: RecallOnlineRoadPlan.Request) -> TravelMode? { rowGuess(request.mode) }
    /// The same for any first guess: a hop the plan left open, guessed from its move's alternatives.
    func rowGuess(_ mode: TravelMode?) -> TravelMode? {
        guard let mode, mode != .unknown, ![.walking, .road, .cycling].contains(mode) else { return nil }
        return mode
    }
    /// Whether anything is drawn for the open trip: a train, flight, ferry or 기타 move.
    private var isActive: Bool { plan?.requests.contains(where: isLocal) == true }
    private(set) var plan: RecallOnlineRoadPlan?
    /// Every line on the maps, in time order. Under the day map's time cursor each leg is its own
    /// line, so it appears when its photo is reached; elsewhere legs that meet are one line.
    private(set) var lines: [AppleRecallRouteLine] = []
    /// The lines as the whole-trip map takes them: the same lines, but only in the paced bunches. A
    /// leg under the day map's cursor reaches the day map at once; on the whole-trip map each one
    /// would replace its run, the photo links around it and the arrows while the owner pans.
    private(set) var overviewLines: [AppleRecallRouteLine] = []
    /// The lines changed since the whole-trip map last took them.
    @ObservationIgnored private var overviewBehind = false
    /// The same lines by request, so a row finds its own without scanning the trip.
    private(set) var linesByRequest: [String: [AppleRecallRouteLine]] = [:]
    /// Each run of flights the owner chose that meet (`flightRuns`, at least two): when it left and landed,
    /// and its first and last position on the ground. The maps draw it as one flight (`joiningFlights`).
    /// `firstRequestID`: the request of its first flight, whose line in the itinerary stands for the run.
    struct JoinedFlight: Equatable { let start: Date, end: Date, from: GeoCoordinate, to: GeoCoordinate; var firstRequestID: String? = nil }
    @ObservationIgnored private(set) var joinedFlights: [JoinedFlight] = []
    /// The joined flight a move from `start` to `end` lies in, if any.
    func joinedFlight(over start: Date, _ end: Date) -> JoinedFlight? {
        joinedFlights.first { $0.start <= start.addingTimeInterval(1) && end <= $0.end.addingTimeInterval(1) }
    }
    /// The joined flights of `lines`: each run of at least two (`flightRuns`), from its first line's start to its last's end.
    static func joinedFlightSpans(_ lines: [AppleRecallRouteLine], chosen: (AppleRecallRouteLine) -> Bool = { _ in true }) -> [JoinedFlight] {
        flightRuns(lines, chosen: chosen).compactMap { run in
            guard run.count > 1, let last = run.max(by: { $0.end < $1.end }), let from = run[0].geometry.first, let to = last.geometry.last else { return nil }
            return JoinedFlight(start: run[0].start, end: last.end, from: from, to: to, firstRequestID: run[0].requestID)
        }
    }
    /// The mode a request is drawn with, once a line of it is on the map.
    func drawnMode(_ requestID: String) -> TravelMode? { linesByRequest[requestID]?.first?.mode }
    /// Legs that could not be connected, by leg id, with what the maps' "?" says about them: the request
    /// and leg (nil for a whole request), and what was tried with which mode and what went wrong.
    struct HopFailure: Equatable {
        let requestID: String
        let leg: Int?
        let detail: RecallHopLookupFailure
    }
    /// Not observed: it changes with every leg. The maps and the itinerary follow `hopRevision`,
    /// which moves on the same throttle as the lines.
    @ObservationIgnored private(set) var failureDetails: [String: HopFailure] = [:]
    /// Moves on when the lines, the failures or the previewed modes the "?" hops are read from
    /// change, at most as often as lines reach the maps.
    private(set) var hopRevision = 0
    @ObservationIgnored private var failuresChanged = false
    @ObservationIgnored private var hopCache: (key: String, table: RecallUnknownHops.Table)?
    /// Why a request has no line on the map, once its lookup is over: nil while a line is drawn or
    /// the request is still waiting.
    func unknownReason(_ request: RecallOnlineRoadPlan.Request) -> RecallUnknownHopReason? {
        guard linesByRequest[request.id] == nil else { return nil }
        let ids = RecallDirectionsQueue.legIDs(request, mode: drawnMode(request)) + [request.id + ":time"]
        return ids.lazy.compactMap { self.failureDetails[$0]?.detail }.first.map(RecallUnknownHopReason.lookup)
    }
    /// A leg failed: the "?" hops follow with the next bunch of lines.
    private func recordFailure(_ id: String, request: RecallOnlineRoadPlan.Request, leg: Int?, detail: RecallHopLookupFailure) {
        failureDetails[id] = HopFailure(requestID: request.id, leg: leg, detail: detail)
        failuresChanged = true
        publish(request)
    }
    private func keepFailures(_ keep: (String) -> Bool) {
        let details = failureDetails.filter { keep($0.key) }
        if details.count != failureDetails.count { failureDetails = details; hopRevision &+= 1 }
    }

    /// The trip's "?" hops, the one list the maps and the itinerary read: each request whose lookup
    /// ended without a line, and each move the plan left out, unless a route `covers` returns (stored
    /// routes and recorded tracks, train rides) is drawn over that time instead. Made again only when
    /// `hopRevision`, the plan or `coversKey` changes. The key it returns names that state.
    func unknownHops(coversKey: String, covers: () -> [(start: Date, end: Date)]) -> (key: String, table: RecallUnknownHops.Table) {
        guard let plan else { return ("none", .empty) }
        let key = "\(plan.fingerprint):\(hopRevision):\(coversKey)"
        if let hopCache, hopCache.key == key { return hopCache }
        var candidates: [RecallUnknownHops.Candidate] = []
        // The first failed leg of each request without a line, among the legs of the mode it is drawn with now.
        var legs: [String: Set<String>] = [:], chosen: [String: (id: String, failure: HopFailure)] = [:]
        for (id, failure) in failureDetails where linesByRequest[failure.requestID] == nil {
            guard let request = requestIndex[failure.requestID] else { continue }
            let current = legs[request.id] ?? Set(RecallDirectionsQueue.legIDs(request, mode: drawnMode(request)) + [request.id + ":time"])
            legs[request.id] = current
            guard current.contains(id) else { continue }
            if let previous = chosen[request.id], (previous.failure.leg ?? -1, previous.id) <= (failure.leg ?? -1, id) { continue }
            chosen[request.id] = (id, failure)
        }
        for (id, failure) in chosen.values {
            guard let request = requestIndex[failure.requestID], let first = request.points.first, let last = request.points.last else { continue }
            let ends = failure.leg.flatMap { leg in leg + 1 < request.points.count ? (request.points[leg], request.points[leg + 1]) : nil } ?? (first, last)
            candidates.append(.init(id: id, movementID: request.movementID, requestID: request.id,
                start: ends.0.time ?? request.start, end: ends.1.time ?? request.end,
                from: ends.0.coordinate, to: ends.1.coordinate, reason: .lookup(failure.detail), acceptsMode: true))
        }
        for hop in plan.unrouted {
            candidates.append(.init(id: "unrouted:\(hop.movementID)", movementID: hop.movementID, requestID: nil,
                start: hop.start, end: hop.end, from: hop.from, to: hop.to, reason: hop.reason, acceptsMode: hop.acceptsMode))
        }
        // A move between two flights the owner chose is part of the one flight the maps draw over them.
        let flown = joinedFlights.map { (start: $0.start, end: $0.end) }
        let result = (key, RecallUnknownHops.table(candidates: candidates, covers: covers() + flown, previewing: Set(modeOverrides.keys)))
        hopCache = result
        return result
    }
    private(set) var isRunning = false
    /// Lines of days not on the day map reach the maps at most this often while few are drawn. Each
    /// bunch redraws every line of the maps, so with many lines drawn they come less often (up to every
    /// 6 s) and the maps stay smooth.
    static let flushInterval: TimeInterval = 0.75
    private var flushSpacing: TimeInterval { min(6, max(Self.flushInterval, Double(linesByRequest.count) / 150)) }
    /// The pane whose map has a time cursor: its legs stay apart and reach it at once.
    static let dayPane = "day"
    var modeOverrides: [String: TravelMode] = [:]
    /// A mode saved for a request while the plan that carries it is still being made: the row shows it
    /// as the hop's saved mode at once, not the plan's old one. `landed` once its save is written: the
    /// next plan speaks for the hop from then on.
    struct SavingHold: Equatable { let mode: TravelMode; let token: UUID; var landed = false }
    private(set) var savingHolds: [String: SavingHold] = [:] { didSet { onSavingChanged?(hasSavingHolds) } }
    /// Told whether a mode's save is still being written after every change of the holds; set by the store.
    @ObservationIgnored var onSavingChanged: ((Bool) -> Void)?
    /// The mode saved for this request that its plan does not carry yet.
    func savingMode(_ requestID: String) -> TravelMode? { savingHolds[requestID]?.mode }
    /// Whether a mode's save is still being written; background work waits for it.
    var hasSavingHolds: Bool { savingHolds.values.contains { !$0.landed } }
    /// Requests opened as an inferred train that found no railway: read as a road instead.
    @ObservationIgnored private var fallbackModes: [String: TravelMode] = [:]
    /// The mode a request is drawn with now: the owner's preview, the fallback of a train without a
    /// railway, or the plan's own.
    private func drawnMode(_ request: RecallOnlineRoadPlan.Request) -> TravelMode {
        modeOverrides[request.id] ?? fallbackModes[request.id] ?? request.mode
    }
    /// A train, a flight, a ferry or a 기타 move: drawn on this Mac.
    private func isLocal(_ request: RecallOnlineRoadPlan.Request) -> Bool {
        let mode = drawnMode(request)
        return [.rail, .flight, .ferry].contains(mode) || (mode == .unknown && request.isOther)
    }
    @ObservationIgnored private var contextKey = ""
    /// Train rides: the hops inside one are drawn by the ride, not by the worker.
    @ObservationIgnored private var railIntervals: [DateInterval] = []
    func setRailIntervals(_ intervals: [DateInterval]) {
        guard intervals != railIntervals else { return }
        railIntervals = intervals; schedule()
    }
    @ObservationIgnored private var preparedKey = ""
    @ObservationIgnored private var preparation: Task<RecallOnlineRoadPlan, Error>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// The days each open map shows. The day map's keep their legs apart under its time cursor.
    @ObservationIgnored private var scopes: [String: [DateInterval]] = [:]
    /// Times the day map already draws a stored route over: its other hops are worked through first.
    @ObservationIgnored private var dayDrawn: [DateInterval] = []
    @ObservationIgnored private var finished = Set<String>()
    /// Every leg found, by leg id. The lines on the maps are drawn from these.
    @ObservationIgnored private var successful: [String: AppleRecallRouteLine] = [:]
    @ObservationIgnored private var requestIndex: [String: RecallOnlineRoadPlan.Request] = [:]
    /// The request that draws a whole move (not one of its saved stages), by move.
    @ObservationIgnored private var requestByMovement: [UUID: RecallOnlineRoadPlan.Request] = [:]
    func request(_ id: String) -> RecallOnlineRoadPlan.Request? { requestIndex[id] }
    func request(movement: UUID) -> RecallOnlineRoadPlan.Request? { requestByMovement[movement] }
    /// The worker's queue, re-read before every request so a day switch takes effect at once.
    @ObservationIgnored private var queue: [RecallOnlineRoadPlan.Request] = []
    /// Requests worked through in this run, and the first queue position that may still be open.
    @ObservationIgnored private var doneRequests = Set<String>()
    @ObservationIgnored private var firstOpen = 0
    /// The lines drawn for each request, and the requests whose lines must be drawn again.
    /// They reach the maps in bunches, so a map is not redrawn for each hop.
    @ObservationIgnored private var display: [String: [AppleRecallRouteLine]] = [:]
    @ObservationIgnored private var changed = Set<String>()
    @ObservationIgnored private var lastFlush = Date.distantPast
    @ObservationIgnored private var flushTimer: Task<Void, Never>?
    @ObservationIgnored private var queueKey = ""
    @ObservationIgnored private var runToken = UUID()

    /// Prepares the open trip's hops (a local read: the itinerary's hop rows and the "?" hops come from
    /// it) and draws the trains, flights, ferries and 기타 moves here.
    func activate(session: LibrarySession, workspace: TripWorkspace, generation: UInt64,
        pane: String, intervals: [DateInterval], drawn: [DateInterval] = []) async {
        let context = "\(ObjectIdentifier(session)):\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? "none")"
        if contextKey != context { reset(); contextKey = context }
        show(pane: pane, intervals: intervals, drawn: drawn)
        guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.analysis != nil else { clearRoutes(); return }
        let key = "\(context):\(generation)"
        if preparedKey != key {
            preparation?.cancel()
            preparedKey = key
            preparation = Task { try await session.prepareOnlineRecallRoadRouting(tripID: workspace.revision.trip.id) }
        }
        do {
            guard let preparation else { return }
            let value = try await preparation.value
            try Task.checkCancellation()
            guard contextKey == context, preparedKey == key,
                  value.tripRevisionID == workspace.revision.id, value.analysisID == workspace.analysis?.id else { return }
            load(value)
        } catch is CancellationError {} catch {
            guard contextKey == context, preparedKey == key else { return }
            plan = nil; clearRoutes()
        }
    }

    /// Takes the open trip's plan and works through it. Saving one hop changes the plan: other hops
    /// keep their unsaved previews and the legs already found for requests that did not change.
    func load(_ value: RecallOnlineRoadPlan) {
        if plan?.fingerprint != value.fingerprint {
            let previews = plan.map { value.carrying(modeOverrides, from: $0) } ?? [:]
            savingHolds = plan.map { value.carrying(savingHolds, from: $0) } ?? [:]
            let unchanged = Set(value.requests.map(\.id))
            let kept = successful.filter { unchanged.contains($0.value.requestID) }
            clearRoutes()
            modeOverrides = previews
            successful = kept; finished = Set(kept.keys)
            changed = Set(kept.values.map(\.requestID))
        }
        // A save written before this plan was made, or one the plan already carries, is shown by the plan itself.
        let byID = Dictionary(value.requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        savingHolds = savingHolds.filter { id, hold in
            guard !hold.landed, let request = byID[id] else { return false }
            return !(request.humanSelectedMode && request.mode == hold.mode)
        }
        plan = value; hopRevision &+= 1
        requestIndex = Dictionary(value.requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        requestByMovement = Dictionary(value.requests.filter { $0.stageID == nil }.map { ($0.movementID, $0) }, uniquingKeysWith: { first, _ in first })
        schedule()
    }

    /// A map shows these days now, with stored routes drawn over the `drawn` times.
    func show(pane: String, intervals: [DateInterval], drawn: [DateInterval] = []) {
        setScope(pane, intervals, drawn: drawn)
        schedule()
    }
    /// A map closed.
    func deactivate(pane: String) {
        setScope(pane, nil)
        schedule()
    }
    /// When the day map moves, the hops it leaves are joined and those it reaches are split into legs.
    private func setScope(_ pane: String, _ intervals: [DateInterval]?, drawn: [DateInterval] = []) {
        if pane == Self.dayPane { dayDrawn = intervals == nil ? [] : drawn }
        let previous = scopes[pane]
        guard previous != intervals else { return }
        scopes[pane] = intervals
        guard pane == Self.dayPane else { return }
        doneRequests = doneRequests.filter { id in
            guard let request = requestIndex[id] else { return false }
            return RecallDirectionsQueue.legIDs(request, mode: drawnMode(request)).allSatisfy(finished.contains)
        }
        guard let plan else { return }
        let touched = (previous ?? []) + (intervals ?? [])
        for request in plan.requests where touched.contains(where: { $0.start < request.end && $0.end > request.start }) {
            changed.insert(request.id)
        }
    }
    private func underCursor(_ request: RecallOnlineRoadPlan.Request) -> Bool {
        scopes[Self.dayPane]?.contains { $0.start < request.end && $0.end > request.start } ?? false
    }

    func setMode(_ mode: TravelMode, requestID: String) {
        guard Self.choices.contains(mode), let request = plan?.requests.first(where: { $0.id == requestID }) else { return }
        // Choosing a mode only previews it. Saving is a separate, explicit step.
        if mode == request.mode, request.humanSelectedMode { modeOverrides.removeValue(forKey: requestID) } else { modeOverrides[requestID] = mode }
        fallbackModes.removeValue(forKey: requestID)
        hopRevision &+= 1
        // Other movements stay visible. Changing this hypothesis recalculates only its legs.
        changed.insert(requestID)
        successful = successful.filter { $0.value.requestID != requestID }
        finished = finished.filter { !$0.hasPrefix(requestID + ":") }
        keepFailures { !$0.hasPrefix(requestID + ":") }
        doneRequests.remove(requestID)
        schedule()
    }

    /// The modes a hop can be given: a road or path is searched for on this Mac once saved, a train
    /// follows the retained railway, a flight is an arc and a ferry a line over the water.
    static let choices: [TravelMode] = RecallUnknownHopText.choices
    /// Draws a train ride along the retained railway for a request; set by the store.
    @ObservationIgnored var railRoute: ((RecallOnlineRoadPlan.Request) async -> [GeoCoordinate]?)?
    /// A mode the owner is previewing but has not saved.
    func unsavedMode(_ request: RecallOnlineRoadPlan.Request) -> TravelMode? {
        guard let chosen = modeOverrides[request.id], savingMode(request.id) != chosen else { return nil }
        return request.humanSelectedMode && chosen == request.mode ? nil : chosen
    }
    /// The mode the owner saved for a hop: shown as saved from the moment it is chosen until the plan
    /// carries it. The token names this save, so a later save of the same hop is not let go by it.
    @discardableResult func holdWhileSaving(_ mode: TravelMode, requestID: String) -> UUID {
        let token = UUID()
        savingHolds[requestID] = SavingHold(mode: mode, token: token)
        hopRevision &+= 1
        return token
    }
    /// The save is written: the hop keeps showing it until the next plan, or at once when the plan carries it.
    func saveLanded(_ token: UUID) {
        guard let (id, hold) = savingHolds.first(where: { $0.value.token == token }) else { return }
        if let request = plan?.requests.first(where: { $0.id == id }), request.humanSelectedMode, request.mode == hold.mode {
            savingHolds.removeValue(forKey: id)
        } else {
            savingHolds[id]?.landed = true
        }
        hopRevision &+= 1
    }
    /// The save failed: the hop shows its plan's mode again.
    func savingFailed(_ token: UUID) {
        guard let id = savingHolds.first(where: { $0.value.token == token })?.key else { return }
        savingHolds.removeValue(forKey: id); hopRevision &+= 1
    }
    /// Another save of the hop (⌘Z, 자동 선택) speaks for it from now on.
    func releaseHolds(movementID: UUID) {
        let ids = savingHolds.keys.filter { requestIndex[$0]?.movementID == movementID }
        guard !ids.isEmpty else { return }
        for id in ids { savingHolds.removeValue(forKey: id) }
        hopRevision &+= 1
    }
    func discardPreview(_ requestID: String) { modeOverrides.removeValue(forKey: requestID); hopRevision &+= 1; schedule() }
    /// Another trip or library opened: nothing of the previous one carries over. It stops further
    /// lookups; a call already running on the library is not interrupted.
    func reset() {
        cancelPreparation(); contextKey = ""
        plan = nil; requestIndex = [:]; requestByMovement = [:]; scopes = [:]; modeOverrides = [:]; savingHolds = [:]
        clearRoutes()
    }

    private func cancelPreparation() {
        preparation?.cancel(); preparation = nil; preparedKey = ""
    }

    private func clearRoutes() {
        runToken = UUID()
        worker?.cancel(); worker = nil
        queue = []; doneRequests = []; firstOpen = 0
        flushTimer?.cancel(); flushTimer = nil; display = [:]; changed = []
        queueKey = ""; lines = []; joinedFlights = []; overviewLines = []; overviewBehind = false; linesByRequest = [:]; successful = [:]; failureDetails = [:]; finished = []
        failuresChanged = false; hopRevision &+= 1; fallbackModes = [:]
        isRunning = false
    }

    /// What is worked through now: every train, flight, ferry and 기타 move of the trip, drawn here, the
    /// day map's day first. The worker restarts only when the plan or a previewed mode changes; a day
    /// switch only changes its queue.
    private func schedule() {
        guard let plan else { return }
        let day = scopes[Self.dayPane] ?? []
        let ordered = RecallDirectionsQueue.ordered(plan.requests, visible: day, rail: railIntervals, drawn: dayDrawn).filter(isLocal)
        queue = ordered; firstOpen = 0
        let current = Set(ordered.map(\.id))
        var ids = Set<String>()
        for request in plan.requests { ids.formUnion(RecallDirectionsQueue.legIDs(request, mode: drawnMode(request))) }
        // Lines of hops that left the plan or changed mode go; the maps get the rest at once.
        let requests = Set(plan.requests.map(\.id))
        for (id, leg) in successful where !ids.contains(id) { changed.insert(leg.requestID) }
        for id in display.keys where !requests.contains(id) { changed.insert(id) }
        successful = successful.filter { ids.contains($0.key) }
        flushLines()
        keepFailures { ids.contains($0) || ($0.hasSuffix(":time") && requests.contains(String($0.dropLast(5)))) }
        finished.formIntersection(ids)
        doneRequests.formIntersection(current)
        let modes = modeOverrides
        let key = plan.fingerprint + ":" + modes.sorted { $0.key < $1.key }.map { $0.key + $0.value.rawValue }.joined(separator: "|")
        if key != queueKey {
            queueKey = key
            runToken = UUID(); worker?.cancel(); worker = nil
            isRunning = false; doneRequests = []
        }
        startWorker()
    }

    private func nextOpen() -> RecallOnlineRoadPlan.Request? {
        while firstOpen < queue.count, doneRequests.contains(queue[firstOpen].id) { firstOpen += 1 }
        return firstOpen < queue.count ? queue[firstOpen] : nil
    }

    private func startWorker() {
        guard worker == nil else { return }
        guard isActive, nextOpen() != nil else { isRunning = false; return }
        let token = UUID(); runToken = token
        isRunning = true
        worker = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, runToken == token, let request = nextOpen() {
                let done = await work(request, token: token)
                guard runToken == token else { return }
                if done { doneRequests.insert(request.id) } else { break }
            }
            guard runToken == token else { return }
            worker = nil; isRunning = false
            flushLines()
        }
    }

    /// A request's lines changed. Those under the day map's time cursor reach it at once; the
    /// others in bunches at most every `flushInterval`, so the maps are not redrawn for each hop.
    private func publish(_ request: RecallOnlineRoadPlan.Request) {
        changed.insert(request.id)
        if Date().timeIntervalSince(lastFlush) >= flushSpacing && NSEvent.pressedMouseButtons == 0 { flushLines(); return }
        // The day map gets a leg under its cursor at once; the whole-trip map waits for the bunch.
        if underCursor(request) { flushLines(dayMapOnly: true) }
        guard flushTimer == nil else { return }
        flushTimer = Task { [weak self] in
            guard let spacing = self?.flushSpacing else { return }
            try? await Task.sleep(for: .seconds(spacing))
            // Not while the owner drags a map or the list: the bunch waits until the button is up.
            while NSEvent.pressedMouseButtons != 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            guard let self, !Task.isCancelled else { return }
            flushTimer = nil; flushLines()
        }
    }
    private func flushLines(dayMapOnly: Bool = false) {
        if !dayMapOnly { flushTimer?.cancel(); flushTimer = nil }
        defer {
            // A bunch for the whole-trip map counts as the flush, so the next one waits its spacing.
            if !dayMapOnly, overviewBehind { overviewBehind = false; overviewLines = lines; lastFlush = Date() }
        }
        guard !changed.isEmpty || failuresChanged else { return }
        var moved = false
        for id in changed {
            let shown = requestIndex[id].map(drawn) ?? []
            if display[id] != nil || !shown.isEmpty { moved = true }
            display[id] = shown.isEmpty ? nil : shown
        }
        changed = []
        if !dayMapOnly { lastFlush = Date() }
        if moved {
            linesByRequest = display
            lines = display.values.flatMap { $0 }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
            joinedFlights = Self.joinedFlightSpans(lines, chosen: chosenFlight)
            overviewBehind = true
        }
        // The "?" hops follow the lines and the failures in the same bunches.
        if moved || failuresChanged { failuresChanged = false; hopRevision &+= 1 }
    }
    /// The lines a request shows: its legs apart under the day map's time cursor, so each appears
    /// when its photo is reached; elsewhere legs drawn alike that meet are one line.
    private func drawn(_ request: RecallOnlineRoadPlan.Request) -> [AppleRecallRouteLine] {
        let legs = RecallDirectionsQueue.legIDs(request, mode: drawnMode(request)).map { successful[$0] }
        return underCursor(request) ? legs.compactMap { $0 } : Self.joined(legs)
    }

    /// Works through one request's legs. False when the run was stopped or replaced before the end.
    private func work(_ request: RecallOnlineRoadPlan.Request, token: UUID) async -> Bool {
        let override = modeOverrides[request.id]
        let mode = override ?? fallbackModes[request.id] ?? request.mode
        let chosen = request.humanSelectedMode || override != nil
        // A 기타 move (a cable car, a horse…) is the owner's own: its two ends joined straight, an inference,
        // never looked up on roads or sent anywhere.
        if mode == .unknown, request.isOther {
            let id = "\(request.id):\(mode.rawValue):local"
            guard !Task.isCancelled, runToken == token else { return false }
            if finished.contains(id) { return true }
            if let line = Self.otherLine(request, id: id) { successful[id] = line; publish(request) }
            finished.insert(id)
            return true
        }
        // A train, a flight or a ferry is drawn on this Mac: along the retained railway, as the
        // aircraft's great-circle curve, or over the water through its photos. Nothing about it is sent anywhere.
        if mode == .rail || mode == .flight || mode == .ferry {
            let id = "\(request.id):\(mode.rawValue):local"
            guard !Task.isCancelled, runToken == token else { return false }
            if finished.contains(id) { return true }
            let geometry: [GeoCoordinate]?
            if mode == .ferry, let first = request.points.first?.coordinate {
                // A boat goes where its photos were taken: a harbour cruise is a loop, not a straight line.
                let points = request.points.map(\.coordinate)
                geometry = zip(points, points.dropFirst()).reduce([first]) { $0 + RecallConnectorBuilder.path($1.0, $1.1).dropFirst() }
            } else if mode != .rail, let first = request.points.first?.coordinate, let last = request.points.last?.coordinate {
                geometry = RecallConnectorBuilder.path(first, last)
            } else { geometry = await railRoute?(request) }
            guard runToken == token else { return false }
            if let geometry, geometry.count >= 2 {
                let points = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                let line = AppleRecallRouteLine(id: id, requestID: request.id, movementID: request.movementID, mode: mode,
                    start: request.start, end: request.end, geometry: geometry,
                    polyline: MKPolyline(coordinates: points, count: points.count), expectedTravelTime: 0,
                    provider: mode == .rail ? .openStreetMap : nil)
                successful[id] = line; publish(request)
            } else if let next = RecallDirectionsQueue.fallbackMode(after: mode, cause: mode == .rail ? .noRailway : .noPosition, chosen: chosen) {
                // An inferred train with no railway under it stays the photo-order line, read as the mode it falls back to.
                fallbackModes[request.id] = next
                return true
            } else {
                recordFailure(id, request: request, leg: nil,
                    detail: .init(providers: mode == .rail ? ["OSM"] : [], mode: mode,
                        photoSeconds: request.end.timeIntervalSince(request.start), cause: mode == .rail ? .noRailway : .noPosition))
            }
            finished.insert(id)
            return true
        }
        // A walk, a drive or a ride is drawn only by a road saved on this Mac, never here.
        return true
    }

    /// A 기타 move's one line: a straight connection between its two ends, never bowed however far apart they
    /// are (a move the owner named is no flight), with the mode `.unknown` and no provider. Nil without two ends.
    static func otherLine(_ request: RecallOnlineRoadPlan.Request, id: String) -> AppleRecallRouteLine? {
        guard request.isOther, let first = request.points.first?.coordinate, let last = request.points.last?.coordinate else { return nil }
        let geometry = [first, last]
        let points = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        return AppleRecallRouteLine(id: id, requestID: request.id, movementID: request.movementID, mode: .unknown,
            start: request.start, end: request.end, geometry: geometry,
            polyline: MKPolyline(coordinates: points, count: points.count), expectedTravelTime: 0, provider: nil)
    }

    /// Consecutive legs of one request drawn alike, meeting at the same point, become one line. A
    /// whole trip holds thousands of legs, and the map stays quick with fewer overlays. The joined
    /// line keeps its first leg's id.
    static func joined(_ legs: [AppleRecallRouteLine?]) -> [AppleRecallRouteLine] {
        var result: [AppleRecallRouteLine] = [], run: [AppleRecallRouteLine] = []
        func close() {
            defer { run = [] }
            guard let first = run.first, let last = run.last else { return }
            guard run.count > 1 else { result.append(first); return }
            let geometry = run.dropFirst().reduce(first.geometry) { $0 + $1.geometry.dropFirst() }
            let points = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            result.append(AppleRecallRouteLine(id: first.id, requestID: first.requestID, movementID: first.movementID, mode: first.mode,
                start: first.start, end: last.end, geometry: geometry, polyline: MKPolyline(coordinates: points, count: points.count),
                expectedTravelTime: run.reduce(0) { $0 + $1.expectedTravelTime }, provider: first.provider))
        }
        for leg in legs {
            guard let leg else { close(); continue }
            if let previous = run.last, previous.mode != leg.mode || previous.provider != leg.provider
                || !(previous.geometry.last.flatMap { end in leg.geometry.first.map { GeoMath.distance(end, $0) <= 30 } } ?? false) { close() }
            run.append(leg)
        }
        close()
        return result
    }

    /// The longest wait between one flight the owner chose landing and the next leaving for the two to be
    /// one flight: the connector builder's wait for a flight's own leg (`RecallConnectorBuilder.legDwell`).
    static let flightJoinSeconds: TimeInterval = 10 * 60

    /// The flight lines among `lines` in runs that meet: each leaves no later than `flightJoinSeconds` after
    /// the run before it landed. A move between two chosen flights that no line draws is inside its run.
    /// Only lines `chosen` accepts take part: a flight the app guessed is never joined to another.
    static func flightRuns(_ lines: [AppleRecallRouteLine], chosen: (AppleRecallRouteLine) -> Bool = { _ in true }) -> [[AppleRecallRouteLine]] {
        var runs: [[AppleRecallRouteLine]] = [], landed = Date.distantPast
        for line in lines.filter({ $0.mode == .flight && $0.end > $0.start && chosen($0) }).sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            if !runs.isEmpty, line.start.timeIntervalSince(landed) <= flightJoinSeconds {
                runs[runs.count - 1].append(line); landed = max(landed, line.end)
            } else {
                runs.append([line]); landed = line.end
            }
        }
        return runs
    }

    /// `lines` with each run of flights the owner chose that meet (`flightRuns`) drawn as one flight: one
    /// smoothed great-circle line from the first position on the ground to the last, through the readings of
    /// its moves (`points`) that an airliner could have flown through, still a flight's dashed curve. It
    /// spans the run's whole time, so the move between two of them is part of it. Other lines stay as they are.
    static func joiningFlights(_ lines: [AppleRecallRouteLine], chosen: (AppleRecallRouteLine) -> Bool = { _ in true },
                               points: (AppleRecallRouteLine) -> [RecallConnectorBuilder.Point]) -> [AppleRecallRouteLine] {
        let runs = flightRuns(lines, chosen: chosen).filter { $0.count > 1 }
        guard !runs.isEmpty else { return lines }
        let joined = Set(runs.flatMap { $0.map(\.id) })
        let flights = runs.map { run -> AppleRecallRouteLine in
            var seen = Set<String>()
            let readings = run.flatMap(points).filter {
                seen.insert("\($0.time.timeIntervalSince1970)|\($0.coordinate.latitude)|\($0.coordinate.longitude)").inserted
            }
            let geometry = RecallConnectorBuilder.flightGeometry(through: readings)
            let coordinates = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let first = run[0], last = run.max { $0.end < $1.end } ?? first
            return AppleRecallRouteLine(id: "\(first.id)+\(last.id)", requestID: first.requestID, movementID: first.movementID, mode: .flight,
                start: first.start, end: last.end, geometry: geometry, polyline: MKPolyline(coordinates: coordinates, count: coordinates.count),
                expectedTravelTime: 0, provider: nil)
        }
        return (lines.filter { !joined.contains($0.id) } + flights).sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// Whether the owner chose 비행기 for the move `line` draws: saved on the move, or picked and not yet saved.
    func chosenFlight(_ line: AppleRecallRouteLine) -> Bool {
        if let picked = modeOverrides[line.requestID] { return picked == .flight }
        guard let request = requestIndex[line.requestID] else { return false }
        return request.humanSelectedMode && request.mode == .flight
    }

    /// `joiningFlights` for this trip's lines, through the readings of each line's request.
    func joiningFlights(_ lines: [AppleRecallRouteLine]) -> [AppleRecallRouteLine] {
        Self.joiningFlights(lines, chosen: chosenFlight) { line in
            let timed = (self.requestIndex[line.requestID]?.points ?? []).compactMap { point in
                point.time.map { RecallConnectorBuilder.Point(time: $0, coordinate: point.coordinate) }
            }
            if timed.count >= 2 { return timed }
            guard let first = line.geometry.first, let last = line.geometry.last else { return [] }
            return [.init(time: line.start, coordinate: first), .init(time: line.end, coordinate: last)]
        }
    }

}
