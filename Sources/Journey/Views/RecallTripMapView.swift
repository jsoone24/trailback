import SwiftUI
import MapKit
import JourneyCore
import OSLog

struct RecallTripMapView: View {
    private static let layoutLog = OSLog(subsystem: AppIdentity.logSubsystem, category: "RecallMapLayout")
    /// What a click on the map did, and why it did nothing when it did nothing.
    static let clickLog = Logger(subsystem: AppIdentity.logSubsystem, category: "MapClick")
    let workspace: TripWorkspace
    let day: TripRecallDay
    let days: [TripRecallDay]
    let store: ArchiveStore
    let roadPreviews: RecallRoadPreviewStore
    @AppStorage("recall.map.showAirports") private var showsAirports = false
    @Environment(\.undoManager) private var undoManager
    @State private var notebookEntry: RecallNotebookPlaces.Entry.ID?
    @State private var pendingNotebookEntry: RecallNotebookPlaces.Entry.ID?
    @State private var selectedAirStop: RecallAirMapStop?
    private var airStops: [RecallAirMapStop] {
        guard showsAirports, roadScope != nil, store.hasResolvedRecallDates(for: workspace),
              store.recallChronologyKey == store.recallChronologyKey(for: workspace) else { return [] }
        let cutoff = overview || !presentation.timeFilter ? nil : Date(timeIntervalSince1970: presentation.cursorSeconds)
        return RecallAirMapStop.visible(store.recallAirLegs, days: scope, through: cutoff)
    }
    let selectDay: (TripRecallDay) -> Void
    let openCoverage: () -> Void
    /// Unused since the route details sheet went away; kept so the workspace's call stays unchanged.
    var overview = false
    var showsTitle = true
    /// The workspace's own controls (map choice, layout). Carried at the start of this map's header
    /// so the map has a single bar above it instead of two.
    var leadingControls: AnyView? = nil
    /// With two maps on screen only one carries the shared search field.
    var showsDirections = true
    @Bindable var presentation: RecallMapPresentation
    @Environment(\.archiveSplitIsResizing) private var splitIsResizing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resizeIsSettling = false
    /// The photo group opened up close (`RecallMapExpansion`), on the day map.
    @State private var expansion: RecallMapExpansion?
    /// The opened group's capsule holds the keyboard focus, so Esc closes the group from the map only.
    @FocusState private var expansionFocused: Bool
    /// The photo the hover list is on; its dot is ringed. Kept outside this view's state.
    @State private var photoFocus = RecallMapPhotoFocus()
    /// The group spread out under the pointer, while no group is opened up close.
    @State private var peek = RecallMapPeek()
    @State private var selectedGroup: RecallMapPhotoSelection?
    /// A photo of another day asked to be shown up close: zoomed once the map has moved to its day.
    @State private var zoomAfterDayChange: UUID?
    /// Hover labels ("3일차") and the hit test behind them live outside this view's state, so a
    /// mouse move redraws only the label, never the map.
    @State private var hover = RecallMapHover()
    /// The moved photo looked at, whose recorded position the map shows beside it. Kept outside this
    /// view's state like the hover label, so choosing any other photo does not draw the map again.
    @State private var movedFocus = RecallMovedPhotoFocus()
    /// "마우스를 대면 일차 표시" or "모든 일차 항상 표시" on the whole-trip map.
    @AppStorage("recall.map.dayLabels") private var dayLabelMode = RecallMapHover.DayLabels.onHover
    /// The "?" the pointer rests on: it stays while the pointer is on it, off its line.
    @State private var pointedHop: String?
    /// A stretch asked for from the itinerary, drawn once on top with a glow that fades.
    @State private var spanGlow: SpanGlow?
    @State private var pendingSpan: MapSpanFocus?
    @State private var photoGroups: [RecallPhotoMapGroup] = []
    /// The photos the shown groups were made from.
    @State private var photoGroupsKey: String?
    /// The landmark or visit each photo belongs to, for naming a photo group on the map.
    @State private var photoPlaceNames: [UUID: String] = [:]
    @State private var placeGroups: [RecallMapPlacePin] = []
    /// The request the place pins were made for; pins of another scope are not shown.
    @State private var placeGroupsKey: String?
    /// The direction arrows with the overlays they are drawn by, kept while an arrow stays in place.
    @State private var directionArrows: [RecallMapDirectionRequest.ShownArrow] = []
    /// What the marks above were last laid out for. Nothing is drawn from it, so writing it redraws nothing.
    @State private var laidOut = RecallMapMarksLedger()
    /// Whether the itinerary unfolds every move's photos (사진마다) or keeps them under the move (큰 장소마다).
    @AppStorage(RecallRoutePoints.defaultsKey) private var routePoints = RecallRoutePoints.places
    @State private var showsDayFilter = false
    @State private var portionDraft: NetworkImportDraft?
    /// The pointer while a route is drawn, for the line from the selected point to it.
    @State private var drawingPointer = RecallRouteDrawingPointer()
    /// The place search in the map's bar, on the map that carries the shared controls.
    @State private var mapSearch = RecallMapSearchModel()
    private var showsSearch: Bool { showsDirections }

    private var roadScope: RecallRoadPreviewStore.Scope? {
        .init(store: store, workspace: workspace)
    }
    private var roadResult: RecallRoadPreviewStore.Result? {
        guard overview || !presentation.timeFilter else { return nil }
        return roadPreviews.result(on: day.id, in: roadScope)
    }
    private var fileRoad: RoadFileMapSelection? {
        guard !workspace.isHistorical, !workspace.isAnalysisStale,
              let road = store.roadFileMapSelection, road.revision == workspace.revision.id,
              road.generation.map({ $0 == store.recallMapGeneration }) ?? true, road.analysis == workspace.analysis?.id, road.legs.contains(where: { scope.overlaps(start: $0.start, end: $0.end) }) else { return nil }
        return road
    }
    @State private var roadLegDetail: RoadFileMapSelection.Leg?
    private var fileLegs: [RoadFileMapSelection.Leg] {
        fileRoad?.visible(in: scope, through: !overview && presentation.timeFilter ? Date(timeIntervalSince1970: presentation.cursorSeconds) : nil, changedPhotos: store.snapshot?.changedPhotoIDs ?? []) ?? []
    }
    private var fileDirections: [RecallMapDirectionRequest.Path] {
        fileLegs.map { leg in .init(id: "file:" + leg.id, dayKey: days.first { $0.contains(leg.start) }?.id, geometry: leg.geometry) }
    }
    private var excursion: ExcursionInterval? {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, overview || !presentation.timeFilter,
              let s = store.excursionMapSelection, s.revision == workspace.revision.id, s.analysis == workspace.analysis?.id,
              scope.overlaps(start: s.row.start, end: s.row.end) else { return nil }
        return s.row
    }
    private var windowRail: PhotoRailMapSelection? {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, (overview || !presentation.timeFilter),
              let rail = store.photoRailMapSelection, rail.revision == workspace.revision.id, rail.analysis == workspace.analysis?.id,
              rail.candidate.legs.contains(where: { scope.overlaps(start: $0.departure, end: $0.arrival) }) ||
                rail.access.contains(where: { scope.overlaps(start: $0.start, end: $0.end) }) else { return nil }
        return rail
    }
    private var previewLines: [RecallDayRoadPreview.Line] {
        guard overview || !presentation.timeFilter else { return [] }
        // A saved route already covers that time; a second trial line would double the road.
        let stored = layers.filter { $0.kind != .sampleTrace && $0.geometry.count >= 2 }
        return roadPreviews.lines(in: roadScope, including: includedDays, overview: overview ? days : nil)
            .filter { line in !stored.contains { $0.start < line.end && $0.end > line.start } }
    }
    private var projectionIsPaused: Bool { splitIsResizing || resizeIsSettling }
    private var includedDays: Set<String>? {
        guard overview else { return [day.id] }
        guard let stored = presentation.includedDays(tripID: workspace.revision.trip.id) else { return nil }
        let matched = Set(days.filter { stored.contains($0.id) || stored.contains($0.displayDate) }.map(\.id))
        return matched.isEmpty ? nil : matched
    }
    private func zoneID(at time: Date?) -> String {
        let target = time.flatMap { time in days.first { $0.contains(time) } } ?? day
        return target.timeZoneID(at: time, fallback: workspace.revision.trip.timeZoneID)
    }
    private var scope: RecallMapDayScope { RecallMapDayScope(days:days,included:includedDays) }
    private var scopeKey: String { includedDays?.sorted().joined(separator:",") ?? "all" }
    private var onlinePane: String { overview ? "overview" : "day" }
    private var onlinePreparationKey: String {
        "\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? "none"):\(workspace.isAnalysisStale):\(store.recallMapGeneration):\(scopeKey):\(onlineDrawn.hashValue)"
    }
    /// Times the day map draws a stored route over, whatever the time cursor shows: the day's other
    /// hops are worked through first. The overview has none.
    private var onlineDrawn: [DateInterval] {
        guard !overview else { return [] }
        return layers.filter { $0.kind != .sampleTrace && $0.geometry.count >= 2 && $0.end > $0.start }
            .map { DateInterval(start: $0.start, end: $0.end) }
    }
    private var onlineLines: [AppleRecallRouteLine] { onlineLineSet.lines }
    /// The lines drawn on this Mac for the trip's hops that are drawn here, with the key they were chosen
    /// by, and the saved road guesses they take the place of. Checking every line against the stored
    /// routes and train rides is kept until the lines or the scope change, so a redraw for the pointer
    /// or the camera reuses it.
    private var onlineLineSet: (key: String, lines: [AppleRecallRouteLine], replaced: Set<String>) {
        onlineLineSet(in: scope, key: scopeKey, cutoff: overview || !presentation.timeFilter ? nil : Date(timeIntervalSince1970: presentation.cursorSeconds))
    }
    /// The same for the days of `visibleDays` (`scopeKey` names them), up to `cutoff`: a neighbouring
    /// day's lines are chosen the same way to make its links ahead.
    private func onlineLineSet(in visibleDays: RecallMapDayScope, key scopeKey: String, cutoff: Date?) -> (key: String, lines: [AppleRecallRouteLine], replaced: Set<String>) {
        let directions = store.appleRecallDirections
        guard !workspace.isAnalysisStale, !workspace.isHistorical,
              directions.plan?.tripRevisionID == workspace.revision.id,
              directions.plan?.analysisID == workspace.analysis?.id else { return ("none", [], []) }
        let all = overview ? directions.overviewLines : directions.lines
        let overrides = directions.modeOverrides
        var hasher = Hasher()
        hasher.combine(all.count)
        for line in all { hasher.combine(line.id); hasher.combine(line.mode); hasher.combine(ObjectIdentifier(line.polyline)) }
        for (request, mode) in overrides.sorted(by: { $0.key < $1.key }) { hasher.combine(request); hasher.combine(mode) }
        let key = "\(hasher.finalize()):\(workspace.revision.id):\(onlinePane):\(scopeKey):\(cutoff?.timeIntervalSince1970 ?? -1)"
        let chosen = presentation.cached("online-lines:" + key, generation: store.recallMapGeneration) {
            let stored = layers(in: visibleDays, key: scopeKey).filter { $0.kind != .sampleTrace && $0.geometry.count >= 2 }
            let rail = railIntervals
            let previewing = Set(overrides.keys)
            let overview = overview
            func overlaps(_ line: AppleRecallRouteLine, _ start: Date, _ end: Date) -> Bool { start < line.end && end > line.start }
            // A mode the owner is trying out is always shown; it replaces the other guesses for that hop.
            // A flight the app guessed for one move is left to the links, which draw the whole flight.
            let shown = all.filter { line in
                line.isVisible(in: visibleDays, through: nil) && (previewing.contains(line.requestID) || !rail.contains { overlaps(line, $0.start, $0.end) })
                    && !AppleRecallRouteLine.leftToLinks(line, chosen: directions.chosenFlight(line))
            }
            // A stored route already covers that time; drawing the line too would double it. A boat on the
            // water or a 기타 move takes the place of a saved road guess where it runs over all of it.
            let replacing = shown.filter { line in
                AppleRecallRouteLine.drawnHere(line) && (previewing.contains(line.requestID)
                    || !stored.contains { !AppleRecallRouteLine.mayReplace($0) && overlaps(line, $0.start, $0.end) })
            }
            let replaced = AppleRecallRouteLine.replacedGuesses(stored, by: replacing, previewing: overview ? [] : previewing)
            let kept = stored.filter { !replaced.contains($0.id) }
            let lines = shown.filter { line in
                let mayTakeAGuessesPlace = AppleRecallRouteLine.drawnHere(line)
                return line.isVisible(in: visibleDays, through: cutoff) && (previewing.contains(line.requestID) ||
                    !(mayTakeAGuessesPlace ? kept : stored).contains { overlaps(line, $0.start, $0.end) })
            }
            // Flights the owner chose for moves that meet are one flight, the move between them part of it.
            return (lines: directions.joiningFlights(lines), replaced: replaced)
        }
        return (key, chosen.lines, chosen.replaced)
    }
    /// The stored layers without the saved road guesses a boat on the water or a 기타 move drew a hop of instead.
    private func withoutReplacedGuesses(_ layers: [RecallMapLayer]) -> [RecallMapLayer] {
        let replaced = onlineLineSet.replaced
        guard !replaced.isEmpty else { return layers }
        return layers.filter { !replaced.contains($0.id) }
    }
    private var airportPhotos: AirportPhotoMapSelection? {
        guard let pick = store.airportPhotoSelection, pick.revision == workspace.revision.id,
              pick.analysis == workspace.analysis?.id, !workspace.isHistorical, !workspace.isAnalysisStale,
              pick.photoIDs.isDisjoint(with: store.snapshot?.changedPhotoIDs ?? []),
              pick.area.map({ !(store.snapshot?.changedPhotoIDs.contains($0.id) ?? true) }) ?? true,
              (pick.samples.contains(where: { scope.contains($0.time) }) || pick.area.map { scope.contains($0.target.time) } == true) else { return nil }
        return pick
    }
    private var visibleAirportArea: AirportUnlocatedPhoto? {
        guard let area = airportPhotos?.area, scope.contains(area.target.time),
              overview || !presentation.timeFilter || area.after.time.timeIntervalSince1970 <= presentation.cursorSeconds else { return nil }
        return area
    }

    private func fitAirportPhotos(_ pick: AirportPhotoMapSelection) {
        if let area = visibleAirportArea, let radius = area.radiusMeters {
            presentation.fitArea(around: area.limitingPhoto.coordinate, radius: radius)
        } else {
            let points = airportSamples(pick)
            if !points.isEmpty { presentation.fit(points.map(\.coordinate), force: true) }
        }
    }
    private func airportSamples(_ pick: AirportPhotoMapSelection) -> [AirportCameraPassage.Sample] {
        let within = scope
        return pick.samples.filter { within.contains($0.time) && (overview || !presentation.timeFilter || $0.time.timeIntervalSince1970 <= presentation.cursorSeconds) }
    }
    private var scopedPhotos: [TripPhotoMoment] {
        workspace.photos.filter(photoTimeIsVisible)
    }
    private var photoTimeIsVisible: (TripPhotoMoment) -> Bool {
        let currentScope = scope
        let cutoff = overview || !presentation.timeFilter ? nil : presentation.cursorSeconds
        return { photo in
            guard let time = photo.time, currentScope.contains(time) else { return false }
            return cutoff.map { time.timeIntervalSince1970 <= $0 } ?? true
        }
    }
    /// Groups made from the photos now in scope. A camera move keeps them until the regrouping
    /// for the new view arrives; a change of the photos themselves hides groups made from others.
    ///
    /// The groups cover a region around the screen, so a pan keeps them; the map is handed those on
    /// or near the screen only, as many pins as before. A group with photos on screen stands on it
    /// (`RecallPhotoAnchors`), so it is not left out for an earliest photo just off the edge.
    private var visiblePhotoGroups: [RecallPhotoCluster] {
        guard photoGroupsKey == clusterPhotoKey else { return [] }
        guard let window = presentation.projection?.screen else { return photoGroups }
        return photoGroups.filter { window.contains($0.coordinate) }
    }
    private func closeOutOfScopePhotoGroup() {
        if let selectedGroup, !selectedGroup.isInScope(photoTimeIsVisible) {
            self.selectedGroup = nil
        }
    }
    private var map: RecallMapSnapshot? {
        guard let state = store.recallMapState, state.tripRevisionID == workspace.revision.id,
              state.analysisID == workspace.analysis?.id else { return nil }
        return state.map
    }
    /// Times a train ride covers. Inside them the railway is the one line; automatic road guesses
    /// for the same hop would draw the same journey twice.
    private var railIntervals: [DateInterval] {
        guard !workspace.isAnalysisStale else { return [] }
        let previewed = previewIntervals
        return store.recallRailLines.filter { line in line.end > line.start && !previewed.contains { $0.start < line.end && $0.end > line.start } }
            .map { DateInterval(start: $0.start, end: $0.end) } + previewed
    }
    /// Hops whose mode the owner is trying out in the directions list.
    private var previewIntervals: [DateInterval] {
        let previewing = store.appleRecallDirections.modeOverrides.keys
        return (store.appleRecallDirections.plan?.requests ?? []).filter { previewing.contains($0.id) && $0.end > $0.start }
            .map { DateInterval(start: $0.start, end: $0.end) }
    }
    /// Hops the owner saved as a flight.
    private var savedFlights: [DateInterval] { savedMovements([.flight]) }
    /// Hops the owner saved as a train or ferry ride. Where no line of that mode covers one (no track
    /// was found for it), the map draws it as unknown and straight, from photo to photo, rather than
    /// as a photo-order line or a flight's arc.
    private var savedRides: [DateInterval] { savedMovements([.rail, .ferry]) }
    /// Hops the owner saved as a walk, drive or cycle, or as a 기타 move of their own: never read as a
    /// flight, nor as the ground leg to a flight's airport. Where no line covers one (no road was
    /// found for it), the map draws it straight, from photo to photo, in the style it has with no
    /// saved mode: the owner's choice never makes a line fainter.
    private var savedOnGround: [DateInterval] { savedMovements([.walking, .road, .cycling], other: true) }
    /// What the owner said about flying, which the photos put in the air follow as the links do.
    private var flightModes: PhotoFixFusion.FlightModes {
        var modes = PhotoFixFusion.FlightModes(workspace: workspace, reviews: store.snapshot?.trips.reviews ?? [])
        modes.cabin = store.flightCabinPhotoIDs; modes.seen = store.flightGroundPhotoIDs; modes.scenes = store.photoSceneSettings; modes.namedPlaces = store.signPlacedPhotos; modes.landings = store.flightScreenLandings; modes.tickets = store.flightTickets
        return modes
    }
    /// The moves the owner saved as one of `modes`; with `other`, the 기타 moves too (`RecallOtherMode`).
    private func savedMovements(_ modes: Set<TravelMode>, other: Bool = false) -> [DateInterval] {
        guard let analysis = workspace.analysis else { return [] }
        let latest = Dictionary((store.snapshot?.trips.reviews ?? []).filter { $0.analysisID == analysis.id }.map { ($0.candidateID, $0) },
            uniquingKeysWith: { _, newer in newer })
        return analysis.movements.filter { movement in
            guard let review = latest[movement.id] else { return false }
            return review.decision == .accepted && (modes.contains(review.mode) || other && RecallOtherMode.isOther(review)) && movement.end > movement.start
        }.map { DateInterval(start: $0.start, end: $0.end) }
    }
    nonisolated private static func coveredByRail(_ start: Date, _ end: Date, in rail: [DateInterval]) -> Bool {
        rail.contains { $0.start <= start.addingTimeInterval(60) && $0.end >= end.addingTimeInterval(-60) }
    }
    /// `transform` of every item, joined in the order of `items`, worked on side by side in runs of at
    /// least `minimum` items (fewer items stay on the calling thread). Only for pure work over the
    /// values handed in: nothing of the view is read off the main actor.
    nonisolated static func flatMapInRuns<Item, Result>(_ items: [Item], minimum: Int, width: Int = RoutingTuning.workers,
                                                        _ transform: (Item) -> [Result]) -> [Result] {
        let run = max(minimum, items.count / (max(1, width) * 4) + 1)
        guard items.count > run else { return items.flatMap(transform) }
        let starts = Array(stride(from: 0, to: items.count, by: run))
        return ParallelWork.mapInOrder(starts, width: width) { start in items[start..<min(start + run, items.count)].flatMap(transform) }
            .flatMap { $0 }
    }
    /// The stored routes in the shown days, split by day. A redraw reads them a dozen times; they are
    /// made once per change of the trip's map data (which also follows the train rides), of the shown
    /// days or of the hops being tried out, so a camera move does not check every route again.
    private var layers: [RecallMapLayer] { layers(in: scope, key: scopeKey) }
    /// The stored routes in the days of `scope` (`scopeKey` names them).
    private func layers(in scope: RecallMapDayScope, key scopeKey: String) -> [RecallMapLayer] {
        let rail = railIntervals
        var hasher = Hasher()
        for interval in rail { hasher.combine(interval.start); hasher.combine(interval.end) }
        for day in days { hasher.combine(day.id); hasher.combine(day.interval.start); hasher.combine(day.interval.end) }
        let key = "layers:\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? "none"):\(workspace.isAnalysisStale):\(map != nil):\(scopeKey):\(hasher.finalize())"
        return presentation.cached(key, generation: store.recallMapGeneration) { dayLayers(rail: rail, scope: scope) }
    }
    private func dayLayers(rail: [DateInterval], scope: RecallMapDayScope) -> [RecallMapLayer] {
        let shown = (map?.layers ?? []).filter {
            (!workspace.isAnalysisStale || $0.kind == .sampleTrace) && !$0.isUnreviewedFlightHop &&
            !($0.kind == .unreviewedHypothesis && Self.coveredByRail($0.start, $0.end, in: rail)) &&
            scope.overlaps(start:$0.start,end:$0.end)
        }
        return Self.splitByDay(shown, days: days, scope: scope)
    }
    /// Each layer on the day it falls in, a recorded track cut into its days' parts. The layers read
    /// nothing of one another: worked on side by side in runs, joined in their order.
    nonisolated static func splitByDay(_ layers: [RecallMapLayer], days: [TripRecallDay], scope: RecallMapDayScope,
                                       width: Int = RoutingTuning.workers, minimum: Int = 32) -> [RecallMapLayer] {
        flatMapInRuns(layers, minimum: minimum, width: width) { layer -> [RecallMapLayer] in
            let key = days.first { $0.contains(layer.start) }?.id
            let last = days.first { $0.contains(max(layer.start, layer.end.addingTimeInterval(-0.001))) }?.id
            if key == last { return [layer.displaying(dayKey: key)] }
            // A recorded track is drawn day by day from its records' times; a route without them that
            // ends on a later day than it starts stays a several-day route (no day colour).
            guard layer.pointTimes != nil else { return [layer.displaying(dayKey: nil)] }
            return layer.dayParts(days).filter { scope.overlaps(start: $0.start, end: $0.end) }
        }
    }
    /// Inferred train rides in the shown days, up to the time being looked back at.
    private var visibleInferredRail: [RecallRailLine] {
        guard !workspace.isAnalysisStale else { return [] }
        let scope = scope
        let cutoff = overview || !presentation.timeFilter ? nil : presentation.cursorSeconds
        let previewed = previewIntervals
        // A route the owner drew is the one line for its time: a train ride under it is not drawn.
        let owned = Array(store.ownerRouteSpans.values)
        return store.recallRailLines.filter { line in !previewed.contains { $0.start < line.end && $0.end > line.start } && scope.overlaps(start: line.start, end: line.end) && (cutoff.map { limit in limit >= line.end.timeIntervalSince1970 } ?? true)
            && !RecallOwnerRouteCoverage.covers(start: line.start, end: line.end, spans: owned) }
    }
    private var inferredRailLines: [ConnectorLine] {
        let tolerance = lineTolerance
        let shown = visibleInferredRail
        var points = presentation.mapLines(shown.map { (key: "rail:\($0.id)", geometry: $0.geometry) }, generation: store.recallMapGeneration,
            tolerance: tolerance)[...]
        return shown.map { line in
            let target = days.first { $0.contains(line.start) }
            return ConnectorLine(id: "rail:\(line.id)", kind: .photoOrder, mode: .rail, dayNumber: target?.number, dayKey: target?.id,
                start: line.start, end: line.end, geometry: line.geometry,
                points: points.removeFirst(),
                detail: line.line?.text, pieces: [.init(start: line.start, end: line.end, movementID: line.movementID, geometry: line.geometry)])
        }
    }
    /// Both maps draw simplified lines: no dropped point lies more than about a screen point off the
    /// drawn line at the shown zoom (refined in a few steps as the owner zooms in), and MapKit dashes
    /// far fewer vertices. Up close (a zoom step under 16 m a point) every point is drawn. What is pointed at and
    /// placed reads every point.
    private var lineTolerance: Double {
        overview ? presentation.overviewTolerance(allCoordinates, key: "\(workspace.revision.id):\(scopeKey)")
            : RecallLineSimplifier.dayTolerance(step: presentation.projection?.step)
    }
    /// Links between consecutive located photos that no drawn line covers, plus short joins from a
    /// photo to a drawn route that starts or ends away from it. Computed the same way for every region,
    /// in day pieces: each shown day has only the pieces that left on it.
    private var scopedConnectors: [RecallConnector] { connectorSet.lines }
    /// The links in the shown days with the key they were made by, so what is derived from them
    /// (joined runs, arrows) is kept until they change rather than redone on every redraw.
    /// The routes, directions and train rides the map draws over time. Only lines that are actually
    /// drawn count; a hidden guess must not cover a gap or carry a photo.
    private var drawnRoutes: (drawn: [RecallMapLayer], online: [AppleRecallRouteLine], rail: [RecallRailLine]) {
        drawnRoutes(in: scope, key: scopeKey, cutoff: overview || !presentation.timeFilter ? nil : Date(timeIntervalSince1970: presentation.cursorSeconds))
    }
    /// The same for the days of `scope`, up to `cutoff`.
    private func drawnRoutes(in scope: RecallMapDayScope, key scopeKey: String, cutoff: Date?) -> (drawn: [RecallMapLayer], online: [AppleRecallRouteLine], rail: [RecallRailLine]) {
        let set = onlineLineSet(in: scope, key: scopeKey, cutoff: cutoff)
        let replaced = set.replaced
        let drawn = layers(in: scope, key: scopeKey).filter { !replaced.contains($0.id) }
            .filter { ($0.kind != .sampleTrace || presentation.showsLocationSamples) && $0.geometry.count >= 2 && $0.end > $0.start }
        let online = set.lines.filter { $0.end > $0.start && $0.geometry.count >= 2 }
        let previewed = previewIntervals
        let owned = Array(store.ownerRouteSpans.values)
        let rail = workspace.isAnalysisStale ? [] : store.recallRailLines.filter { line in
            line.end > line.start && line.geometry.count >= 2 && !previewed.contains { $0.start < line.end && $0.end > line.start }
                && !RecallOwnerRouteCoverage.covers(start: line.start, end: line.end, spans: owned)
        }
        return (drawn, online, rail)
    }
    /// The lines an estimated photo stands on (`RecallEstimateOnLine`), with a key that changes with them:
    /// the saved routes and train rides of the whole trip as the map draws them, the same on every map
    /// and at every moment looked back at, so a pin never moves with the view. Location samples, the
    /// lines drawn here for hops and the links are not among them: the links are drawn through the photos and would
    /// follow the pins.
    private var estimateLines: (key: Int, lines: [RecallEstimateOnLine.Line]) {
        let stale = workspace.isAnalysisStale
        let key = "estimate-lines:\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? "none"):\(stale):\(map != nil):\(store.recallRailLines.count)"
        return presentation.cached(key, generation: store.recallMapGeneration) {
            guard !stale else { return (0, []) }
            let rail = store.recallRailLines.filter { $0.end > $0.start && $0.geometry.count >= 2 }
            let riding = rail.map { DateInterval(start: $0.start, end: $0.end) }
            let lines = Self.estimateRouteLines(map?.layers ?? [], riding: riding)
                + rail.map { RecallEstimateOnLine.Line(start: $0.start, end: $0.end, geometry: $0.geometry) }
            var hasher = Hasher()
            for line in lines {
                hasher.combine(line.start); hasher.combine(line.end)
                hasher.combine(RecallMapPresentation.fingerprint(line.geometry))
            }
            return (hasher.finalize(), lines)
        }
    }
    /// The saved routes' lines of `estimateLines`: the routes a photo may stand on (not under a train
    /// ride `riding`), each cut into its drawn parts. The routes are looked at and cut side by side in
    /// runs, and the legs of each drawn route side by side, all joined in the order of one at a time.
    nonisolated static func estimateRouteLines(_ layers: [RecallMapLayer], riding: [DateInterval],
                                               width: Int = RoutingTuning.workers, minimum: Int = 32) -> [RecallEstimateOnLine.Line] {
        let routes = flatMapInRuns(layers, minimum: minimum, width: width) { layer -> [RecallMapLayer] in
            layer.kind != .sampleTrace && !layer.isUnreviewedFlightHop && layer.end > layer.start &&
                !(layer.kind == .unreviewedHypothesis && coveredByRail(layer.start, layer.end, in: riding)) ? [layer] : []
        }
        // The legs of a drawn route share its one span: they are read as one line over it, in order.
        let owned = Dictionary(grouping: routes.filter { $0.ownerRouteID != nil }) { $0.ownerRouteID! }
        return flatMapInRuns(routes.filter { $0.ownerRouteID == nil }, minimum: minimum, width: width) {
                RecallEstimateOnLine.Line.parts($0.mapLineParts, start: $0.start, end: $0.end)
            }
            + flatMapInRuns(Array(owned.values), minimum: 8, width: width) { legs -> [RecallEstimateOnLine.Line] in
                let ordered = RecallOwnerRouteCoverage.ownerLegsInOrder(legs)
                guard let first = ordered.first else { return [] }
                return RecallEstimateOnLine.Line.parts(ordered.flatMap(\.mapLineParts), start: first.start, end: ordered.map(\.end).max() ?? first.end)
            }
    }
    private var connectorSet: (key: String, lines: [RecallConnector]) {
        let request = connectorRequest(drawnRoutes, dayID: overview ? nil : day.id)
        // Made away from the main actor (`RecallMapPresentation.connectors`): until the links of this
        // day land, the links this map drew last stand in, or none on the first look at a trip.
        guard let all = presentation.connectors(key: request.key, family: "\(workspace.revision.trip.id):\(overview ? "all" : "day")",
            generation: store.recallMapGeneration, make: request.make) else { return ("pending", []) }
        let scope = scope
        // Looking back by time, a link grows record by record up to the last one reached.
        let cutoff = overview || !presentation.timeFilter ? nil : Date(timeIntervalSince1970: presentation.cursorSeconds)
        let scopedKey = "\(all.key):\(scopeKey):\(cutoff?.timeIntervalSince1970 ?? -1):\(all.lines.count)"
        return (scopedKey, presentation.cached("scoped-connectors:" + scopedKey, generation: store.recallMapGeneration) {
            all.lines.compactMap { line in
                guard scope.contains(line.start) else { return nil }
                guard let cutoff else { return line }
                return line.reached(by: cutoff)
            }
        })
    }
    /// What one map's links are made from (`RecallMapKeys.connectors`), for the day `dayID` (nil for
    /// the whole trip) with its drawn `routes`, and the work that makes them: the trip's points are
    /// gathered here once and kept, and the links are made from them away from the main actor.
    private func connectorRequest(_ routes: (drawn: [RecallMapLayer], online: [AppleRecallRouteLine], rail: [RecallRailLine]), dayID: String?)
        -> (key: String, make: () -> @Sendable () -> [RecallConnector]) {
        let (drawn, online, rail) = routes
        let flights = savedFlights
        let unconfirmed = savedRides
        let trusted = trustedPhotoIDs
        // The line passes where the pin stands: an estimated position, automatic or confirmed, is the
        // photo's waypoint. Only one the owner confirmed is kept against the impossible-trip check.
        // A photo a drawn road moved onto the way travelled joins its links where its icon stands.
        let moved = photoMoves
        let confirmed = confirmedPhotoIDs
        // A photo from somewhere nobody could have reached in time has no pin; the line does not pass it either.
        let away = store.mapAwayPhotoIDs
        // A day the owner says had no flight draws none either, nor does a move the owner saved as a
        // walk, drive, cycle or 기타. Those moves are part of `grounded`, so the links' key names them.
        let ground = savedOnGround
        let grounded = workspace.flightlessDays + ground
        let infersFlights = !workspace.unusedModes.contains(.flight)
        // A drawn route's legs are joined to the photos only where the whole route starts and ends.
        // The day map's covers are that day's routes: its links are made against them, under a key
        // that names them, and never shared with a day whose routes differ.
        let covers = RecallOwnerRouteCoverage.connectorCovers(drawn)
            + online.map { RecallConnectorBuilder.Cover(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1]) }
            + rail.map { RecallConnectorBuilder.Cover(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1]) }
        // The points the links pass through are the whole trip's, the same for every day and map:
        // made once and kept across map generations while what they are made from holds.
        // The owner's 위치 are points the links pass through, like a photo the owner placed.
        let stopPoints = store.placeStopConnectorPoints
        let pointsKey = RecallMapKeys.connectorPoints(photos: photoInputs, moves: moved.signature, trusted: trusted, confirmed: confirmed,
            placed: placedEstimatesKey(moved) + store.placeStopState.mapKey, away: away, track: trackInputs)
        // The trip's airports: a short flight between two of them, and the airport each flight leaves from.
        let airports = store.recallAirportCatalog?.flightAirports
        let tickets = store.flightTickets
        let key = RecallMapKeys.connectors(points: pointsKey, day: dayID, covers: covers, flights: flights, unconfirmed: unconfirmed,
            infersFlights: infersFlights, grounded: grounded, tickets: tickets) + ":" + (airports?.digest ?? "")
        return (key, {
            // The trip's points are gathered here once (a cheap pass) and made away from the main actor by
            // whichever day's links need them first: the whole trip's GPS fusion never stalls a day switch.
            let points = presentation.estimates(key: pointsKey, generation: store.recallMapGeneration) { () -> RecallSharedWork<[RecallConnectorBuilder.Point]> in
                let placed = placedEstimates(moved)
                // A photo taken in the air stands on the flight line between the readings around it:
                // the line is drawn between those, and the pin stands on it.
                let flown = Set(photoPlacements.filter(\.value.onFlightPath).keys)
                let recorded = store.photosByID
                let fixes = workspace.photos.compactMap { photo -> PhotoFixFusion.Fix? in
                    guard photo.locationBasis == .embedded, let time = photo.time, let coordinate = photo.coordinate else { return nil }
                    return .init(id: photo.id, time: time, coordinate: coordinate, camera: recorded[photo.id]?.metadata.camera ?? "",
                        accuracyMeters: recorded[photo.id]?.metadata.horizontalPositioningErrorMeters)
                }
                let photos = workspace.photos.compactMap { photo -> RecallTripPoints.Photo? in
                    let pinned = trusted.contains(photo.id) || confirmed.contains(photo.id)
                    guard let time = photo.time, !flown.contains(photo.id), let coordinate = placed[photo.id] ?? moved.coordinate(of: photo),
                          !coordinate.isNullIsland, pinned || !away.contains(photo.id) else { return nil }
                    return .init(id: photo.id, time: time, coordinate: coordinate, pinned: pinned, estimated: placed[photo.id] != nil,
                        observed: photo.locationBasis == .embedded)
                }
                let track = workspace.observations.filter { $0.origin.isTrackEvidence }
                    .map { RecallConnectorBuilder.TrackSample(time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters) }
                return .tripPoints(photos: photos, fixes: fixes, stops: stopPoints, track: track)
            }
            // Each day draws its own pieces: a flight that left after a stay, or a walk the morning after,
            // is on the day it left, in that day's colour. A photo without a position still tells when.
            let photoTimes = workspace.photos.compactMap { away.contains($0.id) ? nil : $0.time }
            let days = days
            return RecallDayLinks.work(points: points, flights: flights, unconfirmed: unconfirmed, ground: ground, covers: covers, infersFlights: infersFlights,
                grounded: grounded, airports: airports, days: days, photoTimes: photoTimes, tickets: tickets)
        })
    }
    /// Makes the links of the days before and after the one shown ahead, once the map has its own:
    /// stepping to a neighbouring day then finds them made. Not while looking back by time, whose
    /// links follow the clock.
    private func prefetchNeighbourConnectors() async {
        guard !overview, !presentation.timeFilter, let index = days.firstIndex(where: { $0.id == day.id }) else { return }
        // Wait for the shown day's links first.
        for _ in 0..<40 where presentation.awaitsConnectors {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        for neighbour in [index + 1, index - 1] where days.indices.contains(neighbour) {
            guard !Task.isCancelled, !presentation.timeFilter else { return }
            let next = days[neighbour]
            let request = connectorRequest(drawnRoutes(in: RecallMapDayScope(days: days, included: [next.id]), key: next.id, cutoff: nil), dayID: next.id)
            presentation.prefetchConnectors(key: request.key, generation: store.recallMapGeneration, make: request.make)
        }
    }
    /// Links that continue one another with the same look are drawn as one line. A trip of
    /// thousands of photos otherwise hands MapKit thousands of overlays, and replacing them all at
    /// once each time the trip's data changes stalls the window.
    private var connectorLines: [ConnectorLine] { connectorLines(connectorSet) }
    /// The runs of `set`, for a body that has read the links once and uses them more than once.
    private func connectorLines(_ set: (key: String, lines: [RecallConnector])) -> [ConnectorLine] {
        presentation.cached("connector-runs:\(set.key):\(lineTolerance)", generation: store.recallMapGeneration) {
            runs(set.lines.map { ($0.id, $0.kind, $0.kind == .flight ? .flight : nil, $0.start, $0.end, $0.parts, $0.pieces) }, prefix: "connector-run")
        }
    }
    /// The lines drawn here for hops (trains, flights, boats, 기타 moves), joined the same way: one overlay per stretch of one mode on a day,
    /// not per hop.
    private var onlineRuns: [ConnectorLine] {
        let set = onlineLineSet
        return presentation.cached("online-runs:\(set.key):\(lineTolerance)", generation: store.recallMapGeneration) {
            runs(set.lines.map { ($0.id, .photoOrder, $0.mode, $0.start, $0.end, [$0.geometry],
                [RecallLinePiece(start: $0.start, end: $0.end, movementID: $0.movementID, geometry: $0.geometry)]) }, prefix: "online-run")
        }
    }
    /// Each run keeps the pieces it was joined from (`ConnectorLine.pieces`), so a click opens the piece under the pointer.
    private func runs(_ lines: [(id: String, kind: RecallConnector.Kind, mode: TravelMode?, start: Date, end: Date, parts: [[GeoCoordinate]], pieces: [RecallLinePiece])],
        prefix: String) -> [ConnectorLine] {
        var runs: [(id: String, kind: RecallConnector.Kind, mode: TravelMode?, day: TripRecallDay?, start: Date, end: Date, geometry: [GeoCoordinate], pieces: [RecallLinePiece])] = []
        var lastDay: TripRecallDay?
        for line in lines.sorted(by: { $0.start < $1.start }) {
            if lastDay?.contains(line.start) != true { lastDay = days.first { $0.contains(line.start) } }
            for (index, part) in line.parts.enumerated() where part.count >= 2 {
                if var run = runs.last, run.kind == line.kind, run.mode == line.mode, run.day?.id == lastDay?.id, let end = run.geometry.last,
                   let first = part.first, GeoMath.distance(end, first) < 1 {
                    run.geometry.append(contentsOf: part.dropFirst())
                    run.end = max(run.end, line.end)
                    // A line split at the antimeridian adds its pieces once.
                    if index == 0 || run.pieces.last != line.pieces.last { run.pieces.append(contentsOf: line.pieces) }
                    runs[runs.count - 1] = run
                } else {
                    runs.append(("\(line.id):\(index)", line.kind, line.mode, lastDay, line.start, line.end, part, line.pieces))
                }
            }
        }
        let tolerance = lineTolerance
        var points = presentation.mapLines(runs.map { (key: "\(prefix):\($0.id)", geometry: $0.geometry) }, generation: store.recallMapGeneration,
            tolerance: tolerance)[...]
        return runs.map { run in
            ConnectorLine(id: run.id, kind: run.kind, mode: run.mode, dayNumber: run.day?.number, dayKey: run.day?.id, start: run.start, end: run.end,
                geometry: run.geometry, points: points.removeFirst(), pieces: run.pieces)
        }
    }
    /// The drawn lines with the passes that run along one road, of any day, laid side by side, like
    /// lanes, at the zoom step of `projection` (`RecallLaneLayout`): each pass keeps to its own lane in
    /// time order on the shared stretch and is drawn as it was elsewhere. Recorded tracks count: one
    /// that went out and back gets two lanes. Laid out once per zoom step and set of lines (and, where
    /// the lines are far more than the camera is near, once per window the camera is in), away from
    /// the main actor (see `RecallMapPresentation.lanes`), so a pan within the step changes nothing.
    /// Not while looking back by time, whose lines change with every step of the clock. `key` names
    /// the lanes drawn, and is part of every laned line's own key, so a new layout is drawn anew.
    private func inLanes(_ connectors: [ConnectorLine], _ online: [ConnectorLine], _ rail: [ConnectorLine], _ rendered: [RenderedLayer],
        projection: RecallMapProjection?) -> (connectors: [ConnectorLine], online: [ConnectorLine], rail: [ConnectorLine], rendered: [RenderedLayer], lanes: [String: [GeoCoordinate]], key: Int?) {
        let unchanged = (connectors, online, rail, rendered, [String: [GeoCoordinate]](), Int?.none)
        guard overview || !presentation.timeFilter, let projection, let unit = RecallLaneLayout.unit(projection) else { return unchanged }
        // Every line drawn, whatever its day: the whole-trip map draws all the days, and a road driven on
        // several of them is one road for every one of them (the day map draws one day).
        let lines = (connectors + online + rail).map { RecallLaneLayout.Line(id: $0.id, start: $0.start, end: $0.end, geometry: $0.geometry) }
            + rendered.map { RecallLaneLayout.Line(id: $0.id, start: $0.layer.start, end: $0.layer.end, geometry: $0.geometry) }
        guard lines.count >= 1 else { return unchanged }
        let generation = store.recallMapGeneration
        let identity = presentation.laneLines(lines, generation: generation)
        let window = presentation.laneWindow(lines, identity: identity, window: projection.lineWindow, generation: generation)
        guard let (key, lanes) = presentation.lanes(lines, lines: identity, unit: unit, window: window), !lanes.isEmpty else { return unchanged }
        // The laned lines' points, in the order they were asked for one at a time (the routes, then the
        // links, the hop lines drawn here and the train rides), made side by side where not kept (`mapLines`).
        let lanedIDs = (rendered.map(\.id) + (connectors + online + rail).map(\.id)).filter { lanes[$0] != nil }
        var points = presentation.mapLines(lanedIDs.map { (key: "lane:\(key):\($0)", geometry: lanes[$0]!) }, generation: generation)[...]
        func laned(_ line: ConnectorLine) -> ConnectorLine {
            guard let geometry = lanes[line.id] else { return line }
            return ConnectorLine(id: line.id, kind: line.kind, mode: line.mode, dayNumber: line.dayNumber, dayKey: line.dayKey, start: line.start, end: line.end,
                geometry: geometry, points: points.removeFirst(), detail: line.detail,
                pieces: line.pieces)
        }
        let layers = rendered.map { layer -> RenderedLayer in
            guard let geometry = lanes[layer.id] else { return layer }
            return RenderedLayer(part: layer.part, geometry: geometry, layer: layer.layer, points: points.removeFirst())
        }
        return (connectors.map(laned), online.map(laned), rail.map(laned), layers, lanes, key)
    }
    /// The "?" a day map can show on each hop with no drawn route: the trip's "?" hops in the shown
    /// day (the same list the itinerary reads, so both agree), and every faint unknown link none of
    /// them covers. Made once per change of the links or of that list, which follows the directions'
    /// results on the lines' throttle. Only the hops under the pointer are drawn (`hopBadges`); the
    /// whole-trip map has none. A "?" takes a mode on one click, as the itinerary's row for the hop does.
    private func unknownHopBadges(_ set: (key: String, lines: [RecallConnector])) -> [RecallUnknownHops.Badge] {
        guard !overview else { return [] }
        let directions = store.appleRecallDirections
        let active = !workspace.isAnalysisStale && !workspace.isHistorical
            && directions.plan?.tripRevisionID == workspace.revision.id && directions.plan?.analysisID == workspace.analysis?.id
        let hops = active ? store.unknownHops() : (key: "none", table: .empty)
        let all = presentation.cached("unknown-hops:\(set.key):\(hops.key)", generation: store.recallMapGeneration) { () -> [RecallUnknownHops.Badge] in
            let scope = scope
            let cutoff = !presentation.timeFilter ? nil : Date(timeIntervalSince1970: presentation.cursorSeconds)
            // A hop's "?" is on the day its line is drawn: the day it left (`RecallConnector.dayPieces`).
            let shown = hops.table.hops.filter { hop in scope.contains(hop.start) && (cutoff.map { hop.start < $0 } ?? true) }
            let links = set.lines.compactMap { line -> RecallUnknownHops.Link? in
                guard line.kind == .unknown, !line.id.hasPrefix("join:"), let from = line.parts.first?.first, let to = line.parts.last?.last else { return nil }
                return .init(start: line.start, end: line.end, from: from, to: to)
            }
            let movements = (workspace.analysis?.movements ?? []).map { RecallUnknownHops.Span(id: $0.id, start: $0.start, end: $0.end) }
            return RecallUnknownHops.badges(hops: shown, links: links, movements: movements)
        }
        return all
    }
    /// Whole-trip map: each day's label at the start of the day's first drawn line of any kind.
    private var dayLabels: [RecallMapDayLabel] {
        var lines: [RecallMapDayLabel] = []
        for rendered in renderedLayers where rendered.part == 0 {
            guard let number = number(rendered.layer.dayKey), let first = rendered.first else { continue }
            lines.append(.init(id: rendered.id, dayNumber: number, start: rendered.layer.start, coordinate: first))
        }
        for line in inferredRailLines + connectorLines + onlineRuns {
            guard let number = line.dayNumber, let first = line.geometry.first else { continue }
            lines.append(.init(id: line.id, dayNumber: number, start: line.start, coordinate: first))
        }
        return RecallMapBuilder.dayLabels(lines)
    }
    private var firstRouteByDay: [String:String] {
        var result: [String:String]=[:]
        for layer in layers.sorted(by:{$0.start < $1.start}) where layer.kind != .sampleTrace {
            if let key=layer.dayKey,result[key]==nil { result[key]=layer.id }
        }
        return result
    }
    private func airportPhotoBar(_ pick: AirportPhotoMapSelection) -> some View {
        let samples = airportSamples(pick)
        return HStack {
            Label(String(localized: "\(String(describing: pick.title)) · 촬영 지점 \(String(describing: samples.count))장"), systemImage: "camera").lineLimit(1)
            Spacer()
            if presentation.photoDisplay == .hidden {
                Button("카메라 표시") { presentation.photoDisplay = .standard }
            }
            if let area = visibleAirportArea, let radius = area.radiusMeters {
                Button(String(localized: "가능 범위 \(String(describing: AirportUnlocatedPhotoView.radius(radius)))")) { fitAirportPhotos(pick) }
                    .help("GPS 없는 사진이 있을 수 있는 범위로 확대합니다. 실제 촬영 위치는 알 수 없습니다.")
            } else {
                Button("촬영 구간에 맞추기") { fitAirportPhotos(pick) }.disabled(samples.isEmpty)
            }
            Button("사진 필터 해제", systemImage: "xmark") { store.airportPhotoSelection = nil }.labelStyle(.iconOnly)
        }.font(ArchiveFont.caption)
    }
    /// Set-aside photos are pinned where the other readings place them: the estimates as made from
    /// the recorded positions, with the readings each was made from.
    /// None is made from a photo from somewhere nobody could have reached in time.
    private var photoPlacements: [UUID: PhotoFixFusion.Placement] {
        let trusted = trustedPhotoIDs, away = store.mapAwayPhotoIDs, modes = flightModes
        return presentation.estimates(key: RecallMapKeys.placements(photos: photoInputs, trusted: trusted, away: away, modes: modes), generation: store.recallMapGeneration) {
            let recorded = store.photosByID
            return PhotoFixFusion.anchoredPlacements(workspace.photos, trusted: trusted, unreachable: away, modes: modes) { recorded[$0]?.metadata }
        }
    }
    /// Which photos are estimated, and where the recorded positions alone place them.
    private var photoEstimates: [UUID: GeoCoordinate] {
        presentation.estimates(key: RecallMapKeys.estimates(photos: photoInputs, trusted: trustedPhotoIDs, away: store.mapAwayPhotoIDs, modes: flightModes), generation: store.recallMapGeneration) {
            photoPlacements.mapValues(\.coordinate)
        }
    }
    /// Where the map stands the estimated photos: on the line it draws between the two readings an
    /// estimate was made from, at the share of its length the photo's time gives, rather than on the
    /// straight line between them (`RecallEstimateOnLine`); where a drawn road moved those readings,
    /// from where they stand. A confirmed estimate follows too, so confirming leaves the pin where the
    /// owner saw it. With no drawn line and no move this is `photoEstimates`.
    private func placedEstimates(_ moves: RecallMovedPhotos) -> [UUID: GeoCoordinate] {
        let lines = estimateLines.lines, walks = estimateWalks(moves), misfits = estimateMisfits(moves)
        guard !moves.byPhoto.isEmpty || !lines.isEmpty || !walks.isEmpty || !misfits.isEmpty else { return photoEstimates }
        // (A photo with an estimate is among the moves only when a drawn route put it where its time falls.)
        return presentation.estimates(key: placedEstimatesKey(moves), generation: store.recallMapGeneration) {
            // A photo a drawn route put where its time falls stands there (`RecallMovedPhotos`), not at its estimate.
            RecallEstimateOnLine.placing(photoPlacements, moved: moves.byPhoto.mapValues(\.placed), along: lines, walks: walks, misfits: misfits)
                .filter { moves.byPhoto[$0.key]?.basis != .timeInterpolated }
        }
    }
    /// `placedEstimates` as the map shows them: a photo with no recorded position taken while a drawn
    /// flight was in the air stands on that flight line (`RecallEstimateOnLine.onFlights`), not beside it. The links are drawn without
    /// these photos, so they never follow the pins they carry.
    private func standingEstimates(_ moves: RecallMovedPhotos) -> [UUID: GeoCoordinate] {
        let placed = placedEstimates(moves)
        let links = connectorSet
        guard links.key != "pending" else { return placed }
        return presentation.estimates(key: placedEstimatesKey(moves) + ":on-flights:\(links.key.hashValue):\(moves.signature)", generation: store.recallMapGeneration) {
            let flights = links.lines.filter { $0.kind == .flight }.map { RecallEstimateOnLine.Flight(start: $0.start, end: $0.end, parts: $0.parts) }
            guard !flights.isEmpty else { return placed }
            // Every photo without a recorded position of its own taken while a drawn flight was in the air
            // (an estimate on the flight path, or a position worked out some other way), from where it stands.
            let pinned = trustedPhotoIDs
            var standing = placed, flown: [UUID: Date] = [:]
            for photo in workspace.photos where photo.locationBasis != .embedded && !pinned.contains(photo.id) {
                guard let time = photo.time, flights.contains(where: { $0.start < time && time < $0.end }),
                      let coordinate = placed[photo.id] ?? moves.coordinate(of: photo), !coordinate.isNullIsland else { continue }
                standing[photo.id] = coordinate; flown[photo.id] = time
            }
            return RecallEstimateOnLine.onFlights(standing, flown: flown, flights: flights)
        }
    }
    /// What `placedEstimates` are made from: the photos, the owner's choices, the moves and the lines.
    private func placedEstimatesKey(_ moves: RecallMovedPhotos) -> String {
        RecallMapKeys.placedEstimates(photos: photoInputs, trusted: trustedPhotoIDs, away: store.mapAwayPhotoIDs, moves: moves.signature,
            lines: estimateLines.key, modes: flightModes)
            + ":walks:\(estimateWalks(moves).isEmpty && estimateMisfits(moves).isEmpty ? 0 : store.recallEstimateWalks.key)"
    }
    /// The pairs of readings whose photos no drawn line stands (`RecallEstimateOnLine.walkPairs`), with what
    /// they were found from in one number: the walking paths between them are looked for once per set.
    private func estimateWalkPairs(_ moves: RecallMovedPhotos) -> (key: Int, pairs: [RecallEstimateOnLine.WalkPair]) {
        let lines = estimateLines
        let key = "estimate-walk-pairs:\(photoInputs):\(lines.key):\(moves.signature):\(trustedPhotoIDs.hashValue):\(store.mapAwayPhotoIDs.hashValue)"
        return presentation.cached(key, generation: store.recallMapGeneration) {
            // A crossing by boat keeps its photos' straight estimates: no walking path speaks for it.
            let water = (workspace.analysis?.movements ?? []).filter { movement in
                movement.end > movement.start && (store.ownerHopMode(movementID: movement.id, request: nil) == .ferry
                    || store.drawnHop(movementID: movement.id, start: movement.start, end: movement.end)?.mode == .ferry)
            }.map { DateInterval(start: $0.start, end: $0.end) }
            let pairs = RecallEstimateOnLine.walkPairs(photoPlacements, moved: moves.byPhoto.mapValues(\.placed), along: lines.lines, water: water)
            var hasher = Hasher()
            hasher.combine(pairs)
            return (pairs.isEmpty ? 0 : hasher.finalize(), pairs)
        }
    }
    /// The walking paths found for `estimateWalkPairs`, once they are found for the pairs of now.
    private func estimateWalks(_ moves: RecallMovedPhotos) -> [RecallEstimateOnLine.Line] {
        let walks = store.recallEstimateWalks
        return walks.key != 0 && walks.key == estimateWalkPairs(moves).key ? walks.lines : []
    }
    /// Where the straight line crosses ground off every way between readings no walking path joins in
    /// their time (`RecallEstimateOnLine.misfit`), once found for the pairs of now.
    private func estimateMisfits(_ moves: RecallMovedPhotos) -> [RecallEstimateOnLine.WalkPair: [Bool]] {
        let walks = store.recallEstimateWalks
        return walks.key != 0 && walks.key == estimateWalkPairs(moves).key ? walks.misfits : [:]
    }
    /// Everything about the trip's photos the estimates are made from, in one number
    /// (`RecallMapPresentation.photoSignature`), worked out once per map generation. The estimates are
    /// kept by it, so a change of the map's other data does not run the GPS fusion again.
    private var photoInputs: Int {
        presentation.cached("photo-inputs:\(workspace.revision.id):\(workspace.photos.count)", generation: store.recallMapGeneration) {
            RecallMapPresentation.photoSignature(workspace.photos, revision: workspace.revision.id, recorded: store.photosByID.count)
        }
    }
    /// The recorded track the links pass through, in one number (`RecallMapKeys.trackSignature`),
    /// worked out once per map generation: the links' points are kept by it across generations.
    private var trackInputs: Int {
        presentation.cached("track-inputs:\(workspace.revision.id):\(workspace.observations.count)", generation: store.recallMapGeneration) {
            RecallMapKeys.trackSignature(workspace.observations)
        }
    }
    /// Photos the drawn roads stand on the way travelled instead of where they were recorded, read
    /// with the map and checked once per change of the trip's data against the photos as they are now.
    private var photoMoves: RecallMovedPhotos {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let state = store.recallMapState, !state.photoPositionAdjustments.isEmpty,
              state.tripRevisionID == workspace.revision.id, state.analysisID == workspace.analysis?.id else { return .none }
        let trusted = trustedPhotoIDs, estimates = photoEstimates
        return presentation.cached("photo-moves:\(workspace.revision.id):\(workspace.photos.count):\(trusted.count):\(estimates.count)", generation: store.recallMapGeneration) {
            RecallMovedPhotos(state.photoPositionAdjustments, photos: workspace.photos, trusted: trusted, estimated: Set(estimates.keys))
        }
    }
    /// The moves the photo icons are drawn by. Looking back by time shows recorded points only.
    private var shownPhotoMoves: RecallMovedPhotos { !overview && presentation.timeFilter ? .none : photoMoves }
    /// The recorded position of the moved photo looked at, while that photo is among those on this map.
    private var movedPhotoMark: RecallMovedPhotos.Mark? {
        guard let mark = movedFocus.mark, presentation.photoDisplay != .hidden, shownPhotoMoves.byPhoto[mark.photoID] != nil,
              clusterPhotos.photos.contains(where: { $0.id == mark.photoID }) else { return nil }
        // Only at a zoom where the ring stands clear of the icon: further out it would lie on or under
        // the icon, and the icon's own label tells the move instead.
        guard let scale = presentation.projection?.metresPerPoint,
              mark.clearsIcon(metresPerPoint: scale, heading: presentation.heading, thumbnail: presentation.photoDisplay == .thumbnails) else { return nil }
        return mark
    }
    private var comparison: (recorded: GeoCoordinate, estimate: GeoCoordinate)? {
        guard let id = store.mapComparePhoto, let estimate = standingEstimates(shownPhotoMoves)[id],
              let recorded = workspace.photos.first(where: { $0.id == id })?.coordinate, !recorded.isNullIsland else { return nil }
        return (recorded, estimate)
    }
    /// Photos whose recorded position the owner chose to keep.
    private var trustedPhotoIDs: Set<UUID> { Set(store.photoPlacementChoices.filter { $0.value == .recorded }.keys) }
    /// Photos whose estimated position the owner confirmed: drawn as an ordinary pin there.
    private var confirmedPhotoIDs: Set<UUID> { Set(store.photoPlacementChoices.filter { $0.value == .confirmed }.keys) }
    /// Photos drawn at an estimated position the owner has not confirmed: dashed pins.
    private var estimatedPhotoIDs: Set<UUID> { Set(photoEstimates.keys).subtracting(confirmedPhotoIDs) }
    private func placeName(_ group: RecallPhotoCluster, in names: [UUID: String]) -> String? {
        guard let name = group.photos.first.flatMap({ names[$0.id] }), group.photos.allSatisfy({ names[$0.id] == name }) else { return nil }
        return name
    }
    /// Photos from somewhere the traveller could not have reached: off the map and out of its framing,
    /// still in the itinerary with a question under them.
    private func shownOnMap(_ photo: TripPhotoMoment) -> Bool { !store.mapAwayPhotoIDs.contains(photo.id) }
    /// What decides which photos are grouped; the camera is not part of it.
    private var clusterPhotoKey: String {
        let cutoff = !overview && presentation.timeFilter ? "\(presentation.cursorSeconds)" : "all"
        let focus = airportPhotos.map { "\($0.photoIDs.count):\($0.photoIDs.hashValue)" } ?? "none"
        let placing = overview ? "-" : store.mapPlacing.signature
        // The lit move's end photos stand on pins of their own, out of the groups.
        let ends = overview || presentation.timeFilter || presentation.photoDisplay == .hidden ? "" : store.litHopEndPhotoIDs.map(\.uuidString).joined(separator: ",")
        return "\(workspace.revision.id):\(overview ? "all" : day.id):\(scopeKey):\(cutoff):\(workspace.photos.count):\(store.mapAwayPhotoIDs.count):\(store.photoPlacementChoices.count):\(focus):\(shownPhotoMoves.signature):\(placing):\(ends):\(connectorSet.key.hashValue)"
    }
    /// The photos to group, prepared once per change of the trip's data: a camera move only regroups them.
    private var clusterPhotos: (photos: [TripPhotoMoment], estimated: Set<UUID>) {
        presentation.cached("cluster-photos:" + clusterPhotoKey, generation: store.recallMapGeneration) {
            let focus = airportPhotos?.photoIDs
            let moves = shownPhotoMoves, estimates = standingEstimates(moves)
            // Looking back by time shows recorded points only: a calculated position is not one.
            let playback = !overview && presentation.timeFilter
            // 옮기기 상태 for chosen photos: they stand on pins of their own (`placingPins`), and photos
            // just put somewhere stand there until the library has them there.
            let placing = overview ? nil : store.mapPlacing.scope
            let ownPins = Set(placingPins.map(\.id))
            let placed = placing == nil ? [:] : store.mapPlacing.placed
            let photos = scopedPhotos.filter { (focus?.contains($0.id) ?? true) && shownOnMap($0) && !ownPins.contains($0.id) }.compactMap { photo -> TripPhotoMoment? in
                if let spot = placed[photo.id] {
                    return TripPhotoMoment(photoID: photo.photoID, time: photo.time, coordinate: spot, locationBasis: photo.locationBasis,
                        clockRevisionID: photo.clockRevisionID, locationRevisionID: photo.locationRevisionID, manualAnchor: photo.manualAnchor)
                }
                guard let estimate = estimates[photo.id] else { return moves.displayed(photo) }
                if playback { return nil }
                return TripPhotoMoment(photoID: photo.photoID, time: photo.time, coordinate: estimate, locationBasis: photo.locationBasis,
                    clockRevisionID: photo.clockRevisionID, locationRevisionID: photo.locationRevisionID, manualAnchor: photo.manualAnchor)
            }
            // A photo moved off a reading no road reaches is an inferred position too.
            return (photos, estimatedPhotoIDs.union(moves.unreachable).union(moves.placedByTime))
        }
    }
    private func clusterRequest(_ projection: RecallMapProjection, _ lines: DrawnLineSet) -> RecallMapClusterRequest? {
        guard presentation.photoDisplay != .hidden else { return nil }
        let input = clusterPhotos
        guard !input.photos.isEmpty else { return nil }
        let turn = turnLines(lines)
        return RecallMapClusterRequest(photos: input.photos, estimated: input.estimated, projection: projection, key: clusterPhotoKey,
            lines: turn.lines, linesKey: turn.key, bundles: bundleInput)
    }
    /// The day's bundles as its itinerary laid them out; none on the whole-trip map, for a past analysis,
    /// while looking back by time, or in 옮기기 상태 (each pin then stands where its photos are).
    private var itineraryBundles: RecallItineraryBundles? {
        guard !overview, !presentation.timeFilter, !store.mapPlacing.isActive, let published = store.mapBundles.days[day.id],
              published.tripRevisionID == workspace.revision.id else { return nil }
        return published
    }
    /// The bundles with where their photos were recorded and how precisely, which decides their shape.
    private var bundleInput: RecallMapClusterRequest.Bundles {
        guard let published = itineraryBundles else { return .none }
        let bundles = published.clustering
        var hasher = Hasher()
        hasher.combine(bundles)
        return presentation.cached("map-bundles:\(workspace.revision.id):\(day.id):\(hasher.finalize())", generation: store.recallMapGeneration) {
            let all = photoRecords
            var recorded: [UUID: GeoCoordinate] = [:], accuracy: [UUID: Double] = [:]
            for id in bundles.lazy.flatMap(\.photoIDs) {
                if let coordinate = all.recorded[id] { recorded[id] = coordinate }
                if let meters = all.accuracy[id] { accuracy[id] = meters }
            }
            return .init(bundles: bundles, recorded: recorded, accuracy: accuracy)
        }
    }
    /// Where every photo of the trip was recorded, and its stated error: read once per change of the
    /// trip's data, not on every edit of the day's blocks.
    private var photoRecords: (recorded: [UUID: GeoCoordinate], accuracy: [UUID: Double]) {
        presentation.cached("photo-records:\(workspace.revision.id)", generation: store.recallMapGeneration) {
            var recorded: [UUID: GeoCoordinate] = [:], accuracy: [UUID: Double] = [:]
            for photo in workspace.photos {
                if let coordinate = photo.coordinate, !coordinate.isNullIsland { recorded[photo.id] = coordinate }
            }
            for observation in workspace.observations {
                guard let id = observation.recallPhotoID, accuracy[id] == nil, let meters = observation.accuracyMeters else { continue }
                accuracy[id] = meters
            }
            return (recorded, accuracy)
        }
    }
    /// The lines photo icons follow the turns of, as drawn before they are laid in lanes (their points
    /// stand on the photos), made once per change of the drawn lines and known by their key.
    private func turnLines(_ lines: DrawnLineSet) -> (key: Int, lines: [[GeoCoordinate]]) {
        let drawn = (lines.links + lines.online + lines.rail).map { (id: $0.id, start: $0.start, geometry: $0.geometry, recorded: false) }
            + lines.rendered.map { (id: $0.id, start: $0.layer.start, geometry: $0.geometry, recorded: $0.layer.kind == .sampleTrace) }
        var hasher = Hasher()
        for line in drawn {
            hasher.combine(line.id); hasher.combine(line.start); hasher.combine(line.recorded)
            hasher.combine(RecallMapPresentation.fingerprint(line.geometry))
        }
        let key = hasher.finalize()
        return (key, presentation.cached("turn-lines:\(key)", generation: store.recallMapGeneration) {
            RecallMapClusterRequest.turnLines(drawn.map { ($0.start, $0.geometry, $0.recorded) })
        })
    }
    private var allCoordinates: [GeoCoordinate] {
        presentation.coordinates(key: "all:\(workspace.revision.id):\(scopeKey):\(days.count):\(workspace.photos.count):\(store.mapAwayPhotoIDs.count)", generation: store.recallMapGeneration) {
        let scope = scope
        let photos: [GeoCoordinate] = scopedPhotos.filter(shownOnMap).compactMap(\.coordinate)
        let observed: [GeoCoordinate] = workspace.observations.filter { scope.contains($0.timestamp) }.map(\.coordinate)
        let intervals = workspace.intervals.filter { scope.overlaps(start: $0.start, end: $0.end) }
        let starts: [GeoCoordinate] = intervals.compactMap(\.startCoordinate)
        let ends: [GeoCoordinate] = intervals.compactMap(\.endCoordinate)
        let drawn: [GeoCoordinate] = layers.flatMap(\.geometry)
        var all: [GeoCoordinate] = photos.filter { !$0.isNullIsland }
        all += observed
        all += starts
        all += (ends + drawn).filter { !$0.isNullIsland }
        return all
        }
    }
    /// Lines drawn for something the owner opened: a train window, an excursion.
    private var openedDirections: [RecallMapDirectionRequest.Piece] {
        var pieces: [RecallMapDirectionRequest.Piece] = []
        if let rail = windowRail {
            pieces += rail.access.filter { scope.overlaps(start: $0.start, end: $0.end) }.map { road in
                .init(id: "window-access:\(road.id)", dayKey: days.first { $0.contains(road.start) }?.id, start: road.start, geometry: road.path.geometry)
            }
            pieces += rail.candidate.legs.filter { scope.overlaps(start: $0.departure, end: $0.arrival) }.map { leg in
                .init(id: "window-leg:\(leg.tripID)", dayKey: days.first { $0.contains(leg.departure) }?.id, start: leg.departure, geometry: leg.geometry ?? [], mode: .rail)
            }
        }
        if let excursion {
            pieces.append(.init(id: "excursion", dayKey: days.first { $0.contains(excursion.start) }?.id, start: excursion.start, geometry: excursion.passage.geometry))
        }
        return pieces
    }
    /// Every drawn line gets direction marks: photo links, flights, unknown gaps, train rides, roads and
    /// saved routes, also while looking back by time. Lines that continue one another, and the lines of
    /// one transport-mode run, are joined, so the marks are evenly spaced along the whole run.
    private func directionRequest(_ projection: RecallMapProjection, _ lines: DrawnLineSet) -> RecallMapDirectionRequest {
        let playback = !overview && presentation.timeFilter
        let modeRuns = buildModeRuns(lines.links + lines.online + lines.rail, rendered: lines.rendered)
        let runOfLine = modeRuns.runOfLine
        // The marks follow the lanes the lines are drawn in at this step.
        let (connectors, online, rail, rendered, _, _) = inLanes(lines.links, lines.online, lines.rail, lines.rendered, projection: projection)
        var pieces: [RecallMapDirectionRequest.Piece] = (connectors + online + rail).map {
            .init(id: $0.id, dayKey: $0.dayKey, start: $0.start, geometry: $0.geometry, mode: $0.mode, faint: $0.kind == .unknown, run: runOfLine[$0.id],
                ownerNamed: modeRuns.others.contains($0.id))
        }
        pieces += rendered.filter { $0.layer.kind != .sampleTrace }.map {
            .init(id: $0.id, dayKey: $0.layer.dayKey, start: $0.layer.start, geometry: $0.geometry, mode: travelMode($0.layer),
                faint: $0.layer.isUnconfirmedLink, run: runOfLine[$0.id])
        }
        // Location samples are optional evidence: their marks are their own, never part of a run.
        pieces += rendered.filter { $0.layer.kind == .sampleTrace }.map {
            .init(id: $0.id, dayKey: $0.layer.dayKey, start: $0.layer.start, geometry: $0.geometry, joins: false)
        }
        if !playback {
            pieces += openedDirections
            pieces += previewLines.map {
                .init(id: "preview:\($0.id.movement):\($0.mode.rawValue):\($0.id.portion?.uuidString ?? "full")", dayKey: $0.spansDays ? nil : $0.dayID,
                    start: $0.start, geometry: $0.geometry, mode: $0.mode == .walking ? .walking : $0.mode == .cycling ? .cycling : .road)
            }
        }
        // A route file's legs come first, each its own run.
        let paths = fileDirections + RecallMapDirectionRequest.joined(pieces)
        // Laid out over the projection's margin around the view, so panning within it keeps the same marks.
        // Marks keep clear of the photos on the map, laid out in the same pass.
        let photoClearance = switch presentation.photoDisplay {
        case .hidden: 0.0
        case .groups, .groupsAndDots: RecallMapDirectionRequest.photoDotClearance
        case .thumbnails: RecallMapDirectionRequest.photoIconClearance
        }
        return RecallMapDirectionRequest(paths: paths, projection: projection, enabled: presentation.showsDirectionArrows,
            selectedDay: day.id, overview: overview, photoClearance: photoClearance)
    }
    private var placeRequestID: String {
        let reviews=(store.snapshot?.trips.reviews ?? []).filter { $0.analysisID==workspace.analysis?.id }.map(\.id.uuidString).joined(separator:",")
        return "\(workspace.revision.id):\(store.recallMapGeneration):\(store.recallAirportChapterGeneration):\(scopeKey):\(presentation.showsPlaces):\(overview || !presentation.timeFilter ? 0:presentation.cursorSeconds):\(reviews)"
    }
    private var visiblePlaces: [RecallMapPlacePin] {
        guard airportPhotos == nil else { return [] }
        guard presentation.showsPlaces, placeGroupsKey == placeRequestID else { return [] }
        guard let projection = presentation.projection else { return Array(placeGroups.prefix(RecallMapPlaceLabels.cap)) }
        // The places with the most photos keep their names; a name that would cover one of them waits for a closer zoom.
        let window = projection.screen
        return RecallMapPlaceLabels.kept(placeGroups.filter { window.contains($0.coordinate) }, projection: projection,
            clearance: placeLabelClearance, title: \.title, photoCount: \.photoCount, coordinate: \.coordinate)
    }
    /// A place's name stands clear above its own photo group's icon, which stands on the same point.
    private var placeLabelClearance: Double {
        presentation.photoDisplay.showsGroupIcons ? RecallMapPlaceLabels.iconClearance : 0
    }
    /// Where the day map opens: the part of the day with the most places, so a flight day shows the city;
    /// a day whose photos are mostly taken in the air frames the whole day, so the flight shows.
    private var dayFitCoordinates: [GeoCoordinate] {
        let photos = workspace.photos.filter { $0.time.map(day.contains) == true && shownOnMap($0) }.compactMap(\.coordinate).filter { !$0.isNullIsland }
        if RecallStageText.opensOnWholeDay(inTheAir: photosInTheAir, onTheGround: photos.count) { return dayFrameCoordinates }
        return GeoClusters.largest(photos: photos, others: selectedCoordinates)
    }
    /// How many photos of the day stand on a flight line (`PhotoFixFusion.Placement.onFlightPath`).
    private var photosInTheAir: Int {
        guard !overview else { return 0 }
        let placements = photoPlacements
        return placements.isEmpty ? 0 : workspace.photos.lazy.filter { $0.time.map(day.contains) == true && placements[$0.id]?.onFlightPath == true }.count
    }
    private var selectedCoordinates: [GeoCoordinate] {
        presentation.coordinates(key: "\(workspace.revision.id):\(day.id):\(workspace.isAnalysisStale):\(store.mapAwayPhotoIDs.count)", generation: store.recallMapGeneration) {
        workspace.photos.filter { $0.time.map(day.contains) == true && shownOnMap($0) }.compactMap(\.coordinate).filter { !$0.isNullIsland } +
        workspace.observations.filter { day.contains($0.timestamp) }.map(\.coordinate) +
        workspace.intervals.filter { day.overlaps(start: $0.start, end: $0.end) }.compactMap(\.startCoordinate) +
        workspace.intervals.filter { day.overlaps(start: $0.start, end: $0.end) }.compactMap(\.endCoordinate) +
        // A recorded track frames the day by that day's own records only.
        layers.framing(dayKey: day.id)
        }
    }
    /// Where the day map draws the day, for "이날 전체 맞추기": the photo icons where they stand (an
    /// estimated or moved photo at its pin, not at the reading it was moved from), the saved routes and
    /// records, and the links, flight arcs, train rides and directions drawn over the day, so a day that
    /// ends on a flight shows where the flight went.
    private var dayFrameCoordinates: [GeoCoordinate] {
        let day = day
        let moves = photoMoves, estimates = standingEstimates(moves)
        let pins = workspace.photos.filter { $0.time.map(day.contains) == true && shownOnMap($0) }
            .compactMap { estimates[$0.id] ?? moves.displayed($0).coordinate }
        let links = scopedConnectors.filter { day.contains($0.start) }.flatMap { $0.parts.joined() }
        let rail = visibleInferredRail.filter { day.overlaps(start: $0.start, end: $0.end) }.flatMap(\.geometry)
        let online = onlineLines.filter { day.overlaps(start: $0.start, end: $0.end) }.flatMap(\.geometry)
        let drawn = (pins + layers.framing(dayKey: day.id) + links + rail + online).filter { !$0.isNullIsland }
        return drawn.isEmpty ? selectedCoordinates : drawn
    }
    /// The buttons fill the map with what they frame, leaving a slim margin (a tenth on each side).
    static let buttonFitMargin = 1.2
    private func number(_ key: String?) -> Int? { days.first { $0.id == key }?.number }
    private var selectedPoint: TrackObservation? {
        if let point = workspace.observations.first(where: { $0.id == store.selectedObservationID }) { return point }
        guard let interval = workspace.intervals.first(where: { $0.id == store.selectedObservationID }),
              let coordinate = interval.startCoordinate else { return nil }
        return TrackObservation(sourceID: interval.sourceID, segmentID: "provider-interval:\(interval.id)", timestamp: interval.start,
            coordinate: coordinate, accuracyMeters: nil, origin: .timelineDerived, sourcePath: interval.sourcePath, id: interval.id)
    }
    private var timeRange: ClosedRange<Double> {
        let start = max(day.interval.start, workspace.revision.trip.start).timeIntervalSince1970
        return start...max(start, min(day.interval.end.addingTimeInterval(-0.001), workspace.revision.trip.end).timeIntervalSince1970)
    }
    private var replayPoint: TrackObservation? {
        guard presentation.timeFilter else { return nil }
        return workspace.observations.filter { day.contains($0.timestamp) && $0.origin != .timelineDerived && $0.timestamp.timeIntervalSince1970 <= presentation.cursorSeconds }
            .max { $0.timestamp < $1.timestamp }
    }
    private var recordedTimes: [Double] {
        let times = workspace.observations.map(\.timestamp) + workspace.photos.compactMap(\.time)
        return Set(times.filter(day.contains).map(\.timeIntervalSince1970))
            .filter { timeRange.contains($0) }.sorted()
    }
    private var previousRecordedTime: Double? { recordedTimes.last { $0 < presentation.cursorSeconds - 0.001 } }
    private var nextRecordedTime: Double? { recordedTimes.first { $0 > presentation.cursorSeconds + 0.001 } }
    /// The map and what stands around it, timed stage by stage while a day switch runs (`RecallDaySwitchTrace`).
    private var mapContent: some View {
        let trace = RecallDaySwitchTrace.shared
        return trace.measure(traceName + " · body") {
            if trace.isActive {
                // The values the map is drawn from, timed one by one in the order the body first reads
                // them. Only while a switch is traced (the default `RecallDaySwitchTrace` names): the links and
                // the routes are kept once made, but the drawn routes and the route parts are worked out
                // again by the body below, so a traced switch does more than an untraced one.
                trace.measure(traceName + " · routes") { _ = drawnRoutes }
                trace.measure(traceName + " · links request") { _ = connectorSet }
                trace.measure(traceName + " · link runs") { _ = connectorLines; _ = onlineRuns; _ = inferredRailLines }
                trace.measure(traceName + " · route parts") { _ = renderedLayers }
            }
            return mapContentBody
        }
    }
    /// The map's name in the day switch's timings.
    private var traceName: String { overview ? "trip map" : "day map" }
    private var mapContentBody: some View {
        let trace = RecallDaySwitchTrace.shared
        let firstRoutes=firstRouteByDay
        let placeNames = photoPlaceNames
        // Read once for all the photo groups: each group's label tells the move of a photo it stands for.
        let iconMoves = shownPhotoMoves
        let previews = previewLines
        // The runs and their labels come from the lines themselves, so a zoom step that moves a lane
        // leaves them be; what is drawn and pointed at follows the lanes.
        // The links and the lines are read once here: each read of the links works out their key anew.
        let (links, linkLines, onlineRunLines, railLines, routeParts, modeRuns) = trace.measure(traceName + " · mode runs") {
            let links = connectorSet
            let linkLines = connectorLines(links), onlineRunLines = onlineRuns, railLines = inferredRailLines, routeParts = renderedLayers
            return (links, linkLines, onlineRunLines, railLines, routeParts, buildModeRuns(linkLines + onlineRunLines + railLines, rendered: routeParts))
        }
        let (connectors, online, rail, rendered, lanes, laneKey) = trace.measure(traceName + " · lanes") {
            inLanes(linkLines, onlineRunLines, railLines, routeParts, projection: presentation.projection)
        }
        func span(_ start: Date, _ end: Date) -> DateInterval { DateInterval(start: start, end: max(start, end)) }
        // How each line was travelled, in the label's words: its run's mode, else its own.
        func mode(_ id: String, _ own: TravelMode?) -> String? {
            (modeRuns.runOfLine[id].flatMap { modeRuns.byID[$0]?.mode } ?? own).flatMap { $0 == .unknown ? nil : RecallStageText.mode($0) }
        }
        func lanesOf(_ id: String) -> Int? { lanes[id] == nil ? nil : laneKey }
        let hoverTargets = trace.measure(traceName + " · hover targets") { (connectors + online + rail).map { RecallMapHover.Target(id: $0.id, dayNumber: $0.dayNumber, geometry: $0.geometry, run: modeRuns.info($0.id),
                span: span($0.start, $0.end), mode: mode($0.id, $0.mode), zoneID: zoneID(at: $0.start), lanes: lanesOf($0.id)) }
            + rendered.map { RecallMapHover.Target(id: $0.id, dayNumber: number($0.layer.dayKey), geometry: $0.geometry, run: modeRuns.info($0.id),
                span: span($0.layer.start, $0.layer.end), mode: mode($0.id, travelMode($0.layer)), zoneID: zoneID(at: $0.layer.start), lanes: lanesOf($0.id)) }
            + previews.map { RecallMapHover.Target(id: "preview:\($0.id.movement):\($0.mode.rawValue)", dayNumber: $0.spansDays ? nil : $0.dayNumber, geometry: $0.geometry,
                span: span($0.start, $0.end), zoneID: zoneID(at: $0.start)) } }
        // A row of the click menu points at its pass; otherwise the run under the pointer. A pass with
        // no run of its own among the rows (one of two passes of one walk) is highlighted alone: its
        // line, or its part of a line that came back along itself.
        // While a route is drawn the automatic lines of its time give way to it, and so does their highlight.
        let drawingActive = !overview && store.routeDrawing.isActive
        let menuPass = drawingActive ? nil : hover.menuPass
        let highlightedRun = drawingActive ? nil : (menuPass.map { $0.run } ?? hover.hoveredRun).flatMap { modeRuns.byID[$0] }
        let highlightedLine: (key: String, dayNumber: Int?, geometry: [GeoCoordinate])? = menuPass.flatMap { pass in
            guard pass.run == nil, let target = hoverTargets.first(where: { $0.id == pass.line }) else { return nil }
            let geometry = pass.portion.map { portion in Array(target.geometry[min(portion.lowerBound, target.geometry.count - 1)...min(portion.upperBound, target.geometry.count - 1)]) } ?? target.geometry
            let part = pass.portion.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "all"
            return ("highlight-line:\(target.lanes.map(String.init) ?? "-"):\(target.id):\(part)", target.dayNumber, geometry)
        }
        // The day map's "?" only for the hops under the pointer: those of the hovered line or its run
        // (matched in `hover`, so a move across photo links does not redraw the map), and the "?" the
        // pointer rests on. The whole-trip map has none.
        let allHopBadges = overview ? [] : trace.measure(traceName + " · hop badges") { unknownHopBadges(links) }
        let hopBadges: [RecallUnknownHops.Badge] = {
            let hovered = hover.hoveredHops
            guard !drawingActive, !hovered.isEmpty || pointedHop != nil else { return [] }
            return allHopBadges.filter { badge in badge.id == pointedHop || hovered.contains(badge.id) }
        }()
        let mapHeading = presentation.heading
        // Lines and arrows drawn straight on a satellite photo take the day colours' satellite tone;
        // labels on their own background keep the standard tone, as the day strip does.
        let satellite = presentation.satellite
        let tolerance = lineTolerance
        let shownGroups = visiblePhotoGroups
        // The group opened up close, if any: its photos and the icons they are fanned into.
        let opened = expandedPhotos
        let openedLayout = expandedLayout(opened)
        let openedClusters = openedLayout.clusters
        let openedByID = Dictionary(opened.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let openedEstimated = opened.isEmpty ? [] : estimatedPhotoIDs
        // The opened group's own icons give way to its photos' icons; a group spread under the pointer
        // keeps its icon beneath them, so the pointer resting on it keeps it spread.
        let groupIcons = opened.isEmpty || expansion == nil ? shownGroups : shownGroups.filter { group in !group.photos.allSatisfy { openedByID[$0.id] != nil } }
        // While a route is drawn on this day map (read here: it opens and closes only now and then).
        let drawing = store.routeDrawing
        // 옮기기 상태 on this day map: pins wobble and drag; the mode icons along the lines step aside.
        let placing = overview ? nil : store.mapPlacing.scope
        let editing = drawingActive || placing != nil
        let pinnedPhotos = placingPins
        let wobbling = placing == .all ? Set(shownGroups.prefix(Self.wobbleCap).map(\.id)) : []
        // Up close only the parts of long lines near the screen are drawn; the hover, the marks and
        // the photo positions above read the whole lines.
        // The lines not kept for the window are cut side by side (`clippedLines`), taken in this order.
        let lineContent = trace.measure(traceName + " · line content") { () -> RecallMapLineContent in
            var parts = presentation.clippedLines(connectors.map { (id: "link:" + $0.id, points: $0.points) } + rail.map { (id: "rail:" + $0.id, points: $0.points) }
                + online.map { (id: "online:" + $0.id, points: $0.points) } + rendered.map { (id: "route:" + $0.id, points: $0.points) })[...]
            let linkSources: [RecallMapLineContent.Source] = connectors.map { .init(id: "link:" + $0.id, parts: parts.removeFirst(), dayNumber: $0.dayNumber, dayKey: $0.dayKey, look: .link($0.kind), span: span($0.start, $0.end)) }
            let railSources: [RecallMapLineContent.Source] = rail.map { .init(id: "rail:" + $0.id, parts: parts.removeFirst(), dayNumber: $0.dayNumber, dayKey: $0.dayKey, look: .rail, span: span($0.start, $0.end)) }
            let onlineSources: [RecallMapLineContent.Source] = online.map { .init(id: "online:" + $0.id, parts: parts.removeFirst(), dayNumber: $0.dayNumber, dayKey: $0.dayKey, look: .roadMatched, span: span($0.start, $0.end)) }
            // A leg of a drawn route no road joined is an unconfirmed connection, never a travelled line.
            let routeSources: [RecallMapLineContent.Source] = rendered.map { .init(id: "route:" + $0.id, parts: parts.removeFirst(), dayNumber: number($0.layer.dayKey), dayKey: $0.layer.dayKey,
                look: $0.layer.isUnconfirmedLink ? .link(.unknown) : .route($0.layer.kind), span: span($0.layer.start, $0.layer.end)) }
            return RecallMapLineContent(linkSources + railSources + onlineSources + routeSources,
            overview: overview, shownDay: day.id, dimming: drawingActive ? drawing.span : nil, focus: expandedSpan, satellite: satellite)
        }
        // Each photo of the shown groups as a small dot, compared as a whole like the lines.
        let dotContent = presentation.photoDisplay == .hidden ? RecallMapPhotoDotContent() : photoDots(shownGroups, skipping: openedLayout.iconIDs, satellite: satellite)
        if trace.wantsCount(traceName) {
            countDrawn(lineContent, dots: dotContent.dots.count, groups: shownGroups.count, hopBadges: hopBadges.count, previews: previews.count, rendered: rendered,
                highlighted: (highlightedRun?.parts.count ?? 0) + (highlightedLine == nil ? 0 : 1), ticks: highlightedRun == nil ? 0 : 2)
        }
        // The day map's own links for the new day, not the day before's standing in.
        if trace.isActive, !overview, !links.key.hasPrefix("stale:"), links.key != "pending" { trace.linksReady() }
        if Self.layoutLog.isEnabled(type: .debug) {
            os_log(.debug, log: Self.layoutLog, "content connectors=%{public}d online=%{public}d rail=%{public}d rendered=%{public}d arrows=%{public}d groups=%{public}d hops=%{public}d tolerance=%{public}.0f",
                connectors.count, online.count, rail.count, rendered.count, directionArrows.count, shownGroups.count, hopBadges.count, tolerance)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if showsTitle { Text(overview ? (includedDays == nil ? String(localized: "여행 전체 지도"):String(localized: "여행 지도 · 선택 \(String(describing: includedDays?.count ?? 0))일")) : String(localized: "\(String(describing: day.number))일차 동선")).font(ArchiveFont.title3) }
                if let leadingControls { leadingControls }
                if showsSearch {
                    RecallMapSearchField(model: mapSearch, changed: { searchPlaces() },
                        submit: { mapSearch.submit { chooseSearchResult($0) } })
                        .frame(minWidth: 140, idealWidth: 240, maxWidth: 260)
                }
                Spacer(minLength: 8)
                mapActions.labelStyle(.iconOnly)
                mapDisplayMenu
            }
            // Set the presentation scope before MapKit can report its first pose.
            // Otherwise a first callback can be rejected as belonging to an old scope.
            // Another day of the same trip keeps the map: its lines are drawn at once, and only the
            // first opening of a trip waits for the scope to be set.
            if presentation.initializedTripID == workspace.revision.trip.id,
               overview || presentation.initializedDayID != nil {
            MapReader { proxy in
            Map(position: $presentation.camera) {
                if let area = visibleAirportArea { AirportRangeOverlay(item: area) }
                // Photo links, train rides, road-matched hops and stored routes: compared as a whole, so
                // a redraw that leaves them alone does not hand them to MapKit again.
                lineContent
                // The route being drawn, above every other line.
                if drawingActive { RecallRouteDrawingLayer(drawing: drawing, proxy: proxy, satellite: satellite) }
                // A moved photo: where it said it was, where the app placed it, and the move between.
                if let compare = comparison {
                    MapPolyline(coordinates: [compare.recorded, compare.estimate].map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                        .stroke(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 4]))
                    Annotation(String(localized: "기록된 위치"), coordinate: CLLocationCoordinate2D(latitude: compare.recorded.latitude, longitude: compare.recorded.longitude)) {
                        Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(.secondary).help("사진에 기록된 위치")
                    }
                    Annotation(String(localized: "추정한 위치"), coordinate: CLLocationCoordinate2D(latitude: compare.estimate.latitude, longitude: compare.estimate.longitude)) {
                        Image(systemName: "location.circle.fill").font(.title2).foregroundStyle(.teal).help("앱이 다른 사진들로 추정한 위치")
                    }
                }
                // A photo stood on the road while it is looked at, at a zoom that tells the two places
                // apart: a ring where it was recorded and the move to its icon, in the dashes of an inference.
                if let mark = movedPhotoMark {
                    MapPolyline(coordinates: [mark.recorded, mark.placed].map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                        .stroke(.secondary, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2, 3]))
                    Annotation(mark.label, coordinate: CLLocationCoordinate2D(latitude: mark.recorded.latitude, longitude: mark.recorded.longitude), anchor: .center) {
                        RecallRecordedPositionMark()
                    }.annotationTitles(.hidden)
                }
                // The day map's thumbnails name each day's first stored route where it starts.
                ForEach(!overview && presentation.photoDisplay == .thumbnails ? rendered : []) { rendered in
                    let layer = rendered.layer
                    let selected = layer.dayKey == day.id
                    if rendered.part == 0, let key = layer.dayKey, firstRoutes[key] == layer.id, let target = days.first(where: { $0.id == key }), let first = rendered.first {
                        Annotation(String(localized: "\(String(describing: target.number))일차 · \(String(describing: RecallText.time(layer.start, zoneID: zoneID(at: layer.start))))"),
                            coordinate: CLLocationCoordinate2D(latitude: first.latitude, longitude: first.longitude)) {
                            Text("\(target.number)일차 · \(routeTitle(layer))").font(ArchiveFont.caption).padding(5)
                                .background(.background, in: .capsule)
                                .overlay { Capsule().stroke(RecallMapStyle.color(day: target.number), lineWidth: selected ? 2 : 1) }
                                .accessibilityLabel(routeAccessibilityTitle(layer))
                        }
                    }
                }
                // Whole-trip map: every day with a drawn line is labelled where that day's first line
                // starts, when the owner asked for all labels; otherwise the label follows the pointer.
                ForEach(overview && dayLabelMode == .always ? dayLabels : []) { label in
                    if let target = days.first(where: { $0.number == label.dayNumber }) {
                        Annotation(String(localized: "\(String(describing: label.dayNumber))일차 · \(String(describing: RecallText.time(label.start, zoneID: zoneID(at: label.start))))"),
                            coordinate: CLLocationCoordinate2D(latitude: label.coordinate.latitude, longitude: label.coordinate.longitude)) {
                            Button { selectDay(target) } label: {
                                Text(presentation.photoDisplay == .thumbnails ? String(localized: "\(String(describing: label.dayNumber))일차") : "\(label.dayNumber)").font(ArchiveFont.caption)
                                    .padding(presentation.photoDisplay == .thumbnails ? 5 : 3)
                                    .background(.background, in: .capsule)
                                    .overlay { Capsule().stroke(RecallMapStyle.color(day: label.dayNumber), lineWidth: 1) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(label.dayNumber)일차 동선과 기록 선택")
                        }
                    }
                }
                if let rail = windowRail {
                    ForEach(rail.access.filter { scope.overlaps(start: $0.start, end: $0.end) }) { road in
                        MapPolyline(coordinates: road.path.geometry.map { .init(latitude: $0.latitude, longitude: $0.longitude) })
                            .stroke(RecallMapStyle.color(day: days.first { $0.contains(road.start) }?.number, satellite: satellite), style: RecallMapStyle.inferred(width: 2))
                    }
                    ForEach(rail.candidate.legs.filter { scope.overlaps(start: $0.departure, end: $0.arrival) }, id: \.tripID) { leg in
                        MapPolyline(coordinates:(leg.geometry ?? []).map { .init(latitude:$0.latitude,longitude:$0.longitude) })
                            .stroke(RecallMapStyle.color(day: days.first { $0.contains(leg.departure) }?.number, satellite: satellite), style: RecallMapStyle.inferred(width: 2))
                    }
                }
                ForEach(previews) { line in
                    MapPolyline(coordinates: line.points)
                        .stroke(RecallMapStyle.color(day: line.spansDays ? nil : line.dayNumber, satellite: satellite), style: RecallMapStyle.inferred(width: line.mode == .driving ? RecallMapStyle.selectedLineWidth : RecallMapStyle.inferredLineWidth))
                }
                if !fileLegs.isEmpty {
                    ForEach(fileLegs) { leg in
                        MapPolyline(coordinates: leg.points).stroke(RecallMapStyle.color(day: days.first { $0.contains(leg.start) }?.number, satellite: satellite), style: RecallMapStyle.inferred(width: 2))
                    }
                }
                if let excursion {
                    MapPolyline(coordinates: excursion.passage.geometry.map { .init(latitude: $0.latitude, longitude: $0.longitude) })
                        .stroke(RecallMapStyle.color(day: days.first { $0.contains(excursion.start) }?.number, satellite: satellite), style: RecallMapStyle.inferred(width: 2))
                }
                ForEach(airStops) { stop in
                    Annotation(stop.airport.name, coordinate: CLLocationCoordinate2D(latitude: stop.airport.coordinate.latitude, longitude: stop.airport.coordinate.longitude)) {
                        Button { selectedAirStop = stop } label: {
                            Image(systemName: "airplane.circle.fill").font(.system(size: 19)).symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .teal)
                        }.buttonStyle(.plain).help(String(localized: "항공 이동 후보 · \(String(describing: stop.airport.name))"))
                    }.annotationTitles(.hidden)
                }
                // While a route is drawn the arrows would stand on the lines that gave way to it.
                if presentation.showsDirectionArrows && !drawingActive {
                    // The arrowheads, compared as a whole: a redraw that leaves them alone does not hand them to MapKit again.
                    RecallMapArrowheadContent(directionArrows, satellite: satellite) { number($0) }
                    ForEach(directionArrows) { shown in
                        let arrow = shown.arrow
                        switch arrow.look {
                        case .icon(let mode) where placing == nil:
                            // How the run was travelled, facing the way the arrows beside it point.
                            Annotation("", coordinate: CLLocationCoordinate2D(latitude: arrow.direction.coordinate.latitude, longitude: arrow.direction.coordinate.longitude), anchor: .center) {
                                RecallDirectionModeMark(symbol: RecallStageText.mapSymbol(mode), color: RecallMapStyle.color(day: number(arrow.dayKey)),
                                                        pose: RecallStageText.pose(mode, screenHeading: arrow.direction.heading - presentation.heading))
                                    .opacity(expansion == nil ? 1 : 0.5)
                            }.annotationTitles(.hidden)
                        case .icon, .faint, .chevron:
                            // 옮기기 상태 shows the arrows only; the arrowheads are drawn above.
                            EmptyMapContent()
                        }
                    }
                }
                // The transport-mode run under the pointer, drawn wide and faint, with a small tick where
                // it starts and where it ends; the hover label says what it covers. Its points are kept like
                // the lines' own (and simplified like them), so a redraw while the pointer rests there keeps
                // its overlays.
                if let run = highlightedRun {
                    let color = RecallMapStyle.color(day: number(run.dayKey), satellite: satellite)
                    ForEach(Array(run.parts.enumerated()), id: \.offset) { index, part in
                        // The whole pass, along the lane each of its lines is drawn in.
                        let laned = index < run.segmentIDs.count ? lanes[run.segmentIDs[index]] : nil
                        MapPolyline(coordinates: presentation.mapLine(key: laned == nil ? "highlight:\(run.id):\(index)" : "highlight:\(laneKey ?? 0):\(run.id):\(index)", geometry: laned ?? part,
                            generation: store.recallMapGeneration, tolerance: laned == nil ? tolerance : 0))
                            .stroke(color.opacity(0.3), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                    }
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: run.first.latitude, longitude: run.first.longitude), anchor: .center) {
                        RecallModeRunTick(color: color, angle: run.startHeading - mapHeading)
                    }.annotationTitles(.hidden)
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: run.last.latitude, longitude: run.last.longitude), anchor: .center) {
                        RecallModeRunTick(color: color, angle: run.endHeading - mapHeading)
                    }.annotationTitles(.hidden)
                }
                if let line = highlightedLine, line.geometry.count >= 2 {
                    MapPolyline(coordinates: presentation.mapLine(key: line.key, geometry: line.geometry,
                        generation: store.recallMapGeneration, tolerance: tolerance))
                        .stroke(RecallMapStyle.color(day: line.dayNumber, satellite: satellite).opacity(0.3), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                }
                // A "?" halfway along the hovered hop no route is drawn for; it says why. One click chooses
                // how the hop was travelled, where a chosen mode is saved and drawn; a double click shows the
                // hop in the itinerary, as a click on its line does.
                ForEach(hopBadges) { badge in
                    Annotation("이동 수단 미확인", coordinate: CLLocationCoordinate2D(latitude: badge.coordinate.latitude, longitude: badge.coordinate.longitude), anchor: .center) {
                        let target = RecallUnknownHopMenu.target(badge, request: badge.requestID.flatMap(store.appleRecallDirections.request),
                            historical: workspace.isHistorical)
                        RecallUnknownHopMenu(store: store, movementID: target.movementID, request: target.request, reason: badge.sentence,
                            editable: target.unavailable == nil, unavailable: target.unavailable,
                            reveal: { revealLine(start: badge.start, end: badge.end, movementID: badge.movementID) })
                            .onHover { inside in
                                if inside { pointedHop = badge.id } else if pointedHop == badge.id { pointedHop = nil }
                            }
                            // A "?" taken away under a resting pointer (its hop got a route) gets no hover end.
                            .onDisappear { if pointedHop == badge.id { pointedHop = nil } }
                    }.annotationTitles(.hidden)
                }
                if let glow = spanGlow, glow.dayID == day.id {
                    // Two overlays for each part, a halo and the line, each kept while the part stays the same.
                    ForEach(glow.parts.indices, id: \.self) { index in
                        MapPolyline(coordinates: presentation.mapLine(key: "glow-halo:\(index)", geometry: glow.parts[index], generation: store.recallMapGeneration))
                            .stroke(Color.yellow.opacity(0.6 * glow.strength), style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
                        MapPolyline(coordinates: presentation.mapLine(key: "glow:\(index)", geometry: glow.parts[index], generation: store.recallMapGeneration))
                            .stroke(RecallMapStyle.color(day: glow.dayNumber, satellite: satellite).opacity(glow.strength), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                }
                if presentation.photoDisplay != .hidden {
                // Each photo of the shown groups as a small dot where the map stands it, under the icons.
                dotContent
                ForEach(groupIcons) { group in
                    let representedDay = days.first { target in group.photos.first?.time.map(target.contains) == true } ?? day
                    // Estimated positions are clustered on their own, under their own id prefix.
                    let estimated = group.id.hasPrefix(RecallMapClusterRequest.estimatedPrefix)
                    Annotation(overview ? String(localized: "여행 전체 사진") : String(localized: "\(String(describing: day.number))일차 사진"), coordinate: CLLocationCoordinate2D(latitude: group.coordinate.latitude, longitude: group.coordinate.longitude)) {
                        photoMarker(group, day: representedDay, estimated: estimated, place: placeName(group, in: placeNames), moves: iconMoves, proxy: proxy,
                            placing: placing == nil ? .none : placing == .all ? .movable(animated: wobbling.contains(group.id)) : .faded)
                            // The photo the hover list is on, ringed where the map stands it (the
                            // annotation stands on its bottom edge); only the ring reads the focus.
                            .background(alignment: .bottom) { focusRing(group, heading: mapHeading).offset(y: 7) }
                            // A group opened up close: the others step back.
                            .opacity(expansion == nil ? 1 : 0.3)
                    }.annotationTitles(.hidden)
                }
                // The opened group: each photo an icon at its own position, those that would cover one
                // another fanned out around the first, each joined to where it was taken.
                ForEach(openedClusters) { cluster in
                    Annotation("\(day.number)일차 사진", coordinate: CLLocationCoordinate2D(latitude: cluster.centre.latitude, longitude: cluster.centre.longitude), anchor: .center) {
                        RecallMapSpiderView(cluster: cluster, color: RecallMapStyle.color(day: day.number), estimated: openedEstimated, focus: photoFocus) { item in
                            expandedIcon(item.id, photo: openedByID[item.id], estimated: openedEstimated.contains(item.id))
                        }
                        // Spread under the pointer: the group stays spread while the pointer is on its photos.
                        .onHover { [peek] inside in
                            let part = "photos:" + cluster.id.uuidString
                            if inside { peek.enter(part) } else { peek.leave(part) }
                        }
                    }.annotationTitles(.hidden)
                }
                }
                // 옮기기 상태 for chosen photos: each on a pin of its own, a "?" where the map had no place
                // for it, and a ring where its own GPS put it. With no mode on, the lit move's two end
                // photos, standing still: a drag moves one; a click is the line's beneath.
                ForEach(pinnedPhotos) { pin in
                    if let recorded = pin.recorded {
                        Annotation("기록된 위치", coordinate: CLLocationCoordinate2D(latitude: recorded.latitude, longitude: recorded.longitude), anchor: .center) {
                            RecallRecordedPositionMark()
                        }.annotationTitles(.hidden)
                    }
                    Annotation("옮길 사진", coordinate: CLLocationCoordinate2D(latitude: pin.coordinate.latitude, longitude: pin.coordinate.longitude), anchor: .center) {
                        RecallMapPlacingPin(photoID: pin.id, day: days.first { pin.moment.time.map($0.contains) == true } ?? day, store: store,
                            guessed: pin.guessed, estimated: pin.estimated, picked: store.mapPlacing.picked.contains(pin.id), hopEnd: pin.hopEnd) {
                            store.pickPhotosOnMap([pin.id]); store.selectedPhotoID = pin.id
                        }
                        .modifier(MapMovablePin(active: true, seed: pin.id.hashValue, wobbles: pin.hopEnd == nil,
                                                nudge: store.mapPlacing.nudge(for: [pin.id])) { translation in
                            dropPinned(pin, by: translation, proxy: proxy)
                        })
                    }.annotationTitles(.hidden)
                }
                ForEach(visiblePlaces) { place in
                    Annotation(place.title, coordinate: CLLocationCoordinate2D(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude), anchor: .bottom) {
                        // While a route is drawn on the day map, a click there places a point, not a place's photos.
                        Button { guard overview || !store.mapEditMode.isActive else { return }; selectedGroup = .place(place) } label: {
                            Label(RecallMapPlaceLabels.text(place.title, photoCount: place.photoCount), systemImage: "mappin.circle.fill")
                                .font(ArchiveFont.caption).lineLimit(1).padding(4)
                                // Opaque, not a live blur: up to 80 of these ride along with every pan and zoom.
                                .background(.background, in: .capsule)
                                .overlay { Capsule().stroke(.separator, lineWidth: 0.5) }
                        }.buttonStyle(.plain)
                            .help("촬영 묶음 \(place.visits.count)개 · 날짜별 사진 보기")
                            // Above its group's icon, which stands on the same point, so the icon never covers the name.
                            .padding(.bottom, placeLabelClearance)
                    }.annotationTitles(.hidden)
                }
                // The place found by the search, until the search is cleared.
                if showsSearch, let found = mapSearch.chosen {
                    Annotation(found.place.title, coordinate: CLLocationCoordinate2D(latitude: found.place.coordinate.latitude, longitude: found.place.coordinate.longitude), anchor: .bottom) {
                        RecallMapSearchMarker(result: found, photoCount: mapSearch.chosenPhotoCount,
                            showPhotos: { showSearchPhotos(found) }, close: { mapSearch.clear() })
                    }.annotationTitles(.hidden)
                }
                // The owner's 위치 stand solid; a suggestion's place is hollow until it is added.
                ForEach(RecallPlaceMapMark.marks(store: store, within: scope.contains)) { mark in
                    Annotation(mark.title, coordinate: CLLocationCoordinate2D(latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude), anchor: .center) {
                        RecallPlaceMapMarker(mark: mark, color: RecallMapStyle.color(day: days.first { $0.contains(mark.time) }?.number, satellite: satellite), store: store)
                    }.annotationTitles(.hidden)
                }
                if let point = selectedPoint, scope.contains(point.timestamp), (presentation.photoDisplay == .thumbnails || !point.origin.isPhotoEvidence), !presentation.timeFilter || (day.contains(point.timestamp) && point.timestamp.timeIntervalSince1970 <= presentation.cursorSeconds) {
                    Annotation("선택한 위치", coordinate: CLLocationCoordinate2D(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude)) {
                        Image(systemName: point.origin == .timelineDerived ? "square.fill" : "circle.fill")
                            .font(ArchiveFont.title3).foregroundStyle(.teal).padding(5).background(.background, in: .circle)
                    }.annotationTitles(.hidden)
                }
                if let point = replayPoint, point.id != selectedPoint?.id {
                    Annotation("마지막 위치 기록 · \(RecallText.time(point.timestamp, zoneID: zoneID(at: point.timestamp)))",
                        coordinate: CLLocationCoordinate2D(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude)) {
                        Image(systemName: "clock.fill").foregroundStyle(RecallMapStyle.color(day: day.number))
                            .padding(7).background(.background, in: .circle)
                    }.annotationTitles(.hidden)
                }
            }
            .mapStyle(presentation.satellite ? .hybrid(elevation: .flat) : .standard(elevation: .flat))
            .mapControls { MapCompass(); MapScaleView() }
            // Hovering a line names its day. The lookup runs on a coarse index, throttled, and only
            // the small label redraws. The pointer is placed on the map from the settled camera.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { hover.resize(to: $0) }
            .onContinuousHover { phase in
                // While a route is drawn the lines' labels rest; the pointer feeds the line to the next point.
                switch phase {
                case .active(let point) where store.routeDrawing.isActive && !overview: hover.end(); drawingPointer.move(to: point)
                case .active(let point): hover.move(to: point, resolve: RecallMapHover.resolver(proxy))
                case .ended: hover.end(); drawingPointer.end()
                }
            }
            .onMapCameraChange(frequency: .continuous) { context in hover.cameraMoving(context.rect) }
            .onMapCameraChange(frequency: .onEnd) { context in
                hover.cameraSettled(context.rect, heading: context.camera.heading, pitch: context.camera.pitch)
                // A zoom or turn regroups the marks; a group taken away under the pointer gets no hover end.
                peek.close()
                presentation.recordCamera(context.camera, region: context.region, tripID: workspace.revision.trip.id,
                    dayID: overview ? nil : day.id, deferProjection: projectionIsPaused)
                if Self.layoutLog.isEnabled(type: .debug) {
                    let points = overview ? allCoordinates : selectedCoordinates
                    let contained = points.filter {
                        context.rect.contains(MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)))
                    }.count
                    os_log(.debug, log: Self.layoutLog, "overview=%{public}d viewport=%{public}.0fx%{public}.0f contained=%{public}d/%{public}d distance=%{public}.2f heading=%{public}.2f pitch=%{public}.2f deferred=%{public}d",
                        overview ? 1 : 0, presentation.viewportSize.width, presentation.viewportSize.height, contained, points.count,
                        context.camera.distance, context.camera.heading, context.camera.pitch, projectionIsPaused ? 1 : 0)
                }
            }
            // Click a drawn route to see that move in the itinerary; its row there changes the mode. A
            // double click on the day map draws that move by hand, or opens the route drawn over it.
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                // A click on the map puts the search's list away; the place found stays marked.
                if mapSearch.listIsOpen { mapSearch.listIsOpen = false }
                // Drawing a route: a click picks a point or adds a point there.
                if !overview, store.routeDrawing.isActive { drawingTap(at: tap.location, groups: shownGroups, proxy: proxy); return }
                // Placing a 위치: the click is where it stands.
                if !overview, store.placeStopState.placing != nil {
                    if let point = proxy.convert(tap.location, from: .local), let coordinate = try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) {
                        store.placeStopTapped(at: coordinate, on: day, undoManager: undoManager)
                    }
                    return
                }
                // 옮기기 상태: a click on a pin is the pin's own; elsewhere it puts the clicked pin there, or ends.
                if !overview, store.mapPlacing.isActive { placingTap(at: tap.location, groups: shownGroups, pins: pinnedPhotos, proxy: proxy); return }
                guard !presentation.timeFilter else { return }
                // A click on a photo's icon is the icon's own; measured where the icon is drawn, which
                // stands on its coordinate, so a click on the line just below it still opens the line.
                let display = presentation.photoDisplay
                // The icons drawn: an opened group's own icon gives way to its photos' icons.
                let onPhoto = display != .hidden && groupIcons.contains { group in
                    proxy.convert(CLLocationCoordinate2D(latitude: group.coordinate.latitude, longitude: group.coordinate.longitude), to: .local)
                        .map { RecallPhotoMarkerArea.covers(tap.location, markerAt: $0, thumbnails: display == .thumbnails,
                            named: display == .thumbnails && placeName(group, in: placeNames) != nil) } ?? false
                }
                // A "?" on the line answers its own click (its choices, or the itinerary), once.
                let onHop = hopBadges.contains { badge in
                    proxy.convert(CLLocationCoordinate2D(latitude: badge.coordinate.latitude, longitude: badge.coordinate.longitude), to: .local)
                        .map { hypot($0.x - tap.location.x, $0.y - tap.location.y) < 11 } ?? false
                }
                // An opened group's icons answer their own clicks; a click on empty map closes the group.
                let onExpanded = openedClusters.contains { cluster in
                    guard let centre = proxy.convert(CLLocationCoordinate2D(latitude: cluster.centre.latitude, longitude: cluster.centre.longitude), to: .local) else { return false }
                    return cluster.items.contains { hypot(centre.x + $0.icon.x - tap.location.x, centre.y + $0.icon.y - tap.location.y) < 18 }
                }
                guard !onPhoto, !onHop, !onExpanded else {
                    Self.clickLog.notice("click taken by photo=\(onPhoto) hop=\(onHop) expanded=\(onExpanded)"); return
                }
                if expansion != nil { closeExpansion(); return }
                let resolve = RecallMapHover.resolver(proxy)
                let passes = hover.passes(at: tap.location, among: hoverTargets, resolve: resolve)
                Self.clickLog.notice("click passes=\(passes.map(\.line).joined(separator: ","), privacy: .public) targets=\(hoverTargets.count)")
                // Where the click is, and how far a lane apart is there.
                let place = resolve(tap.location)?.place(tap.location, reach: RecallMapHover.sharedGap)
                // The second click of a double click: the first one already revealed the same line. Read
                // from the click itself, so the first click never waits to learn whether a second follows.
                let draws = !overview && (NSApp.currentEvent?.clickCount ?? 1) >= 2
                // The pass's own time: its line's, or its part of a line that came back along itself.
                @MainActor func reveal(_ pass: RecallMapHover.Pass) {
                    let id = pass.line
                    if let line = (connectors + online + rail).first(where: { $0.id == id }) {
                        // A joined line opens the piece under the pointer, with its own time and move. Where
                        // the line comes back along itself, the pass chosen tells its pieces apart.
                        let piece = place.flatMap { place in
                            RecallMapHover.piece(of: pass, pieces: line.pieces, geometry: line.geometry, at: place)
                        }
                        if let piece {
                            revealLine(start: piece.start, end: piece.end, movementID: piece.movementID, draws: draws)
                        } else {
                            revealLine(start: pass.span?.start ?? line.start, end: pass.span?.end ?? line.end, movementID: nil, draws: draws)
                        }
                    } else if let layer = rendered.first(where: { $0.id == id })?.layer {
                        revealLine(start: pass.span?.start ?? layer.start, end: pass.span?.end ?? layer.end, movementID: layer.movementID,
                                   draws: draws, ownerRouteID: layer.ownerRouteID)
                    } else if let line = previews.first(where: { "preview:\($0.id.movement):\($0.mode.rawValue)" == id }) {
                        // A road the directions found and drew while it is not saved yet.
                        revealLine(start: line.start, end: line.end, movementID: line.id.movement, draws: draws)
                    } else if let span = pass.span {
                        // A line the click found that no drawn set lists (it changed since): it still asks by its own time.
                        revealLine(start: span.start, end: span.end, movementID: nil, draws: draws)
                    }
                }
                // One pass: its move in the itinerary. A road gone along more than once: which pass.
                if passes.count > 1 {
                    hover.popUpMenu(passes) { reveal($0) }
                } else if let pass = passes.first {
                    reveal(pass)
                }
            })
            .overlay { RecallMapHoverLabel(hover: hover) }
            .overlay(alignment: .top) { expansionCapsule }
            // Esc on the map closes an opened group; a text field elsewhere keeps its own Esc.
            .onExitCommand(perform: expansion == nil ? nil : { closeExpansion() })
            .overlay {
                if drawingActive {
                    RecallRouteDrawingRubberBand(pointer: drawingPointer, drawing: drawing, proxy: proxy)
                }
            }
            .background {
                // Esc while a 위치 is being placed, with or without its row on screen.
                if !overview, store.placeStopState.placing != nil {
                    Button("위치 정하기 그만두기") { store.cancelPlacingStop(undoManager: undoManager) }
                        .keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            // Photos dragged from the itinerary are put where they are let go of, in any mode.
            .dropDestination(for: JournalDragPayload.self) { payloads, location in
                guard !workspace.isHistorical, case .photos(let ids)? = try? JournalEditorDraft.dragItem(payloads.map(\.text)),
                      let point = proxy.convert(location, from: .local),
                      let coordinate = try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) else { return false }
                // The time question shows under the day map only: a drop on the whole-trip map asks none.
                return store.dropPhotosOnMap(ids, at: coordinate, asksTime: !overview, undoManager: undoManager)
            }
            // The keyboard's moves in 옮기기 상태 are turned into places through this map.
            .task(id: overview ? "overview" : "\(workspace.revision.id):\(store.recallMapGeneration):\(store.mapPlacing.signature)") {
                guard !overview else { return }
                store.mapPlacing.convert = { [self] id, offset in
                    placingPosition(of: id).flatMap { moved($0, by: offset, proxy: proxy) }
                }
            }
            .task(id: RecallMapHover.signature(hoverTargets)) { await hover.rebuild(hoverTargets) }
            // A glow follows the lanes its lines are drawn in at the step shown.
            .onChange(of: laneKey) { refreshSpanGlow() }
            .onChange(of: allHopBadges, initial: true) { _, badges in hover.showHops(badges) }
            }
            // Clustering uses coarse viewport buckets; every subpixel of a drag must not regroup photos.
            .onGeometryChange(for: CGSize.self) { geometry in
                CGSize(width: max(64, (geometry.size.width / 64).rounded() * 64),
                       height: max(64, (geometry.size.height / 64).rounded() * 64))
            } action: { presentation.recordViewportSize($0, deferProjection: projectionIsPaused) }
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(.rect(cornerRadius: 6))
            // What the search found, under the field, over the top of the map.
            .overlay(alignment: .topLeading) {
                if showsSearch {
                    RecallMapSearchResults(model: mapSearch, choose: { chooseSearchResult($0) }, showPhotos: { showSearchPhotos($0) })
                }
            }
            .overlay(alignment: .bottomTrailing) {
                ControlGroup {
                    zoomButton(inward: false)
                    zoomButton(inward: true)
                }
                .labelStyle(.iconOnly)
                .controlSize(.regular)
                .fixedSize()
                .padding(8)
            }
            .popover(item: $selectedGroup) { selection in
                RecallMapPhotoSelectionView(selection: selection,
                    notebookGroups: notebookMatches(selection.members), openNotebook: { entry in pendingNotebookEntry = entry.id; selectedGroup = nil },
                    nearbyTitle: overview ? String(localized: "가까운 위치의 여행 사진") : String(localized: "\(String(describing: day.number))일차 · 가까운 위치의 사진"),
                    days: days, zoneID: { zoneID(at: $0) }, isHistorical: workspace.isHistorical, store: store,
                    openPhoto: { moment in
                        if overview, let target = days.first(where: { moment.time.map($0.contains) == true }) { selectDay(target) }
                        store.selectedPhotoID = moment.id
                        selectedGroup = nil
                    }, editPlace: { photo, coordinate in
                        selectedGroup = nil
                        store.beginMapPlacing([photo.id], near: photo.metadata.latitude == nil ? coordinate : nil)
                    })
            }
            } else {
                ProgressView("지도 준비 중…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // The route being drawn, or 옮기기 상태: one row under the day map.
            if editing {
                RecallMapEditPanel(store: store, presentation: presentation, search: showsSearch ? mapSearch : nil)
            } else if !overview {
                // The time question after photos were dropped here from the itinerary.
                EditFollowUpRow(store: store, site: .map)
            }
            if !editing, let road = fileRoad, !fileLegs.isEmpty {
                let visible = fileLegs
                let partial = visible.contains(where: \.partial) ? String(localized: " · 부분 경로 포함") : ""
                let count = visible.count > 1 ? String(localized: " · \(String(describing: visible.count))구간") : ""
                HStack {
                    Text("\(RoadFileMapSelection.modeLabel(for: visible)) 도로 후보\(count)\(partial)")
                        .help(String(localized: "\(String(describing: road.source)) · 도로망 예상 경로, 실제 이동 미확인"))
                    Spacer()
                    Menu("구간 보기") {
                        ForEach(visible) { leg in
                            Menu(fileLegTitle(leg)) {
                                Text(leg.source)
                                Button("지도에서 이 구간 보기") { presentation.fit(leg.geometry, force: true) }
                                Button("촬영 위치와 비교…") { roadLegDetail = leg }
                                if let file = road.file, let day = road.day, let selection = leg.selection {
                                    Button("이 부분 경로 검토…") {
                                        portionDraft = NetworkImportDraft(file: file, expectedDigest: selection.sourceDigest, trialDay: day, portion: selection)
                                    }
                                }
                            }
                        }
                    }.fixedSize()
                    Button("도로 후보에 맞추기") { presentation.fit(visible.flatMap(\.geometry),force:true) }
                    Button("도로 후보 숨기기",systemImage:"xmark") { store.roadFileMapSelection = nil }.labelStyle(.iconOnly)
                }.font(ArchiveFont.caption)
            }
            if !editing, let pick = airportPhotos {
                airportPhotoBar(pick)
            }
            if !editing, let excursion {
                HStack {
                    Label(String(localized: "\(String(describing: excursion.passage.name)) · 유람선 항로 후보"), systemImage: "water.waves").lineLimit(1)
                    Spacer()
                    Button("항로에 맞추기") { presentation.fit(excursion.passage.geometry, force: true) }
                    Button("유람선 후보 숨기기", systemImage: "xmark") { store.excursionMapSelection = nil }.labelStyle(.iconOnly)
                }.font(ArchiveFont.caption)
            }
            if !editing, let rail = windowRail {
                HStack {
                    Label("\(rail.candidate.from) → \(rail.candidate.to) · \(rail.candidate.interchange.map { String(localized: "\(String(describing: $0)) 환승") } ?? String(localized: "열차 후보"))",systemImage:"tram")
                        .lineLimit(1).help("\(rail.source) · 예정 노선, 탑승 미확인")
                    ForEach(rail.access.filter { scope.overlaps(start: $0.start, end: $0.end) }) { road in
                        Label(JournalRouteText.mode(road.path.mode.rawValue), systemImage: road.path.mode == .walking ? "figure.walk" : "car")
                            .help("\(road.side.title) · \(road.source.attribution) · \(ArchiveText.datasetTitle(road.source.title)) · 검토 전 도로 후보")
                    }
                    Button("열차 노선에 맞추기") { presentation.fit(rail.fitCoordinates,force:true) }
                    Button("열차 후보 숨기기",systemImage:"xmark") { store.photoRailMapSelection=nil }.labelStyle(.iconOnly)
                }.font(ArchiveFont.caption)
            }
            if !overview, !drawingActive, let roadResult, case .failure = roadResult {
                roadPreviewBar(roadResult)
            }
            HStack(spacing: 8) {
                let drawsLines = drawsMapLines(links: linkLines)
                // The status gives way first; the legend and the OpenStreetMap credit stay readable
                // in the narrowest map pane.
                // While a route is drawn, the panel above holds the one status line.
                if !drawingActive {
                    mapStatus(drawsLines: drawsLines)
                        .lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(ArchiveTheme.supportingText)
                        .accessibilityElement(children: .combine)
                }
                if drawsLines {
                    // The three line kinds drawn with the map's own strokes, not look-alike characters.
                    HStack(spacing: 10) {
                        legendItem(String(localized: "legend.confirmed", defaultValue: "확인"), RecallMapStyle.confirmed(selected: false))
                        legendItem(String(localized: "추정"), RecallMapStyle.inferred())
                        legendItem(String(localized: "미확인"), RecallMapStyle.unknown, faint: true)
                    }
                    .help(Self.legendHelp)
                    .foregroundStyle(ArchiveTheme.supportingText)
                    .fixedSize().layoutPriority(2)
                    .accessibilityElement(children: .ignore).accessibilityLabel("선 모양: 실선 확인, 짧은 점선 추정, 흐린 점선 미확인")
                }
                Spacer(minLength: 4)
                if drawsOpenStreetMapLines {
                    let copyright = URL(string: "https://www.openstreetmap.org/copyright")!
                    ViewThatFits(in: .horizontal) {
                        Link("© OpenStreetMap contributors, ODbL", destination: copyright).fixedSize()
                        Link("© OpenStreetMap", destination: copyright).fixedSize()
                    }
                    .layoutPriority(1)
                    .help("이 지도의 도로·철도 경로는 OpenStreetMap 자료(ODbL)로 계산했습니다.")
                }
                if !overview && presentation.timeFilter {
                    Button("시각 필터 해제") { presentation.timeFilter = false }
                }
            }.font(ArchiveFont.caption)
        }
    }

    /// The place search's ⌘F and its answers to typing and to another trip.
    private var searchHooks: some View {
        let search = mapSearch
        var focus: (@MainActor () -> Void)?
        if showsSearch { focus = { search.focus() } }
        return projectionContent
            .modifier(RecallMapSearchCommand(action: focus))
            .onChange(of: workspace.revision.trip.id) { mapSearch.clear() }
    }

    /// What this map hands MapKit now, for the day switch's log line (`RecallDaySwitchTrace`).
    private func countDrawn(_ content: RecallMapLineContent, dots: Int, groups: Int, hopBadges: Int, previews: Int, rendered: [RenderedLayer],
                            highlighted: Int, ticks: Int) {
        var counts = RecallDaySwitchTrace.Counts()
        counts.lines = content.lines.count + content.lines.count(where: \.cased)
        counts.vertices = content.lines.reduce(0) { $0 + $1.points.count * ($1.cased ? 2 : 1) }
        let glow = spanGlow.map { $0.dayID == day.id ? $0.parts.count * 2 : 0 } ?? 0
        counts.otherLines = previews + fileLegs.count + (excursion == nil ? 0 : 1) + highlighted + glow
            + (windowRail.map { $0.access.count + $0.candidate.legs.count } ?? 0) + (comparison == nil ? 0 : 1) + (movedPhotoMark == nil ? 0 : 1)
        if presentation.showsDirectionArrows {
            counts.modeIcons = directionArrows.count { if case .icon = $0.arrow.look { true } else { false } }
            counts.polygons = directionArrows.count - counts.modeIcons
        }
        counts.photoGroups = presentation.photoDisplay == .hidden ? 0 : groups
        counts.photoDots = dots
        counts.hopBadges = hopBadges
        counts.airStops = airStops.count
        counts.places = visiblePlaces.count
        let routeLabels = !overview && presentation.photoDisplay == .thumbnails ? rendered.count { $0.part == 0 && firstRouteByDay[$0.layer.dayKey ?? ""] == $0.layer.id } : 0
        counts.otherAnnotations = routeLabels + (overview && dayLabelMode == .always ? dayLabels.count : 0) + ticks
            + (comparison == nil ? 0 : 2) + (movedPhotoMark == nil ? 0 : 1) + (selectedPoint == nil ? 0 : 1) + (replayPoint == nil ? 0 : 1)
        RecallDaySwitchTrace.shared.count(traceName, counts, lines: content.lines)
    }

    private var panelsAndLookups: some View {
        searchHooks
        .onChange(of: selectedGroup?.id) {
            if selectedGroup == nil, let pendingNotebookEntry { notebookEntry = pendingNotebookEntry; self.pendingNotebookEntry = nil }
        }
        .sheet(item: $notebookEntry) { id in
            RecallNotebookPlaceView(entryID:id,store:store) { entry, selected in
                if let target = days.first(where: { $0.id == entry.day }) { selectDay(target) }
                if let selected { store.selectedPhotoID = selected }
                store.notebookMapReveal = (entry.id, UUID())
            }
        }
        .sheet(item: $selectedAirStop) { selected in
            if let current = airStops.first(where: { $0.id == selected.id }) {
                RecallAirMapStopView(stop: current, zone: zoneID(at:)) { leg in
                    selectedAirStop = nil
                    store.openFlightReview(candidate: leg, tripID: workspace.revision.trip.id)
                }
            } else {
                Button("현재 지도 범위로 돌아가기") { selectedAirStop = nil }.padding()
            }
        }
        .sheet(item: $roadLegDetail) { leg in
            if let current = fileLegs.first(where: { $0.id == leg.id }) {
                RoadFileEvidenceView(leg: current, source: current.source, store: store, zone: zoneID(at:))
            } else {
                Text("지도에 표시한 구간이 바뀌었습니다.").padding()
                Button("닫기") { roadLegDetail = nil }.keyboardShortcut(.cancelAction).padding()
            }
        }
        .sheet(item: $portionDraft) { draft in
            NetworkImportSheet(draft: draft, store: store)
        }
        .task(id: onlinePreparationKey) {
            guard let session = store.session else { return }
            let intervals = days.filter { includedDays?.contains($0.id) ?? true }.map(\.interval)
            await store.appleRecallDirections.activate(session: session, workspace: workspace,
                generation: store.recallMapGeneration, pane: onlinePane, intervals: intervals, drawn: onlineDrawn)
        }
        .onDisappear {
            presentation.publishPendingViewport()
            store.appleRecallDirections.deactivate(pane: onlinePane)
        }
        // Once the day's own links are drawn, its neighbours' are made ahead.
        .task(id: overview ? "overview" : "\(day.id):\(workspace.revision.id):\(store.recallMapGeneration):\(presentation.timeFilter)") {
            await prefetchNeighbourConnectors()
        }
        .task(id:placeRequestID) {
            // A new review can remove the visit or replace its evidence.
            if case .place = selectedGroup { selectedGroup = nil }
            guard presentation.showsPlaces else { placeGroups=[];photoPlaceNames=[:];return }
            let chapters = store.hasResolvedRecallDates(for:workspace) && !workspace.isHistorical && !workspace.isAnalysisStale ? store.recallAirportChapters : [:]
            let reviewedMap = store.recallMapState
            let photos=scopedPhotos,workspace=workspace,days=days,reviews=store.snapshot?.trips.reviews ?? [],landmarks=store.recallLandmarkVisits
            do {
                let worker=Task.detached(priority:.userInitiated) {
                    let visits = try RecallMapPlaceGroup.groups(photos: photos, timeZoneID: workspace.revision.trip.timeZoneID,
                        contexts: RecallPhotoEpisodeContext.sources(in: workspace, reviews: reviews, reviewedMap: reviewedMap, landmarks: landmarks),
                        days: days, airportChapters: chapters)
                    let pins = RecallMapPlacePin.groupVisits(visits)
                    var names: [UUID: String] = [:]
                    for pin in pins { for visit in pin.visits { for photo in visit.photoGroup.photos { names[photo.id] = pin.title } } }
                    return (pins, names)
                }
                let (places, names)=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                try Task.checkCancellation();placeGroups=places;photoPlaceNames=names;placeGroupsKey=placeRequestID
            } catch is CancellationError {} catch { placeGroups=[];photoPlaceNames=[:] }
        }
    }

    private var displayControls: some View {
        panelsAndLookups
        .onChange(of:presentation.photoDisplay) {
            selectedGroup = nil
            if presentation.photoDisplay == .hidden, expansion != nil { closeExpansion() }
            presentation.retainCamera()
            logCameraRequest("photo-display")
        }
        .onChange(of: store.airportPhotoSelection?.request) {
            selectedGroup = nil
            guard !overview, let pick = airportPhotos else { return }
            fitAirportPhotos(pick)
        }
        .onChange(of: presentation.cursorSeconds) { closeOutOfScopePhotoGroup() }
        .onChange(of: presentation.timeFilter) { closeOutOfScopePhotoGroup() }
        .onChange(of: presentation.showsPlaces) {
            if !presentation.showsPlaces, case .place = selectedGroup { selectedGroup = nil }
            presentation.retainCamera()
        }
    }

    private var filterControls: some View {
        displayControls
        .onChange(of:presentation.showsDirectionArrows) { presentation.retainCamera() }
        .onChange(of:presentation.dayFilters) {
            if overview { selectedGroup=nil;clearMarks();placeGroups=[];presentation.fitScope(allCoordinates, force: false) }
        }
        .onChange(of:presentation.fitRequest) { presentation.fitScope(overview ? allCoordinates:dayFitCoordinates, force: false) }
    }

    var body: some View {
        filterControls
        .task(id: workspace.revision.trip.id) {
            // The day on the day map is the remembered day, under the id it has now.
            if !overview { store.recallTripViews.select(day, tripID: workspace.revision.trip.id) }
            if presentation.activate(tripID: workspace.revision.trip.id, dayID: day.id, overview: overview,
                coordinates: overview ? allCoordinates : dayFitCoordinates) {
                presentation.cursorSeconds = timeRange.upperBound
            }
        }
        // The trip can open before its photos and days are ready. Fit once they arrive
        // instead of leaving the empty-world view from that first moment.
        .onChange(of: "\(store.recallMapGeneration):\(days.count):\(workspace.photos.count)") {
            guard presentation.awaitsFirstFit else { return }
            let coordinates = overview ? allCoordinates : dayFitCoordinates
            if !coordinates.isEmpty { presentation.fitScope(coordinates) }
        }
        .onChange(of: overview) { peek.close() }
        .onChange(of: day.id) {
            // A group spread under the pointer belongs to the day left; its marks get no hover end.
            peek.close()
            // The whole-trip map never stays on a look at another day: it goes back to the view it had.
            if overview, RecallMapFocusRule.returnsOnDayChange(heldFor: presentation.heldDayID, to: day.id) { presentation.releaseHold() }
            // Another day ends placing a 위치: a click on its map places nothing.
            if !overview { store.placeStopDayChanged() }
            // Another day closes a route drawn on this one, as 취소 would.
            if !overview, let drawing = store.routeDrawing.session, drawing.dayKey != day.id { store.closeRouteDrawingForNewOne() }
            // Chosen photos are moved on their own day; another day ends that (every move made stays).
            if !overview, case .photos? = store.mapPlacing.scope, let key = store.mapPlacing.dayKey, key != day.id { store.endMapPlacing() }
            if !overview {
                selectedGroup = nil
                // An opened group belongs to its day; the new day is framed whole.
                if expansion != nil { expansion = nil; presentation.dropExpansion() }
                // The marks on the map stay until the new day's are laid out (at once for a day and
                // camera laid out before), so the map never stands empty between two days. Its place
                // pins are those of their own request and are not shown for another.
                // The new day's photo groups are laid out on a fresh grid, never on the last day's cell.
                laidOut.cells = .init()
                // The glow belongs to the day it was asked on; it does not come back with that day.
                spanGlow = nil
                pointedHop = nil
                store.recallTripViews.select(day, tripID: workspace.revision.trip.id)
                // The camera eases to a day nearby and jumps to one far away, or always with less motion.
                RecallDaySwitchTrace.shared.measure("day map · camera") {
                    presentation.activate(tripID: workspace.revision.trip.id, dayID: day.id, overview: false, coordinates: dayFitCoordinates,
                        animated: !reduceMotion)
                }
                // "지도에서 보기" on another day's photo: the day opens on that photo, not on the whole day.
                if let pending = zoomAfterDayChange { zoomAfterDayChange = nil; zoomToPhoto(pending) }
                if let pending = pendingSpan { pendingSpan = nil; focusSpan(pending) }
            }
            presentation.cursorSeconds = timeRange.upperBound
            if timeRange.lowerBound == timeRange.upperBound { presentation.timeFilter = false }
        }
        .modifier(RecallSelectedPhotoFollower(store: store) { movedFocus.select($0); focusSelectedPhoto($0) })
        .onChange(of: photoMoves.signature, initial: true) { movedFocus.show(photoMoves, selected: store.selectedPhotoID) }
        .onChange(of: store.mapPhotoZoom?.token) {
            guard followsItinerary else { return }
            zoomToPhoto(store.mapPhotoZoom?.photoID)
            // The recorded-and-estimated comparison is framed on the day map only.
            guard !overview else { return }
            if let compare = comparison, store.mapComparePhoto == store.mapPhotoZoom?.photoID {
                presentation.fit([compare.recorded, compare.estimate], force: true)
            } else { store.mapComparePhoto = nil }
        }
        .onChange(of: store.mapSpanFocus?.token) { if followsItinerary { focusSpan(store.mapSpanFocus) } }
        // A suggested or added place asked for from its itinerary row: the map closes in on it, and its
        // mark stands out (`RecallPlaceMapMarker`) for a few seconds.
        .task(id: store.mapPlaceFocus?.token) {
            guard let focus = store.mapPlaceFocus else { return }
            if followsItinerary { holdOverview(for: day.id); presentation.fitArea(around: focus.coordinate, radius: 400) }
            try? await Task.sleep(for: .seconds(4))
            if store.mapPlaceFocus?.token == focus.token { store.mapPlaceFocus = nil }
        }
        // A drawing opened: once the day is the drawing's, the map frames the stretch.
        .task(id: "\(store.routeDrawing.startToken?.uuidString ?? "-"):\(day.id)") {
            guard !overview, store.routeDrawing.isActive else { return }
            // Drawing a route closes an opened group: the drawing frames its own stretch, and its 취소 is
            // the map's one Esc.
            if expansion != nil { expansion = nil; photoFocus.focus(nil); presentation.dropExpansion() }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            fitDrawing()
        }
        // 옮기기 상태 opened for chosen photos: once the day is theirs, the map frames them and their neighbours.
        .task(id: "\(store.mapPlacing.startToken?.uuidString ?? "-"):\(day.id)") {
            guard !overview, store.mapPlacing.isActive, store.mapPlacing.dayKey.map({ $0 == day.id }) ?? true else { return }
            // An opened group closes: every pin of the day wobbles and drags on its own.
            if expansion != nil { expansion = nil; photoFocus.focus(nil); presentation.dropExpansion() }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let frame = store.mapPlacing.frame
            selectedGroup = nil; pointedHop = nil
            if frame.count == 1, let only = frame.first { presentation.fitArea(around: only, radius: 300) }
            else if frame.count > 1 { presentation.fit(frame, force: true) }
        }
        .onDisappear { if !overview { store.mapPlacing.convert = nil } }
        // The day map tells a drawing where it stands each photo's icon.
        .task(id: overview ? "overview" : "\(workspace.revision.id):\(store.recallMapGeneration)") {
            if !overview { store.routeDrawing.photoPosition = { [self] id in drawnPosition(of: id) } }
        }
        .onDisappear { if !overview { store.routeDrawing.photoPosition = nil } }
        // The walking paths that stand photos without a position where no drawn line joins their readings.
        .task(id: overview ? 0 : estimateWalkPairs(photoMoves).key) {
            guard !overview else { return }
            let found = estimateWalkPairs(photoMoves)
            await store.findEstimateWalks(found.pairs, key: found.key)
        }
        .task(id: spanGlow?.token) { await fadeSpanGlow() }
        // Watched by a view of its own, and only while a stretch glows: read here, every result of a
        // route lookup would make both maps evaluate all their content again.
        .background { if spanGlow != nil { RecallDrawnLinesWatch(store: store, changed: refreshSpanGlow) } }
        .onChange(of: store.selectedObservationID) {
            if !overview, let point = selectedPoint, day.contains(point.timestamp) {
                if presentation.timeFilter, day.contains(point.timestamp) { presentation.cursorSeconds = point.timestamp.timeIntervalSince1970 }
                presentation.focus(coordinate: point.coordinate)
            }
        }
    }

    /// The itinerary asked for a stretch of time: the day map (or the whole-trip map shown alone, see
    /// `RecallMapFocusRule`) frames what is drawn between those times and, when asked, makes it glow once and stays there with it highlighted.
    private func focusSpan(_ focus: MapSpanFocus?) {
        guard let focus, focus.end >= focus.start else { return }
        if !overview, !day.contains(focus.start), let target = days.first(where: { $0.contains(focus.start) }) {
            pendingSpan = focus
            selectDay(target)
            return
        }
        let parts = spanParts(from: focus.start, to: focus.end)
        let placed = standingEstimates(shownPhotoMoves)
        let photos = workspace.photos.compactMap { photo -> GeoCoordinate? in
            guard let time = photo.time, time >= focus.start, time <= focus.end, shownOnMap(photo) else { return nil }
            return placed[photo.id] ?? shownPhotoMoves.coordinate(of: photo).flatMap { $0.isNullIsland ? nil : $0 }
        }
        let points = parts.flatMap { $0 } + photos
        guard !points.isEmpty else { return }
        holdOverview(for: days.first { $0.contains(focus.start) }?.id ?? day.id)
        presentation.fit(points, force: true)
        spanGlow = focus.highlight && !parts.isEmpty
            ? SpanGlow(token: focus.token, dayID: day.id, start: focus.start, end: focus.end, parts: parts, dayNumber: days.first { $0.contains(focus.start) }?.number) : nil
    }
    /// The drawn lines between two times: a record-timed line is cut to them, a link between photos
    /// keeps the records it passes in that time, a flight and any other line that overlaps is taken whole.
    private func spanParts(from start: Date, to end: Date) -> [[GeoCoordinate]] {
        let from = start.addingTimeInterval(-1), to = end.addingTimeInterval(1)
        func overlaps(_ a: Date, _ b: Date) -> Bool { a <= to && b >= from }
        var parts: [[GeoCoordinate]] = []
        for line in scopedConnectors where overlaps(line.start, line.end) {
            // A flight glows along its drawn curve: its records alone (two airports) would cut straight across.
            if (line.start >= from && line.end <= to) || line.kind == .flight { parts += line.parts; continue }
            let inside = line.waypoints.filter { $0.time >= from && $0.time <= to }.map(\.coordinate)
            if inside.count >= 2 { parts.append(inside) }
        }
        for rendered in renderedLayers where overlaps(rendered.layer.start, rendered.layer.end) {
            let layer = rendered.layer
            if let times = layer.pointTimes, times.count == rendered.geometry.count {
                let inside = zip(times, rendered.geometry).filter { $0.0 >= from && $0.0 <= to }.map(\.1)
                if inside.count >= 2 { parts.append(inside) }
            } else { parts.append(rendered.geometry) }
        }
        parts += onlineLines.filter { overlaps($0.start, $0.end) }.map(\.geometry)
        parts += visibleInferredRail.filter { overlaps($0.start, $0.end) }.map(\.geometry)
        return lanedParts(parts.filter { $0.count >= 2 }, from: from, to: to)
    }
    /// The glow's parts along the lanes their lines are drawn in at the step shown, so a chosen pass
    /// glows on its own lane: a part made of a laned line's points is replaced by that lane, cut to the
    /// time asked (the line's time spread evenly along it).
    private func lanedParts(_ parts: [[GeoCoordinate]], from: Date, to: Date) -> [[GeoCoordinate]] {
        let lanes = inLanes(connectorLines, onlineRuns, inferredRailLines, renderedLayers, projection: presentation.projection).lanes
        guard !lanes.isEmpty else { return parts }
        var laned: [(start: Date, end: Date, original: [GeoCoordinate], lane: [GeoCoordinate])] = []
        for line in connectorLines + onlineRuns + inferredRailLines { if let lane = lanes[line.id] { laned.append((line.start, line.end, line.geometry, lane)) } }
        for layer in renderedLayers { if let lane = lanes[layer.id] { laned.append((layer.layer.start, layer.layer.end, layer.geometry, lane)) } }
        laned = laned.filter { $0.start <= to && $0.end >= from }
        guard !laned.isEmpty else { return parts }
        return Self.lanedParts(parts, laned: laned, from: from, to: to)
    }
    /// `lanedParts` once the laned lines are known: each line's points gathered, each part checked
    /// against them and each lane cut to the time asked, every step side by side in runs and joined in
    /// the order of one at a time.
    nonisolated static func lanedParts(_ parts: [[GeoCoordinate]], laned: [(start: Date, end: Date, original: [GeoCoordinate], lane: [GeoCoordinate])],
                                       from: Date, to: Date, width: Int = RoutingTuning.workers, minimum: Int = 8) -> [[GeoCoordinate]] {
        func key(_ coordinate: GeoCoordinate) -> SIMD2<Double> { SIMD2(coordinate.latitude, coordinate.longitude) }
        let points = flatMapInRuns(laned, minimum: minimum, width: width) { [Set($0.original.map(key))] }
        let kept = flatMapInRuns(parts, minimum: minimum, width: width) { part in
            points.contains { line in part.allSatisfy { line.contains(key($0)) } } ? [] : [part]
        }
        return kept + flatMapInRuns(laned, minimum: minimum, width: width) { line -> [[GeoCoordinate]] in
            let duration = line.end.timeIntervalSince(line.start)
            guard duration > 0, line.start < from || line.end > to else { return [line.lane] }
            let lowFraction = max(0, from.timeIntervalSince(line.start) / duration), highFraction = min(1, to.timeIntervalSince(line.start) / duration)
            let piece = GeoMath.portion(line.lane, from: lowFraction, to: highFraction)
            return piece.count >= 2 ? [piece] : []
        }
    }
    /// The glow follows the lines now drawn between its times, not the ones it was asked on: a hop
    /// given a mode glows along its new route, and a stretch with nothing left to draw stops glowing.
    private func refreshSpanGlow() {
        guard let glow = spanGlow else { return }
        let parts = spanParts(from: glow.start, to: glow.end)
        if parts.isEmpty { spanGlow = nil } else if parts != glow.parts { spanGlow?.parts = parts }
    }
    /// Full strength while the camera arrives, then a short settle to a steady highlight that stays,
    /// with the map where it zoomed, until another stretch or day is chosen.
    private func fadeSpanGlow() async {
        guard let token = spanGlow?.token else { return }
        do {
            try await Task.sleep(for: .milliseconds(900))
            for step in 1...6 {
                try await Task.sleep(for: .milliseconds(100))
                guard spanGlow?.token == token else { return }
                spanGlow?.strength = 1 - 0.45 * Double(step) / 6
            }
        } catch { return }
    }
    /// One click on a photo shown on the map selects that photo.
    /// A photo group on the map: a dot with a hover preview, or a thumbnail. Either selects on one
    /// click and opens the photo large in the itinerary on a double click.
    @ViewBuilder private func photoMarker(_ group: RecallPhotoCluster, day representedDay: TripRecallDay, estimated: Bool, place: String?, moves: RecallMovedPhotos, proxy: MapProxy,
                             placing: PlacingLook = .none) -> some View {
        let icon = photoMarkerIcon(group, day: representedDay, estimated: estimated, place: place, moves: moves, proxy: proxy)
        // Each icon carries only what its state uses: hundreds of them stand on a day map.
        switch Self.markerRole(overview: overview, placing: placing) {
        case .plain:
            icon
        case .dayMap(let faded):
            // 옮기기 상태 for chosen photos: the others step back and take no clicks, keeping the icon they had.
            icon.opacity(faded ? 0.35 : 1)
                .allowsHitTesting(!faded)
        case .movable(let animated):
            // 옮기기 상태 for every photo: the icon wobbles and drags, its photos all moving together.
            icon.modifier(MapMovablePin(active: true, seed: group.id.hashValue, animates: animated,
                nudge: store.mapPlacing.nudge(for: group.photos.map(\.id))) { translation in dropGroup(group, by: translation, proxy: proxy) })
        }
    }
    /// What a photo icon carries besides itself.
    enum MarkerRole: Equatable { case plain, dayMap(faded: Bool), movable(animated: Bool) }
    /// A day map's icon stays the same view in and out of 옮기기 상태, only stepping back for the photos it
    /// leaves alone, so nothing is remade; the drag only while 옮기기 moves the icon.
    nonisolated static func markerRole(overview: Bool, placing: PlacingLook) -> MarkerRole {
        switch placing {
        case .none: overview ? .plain : .dayMap(faded: false)
        case .movable(let animated): .movable(animated: animated)
        case .faded: .dayMap(faded: true)
        }
    }
    /// How a photo icon takes part in 옮기기 상태.
    enum PlacingLook: Equatable { case none, movable(animated: Bool), faded }
    /// At most so many icons wobble at once; the others show the still outline.
    static let wobbleCap = 120
    @ViewBuilder private func photoMarkerIcon(_ group: RecallPhotoCluster, day representedDay: TripRecallDay, estimated: Bool, place: String?, moves: RecallMovedPhotos, proxy: MapProxy) -> some View {
        let zone = zoneID(at: group.photos.first?.time)
        // An estimated photo is never moved; one moved off an unreachable reading keeps its label.
        let moved = moves.labels(of: group.photos.map(\.id))
        if presentation.photoDisplay.showsGroupIcons {
            RecallMapPhotoDot(group: group, day: representedDay, store: store, zone: zone,
                estimated: estimated, place: place, days: days,
                choose: { choosePhoto($0) }, openInItinerary: { openPhotoInItinerary($0) },
                mapPlace: { [hover] in
                    proxy.convert(CLLocationCoordinate2D(latitude: group.coordinate.latitude, longitude: group.coordinate.longitude), to: .local)
                        .map { (anchor: $0, size: hover.size) }
                }, movedLabels: moved, hovered: { [movedFocus] in movedFocus.hover(group: group.id, photos: group.photos.map(\.id), inside: $0) },
                focus: { [photoFocus] in photoFocus.focus($0) },
                // On the day map a group of photos spreads out to where each was taken under the pointer.
                spread: overview || group.photos.count < 2 || expansion != nil ? nil : { [peek, day] inside in
                    let part = "group:" + group.id
                    if inside { peek.enter(part, open: RecallMapExpansion(photoIDs: group.photos.map(\.id), dayID: day.id, place: place)) } else { peek.leave(part) }
                }) {
                selectPhotoGroup(group, day: representedDay)
            }
        } else {
            RecallMapPhotoPin(group: group, day: representedDay, days: days, store: store, zone: zone,
                estimated: estimated, place: place, select: { selectPhotoGroup(group, day: representedDay) },
                openInItinerary: { openPhotoInItinerary($0) }, movedLabels: moved,
                hovered: { [movedFocus] in movedFocus.hover(group: group.id, photos: group.photos.map(\.id), inside: $0) })
        }
    }
    private func choosePhoto(_ id: UUID) {
        guard let time = workspace.photos.first(where: { $0.photoID == id })?.time else { store.selectedPhotoID = id; return }
        if overview, !day.contains(time), let target = days.first(where: { $0.contains(time) }) { selectDay(target) }
        // The itinerary brings the chosen photo to its middle.
        store.showPhotoInItinerary(id)
    }
    /// A clicked line or "?" opens its move in the itinerary: the move it was drawn for, else the move it
    /// falls within. The itinerary finds that move's row, or the row the line's time falls in. A day
    /// map stays on its day for anything it shows, also a hop that began the day before.
    /// Only a move the line was drawn for chooses the row; the move its time falls within is selected
    /// for the menu bar, while the row follows the clicked piece's time (`RecallRevealTarget`).
    /// `draws`: a double click, which then opens the drawing panel for that move, as its row's 경로 그리기
    /// does; a route the owner drew (`ownerRouteID`) opens itself to be changed.
    private func revealLine(start: Date, end: Date, movementID: UUID?, draws: Bool = false, ownerRouteID: UUID? = nil) {
        let movements = workspace.isAnalysisStale ? [] : workspace.analysis?.movements ?? []
        let middle = start.addingTimeInterval(max(0, end.timeIntervalSince(start)) / 2)
        let movement = movements.first(where: { $0.id == movementID })
            ?? movements.first(where: { $0.start <= middle && middle <= $0.end })
        guard let target = TripRecallDay.revealDay(start: start, end: end, shown: overview ? nil : day, in: days) else {
            Self.clickLog.notice("reveal: no day for the line"); return
        }
        Self.clickLog.notice("reveal day=\(target.number) shown=\(day.number) movement=\(movement != nil) own=\(movementID != nil)")
        if target.id != day.id { selectDay(target) }
        store.selectedTripCandidateID = movement?.id
        store.recallRevealPiece = .init(span: DateInterval(start: start, end: max(start, end)), movementID: movementID)
        store.requestItineraryReveal()
        guard draws else { return }
        if let ownerRouteID { store.editOwnerRoute(routeID: ownerRouteID) }
        else if let movement { store.drawHop(movementID: movement.id, start: movement.start, end: movement.end) }
    }
    /// A double click opens the photo's day in the itinerary and shows the photo large there.
    private func openPhotoInItinerary(_ id: UUID) {
        // While a route is drawn a click on a photo chooses or passes it; a double click opens nothing.
        guard overview || !store.routeDrawing.isActive else { return }
        if let time = workspace.photos.first(where: { $0.photoID == id })?.time, !day.contains(time),
           let target = days.first(where: { $0.contains(time) }) { selectDay(target) }
        store.showPhotoInItinerary(id)
    }

    /// Moves to the photo's day and shows its place up close: its own position, or where the other
    /// photos place it when its own was set aside or missing. The whole-trip map shown alone zooms to the
    /// photo instead, with a little more of its surroundings, and selects its day.
    private func zoomToPhoto(_ id: UUID?) {
        guard let id, let photo = workspace.photos.first(where: { $0.photoID == id }) else { return }
        let photoDay = photo.time.flatMap { time in days.first { $0.contains(time) } }
        if let time = photo.time, !day.contains(time), let target = photoDay {
            selectDay(target)
            // Choosing a day clears the selection; the photo asked for stays the selected one.
            store.selectedPhotoID = id
            // The day map zooms once it has moved to the photo's day.
            if !overview { zoomAfterDayChange = id; return }
        }
        guard let coordinate = RecallPhotoMapJump.target(recorded: photo.coordinate, estimate: standingEstimates(shownPhotoMoves)[id],
            adjusted: shownPhotoMoves.byPhoto[id]?.placed) else { return }
        if !overview, presentation.timeFilter, let time = photo.time { presentation.cursorSeconds = time.timeIntervalSince1970 }
        holdOverview(for: photoDay?.id ?? day.id)
        // A moved photo is shown close enough for its recorded position to read beside the icon.
        let moved = photoEstimates[id] == nil ? shownPhotoMoves.byPhoto[id]?.movedMeters : nil
        presentation.fitArea(around: coordinate, radius: RecallPhotoMapJump.radius(overview: overview, movedMeters: moved))
    }
    /// Whether this map answers the itinerary's requests to look at something up close.
    private var followsItinerary: Bool {
        RecallMapFocusRule.follows(overview: overview, mapMode: store.recallMapModeInForce)
    }
    /// The whole-trip map is about to look at something of `dayID` up close: it keeps the view it had
    /// to go back to once another day is chosen or the day map comes on screen.
    private func holdOverview(for dayID: String) {
        if overview { presentation.hold(dayID: dayID) }
    }
    private func focusSelectedPhoto(_ next: UUID?) {
        guard !overview, let next, let photo = workspace.photos.first(where: { $0.photoID == next }),
              let time = photo.time, day.contains(time) else { return }
        // A photo of the group opened up close is on screen already.
        if expansion?.photoIDs.contains(next) == true { return }
        // Where the photo's icon stands, at its estimate when it has one; looking back by time that is
        // where it was recorded (estimated photos are not drawn then).
        guard let coordinate = presentation.timeFilter ? photo.coordinate : standingEstimates(photoMoves)[photo.id] ?? photoMoves.coordinate(of: photo) else { return }
        if presentation.timeFilter { presentation.cursorSeconds = time.timeIntervalSince1970 }
        presentation.focus(coordinate: coordinate)
        logCameraRequest("photo-focus")
    }

    private var projectionContent: some View {
        mapContent
        .onChange(of: splitIsResizing, initial: true) {
            if splitIsResizing {
                resizeIsSettling = true
                logProjection("resize-begin")
            }
        }
        .task(id: splitIsResizing) {
            guard !splitIsResizing, resizeIsSettling else { return }
            // MapKit can report a final camera after the pointer is released.
            do { try await Task.sleep(for: .milliseconds(180)) }
            catch { return }
            presentation.publishPendingViewport()
            resizeIsSettling = false
            logProjection("resize-end")
        }
        // The marks are laid out by a small view of their own: a settled camera redraws only that view
        // until its marks are ready, and then the map once, with the camera's steps and the marks together.
        .background {
            RecallMapMarksLayout(presentation: presentation, paused: projectionIsPaused,
                request: marksRequest, layOut: layOutMarks)
        }
    }

    /// The photo groups and direction arrows to lay out for a camera: the one
    /// that has just settled, or the one shown.
    private func marksRequest(for settled: RecallMapProjection?) -> RecallMapMarksRequest {
        RecallDaySwitchTrace.shared.measure(traceName + " · marks request") {
            guard let projection = settled ?? presentation.projection
                ?? presentation.projection(for: RecallMapStyle.region(overview ? allCoordinates : selectedCoordinates)) else { return .init() }
            // The drawn lines are read once for both the photo groups and the direction marks.
            let lines = drawnLineSet
            return RecallMapMarksRequest(projection: projection, cluster: clusterRequest(projection, lines),
                direction: directionRequest(projection, lines))
        }
    }
    /// The lines the map draws, before they are laid in lanes.
    private struct DrawnLineSet { let links: [ConnectorLine]; let online: [ConnectorLine]; let rail: [ConnectorLine]; let rendered: [RenderedLayer] }
    private var drawnLineSet: DrawnLineSet {
        DrawnLineSet(links: connectorLines, online: onlineRuns, rail: inferredRailLines, rendered: renderedLayers)
    }

    /// Lays out what differs from the marks now on the map, away from the main actor, and shows it.
    /// A newer request cancels this one, and the marks on the map stay until theirs arrive.
    private func layOutMarks(_ request: RecallMapMarksRequest) async {
        let shown = laidOut.request, cells = laidOut.cells
        // Where the photo groups on the map stand, for the arrows to keep clear of while the groups stay.
        let photos = photoGroupsKey == shown.cluster?.key ? photoGroups.map(\.coordinate) : []
        // Whether this request was made from the day's final lines: none of its links on their way, and
        // its lanes laid out. Until a day's marks are laid out from those, each layout for it is done at
        // once: the lines it waits for land within the pause a layout would otherwise take.
        let final = !presentation.awaitsConnectors && !presentation.lanesPending
        let chosen = request.direction?.selectedDay
        func finished() {
            guard final else { return }
            laidOut.finishedDay = chosen
            marksShown(request)
        }
        // A camera that settled back on what the marks were made for has nothing to wait for.
        guard request != shown else { presentation.show(request.projection); finished(); return }
        // Marks laid out before for this very request (a day and camera seen again) are shown at once.
        if let kept = laidOut.remembered(request) {
            guard presentation.show(request.projection) else { return }
            if photoGroups != kept.groups { photoGroups = kept.groups }
            if photoGroupsKey != kept.groupsKey { photoGroupsKey = kept.groupsKey }
            if directionArrows.map(\.arrow) != kept.arrows { directionArrows = kept.arrows.map(RecallMapDirectionRequest.ShownArrow.init) }
            laidOut.cells = kept.cells
            laidOut.request = request
            finished()
            logProjection("marks-kept")
            return
        }
        do {
            // A camera MapKit reported has settled before it gets here, and is laid out at once; so is the
            // app's own fit of a rectangle, which publishes the camera MapKit will report, and a day chosen
            // until its marks are laid out from its final lines: they follow its lines without a pause.
            // Anything else is waited out, the whole-trip map longer: a change of the trip's data for the
            // same camera comes in bursts.
            let trace = RecallDaySwitchTrace.shared, name = traceName
            let dayPending = chosen != laidOut.finishedDay
            if presentation.settlingProjection == nil, !dayPending, !presentation.showsOwnFit {
                let waited = ContinuousClock.now
                try await Task.sleep(for: .milliseconds(overview ? 250 : 120))
                trace.add(name + " · marks wait", .now - waited)
            }
            let worker = Task.detached(priority: .userInitiated) { () throws -> (RecallMapMarksRequest.Marks, Duration) in
                let start = ContinuousClock.now
                let marks = try request.layOut(after: shown, cells: cells, photos: photos)
                return (marks, .now - start)
            }
            let (marks, took) = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            trace.add(name + " · marks layout", took)
            trace.measure(name + " · marks show") { show(marks, for: request, final: final) }
        } catch {
            // Superseded: the marks on the map stay until the newer request's arrive.
        }
    }

    /// One update of the map: the settled camera's steps and every mark laid out for it. A mark that
    /// came out the same as the one on the map is not written, so it redraws nothing.
    private func show(_ marks: RecallMapMarksRequest.Marks, for request: RecallMapMarksRequest, final: Bool) {
        guard presentation.show(request.projection) else { return }
        switch marks.photos {
        case .unchanged: break
        case .failed:
            if !photoGroups.isEmpty { photoGroups = [] }
        case .laidOut(let made):
            if photoGroups != made.groups { photoGroups = made.groups }
            if photoGroupsKey != request.cluster?.key { photoGroupsKey = request.cluster?.key }
            laidOut.cells = made.cells
        }
        switch marks.arrows {
        case .unchanged: break
        case .failed:
            if !directionArrows.isEmpty { directionArrows = [] }
        case .laidOut(let arrows):
            // An arrow that stays in place keeps its overlay; only the others are new to MapKit.
            if directionArrows.map(\.arrow) != arrows { directionArrows = arrows.map(RecallMapDirectionRequest.ShownArrow.init) }
        }
        laidOut.request = request
        laidOut.remember(request, groups: photoGroups, groupsKey: photoGroupsKey, arrows: directionArrows.map(\.arrow))
        if final {
            laidOut.finishedDay = request.direction?.selectedDay
            marksShown(request)
        }
        logProjection("marks")
    }

    /// The day map's marks for the day it shows are on it: the day switch has them.
    private func marksShown(_ request: RecallMapMarksRequest) {
        guard !overview, request.direction?.selectedDay == day.id else { return }
        RecallDaySwitchTrace.shared.marksShown()
    }

    /// The marks belong to another day or another choice of days: none of them is shown meanwhile,
    /// and all are laid out anew.
    private func clearMarks() {
        photoGroups = []
        directionArrows = []
        laidOut.request = .init(); laidOut.cells = .init()
    }

    private func logCameraRequest(_ action: String) {
        guard Self.layoutLog.isEnabled(type: .debug) else { return }
        guard let camera = presentation.camera.camera else {
            os_log(.debug, log: Self.layoutLog, "request=%{public}@ overview=%{public}d camera=unavailable", action, overview ? 1 : 0)
            return
        }
        os_log(.debug, log: Self.layoutLog, "request=%{public}@ overview=%{public}d distance=%{public}.2f heading=%{public}.2f pitch=%{public}.2f",
               action, overview ? 1 : 0, camera.distance, camera.heading, camera.pitch)
    }
    private func logProjection(_ event: String) {
        os_log(.debug, log: Self.layoutLog, "projection=%{public}@ overview=%{public}d viewport=%{public}.0fx%{public}.0f",
            event, overview ? 1 : 0, presentation.viewportSize.width, presentation.viewportSize.height)
    }
    /// The dots of the shown groups' photos on screen (`RecallMapPhotoDotContent`), none for the photos
    /// an opened group draws as icons (`skipped`).
    private func photoDots(_ groups: [RecallPhotoCluster], skipping skipped: Set<UUID>, satellite: Bool) -> RecallMapPhotoDotContent {
        guard presentation.photoDisplay.showsDots, !overview, !store.mapPlacing.isActive, let projection = presentation.projection else { return .init() }
        return RecallMapPhotoDotContent(groups, skipping: skipped, window: projection.screen, metresPerPoint: projection.metresPerPoint,
            satellite: satellite) { time in time.flatMap { time in days.first { $0.contains(time) }?.number } ?? day.number }
    }
    /// The ring round the group's photo the hover list is on, in points from the group's icon.
    private func focusRing(_ group: RecallPhotoCluster, heading: Double) -> some View {
        let scale = overview ? nil : presentation.projection?.metresPerPoint
        return RecallMapFocusRing(focus: photoFocus) { id in
            guard let scale, let coordinate = group.photos.first(where: { $0.id == id })?.coordinate else { return nil }
            return RecallMapSpider.offset(of: coordinate, from: group.coordinate, metresPerPoint: scale, heading: heading)
        }
    }
    /// Those photos where the map stands them, in time order.
    private var expandedPhotos: [TripPhotoMoment] {
        guard let expansion = expansion ?? peek.shown, !overview, expansion.dayID == day.id else { return [] }
        let wanted = Set(expansion.photoIDs)
        return clusterPhotos.photos.filter { wanted.contains($0.id) && $0.coordinate != nil }
            .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }
    }
    /// The time the opened group spans; the map's other lines step back.
    private var expandedSpan: DateInterval? {
        guard expansion != nil else { return nil }
        let times = expandedPhotos.compactMap(\.time)
        guard let first = times.min(), let last = times.max() else { return nil }
        return DateInterval(start: first, end: last)
    }
    private func expandedLayout(_ photos: [TripPhotoMoment]) -> RecallMapSpider.Layout {
        guard !photos.isEmpty, let scale = presentation.projection?.metresPerPoint else { return .empty }
        return RecallMapSpider.layout(photos.compactMap { photo in photo.coordinate.map { (photo.id, $0) } }, metresPerPoint: scale, heading: presentation.heading)
    }
    private func expandedIcon(_ id: UUID, photo: TripPhotoMoment?, estimated: Bool) -> some View {
        let time = photo?.time.map { RecallText.time($0, zoneID: zoneID(at: $0)) }
        return RecallMapExpandedPhoto(photoID: id, store: store, color: RecallMapStyle.color(day: day.number), estimated: estimated,
            help: [time, estimated ? String(localized: "앞뒤 사진으로 추정한 위치") : nil, String(localized: "클릭하면 선택, 두 번 클릭하면 일정에서 크게 봅니다")].compactMap { $0 }.joined(separator: " · "),
            choose: { choosePhoto(id) }, open: { openPhotoInItinerary(id) },
            // Leaving clears the focus only while it is still this photo's: the pointer may already rest on the next.
            hovered: { [photoFocus] inside in if inside { photoFocus.focus(id) } else if photoFocus.photoID == id { photoFocus.focus(nil) } },
            enlarges: photoFocus.photoID == id)
    }
    /// Opens a group of the day map up close.
    /// Another group clicked while one is open: the map frames it without zooming further in.
    private func expand(_ group: RecallPhotoCluster) {
        let place = placeName(group, in: photoPlaceNames)
        let switching = expansion != nil
        peek.close()
        expansion = RecallMapExpansion(photoIDs: group.photos.map(\.id), dayID: day.id, place: place)
        selectedGroup = nil
        photoFocus.focus(nil)
        presentation.expand(onto: group.photos.compactMap(\.coordinate), stepIn: !switching)
        expansionFocused = true
    }
    private func closeExpansion() {
        guard expansion != nil else { return }
        expansion = nil
        photoFocus.focus(nil)
        presentation.closeExpansion()
    }
    /// The itinerary bundle the opened photos all belong to, when there is one.
    private var expandedBundle: RecallItineraryBundles.Bundle? {
        guard let expansion, let first = expansion.photoIDs.first, let published = itineraryBundles,
              let bundle = published.bundles.first(where: { $0.photoIDs.contains(first) }),
              Set(bundle.photoIDs).isSuperset(of: expansion.photoIDs) else { return nil }
        return bundle
    }
    /// The bundle's measured photos as the map classifies them (`RecallPhotoClustering.bundleGroups`):
    /// where each was recorded, with its stated error; an estimated photo has no say.
    private func measuredPoints(of bundle: RecallItineraryBundles.Bundle) -> [RecallPhotoBundleShape.Point] {
        let input = bundleInput, cluster = clusterPhotos
        let shown = Dictionary(cluster.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return bundle.photoIDs.compactMap { id -> RecallPhotoBundleShape.Point? in
            guard !cluster.estimated.contains(id), let photo = shown[id], let coordinate = input.recorded[id] ?? photo.coordinate else { return nil }
            return RecallPhotoBundleShape.Point(id: id, time: photo.time, coordinate: coordinate, accuracyMeters: input.accuracy[id])
        }
    }
    /// How the map shows the bundle now: the owner's choice, else the app's from the photos' records.
    private func shape(of bundle: RecallItineraryBundles.Bundle, points: [RecallPhotoBundleShape.Point]) -> RecallPhotoBundleShape.Shape {
        bundle.shape ?? RecallPhotoBundleShape.shape(points)
    }
    /// 한 곳으로 모으기, 나눠 보기 or 앱 판단으로 되돌리기 for the opened bundle: one undo step, saved with
    /// the day's record like any block change, after which the day's routes are worked out again.
    private func placeBundle(_ bundle: RecallItineraryBundles.Bundle, _ placement: JournalCell.MapPlacement?, name: String) {
        guard !workspace.isHistorical, let published = itineraryBundles, let member = bundle.photoIDs.first else { return }
        let photoDay = published.photoDay, undoManager = undoManager
        // The group shows the whole bundle from now on: its photos stand together or apart.
        expansion?.photoIDs = bundle.photoIDs
        store.startInlineJournal(day, insert: nil, before: nil, undoManager: undoManager) { [store] draft in
            draft.edit(name, store: store, undoManager: undoManager) { notebook in
                try notebook.setMapPlacement(placement, forRunHolding: member, in: photoDay)
            }
        }
    }
    @ViewBuilder private var expansionCapsule: some View {
        if let expansion, !overview {
            let photos = expandedPhotos
            let bundle = expandedBundle
            let title = bundle?.title ?? expansion.place ?? String(localized: "\(String(describing: day.number))일차 사진")
            let times = RecallGroupSpan.times(photos.first?.time, photos.last?.time, zoneID: zoneID(at: photos.first?.time))
            let change: (title: String, help: String, action: () -> Void)? = bundle.flatMap { bundle in
                guard !workspace.isHistorical else { return nil }
                let points = measuredPoints(of: bundle)
                if shape(of: bundle, points: points) == .collapsed {
                    return (String(localized: "나눠 보기"), String(localized: "이 묶음의 사진을 지도에서 각자 찍은 자리에 둡니다 · ⌘Z로 되돌립니다"), {
                        placeBundle(bundle, .spread, name: String(localized: "나눠 보기"))
                    })
                }
                // All at the measured photo nearest the whole bundle's middle: a real position, never a
                // made-up one, and one the routes can gather the bundle at.
                guard let centre = RecallPhotoBundleShape.centre(points) else { return nil }
                return (String(localized: "한 곳으로 모으기"), String(localized: "이 묶음의 사진을 지도에서 한 자리에 모읍니다 · ⌘Z로 되돌립니다"), {
                    placeBundle(bundle, .at(photoID: centre.id), name: String(localized: "한 곳으로 모으기"))
                })
            }
            let reset: (() -> Void)? = bundle.flatMap { bundle in
                bundle.placement == nil || workspace.isHistorical ? nil : { placeBundle(bundle, nil, name: String(localized: "앱 판단으로 되돌리기")) }
            }
            RecallMapExpansionCapsule(title: title, times: times, count: photos.count, change: change, reset: reset, close: closeExpansion)
                .focusable(interactions: .edit)
                .focused($expansionFocused)
                .focusEffectDisabled()
                .onKeyPress(.escape) { closeExpansion(); return .handled }
                .onAppear { expansionFocused = true }
        }
    }
    private func selectPhotoGroup(_ group: RecallPhotoCluster,day target: TripRecallDay) {
        // While a route is drawn the map's own click on the icon decides (`drawingTap`).
        guard overview || !store.routeDrawing.isActive else { return }
        // 옮기기 상태: a click picks the icon's photos for the keyboard, and for a click on the map.
        if !overview, store.mapPlacing.isActive {
            store.pickPhotosOnMap(group.photos.map(\.id))
            if let first = group.photos.min(by: { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }) { store.selectedPhotoID = first.id }
            return
        }
        // On the day map a group of several photos opens up close, its first photo chosen in the itinerary.
        if !overview, group.photos.count > 1, let first = group.photos.first {
            store.showPhotoInItinerary(first.id)
            expand(group)
            return
        }
        // A click moves the day's story to exactly this photo, or to the first photo of a group.
        // Clicking the group that already holds the selected photo lists every photo at that spot.
        if group.photos.count > 1, group.photos.contains(where: { $0.id == store.selectedPhotoID }) {
            selectedGroup = .nearby(group)
        } else if let first = group.photos.min(by: { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }) {
            if overview, !day.contains(first.time ?? .distantPast) { selectDay(target) }
            store.showPhotoInItinerary(first.id)
        }
    }
    /// A chosen photo in 옮기기 상태 on the day map: where its pin stands, whether that is only a first
    /// guess (a "?" where the map had no place for it) or the app's estimate, and where its own GPS put
    /// it, when elsewhere.
    struct PlacingPin: Identifiable {
        let moment: TripPhotoMoment
        let coordinate: GeoCoordinate
        let guessed: Bool
        var estimated = false
        let recorded: GeoCoordinate?
        /// The lit move's start or end photo, dragged with no mode on (`ArchiveStore.litHopEndPhotoIDs`).
        var hopEnd: RecallMapPlacingPin.HopEnd?
        var id: UUID { moment.id }
    }
    /// The chosen photos of this day in 옮기기 상태, each on a pin of its own (at most `wobbleCap`); with
    /// no mode on, the lit move's two end photos, so they are dragged where they stand.
    private var placingPins: [PlacingPin] {
        guard !overview, !presentation.timeFilter || store.mapPlacing.isActive else { return [] }
        let ids: Set<UUID>, ends: [UUID]
        switch store.mapPlacing.scope {
        case .photos(let chosen)?: ids = chosen; ends = []
        case .all?: return []
        // Photos hidden from the map stay hidden for a lit move too.
        case nil: ends = presentation.photoDisplay == .hidden ? [] : store.litHopEndPhotoIDs; ids = Set(ends)
        }
        guard !ids.isEmpty else { return [] }
        let moves = shownPhotoMoves, estimates = standingEstimates(moves), placing = store.mapPlacing
        return workspace.photos.lazy.filter { ids.contains($0.id) && ($0.time.map(day.contains) ?? true) }.prefix(Self.wobbleCap).compactMap { photo -> PlacingPin? in
            let recorded = store.photo(photo.id).flatMap { record -> GeoCoordinate? in
                guard let latitude = record.metadata.latitude, let longitude = record.metadata.longitude else { return nil }
                return (try? GeoCoordinate(latitude: latitude, longitude: longitude)).flatMap { $0.isNullIsland ? nil : $0 }
            }
            func pin(_ coordinate: GeoCoordinate, guessed: Bool, estimated: Bool = false) -> PlacingPin {
                let apart = recorded.map { GeoMath.distance($0, coordinate) > 5 } ?? false
                let end: RecallMapPlacingPin.HopEnd? = ends.isEmpty ? nil : ends.first == photo.id ? .start : .end
                return PlacingPin(moment: photo, coordinate: coordinate, guessed: guessed, estimated: estimated, recorded: apart ? recorded : nil, hopEnd: end)
            }
            if let spot = placing.placed[photo.id] { return pin(spot, guessed: false) }
            // Where the app worked the photo out stays an estimate on its pin too.
            if shownOnMap(photo), let shown = estimates[photo.id], !shown.isNullIsland { return pin(shown, guessed: false, estimated: true) }
            if shownOnMap(photo), let shown = moves.displayed(photo).coordinate, !shown.isNullIsland {
                return pin(shown, guessed: false, estimated: photo.locationBasis == .reviewedEstimate || photo.manualAnchor?.isEstimate == true)
            }
            return placing.starts[photo.id].map { pin($0, guessed: true) }
        }
    }
    /// Where the day map stands a photo in 옮기기 상태: on its own pin, or among the icons.
    private func placingPosition(of id: UUID) -> GeoCoordinate? {
        if let spot = store.mapPlacing.placed[id] { return spot }
        if let pin = placingPins.first(where: { $0.id == id }) { return pin.coordinate }
        return clusterPhotos.photos.first { $0.id == id }?.coordinate
    }
    /// The place `offset` points away from `coordinate` on this map, as it is shown now.
    private func moved(_ coordinate: GeoCoordinate, by offset: CGSize, proxy: MapProxy) -> GeoCoordinate? {
        guard let screen = proxy.convert(CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude), to: .local),
              let point = proxy.convert(CGPoint(x: screen.x + offset.width, y: screen.y + offset.height), from: .local) else { return nil }
        return try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude)
    }
    /// A chosen photo's pin let go of: the photo stands there (one undo step, then the time question).
    private func dropPinned(_ pin: PlacingPin, by translation: CGSize, proxy: MapProxy) {
        // The pin was drawn where the arrow keys had moved it so far: the drop takes that move in.
        let nudge = store.mapPlacing.nudge(for: [pin.id])
        guard let target = moved(pin.coordinate, by: CGSize(width: translation.width + nudge.width, height: translation.height + nudge.height), proxy: proxy) else { return }
        // A lit move's end photo moves without being chosen, so the move stays lit with its two pins.
        guard pin.hopEnd == nil else { store.movePhotosOnMap([pin.id: target], undoManager: undoManager); return }
        store.pickPhotosOnMap([pin.id]); store.selectedPhotoID = pin.id
        store.movePhotosOnMap([pin.id: target], undoManager: undoManager)
    }
    /// A photo icon let go of in 사진 위치 옮기기: every photo of it moves by the icon's own move.
    private func dropGroup(_ group: RecallPhotoCluster, by translation: CGSize, proxy: MapProxy) {
        let nudge = store.mapPlacing.nudge(for: group.photos.map(\.id))
        guard let target = moved(group.coordinate, by: CGSize(width: translation.width + nudge.width, height: translation.height + nudge.height), proxy: proxy) else { return }
        let photos = Dictionary(group.photos.compactMap { photo in photo.coordinate.map { (photo.id, $0) } }) { first, _ in first }
        store.pickPhotosOnMap(group.photos.map(\.id))
        store.movePhotosOnMap(RecallMapPlacing.moved(photos, from: group.coordinate, to: target), undoManager: undoManager)
    }
    /// A click on the day map in 옮기기 상태: on a pin or an icon, it is theirs (they pick themselves);
    /// elsewhere, the photos just picked are put there, and with none waiting, the mode ends.
    private func placingTap(at location: CGPoint, groups: [RecallPhotoCluster], pins: [PlacingPin], proxy: MapProxy) {
        func screen(_ coordinate: GeoCoordinate) -> CGPoint? {
            proxy.convert(CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude), to: .local)
        }
        let display = presentation.photoDisplay
        let onPin = pins.contains { pin in screen(pin.coordinate).map { hypot($0.x - location.x, $0.y - location.y) < RecallMapPlacingPin.diameter / 2 + 4 } ?? false }
        let onGroup = display != .hidden && store.mapPlacing.scope == .all && groups.contains { group in
            screen(group.coordinate).map { RecallPhotoMarkerArea.covers(location, markerAt: $0, thumbnails: display == .thumbnails,
                named: display == .thumbnails && placeName(group, in: photoPlaceNames) != nil) } ?? false
        }
        guard !onPin, !onGroup else { return }
        let placing = store.mapPlacing
        guard placing.armed, let first = placing.picked.first,
              let point = proxy.convert(location, from: .local),
              let target = try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) else {
            store.endMapPlacing(); return
        }
        // The picked photos keep their places around the first; one the map shows nowhere goes to the click.
        let positions = Dictionary(placing.picked.compactMap { id in placingPosition(of: id).map { (id, $0) } }) { first, _ in first }
        var places = placingPosition(of: first).map { RecallMapPlacing.moved(positions, from: $0, to: target) } ?? [:]
        for id in placing.picked where places[id] == nil { places[id] = target }
        store.movePhotosOnMap(places, undoManager: undoManager)
    }
    /// A click on the day map while a route is drawn: on a point, it becomes the selected one; on the
    /// start or end photo, its point is selected; on another photo icon, a point where the photo stands;
    /// anywhere else, a point there, after the selected one.
    private func drawingTap(at location: CGPoint, groups: [RecallPhotoCluster], proxy: MapProxy) {
        let drawing = store.routeDrawing
        guard let session = drawing.session, !drawing.isSaving else { return }
        func distance(_ coordinate: GeoCoordinate) -> CGFloat? {
            proxy.convert(CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude), to: .local)
                .map { hypot($0.x - location.x, $0.y - location.y) }
        }
        let vias = session.nodes.filter { $0.role == .via }.compactMap { node in distance(node.coordinate).map { (node, $0) } }
        if let (node, _) = vias.filter({ $0.1 < 10 }).min(by: { $0.1 < $1.1 }) { drawing.select(node.id); return }
        let photos = groups.compactMap { group in distance(group.coordinate).map { (group, $0) } }.filter { $0.1 < 16 }
        if let (group, _) = photos.min(by: { $0.1 < $1.1 }) {
            // The start or end photo itself: its point is selected, so the next click continues from there.
            if let node = session.nodes.first(where: { $0.role != .via && distance($0.coordinate).map { $0 < 16 } == true }),
               group.photos.contains(where: { $0.id == session.start.photoID || $0.id == session.end.photoID }) {
                drawing.select(node.id); return
            }
            // Another photo: a point where it stands ("I passed here").
            drawing.add(group.coordinate)
            return
        }
        guard let point = proxy.convert(location, from: .local),
              let coordinate = try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) else { return }
        drawing.add(coordinate)
    }
    /// Frames the stretch being drawn: its two photos, its points and the lines drawn between their times now.
    private func fitDrawing() {
        guard !overview, let session = store.routeDrawing.session, session.dayKey == day.id else { return }
        selectedGroup = nil; pointedHop = nil
        let points = session.nodes.map(\.coordinate) + spanParts(from: session.start.time, to: session.end.time).flatMap { $0 }
        presentation.fit(points, force: true)
    }
    /// Where the day map stands a photo's icon, for a drawing to start or end at.
    private func drawnPosition(of id: UUID) -> GeoCoordinate? {
        guard let photo = workspace.photos.first(where: { $0.photoID == id }), shownOnMap(photo) else { return nil }
        let moves = photoMoves
        return (standingEstimates(moves)[id] ?? moves.coordinate(of: photo)).flatMap { $0.isNullIsland ? nil : $0 }
    }
    private func notebookMatches(_ photos: [TripPhotoMoment]) -> [RecallNotebookPlaces.Entry] {
        guard !workspace.isHistorical, !workspace.isAnalysisStale else { return [] }
        return store.notebookPlaces.matching(photos.map(\.id), trip:workspace.revision.trip.id, days:includedDays ?? Set(days.map(\.id)))
    }
    private func fileLegTitle(_ leg: RoadFileMapSelection.Leg) -> String {
        let dayLabel = overview ? days.first { $0.contains(leg.start) }.map { String(localized: "\(String(describing: $0.number))일차 · ") } ?? "" : ""
        return dayLabel + RecallText.time(leg.start, zoneID: zoneID(at: leg.start), showsSeconds: true) + " · " + PlannedRouteText.distance(leg.meters)
    }
    private var mapDisplayMenu: some View {
        Menu {
            Picker("지도 배경", selection: $presentation.satellite) { Text("일반 지도").tag(false); Text("위성 지도").tag(true) }
            // The whole-trip map draws no photo dots: it offers the choices it shows.
            Picker("사진 표시", selection: Binding(get: { presentation.photoDisplay.shown(overview: overview) }, set: { presentation.photoDisplay = $0 })) {
                ForEach(RecallMapPhotoDisplay.offered(overview: overview), id: \.self) { Text($0.title).tag($0) }
            }
            if layers.contains(where: { $0.kind == .sampleTrace }) {
                Toggle("기록된 위치 트랙", isOn: $presentation.showsLocationSamples)
            }
            Picker("경로 지점", selection: $routePoints) {
                ForEach(RecallRoutePoints.allCases) { Text($0.title).tag($0) }
            }
            Toggle("이동 방향", isOn: $presentation.showsDirectionArrows)
            Toggle("연결한 장소·랜드마크",isOn:$presentation.showsPlaces)
            if overview {
                Divider()
                Picker("일차 표시", selection: $dayLabelMode) {
                    Text("마우스를 대면 일차 표시").tag(RecallMapHover.DayLabels.onHover)
                    Text("모든 일차 항상 표시").tag(RecallMapHover.DayLabels.always)
                }
                Button("표시할 일차 고르기…") { showsDayFilter=true }
                if includedDays != nil { Button("모든 일차 표시") { presentation.setIncludedDays(nil,tripID:workspace.revision.trip.id) } }
            }
        } label: { Label("지도 표시",systemImage:"slider.horizontal.3") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(overview ? "전체 지도 표시 설정":"하루 지도 표시 설정")
            .popover(isPresented:$showsDayFilter) {
                RecallMapDayFilterView(days:days,zoneID:workspace.revision.trip.timeZoneID,included:includedDays) {
                    presentation.setIncludedDays($0,tripID:workspace.revision.trip.id)
                }
            }
    }

    private func zoomButton(inward: Bool) -> some View {
        let title = inward ? String(localized: "한 단계 확대") : String(localized: "한 단계 축소")
        return Button(title, systemImage: inward ? "plus.magnifyingglass" : "minus.magnifyingglass") {
            if presentation.zoom(inward: inward) { logCameraRequest(inward ? "zoom-in" : "zoom-out") }
        }
        .help(title)
        .disabled(!presentation.canZoom)
    }
    private func clearRoadPreview() {
        roadPreviews.setVisible(false, day: day.id)
    }
    private func roadPreviewBar(_ result: RecallRoadPreviewStore.Result) -> some View {
        HStack(spacing: 8) {
            switch result {
            case .loading:
                ProgressView().controlSize(.small)
                Text("보관한 도로 자료에서 빠진 경로를 찾는 중…").lineLimit(1)
            case .failure(let message):
                Label(message, systemImage: "exclamationmark.circle").lineLimit(1).help(message)
            case .ready(let preview):
                if let preview {
                    let more = preview.hasMore
                    let visible = previewLines
                    let ambiguous = Dictionary(grouping: preview.lines, by: { $0.id.movement }).values.count { Set($0.map(\.mode)).count > 1 }
                    let detail = if preview.lines.isEmpty {
                        if !preview.spanning.isEmpty || preview.trial?.results.contains(where: { $0.candidate != nil }) == true {
                            String(localized: "여러 일차에 걸친 후보 · 전체 지도에서 확인")
                        } else {
                            more ? String(localized: "다음 도로 자료 확인 중…") : String(localized: "시험한 보관 자료에 가능한 후보 없음")
                        }
                    } else {
                        ambiguous > 0 ? String(localized: "복수 수단 가능 \(String(describing: ambiguous))구간") : String(localized: "\(String(describing: temporaryModeCounts(preview.lines))) 후보 · 실제 이동 미확인")
                    }
                    let partial = preview.lines.count { $0.id.portion != nil }
                    Label(partial == 0 ? detail : String(localized: "\(String(describing: detail)) · 일부 경로 \(String(describing: partial))개"), systemImage: "road.lanes").lineLimit(1).help(detail)
                        .accessibilityValue(detail)
                    if more { ProgressView().controlSize(.small).help("남은 구간을 확인하는 중입니다.") }
                    if Set(preview.lines.map(\.mode)).count > 1 || roadPreviews.displayMode(for: day.id) != nil {
                        Picker("표시할 수단", selection: Binding(get: { roadPreviews.displayMode(for: day.id) },
                            set: { roadPreviews.display($0, for: day.id) })) {
                            Text("모든 후보").tag(nil as RoadMode?)
                            ForEach(RoadMode.allCases.filter { mode in preview.lines.contains { $0.mode == mode } || roadPreviews.displayMode(for: day.id) == mode }, id: \.self) { mode in
                                Text("\(PlannedRouteText.mode(mode))만").tag(Optional(mode))
                            }
                        }.labelsHidden().fixedSize().help("이날 두 지도에 표시할 경로만 바꿉니다. 실제 이동 수단으로 저장하지 않습니다.")
                    }
                    if !visible.isEmpty {
                        Button("후보에 맞추기") {
                            presentation.fit(visible.flatMap(\.geometry), force: true)
                        }.fixedSize()
                    }
                } else {
                    Text("보관한 도로 자료로 다시 시험할 구간이 없습니다.").lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button("도로 미리보기 닫기", systemImage: "xmark", action: clearRoadPreview).labelStyle(.iconOnly)
        }
        .font(ArchiveFont.caption)
        .padding(6)
        .background(.quaternary, in: .rect(cornerRadius: 6))
    }
    /// Whether any line is on the map; the legend stays beside the status whenever one is, also
    /// while routes are checked.
    private func drawsMapLines(links: [ConnectorLine]) -> Bool {
        !layers.isEmpty || !links.isEmpty || !inferredRailLines.isEmpty || hasVisibleTrial
    }
    /// One status line.
    @ViewBuilder private func mapStatus(drawsLines: Bool) -> some View {
        if store.recallOpening == .checkingRoutes || store.recallOpening == .opening {
            Label("경로 후보 확인 중…", systemImage: "clock")
        } else if case .failed = store.recallOpening {
            Label("경로 후보 확인 중단", systemImage: "exclamationmark.circle")
        } else if let roadScope, store.rememberedRoadMaps.loadingScope == roadScope {
            Label("기억한 도로 지도로 경로 계산 중…", systemImage: "clock")
        } else if !hasVisibleTrial && (overview ? allCoordinates : selectedCoordinates).isEmpty {
            Text("위치 근거 없음")
        } else if !drawsLines {
            Text(layers.contains(where: { $0.kind == .sampleTrace }) ? String(localized: "위치 기록 표시 중") : String(localized: "저장된 경로 없음"))
        }
    }

    /// Whether a line now on the map was computed from OpenStreetMap data, which must be credited.
    private var drawsOpenStreetMapLines: Bool {
        func credited(_ text: String?) -> Bool { text.map { $0.localizedCaseInsensitiveContains("openstreetmap") || $0.hasPrefix("OSM") } ?? false }
        return !inferredRailLines.isEmpty || !previewLines.isEmpty || !fileLegs.isEmpty || windowRail != nil
            || onlineLines.contains { $0.provider == .openStreetMap }
            // A route being drawn follows the stored OpenStreetMap roads, the only roads it is drawn along.
            || (!overview && store.routeDrawing.isActive)
            || renderedLayers.contains { credited($0.layer.attribution) || credited($0.layer.licenseURL) || credited($0.layer.roadSourceTitle) }
    }

    private func temporaryModeCounts(_ lines: [RecallDayRoadPreview.Line]) -> String {
        let counts = Dictionary(grouping: lines, by: \.mode)
        return RoadMode.allCases.compactMap { mode in
            counts[mode].map { String(localized: "\(String(describing: PlannedRouteText.mode(mode))) \(String(describing: $0.count))개") }
        }.joined(separator: " · ")
    }
    private var displayedUnknownCount: Int {
        guard let map else { return 0 }
        return overview && includedDays == nil ? map.unknownPartCount : map.unknownCount(in: scope)
    }

    private var hasVisibleTrial: Bool {
        !fileLegs.isEmpty || !previewLines.isEmpty || windowRail != nil || excursion != nil || !onlineLines.isEmpty
    }

    private func legendItem(_ title: String, _ style: StrokeStyle, faint: Bool = false) -> some View {
        HStack(spacing: 4) {
            RecallHopLook.swatch(style, faint: faint, width: 26)
            Text(title)
        }
    }
    static let legendHelp = String(localized: "실선 확인 · 짧은 점선 추정 · 흐린 점선 미확인\n실선은 기록된 위치 트랙과 직접 확인한 구간, 짧은 점선은 사진 순서·길찾기·열차·비행기로 앱이 추정한 구간, 흐린 점선은 근거가 없어 이어만 둔 구간입니다. 색은 일차를 나타내고, 회색은 여러 날에 걸친 경로입니다.")
    private var renderedLayers: [RenderedLayer] {
        let playback = !overview && presentation.timeFilter
        let points = playback ? Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) }) : [:]
        // Sample connections are optional evidence, beneath network geometry rather than a route fallback.
        let visible = withoutReplacedGuesses(layers).filter { $0.kind != .sampleTrace || presentation.showsLocationSamples }
        let ordered = visible.filter { $0.kind == .sampleTrace } + visible.filter { $0.kind != .sampleTrace }
        let tolerance = lineTolerance
        let shownDay = day.id
        func playsBack(_ layer: RecallMapLayer) -> Bool { playback && (layer.dayKey == nil || layer.dayKey == shownDay) }
        // Looking back by time, the shown day's lines up to the moment reached are worked out side by
        // side (`playbackLines`) and taken in their order below.
        var played = playback ? Self.playbackLines(ordered.filter(playsBack), asOf: Date(timeIntervalSince1970: presentation.cursorSeconds),
            observations: points)[...] : []
        // The other lines' points, made side by side where they are not kept (`mapLines`), in order.
        let requests = ordered.filter { !playsBack($0) }.flatMap { layer in
            layer.mapLineParts.enumerated().map { (key: "\(layer.id):part:\($0.offset)", geometry: $0.element) }
        }
        var lines = presentation.mapLines(requests, generation: store.recallMapGeneration, tolerance: tolerance)[...]
        return ordered.flatMap { layer -> [RenderedLayer] in
            if !playsBack(layer) {
                return layer.mapLineParts.enumerated().map { i, geometry in
                    RenderedLayer(part: i, geometry: geometry, layer: layer, points: lines.removeFirst())
                }
            }
            guard let line = played.removeFirst() else { return [] }
            return [RenderedLayer(part: 0, geometry: line.geometry, layer: layer, points: line.points)]
        }
    }
    /// Each layer's line up to `asOf` (`RecallMapPlayback`) with the points the map draws it with, or
    /// nil where nothing of it is drawn yet. The layers read nothing of one another: side by side in
    /// runs, in their order. Fewer than 16 recorded tracks stay on the main thread, where a long track's
    /// records are checked in runs side by side (`RecallMapPlayback`).
    nonisolated static func playbackLines(_ layers: [RecallMapLayer], asOf: Date, observations: [UUID: TrackObservation],
        width: Int = RoutingTuning.workers, minimum: Int = 16) -> [(geometry: [GeoCoordinate], points: [CLLocationCoordinate2D])?] {
        // Only a recorded track has a line by time (`RecallMapPlayback`): the others are nil at once, and
        // only the tracks are counted towards working side by side.
        let traced = layers.indices.filter { layers[$0].kind == .sampleTrace }
        // Tracks worked on side by side each check their own vertices one after another; a few tracks on
        // this thread check a long one's vertices in runs side by side instead.
        let each = traced.count > max(minimum, traced.count / (max(1, width) * 4) + 1) ? 1 : width
        let made = flatMapInRuns(traced, minimum: minimum, width: width) { index -> [(geometry: [GeoCoordinate], points: [CLLocationCoordinate2D])?] in
            guard let geometry = RecallMapPlayback.geometry(for: layers[index], asOf: asOf, observations: observations, width: each),
                  geometry.count >= 2 else { return [nil] }
            return [(geometry, RecallMapPresentation.mapLine(geometry))]
        }
        var lines = [(geometry: [GeoCoordinate], points: [CLLocationCoordinate2D])?](repeating: nil, count: layers.count)
        for (index, line) in zip(traced, made) { lines[index] = line }
        return lines
    }
    /// Every drawn line with the mode it stands for, joined into runs of one mode. A stored route takes
    /// its saved mode; a link between photos or an unknown gap has none. A short one (the join from a
    /// hop's end to the photo taken there) carries the run on; a longer one ends it.
    /// Made once per change of the drawn lines, with each run's label and the run each line belongs to.
    private func buildModeRuns(_ lines: [ConnectorLine], rendered: [RenderedLayer]) -> ModeRuns {
        // A 기타 move's line says the name the owner gave it, and is a run of its own.
        var others: [String: String] = [:]
        for line in lines where line.mode == .unknown {
            guard let movement = line.pieces.first?.movementID, let name = store.ownerHopName(movementID: movement, request: nil) else { continue }
            others[line.id] = name
        }
        let segments = lines.map { RecallModeSegment(id: $0.id, mode: $0.mode, dayKey: $0.dayKey, start: $0.start, end: $0.end, geometry: $0.geometry,
                ownerNamed: others[$0.id] != nil) }
            + rendered.filter { $0.layer.kind != .sampleTrace }.map {
                RecallModeSegment(id: $0.id, mode: travelMode($0.layer), dayKey: $0.layer.dayKey, start: $0.layer.start, end: $0.layer.end, geometry: $0.geometry)
            }
        var hasher = Hasher()
        for segment in segments {
            hasher.combine(segment.id); hasher.combine(segment.mode); hasher.combine(RecallMapPresentation.fingerprint(segment.geometry))
        }
        var named = Dictionary(lines.compactMap { line in line.detail.map { (line.id, $0) } }, uniquingKeysWith: { first, _ in first })
        for line in lines { hasher.combine(line.detail) }
        for (id, name) in others.sorted(by: { $0.key < $1.key }) { named[id] = name; hasher.combine(id); hasher.combine(name) }
        hasher.combine(store.recallAirportCatalog?.sourceDigest)
        // A drive the place store named a bus ride says its line and stops: the first label for its
        // move or its road route, looked up once per label rather than once per line and label.
        let labels = store.recallTransitLabels
        var byMovement: [UUID: Int] = [:], byProposal: [UUID: Int] = [:]
        for (index, label) in labels.enumerated() {
            if byMovement[label.movementID] == nil { byMovement[label.movementID] = index }
            if byProposal[label.proposalID] == nil { byProposal[label.proposalID] = index }
        }
        for item in rendered where item.layer.roadMode == .driving {
            let found = [item.layer.movementID.flatMap { byMovement[$0] }, item.layer.roadProposalID.flatMap { byProposal[$0] }].compactMap { $0 }.min()
            guard let found else { continue }
            let bus = labels[found].label.text
            named[item.id] = bus; hasher.combine(bus)
        }
        return presentation.cached("mode-runs:\(hasher.finalize())", generation: store.recallMapGeneration) {
            let runs = RecallMapBuilder.modeRuns(segments)
            var details: [String: String] = [:], runOfLine: [String: String] = [:]
            for run in runs {
                var seen = Set<String>()
                // A flight says the codes of the airports at its two ends: "항공 · AAA → BBB · 09:10–13:40".
                let flown = run.mode == .flight ? store.flightAirports(from: run.first, to: run.last).map { [($0.from.iata ?? $0.from.displayName) + " → " + ($0.to.iata ?? $0.to.displayName)] } : nil
                let rides = (flown ?? []) + run.segmentIDs.compactMap { named[$0] }.filter { seen.insert($0).inserted }
                details[run.id] = modeRunDetail(run, rides: rides)
                for line in run.segmentIDs where runOfLine[line] == nil { runOfLine[line] = run.id }
            }
            return ModeRuns(runs: runs, byID: Dictionary(runs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                details: details, runOfLine: runOfLine, others: Set(others.keys))
        }
    }
    private struct ModeRuns {
        let runs: [RecallModeRun]
        let byID: [String: RecallModeRun]
        let details: [String: String]
        let runOfLine: [String: String]
        /// The lines of 기타 moves (`RecallOtherMode`), which keep their `.unknown` mode.
        let others: Set<String>
        func info(_ line: String) -> (id: String, detail: String)? {
            guard let run = runOfLine[line], let detail = details[run] else { return nil }
            return (run, detail)
        }
    }
    private func travelMode(_ layer: RecallMapLayer) -> TravelMode? { layer.travelMode }
    /// "차량 · 14:02–14:40 · 23 km", with a train or bus ride's line "철도 · 1호선 동문 → 서문 · 14:02–14:25 · 9 km";
    /// the whole-trip map names the day first.
    private func modeRunDetail(_ run: RecallModeRun, rides: [String]) -> String {
        let zone = zoneID(at: run.start)
        // A 기타 run says the owner's name in place of a mode.
        let head = run.mode == .unknown && !rides.isEmpty ? [rides.joined(separator: ", ")]
            : [RecallStageText.mode(run.mode)] + (rides.isEmpty ? [] : [rides.joined(separator: ", ")])
        let text = "\(head.joined(separator: " · ")) · \(RecallText.time(run.start, zoneID: zone))–\(RecallText.time(run.end, zoneID: zoneID(at: run.end))) · \(RecallStageText.distance(run.meters))"
        guard overview, let day = number(run.dayKey) else { return text }
        return String(localized: "\(String(describing: day))일차 · \(String(describing: text))")
    }
    private func routeTitle(_ layer: RecallMapLayer) -> String {
        let title = ArchiveText.routeTitle(layer.title)
        guard let raw = layer.transportMode else { return title }
        let separator = " · "
        let prefix = raw + separator
        let name = layer.title.hasPrefix(prefix) ? String(layer.title.dropFirst(prefix.count)) : title
        if let transit = TransitMode(rawValue: raw), transit != .unknown {
            return ArchiveText.transitMode(transit) + separator + name
        }
        let mode = raw == "flight" ? TravelMode.flight : TravelMode(rawValue: raw)
        guard let mode, mode != .unknown else { return title }
        return RecallStageText.mode(mode) + separator + name
    }
    private func routeAccessibilityTitle(_ layer: RecallMapLayer) -> String {
        let start = ArchiveTime.local(layer.start, zoneID: zoneID(at: layer.start))
        let mode = layer.manualMode.map { " · \(RecallStageText.mode($0))" } ?? ""
        return String(localized: "동선 상세 · \(String(describing: routeTitle(layer)))\(String(describing: mode)) · \(String(describing: start))")
    }
    // MARK: Place search

    /// Searches for what is typed: the place store, then the trip's own places, then Apple while this
    /// trip may send to it; ranked by the match, by closeness to the view and the trip, and by renown.
    private func searchPlaces() {
        guard showsSearch else { return }
        let key = "\(workspace.revision.id):\(store.recallMapGeneration):\(placeGroupsKey ?? "-"):\(placeGroups.count)"
        let pins = placeGroupsKey == placeRequestID ? placeGroups : []
        mapSearch.useTrip(key: key) { RecallMapSearchTrip.make(key: key, store: store, workspace: workspace, pins: pins) }
        let region = presentation.reportedRegion
        let center = region.flatMap { try? GeoCoordinate(latitude: $0.center.latitude, longitude: $0.center.longitude) }
        let span = region.map { max($0.span.latitudeDelta * 111_320, $0.span.longitudeDelta * 111_320 * cos($0.center.latitude * .pi / 180)) }
        let context = PlaceSearchContext(viewCenter: center, viewSpanMetres: span, tripPoints: mapSearch.trip.samplePoints)
        mapSearch.run(store.placeSearch(tripPlaces: mapSearch.trip.places, region: region), context: context)
    }
    /// Shows the chosen place: its footprint fills the map, or the area around it, under a marker. While
    /// one photo is moved on this map (옮기기 상태), the photo goes there too, and stands in the marker's place.
    private func chooseSearchResult(_ result: PlaceSearchResult) {
        let place = result.place
        if let bounds = place.bounds, bounds.radiusMetres > 60 {
            presentation.fit(bounds.corners + [place.coordinate], force: true, margin: 1.5)
        } else {
            presentation.fitArea(around: place.coordinate, radius: place.cameraRadiusMetres)
        }
        if !overview, store.placeFromSearch(place, undoManager: undoManager) { mapSearch.clear() } else { mapSearch.choose(result) }
    }
    /// 이 근처 사진 보기: the trip's photos in or near the place are picked, and the first of them shown in the itinerary.
    private func showSearchPhotos(_ result: PlaceSearchResult) {
        let ids = mapSearch.trip.nearbyPhotos(result.place)
        guard let first = ids.first else { return }
        if mapSearch.chosen?.id != result.id { chooseSearchResult(result) }
        store.itinerary.picked = Set(ids)
        if overview, let time = workspace.photos.first(where: { $0.photoID == first })?.time, !day.contains(time),
           let target = days.first(where: { $0.contains(time) }) { selectDay(target) }
        store.showPhotoInItinerary(first)
    }

    private var mapActions: some View {
        HStack {
            if overview {
                Button("여행 전체 맞추기", systemImage: "arrow.up.left.and.arrow.down.right") {
                    presentation.fitScope(allCoordinates, force: false, margin: Self.buttonFitMargin)
                }.disabled(allCoordinates.isEmpty)
            } else {
                Button("이날 전체 맞추기", systemImage: "arrow.up.left.and.arrow.down.right") {
                    presentation.fitScope(dayFrameCoordinates, force: false, margin: Self.buttonFitMargin)
                }.disabled(selectedCoordinates.isEmpty)
            }
        }
    }
}

private struct ConnectorLine: Identifiable {
    let id: String
    let kind: RecallConnector.Kind
    /// The transport mode the line stands for, when known (a road-matched hop, a train ride, a flight).
    var mode: TravelMode? = nil
    let dayNumber: Int?
    let dayKey: String?
    let start: Date
    let end: Date
    /// Every point of the line; the drawn points may be simplified for the whole-trip map.
    let geometry: [GeoCoordinate]
    /// What the map draws, as points so that an unchanged line keeps its overlay.
    let points: [CLLocationCoordinate2D]
    /// The line a train ride took and its stations ("1호선 동문 → 서문"), for its run's label.
    var detail: String? = nil
    /// What the line was joined from, each with its own time and move: the links between photos, the
    /// roads and the train rides. Their geometry is the line's before it was laid in lanes.
    var pieces: [RecallLinePiece] = []
}

/// Follows the selected photo for the map it is attached to. The selection is read in this
/// modifier's own body, so choosing a photo does not evaluate the map's content again: on a long trip
/// that hands MapKit every line anew and holds the window for a moment on each click.
private struct RecallSelectedPhotoFollower: ViewModifier {
    let store: ArchiveStore
    let follow: (UUID?) -> Void
    func body(content: Content) -> some View {
        content.onChange(of: store.selectedPhotoID) { _, next in follow(next) }
    }
}

/// A stretch asked for from the itinerary, drawn once on top and faded out.
/// The request a trip map's marks were last laid out for, and the photo grid they were grouped with.
/// A plain object: the map is drawn from the marks, not from this, so writing it redraws nothing.
@MainActor private final class RecallMapMarksLedger {
    var request = RecallMapMarksRequest()
    var cells = RecallMapClusterRequest.Cells()
    /// The day whose marks were last laid out from its final lines (`layOutMarks`).
    var finishedDay: String?
    /// The last few layouts, whole, by the request they were made for: the days and cameras the owner
    /// stepped through, shown again at once when stepping back.
    private var kept: [(request: RecallMapMarksRequest, marks: Kept)] = []
    struct Kept { let groups: [RecallPhotoMapGroup]; let groupsKey: String?; let arrows: [RecallMapDirectionRequest.Arrow]; let cells: RecallMapClusterRequest.Cells }
    static let keptLayouts = 8

    func remembered(_ request: RecallMapMarksRequest) -> Kept? {
        guard let index = kept.firstIndex(where: { $0.request == request }) else { return nil }
        let entry = kept.remove(at: index)
        kept.append(entry)
        return entry.marks
    }
    func remember(_ request: RecallMapMarksRequest, groups: [RecallPhotoMapGroup], groupsKey: String?, arrows: [RecallMapDirectionRequest.Arrow]) {
        kept.removeAll { $0.request == request }
        kept.append((request, Kept(groups: groups, groupsKey: groupsKey, arrows: arrows, cells: cells)))
        if kept.count > Self.keptLayouts { kept.removeFirst(kept.count - Self.keptLayouts) }
    }
}

/// Lays out a trip map's marks whenever the request for them changes: the camera has settled on
/// other steps, or the photos and lines have changed. It alone follows a camera that has settled but
/// is not shown yet, so the map itself is not redrawn until that camera's marks are ready.
private struct RecallMapMarksLayout: View {
    let presentation: RecallMapPresentation
    /// While the split view is being resized nothing is laid out; the marks on the map stay.
    let paused: Bool
    let request: (RecallMapProjection?) -> RecallMapMarksRequest
    let layOut: @MainActor (RecallMapMarksRequest) async -> Void
    @State private var ask = RecallMapMarksAsk()

    var body: some View {
        let asked = paused ? nil : request(presentation.settlingProjection)
        // Every drawing hands over what it asks for, and a new request starts its layout there, so a
        // change SwiftUI would drop within a frame is still laid out.
        ask.ask(asked, layOut: layOut)
        return Color.clear
            .onAppear { ask.ask(asked, layOut: layOut) }
            .onDisappear { ask.stop() }
    }
}

/// Calls `changed` when the lines drawn between times may have changed: the trip's map data or the
/// route lookups' results.
private struct RecallDrawnLinesWatch: View {
    let store: ArchiveStore
    let changed: () -> Void
    var body: some View {
        Color.clear.onChange(of: "\(store.recallMapGeneration):\(store.appleRecallDirections.hopRevision)") { changed() }
    }
}

private struct SpanGlow: Equatable {
    let token: UUID
    /// The day map it was asked on; another day's map does not show it.
    let dayID: String
    /// The stretch of time it stands for, so it can follow the lines as they change.
    let start: Date
    let end: Date
    var parts: [[GeoCoordinate]]
    let dayNumber: Int?
    var strength = 1.0
}

private struct RenderedLayer: Identifiable {
    var id: String { "\(layer.id):part:\(part)" }
    let part: Int
    let geometry: [GeoCoordinate]
    var first: GeoCoordinate? { geometry.first }
    let layer: RecallMapLayer
    let points: [CLLocationCoordinate2D]
}

/// A direction mark drawn as the way its part was travelled: the mode's icon, upright, in a small
/// circle of the day's color. The arrows on either side of it along the line show which way it went.
private struct RecallDirectionModeMark: View {
    let symbol: String
    let color: Color
    let pose: (rotation: Double, mirrored: Bool)
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .scaleEffect(x: pose.mirrored ? -1 : 1, y: 1)
            .rotationEffect(.degrees(pose.rotation))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(color, in: .circle)
            .overlay { Circle().stroke(.background, lineWidth: 1.5) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Which map answers the itinerary's requests to look at something up close (a photo, a place, a
/// stretch of time). With the day map on screen only the day map does, and the whole-trip map keeps
/// the whole trip; the whole-trip map shown alone does, and goes back once another day is chosen.
enum RecallMapFocusRule {
    /// `mapMode` is the arrangement in force: "overview" (전체 지도), "day" (하루 지도) or "both" (함께 보기).
    static func follows(overview: Bool, mapMode: String) -> Bool {
        !overview || mapMode == "overview"
    }
    /// The whole-trip map held on a look at `heldFor`'s day goes back to its view when the day becomes
    /// another; a look that itself chose the new day stays.
    static func returnsOnDayChange(heldFor: String?, to dayID: String) -> Bool {
        heldFor.map { $0 != dayID } ?? false
    }
}

/// A short bar across the line where the hovered run of one mode starts or ends.
private struct RecallModeRunTick: View {
    let color: Color
    /// The line's direction on screen, in degrees clockwise from up.
    let angle: Double
    var body: some View {
        Capsule().fill(color)
            .overlay { Capsule().stroke(.background, lineWidth: 0.8) }
            .frame(width: 3, height: 12)
            .rotationEffect(.degrees(angle + 90))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
