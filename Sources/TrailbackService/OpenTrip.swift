import Foundation
import JourneyCore

/// One open trip as the screen reads it: its days, where its photos stand and its map, worked out once
/// when it is opened, with the same core rules the Mac app's map uses.
struct OpenTrip: Sendable {
    /// The lines photo icons follow the turns of, by day: `photoGroups` asks for them at every pan and zoom, and drawing
    /// the whole map for them each time cost 1.5 s on a 20,000-photo trip.
    final class TurnLineCache: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: [[GeoCoordinate]]] = [:]
        func store(_ key: String, _ lines: [[GeoCoordinate]]) { lock.lock(); stored[key] = lines; lock.unlock() }
        func lines(_ key: String, make: () -> [[GeoCoordinate]]) -> [[GeoCoordinate]] {
            lock.lock(); let found = stored[key]; lock.unlock()
            if let found { return found }
            let made = make()
            lock.lock(); stored[key] = made; lock.unlock()
            return made
        }
    }
    let turnLineCache = TurnLineCache()
    /// The photos that can say where the traveller was (`OffRoutePhotoSuggestion.witnesses`), made once for the first off-route photo.
    final class WitnessCache: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [(id: UUID, fix: OffRoutePhotoSuggestion.Fix)]?
        func witnesses(make: () -> [(id: UUID, fix: OffRoutePhotoSuggestion.Fix)]) -> [(id: UUID, fix: OffRoutePhotoSuggestion.Fix)] {
            lock.lock(); let found = stored; lock.unlock()
            if let found { return found }
            let made = make()
            lock.lock(); stored = made; lock.unlock()
            return made
        }
    }
    let witnessCache = WitnessCache()
    /// The links made for a set of covers. Days that share their covers (most do) share the links, so a day switch
    /// does not rebuild them from every photo of the trip; the open trip is rebuilt on each edit.
    final class ConnectorCache: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int: [RecallConnector]] = [:]
        func connectors(_ key: Int, make: () -> [RecallConnector]) -> [RecallConnector] {
            lock.lock(); let found = stored[key]; lock.unlock()
            if let found { return found }
            let made = make()
            lock.lock(); stored[key] = made; lock.unlock()
            return made
        }
    }
    let connectorCache = ConnectorCache()
    /// The trip's photos by id and the stated error of each photo's reading, made once for the first bundle that asks (a map's
    /// groups ask once per bundle, over 20,000 photos each).
    final class PhotoLookup: @unchecked Sendable {
        private let lock = NSLock()
        private var byID: [UUID: TripPhotoMoment]?, accuracy: [UUID: Double]?
        func photos(_ make: () -> [UUID: TripPhotoMoment]) -> [UUID: TripPhotoMoment] {
            lock.lock(); defer { lock.unlock() }
            if let byID { return byID }
            let made = make(); byID = made; return made
        }
        func accuracies(_ make: () -> [UUID: Double]) -> [UUID: Double] {
            lock.lock(); defer { lock.unlock() }
            if let accuracy { return accuracy }
            let made = make(); accuracy = made; return made
        }
    }
    let photoLookup = PhotoLookup()
    let presentation: RecallPresentation
    let days: [TripRecallDay]
    let warnings: [String]
    let placements: TripPhotoPlacements
    /// Photos whose own position the owner kept (`.recorded`) or whose estimate they confirmed.
    let pinned: Set<UUID>
    /// The owner's decisions about photos the app moved or set aside (`ArchiveStore.photoPlacementChoices`).
    let choices: [UUID: PhotoPlacementChoice.Choice]
    /// The trip's 임시 보관함: photos held off the map (`ArchiveStore.trayPhotoIDs`).
    let tray: Set<UUID>
    let estimatedByApp: Set<UUID>
    let fixes: [PhotoFixFusion.Fix]
    let tickets: [FlightTicketLeg]
    let airports: FlightAirports?
    /// The bundled airports and the trip's offline ones together (`ArchiveStore.recallAirportCatalog`).
    let airportCatalog: AirportCatalog?
    let flights: [DateInterval]
    let rides: [DateInterval]
    let ground: [DateInterval]
    /// Train rides inferred for the analysis on screen (`LibrarySession.recallRailLines`), as the Mac app loads them.
    let railLines: [RecallRailLine]
    /// The bus line the place store named for each road hop of the analysis on screen (`ArchiveStore.recallTransitLabels`).
    let transitLabels: [RecallTransitLabel]
    /// Photos a drawn road stands on the way travelled instead of where they were recorded (`RecallMovedPhotos`), by photo.
    let roadMoves: [UUID: RoadPositionAdjustment]
    /// Photos taken in the air with no position of their own, stood on the flight line the map draws (`standingEstimates`): the icons stand there, the links pass the placed estimate.
    var onFlightLine: [UUID: GeoCoordinate] = [:]
    /// Set on a quick open: the lines and the standing estimates are still being drawn, and a second pass with this token replaces it.
    var refineToken: UUID?
    /// The lines drawn for hops without asking anyone (trains, flights, ferries, 기타 moves), as the Mac app's
    /// worker draws them (`RecallLocalLines.draw`), before a map picks the ones it shows.
    let localLines: [RecallLocalLine]
    /// The hops those lines were drawn for, by request id: a joined flight passes through their readings.
    let requests: [String: RecallOnlineRoadPlan.Request]
    /// The trip's counts as the Mac app's heading and day strip show them (`TripStatistics(workspace:)`).
    let statistics: TripStatistics
    /// The days with something the owner wrote (`JournalSnapshot.writtenDays`): the day strip's dot.
    var journalDays: Set<String>
    /// Photo → the day the owner put it in (`PhotoDayPlacements.valid`).
    let dayPlacements: [UUID: String]
    /// Photos the owner hid from the itinerary as off the route.
    let hidden: Set<UUID>
    /// The landmarks the trip's photos were taken at, with the owner's answers.
    let landmarks: RecallLandmarkVisitSet?
    /// The library's reviews of the trips' moves, as read when the trip was opened.
    let reviews: [TripReviewRevision]
    /// The airports the trip's photos were taken at (`RecallTripAirports`), as the itinerary names its groups.
    let tripAirports: RecallTripAirports
    /// The flights the airports' clock comparisons found (`ArchiveStore.recallAirLegs`), for the airport stops on the map.
    let airLegs: [RecallAirLegCandidate]
    /// The names the place data gave the library's spots (`LibrarySession.offlinePlaceNames`).
    let areaNames: [String: OfflinePlaceNameSet.Entry]
    /// The plan's requests in its own order, when the plan is the analysis's (`AppleRecallDirections.plan`).
    let plannedRequests: [RecallOnlineRoadPlan.Request]
    /// The moves the plan left out and why, the itinerary's "?" (`RecallOnlineRoadPlan.unrouted`), by move.
    let unrouted: [UUID: RecallOnlineRoadPlan.Unrouted]
    /// The moves the owner cut into stages (`ArchiveStore.recallRoutePartitions`): they have their stages' rows.
    let partitioned: Set<UUID>
    /// The reviews of the analysis's moves, by move (`ArchiveStore.itineraryReviews`).
    let reviewsByMove: [UUID: [TripReviewRevision]]
    /// The routes the owner drew, as the itinerary reads them (`ArchiveStore.ownerRouteLines`).
    let ownerRoutes: [RecallDrawnRoute]

    var workspace: TripWorkspace { presentation.workspace }

    static func load(tripID: UUID, session: LibrarySession, snapshot: LibrarySnapshot, timeZones: WorldTimeZoneIndex?,
                     airports bundled: AirportCatalog?, deferLines: Bool = false) async throws -> OpenTrip {
        // A load nobody waits for any more (another trip was opened) stops at the next step: every step takes the session from the trip on screen.
        var trace = PhaseTrace("trip.open")
        let inner = PhaseTrace("presentation")
        let box = TraceBox(inner)
        let presentation = try await session.recallPresentation(tripID: tripID, phase: { box.step($0) })
        trace.step("presentation")
        try Task.checkCancellation()
        let workspace = presentation.workspace
        let reviews = snapshot.trips.reviews

        // The reads the Mac app makes before it places the photos (ArchiveStore+Placement).
        var modes = PhotoFixFusion.FlightModes(workspace: workspace, reviews: reviews)
        let choices = (try? await session.photoPlacementChoices(tripID: tripID)) ?? [:]
        trace.step("placement choices")
        try Task.checkCancellation()
        if let flights = try? await session.flightEvidence(tripID: tripID) {
            modes.cabin = flights.cabin; modes.seen = flights.seen; modes.scenes = flights.scenes
            modes.landings = flights.landings; modes.tickets = flights.tickets
        }
        trace.step("flight evidence")
        try Task.checkCancellation()
        modes.namedPlaces = (try? await session.signPlacements(tripID: tripID)) ?? [:]
        trace.step("sign placements")
        try Task.checkCancellation()
        let held = Set((try? await session.trayPhotoIDs(tripID: tripID)) ?? [])
        trace.step("tray")
        let shared = (try? await session.sharedPhotoPlacements(tripID: tripID)) ?? [:]
        trace.step("shared placements")
        try Task.checkCancellation()
        let trusted = Set(choices.filter { $0.value == .recorded }.keys)
        let confirmed = Set(choices.filter { $0.value == .confirmed }.keys)
        let records = snapshot.metadataByID
        let moments = workspace.photos
        let flightModes = modes
        let placements = await Task.detached(priority: .userInitiated) {
            await TripPhotoPlacements.compute(moments: moments, records: records, trusted: trusted, held: held, shared: shared, modes: flightModes)
        }.value

        trace.step("reads+placements")
        try Task.checkCancellation()
        var warnings = presentation.map.map.warnings
        let days: [TripRecallDay]
        if let timeZones {
            let chronology = try TripTravelChronology.build(workspace: workspace, index: timeZones,
                                                            inferred: placements.inferredPlaces(photos: moments))
            days = chronology.days
            warnings += chronology.warnings
        } else {
            days = try TripRecallDay.days(for: workspace.revision.trip)
        }

        var airports: FlightAirports? = nil
        var airportCatalog: AirportCatalog? = nil
        if let bundled {
            let set = try? await session.offlineAirportSet(tripID: tripID)
            airportCatalog = bundled.merging(set ?? nil)
            airports = airportCatalog?.flightAirports
        }
        trace.step("days+airports")
        try Task.checkCancellation()
        let fixes = moments.compactMap { photo -> PhotoFixFusion.Fix? in
            guard photo.locationBasis == .embedded, let time = photo.time, let coordinate = photo.coordinate else { return nil }
            return .init(id: photo.id, time: time, coordinate: coordinate, camera: records[photo.id]?.camera ?? "",
                         accuracyMeters: records[photo.id]?.horizontalPositioningErrorMeters)
        }
        // The train rides and the lines drawn here, read as the Mac app reads them (ArchiveStore.loadRecallRailLines,
        // AppleRecallDirections.activate): only for the analysis on screen, never for a stale or historical one.
        var railLines: [RecallRailLine] = []
        var transitLabels: [RecallTransitLabel] = []
        var localLines: [RecallLocalLine] = []
        var requests: [String: RecallOnlineRoadPlan.Request] = [:]
        var plannedRequests: [RecallOnlineRoadPlan.Request] = []
        var unrouted: [UUID: RecallOnlineRoadPlan.Unrouted] = [:]
        if let analysis = workspace.analysis, !workspace.isAnalysisStale {
            railLines = ((try? await session.recallRailLines(tripID: tripID)) ?? []).filter { $0.analysisID == analysis.id }
            trace.step("rail lines")
            transitLabels = ((try? await session.recallTransitLabels(tripID: tripID)) ?? []).filter { $0.analysisID == analysis.id }
            trace.step("transit labels")
            if !workspace.isHistorical, let plan = try? await session.prepareOnlineRecallRoadRouting(tripID: tripID),
               plan.tripRevisionID == workspace.revision.id, plan.analysisID == analysis.id {
                requests = Dictionary(plan.requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                plannedRequests = plan.requests
                unrouted = Dictionary(plan.unrouted.map { ($0.movementID, $0) }, uniquingKeysWith: { first, _ in first })
                trace.step("road plan (\(plan.requests.count) requests, \(RoadRouteProposalTrace.roadsRead) proposals read their roads)")
                // The Mac draws these on a worker after the trip is on screen (AppleRecallDirections.work); a quick open leaves them for a second pass.
                if !deferLines { localLines = await drawLocalLines(plan.requests, session: session) }
                trace.step("local lines (\(localLines.count); \(RailwayPathTiming.line()))")
            }
        }
        trace.step("rail+lines")
        try Task.checkCancellation()
        // The counts, made as the Mac app makes them (ArchiveStore.prepareTripStatistics): photos the owner hid as
        // off the route left out, the modes the owner saved, the days photos were put in.
        let hidden = placements.impossible.filter { choices[$0] == .hidden }
        let reviewsByMove = workspace.analysis.map { analysis in
            Dictionary(grouping: reviews.lazy.filter { $0.analysisID == analysis.id }, by: \.candidateID)
        } ?? [:]
        let dayPlacements = PhotoDayPlacements.valid((try? await session.photoDayPlacements(tripID: tripID)) ?? [:], days: days)
        trace.step("day placements")
        let statistics = TripStatistics(workspace: workspace, days: days, reviews: reviewsByMove, hidden: hidden,
                                        placements: dayPlacements, airports: airports)
        trace.step("statistics")
        try Task.checkCancellation()
        let journalDays = (try? await session.writtenJournalDays(tripID: tripID)) ?? []
        trace.step("written days")
        let landmarks = (try? await session.recallLandmarkVisits(tripID: tripID)) ?? nil
        trace.step("landmark visits")
        let areaNames = (try? await session.offlinePlaceNames()) ?? [:]
        trace.step("area names")
        try Task.checkCancellation()
        // The airport chapters, as the Mac app works them out (ArchiveStore.prepareRecallChronology): from the
        // airports' clock comparisons, never for a trip looked back at.
        var tripAirports = RecallTripAirports.none
        var airLegs: [RecallAirLegCandidate] = []
        if !workspace.isHistorical, let airportCatalog {
            // Only the photos this trip's positions come from can matter here, so only their folders' looks are waited for.
            let usedPhotos = Set(workspace.revision.trip.photoIDs).union(workspace.observations.compactMap(\.recallPhotoID))
            let changed = snapshot.changedPhotoIDs(inSourcesOf: usedPhotos)
            let partitions = presentation.partitions.map(\.revision)
            let scanned = try? RecallAirLegCandidate.scan(workspace: workspace, catalog: airportCatalog, reviews: reviews,
                                                           partitions: partitions, excludingChangedPhotos: changed)
            trace.step("air leg scan")
            let comparisons = scanned?.clockComparisons ?? []
            airLegs = scanned?.legs ?? []
            let relevant = Set(comparisons.flatMap { ($0.first.photos + $0.second.photos).map(\.id) })
            // Only the photos the comparisons name, looked up in the snapshot's table (the first of a repeated id wins, as before).
            let byID = snapshot.photosByID
            let metadata = Dictionary(relevant.compactMap { id in byID[id].map { (id, $0.metadata) } }, uniquingKeysWith: { first, _ in first })
            tripAirports = (try? RecallTripAirports.make(workspace: workspace, days: days, catalog: airportCatalog, comparisons: comparisons,
                                                         metadata: metadata, excluded: changed)) ?? .none
        }
        trace.step("statistics+airports")
        try Task.checkCancellation()
        // Estimates stand on the line the map draws between their readings, else on the walking path (RecallTripMapView.placedEstimates).
        var standing = placements
        let roadMoves = Self.roadMoves(presentation.map.photoPositionAdjustments, photos: moments, trusted: trusted,
                                       estimated: Set(placements.estimates.keys), usable: !workspace.isHistorical && !workspace.isAnalysisStale)
        if !deferLines, let analysis = workspace.analysis, !workspace.isAnalysisStale {
            let lines = EstimatePlacement.lines(layers: presentation.map.map.layers, rail: railLines)
                let water = analysis.movements.filter { movement in
                movement.end > movement.start && (HopModeHistory(reviews: reviewsByMove[movement.id] ?? [], candidateID: movement.id, analysisID: analysis.id).current == .ferry
                    || localLines.contains { $0.movementID == movement.id && $0.mode == .ferry })
            }.map { DateInterval(start: $0.start, end: $0.end) }
            trace.step("estimate lines (\(lines.count)), water legs (\(water.count))")
            let stood = await EstimatePlacement.placed(session: session, moments: moments, records: records, trusted: trusted, held: held,
                                                       modes: flightModes, lines: lines, water: water,
                                                       moved: roadMoves.mapValues(\.placed))
            for (id, coordinate) in stood where placements.estimates[id] != nil && !placements.flown.contains(id) && roadMoves[id]?.basis != .timeInterpolated { standing.estimates[id] = coordinate }
        }
        trace.step("estimates standing")
        try Task.checkCancellation()
        var trip = OpenTrip(presentation: presentation, days: days, warnings: warnings, placements: standing,
                        pinned: trusted.union(confirmed), choices: choices, tray: held, estimatedByApp: Set(placements.estimates.keys).subtracting(confirmed),
                        fixes: fixes, tickets: placements.landed(modes.tickets), airports: airports, airportCatalog: airportCatalog,
                        flights: RecallSavedMoves.flights(analysis: workspace.analysis, reviews: reviews),
                        rides: RecallSavedMoves.rides(analysis: workspace.analysis, reviews: reviews),
                        ground: RecallSavedMoves.onGround(analysis: workspace.analysis, reviews: reviews),
                        railLines: railLines, transitLabels: transitLabels, roadMoves: roadMoves, localLines: localLines, requests: requests,
                        statistics: statistics, journalDays: journalDays, dayPlacements: dayPlacements, hidden: hidden,
                        landmarks: landmarks, reviews: reviews, tripAirports: tripAirports, airLegs: airLegs, areaNames: areaNames,
                        plannedRequests: plannedRequests, unrouted: unrouted,
                        partitioned: Set(presentation.partitions.map(\.revision.movementID)), reviewsByMove: reviewsByMove,
                        ownerRoutes: RecallDrawnRoute.lines(presentation.map.map.layers))
        // Photos with no position of their own taken while a drawn flight was in the air stand on that flight's line
        // (RecallTripMapView.standingEstimates).
        trace.step("init")
        let flights = trip.drawing(day: nil).flights
        trace.step("drawing(all)")
        try Task.checkCancellation()
        if !flights.isEmpty {
            var from: [UUID: GeoCoordinate] = [:], when: [UUID: Date] = [:]
            for photo in moments where photo.locationBasis != .embedded && !trusted.contains(photo.id) {
                guard let time = photo.time, flights.contains(where: { $0.start < time && time < $0.end }),
                      let coordinate = trip.placements.estimates[photo.id] ?? roadMoves[photo.id]?.placed ?? photo.coordinate,
                      !coordinate.isNullIsland else { continue }
                from[photo.id] = coordinate; when[photo.id] = time
            }
            let onLine = RecallEstimateOnLine.onFlights(from, flown: when, flights: flights)
            trip.onFlightLine = onLine.filter { from[$0.key] != $0.value }
        }
        trace.step("flight standing")
        return trip
    }

    /// Every train, flight, ferry and 기타 move of the plan drawn here, one request after another, as the Mac
    /// app's worker does (`AppleRecallDirections.work`): an inferred train with no railway under it falls back
    /// to the mode it is read as instead, which is not drawn here. Legs of one request drawn alike are one line.
    static func drawLocalLines(_ requests: [RecallOnlineRoadPlan.Request], session: LibrarySession) async -> [RecallLocalLine] {
        var lines: [RecallLocalLine] = []
        for request in requests where RecallLocalLines.isLocal(request, mode: request.mode) {
            if Task.isCancelled { break }   // `load` throws at its next step
            let outcome = await RecallLocalLines.draw(request, mode: request.mode, chosen: request.humanSelectedMode) { request in
                guard let first = request.points.first, let last = request.points.last else { return nil }
                return try? await session.railwayPath(from: first.coordinate, to: last.coordinate,
                    departure: first.time ?? request.start, arrival: last.time ?? request.end)
            }
            if case .line(let line) = outcome { lines.append(line) }
        }
        return lines.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// Whether the owner chose 비행기 for the move a line draws (`AppleRecallDirections.chosenFlight`).
    func chosenFlight(_ line: RecallLocalLine) -> Bool {
        guard let request = requests[line.requestID] else { return false }
        return request.humanSelectedMode && request.mode == .flight
    }

    /// The moves of the drawn roads that hold now (`RecallMovedPhotos.init`): an estimated photo a route put where its time falls keeps
    /// its move, other estimated photos stand at their estimates; a move holds only for the record it was made from.
    static func roadMoves(_ adjustments: [UUID: RoadPositionAdjustment], photos: [TripPhotoMoment], trusted: Set<UUID>, estimated: Set<UUID>,
                          usable: Bool) -> [UUID: RoadPositionAdjustment] {
        guard usable, !adjustments.isEmpty else { return [:] }
        let estimated = estimated.subtracting(RecallPhotoDisplayPosition.placedOnRouteByTime(adjustments, estimated: estimated))
        var kept: [UUID: RoadPositionAdjustment] = [:]
        for photo in photos where !estimated.contains(photo.id) {
            kept[photo.id] = RecallPhotoDisplayPosition.current(adjustments[photo.id], for: photo, trusted: trusted.contains(photo.id))
        }
        return kept
    }

    /// The routes the owner drew, by chain, with the time each stands for (`ArchiveStore.ownerRouteSpans`).
    var ownerRouteSpans: [DateInterval] {
        var spans: [UUID: DateInterval] = [:]
        for layer in presentation.map.map.layers {
            guard let id = layer.ownerRouteID else { continue }
            spans[id] = DateInterval(start: layer.start, end: max(layer.start, layer.end))
        }
        return Array(spans.values)
    }

    /// Where the map stands a photo: the app's estimate, else its own position. Nil for a photo from
    /// somewhere the traveller could not have been (unless the owner kept it) and for one with no place.
    func shownCoordinate(of photo: TripPhotoMoment, links: Bool = false) -> GeoCoordinate? {
        guard pinned.contains(photo.id) || !placements.impossible.contains(photo.id) else { return nil }
        guard let coordinate = (links ? nil : onFlightLine[photo.id]) ?? roadMoves[photo.id]?.placed ?? placements.estimates[photo.id] ?? photo.coordinate, !coordinate.isNullIsland else { return nil }
        return coordinate
    }

    /// Photos the route leaves out because the device marked their position as a rough guess and nothing else places them:
    /// no estimate, no decision of the owner, not held off the map (`ArchiveStore.unplacedRoutePhotos`).
    func leavesOutRoughPosition(_ moment: TripPhotoMoment, error: Double?) -> Bool {
        let id = moment.id
        guard moment.locationBasis == .embedded, moment.time != nil, let coordinate = moment.coordinate, !coordinate.isNullIsland,
              placements.estimates[id] == nil, choices[id] == nil, !tray.contains(id), !placements.impossible.contains(id),
              let error else { return false }
        return error > PhotoFixFusion.coarseAccuracyMeters
    }

    /// recorded, estimated, flight, unreachable or none (`DayPhoto.placement`).
    func placement(of photo: TripPhotoMoment) -> String {
        if !pinned.contains(photo.id), placements.impossible.contains(photo.id) { return "unreachable" }
        if placements.flown.contains(photo.id) { return "flight" }
        if estimatedByApp.contains(photo.id) { return "estimated" }
        return shownCoordinate(of: photo) == nil ? "none" : "recorded"
    }

    /// The trip's map, or one day's, as GeoJSON (`MapFeatures`).
    /// `photos: false` leaves the photo points out (a 20,000-photo trip's were 5 MB); the lines and the frame stay.
    func map(day: TripRecallDay?, photos: Bool = true) -> JSONValue {
        let made = drawing(day: day)
        turnLineCache.store(day?.id ?? "all", made.turnLines)
        let lineFeatures = made.lines.filter { $0.parts.contains { $0.count >= 2 } }.sorted { $0.start < $1.start }.map(MapFeatures.feature)
        var collection = MapFeatures.collection(lineFeatures + (photos ? made.photoFeatures : []))
        if case .object(var members) = collection, let frame = frame(day: day) {
            members["bbox"] = .array(frame.map { .double($0) }); collection = .object(members)
        }
        return collection
    }

    /// What the map fits when it opens, [west, south, east, north], as the Mac app's map frames the trip or a day
    /// (`RecallTripMapView.allCoordinates`): the photos in its days, the location records, the ends of the moves
    /// and the routes drawn on its days. The links into the day before or after are not part of it.
    func frame(day: TripRecallDay?) -> [Double]? {
        let scope = RecallMapDayScope(days: days, included: day.map { [$0.id] })
        let rail = railLines.filter { $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) }
        let layers = RecallMapDayLayers.shown(presentation.map.map.layers, days: days, rail: rail, stale: workspace.isAnalysisStale, scope: scope)
        var all: [GeoCoordinate] = workspace.photos.filter { photo in
            guard let time = photo.time, scope.contains(time) else { return false }
            return !(placements.impossible.contains(photo.id) && !pinned.contains(photo.id))
        }.compactMap(\.coordinate).filter { !$0.isNullIsland }
        all += workspace.observations.filter { scope.contains($0.timestamp) }.map(\.coordinate)
        let intervals = workspace.intervals.filter { scope.overlaps(start: $0.start, end: $0.end) }
        all += intervals.compactMap(\.startCoordinate)
        all += (intervals.compactMap(\.endCoordinate) + layers.flatMap(\.geometry)).filter { !$0.isNullIsland }
        guard !all.isEmpty else { return nil }
        let latitudes = all.map(\.latitude), longitudes = all.map(\.longitude)
        return [longitudes.min()!, latitudes.min()!, longitudes.max()!, latitudes.max()!]
    }

    /// The map's lines and photos, and the lines photo icons follow the turns of (`RecallTripMapView.turnLines`).
    func drawing(day: TripRecallDay?) -> (lines: [MapFeatures.Line], photoFeatures: [JSONValue], turnLines: [[GeoCoordinate]], flights: [RecallEstimateOnLine.Flight]) {
        // The map's days: the whole trip, or one day (RecallTripMapView.scope).
        let scope = RecallMapDayScope(days: days, included: day.map { [$0.id] })
        func inDay(_ start: Date, _ end: Date) -> Bool { scope.overlaps(start: start, end: end) }
        /// The day a line that starts at `time` is drawn on, as the Mac app's runs and train rides take it.
        func dayNumber(at time: Date) -> Int? { days.first { $0.contains(time) }?.number }
        let numbers = Dictionary(days.map { ($0.id, $0.number) }, uniquingKeysWith: { first, _ in first })

        // The stored routes the map draws, each on its day (RecallMapDayLayers, as RecallTripMapView.layers(in:)).
        let rail = railLines.filter { $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) }
        let layers = RecallMapDayLayers.shown(presentation.map.map.layers, days: days, rail: rail,
                                              stale: workspace.isAnalysisStale, scope: scope)

        // The lines drawn here that this map shows and the saved road guesses they replace, picked as the
        // Mac app's map picks them (RecallTripMapView.onlineLineSet), with nothing previewed and no time cursor.
        let stored = layers.filter { $0.kind != .sampleTrace && $0.geometry.count >= 2 }
        let picked = RecallLocalLines.shown(localLines, stored: stored, rail: rail, previewing: [], replacingPreview: [],
            inScope: { inDay($0.start, $0.end) }, reached: { inDay($0.start, $0.end) }, chosenFlight: chosenFlight)
        let online = RecallLocalLines.joiningFlights(picked.lines, chosen: chosenFlight) { line in
            RecallLocalLines.readings(of: line, request: requests[line.requestID])
        }.filter { $0.end > $0.start && $0.geometry.count >= 2 }
        // The routes drawn (RecallTripMapView.drawnRoutes): location samples are shown, as the Mac app's default.
        let drawn = layers.filter { !picked.replaced.contains($0.id) && $0.geometry.count >= 2 && $0.end > $0.start }
        // Train rides in the map's days, unless the owner drew a route over the time (visibleInferredRail).
        let owned = ownerRouteSpans
        let trainRides = railLines.filter { line in
            line.end > line.start && line.geometry.count >= 2 && inDay(line.start, line.end)
                && !RecallOwnerRouteCoverage.covers(start: line.start, end: line.end, spans: owned)
        }

        var trace = PhaseTrace("drawing")
        var lines: [MapFeatures.Line] = []
        for layer in drawn {
            var line = MapFeatures.line(layer)
            line.day = layer.dayKey.flatMap { numbers[$0] }
            lines.append(line)
        }
        for ride in trainRides {
            var line = MapFeatures.line(ride)
            line.day = dayNumber(at: ride.start)
            lines.append(line)
        }
        for local in online {
            var line = MapFeatures.line(local)
            line.day = dayNumber(at: local.start)
            lines.append(line)
        }

        trace.step("lines")
        // The links no drawn line covers, made as the Mac app's map makes them (RecallTripMapView.connectorRequest).
        let flown = placements.flown, away = placements.impossible
        var photoPoints: [RecallTripPoints.Photo] = []
        var photoFeatures: [JSONValue] = []
        for photo in workspace.photos {
            guard let time = photo.time, let coordinate = shownCoordinate(of: photo), let linked = shownCoordinate(of: photo, links: true) else { continue }
            if day.map({ $0.contains(time) }) ?? true {
                photoFeatures.append(MapFeatures.photoFeature(photo, time: time, coordinate: coordinate, placement: placement(of: photo),
                                                                 day: dayNumber(at: time)))
            }
            guard !flown.contains(photo.id) else { continue }
            photoPoints.append(.init(id: photo.id, time: time, coordinate: linked, pinned: pinned.contains(photo.id),
                                     estimated: placements.estimates[photo.id] != nil, observed: photo.locationBasis == .embedded))
        }
        trace.step("photos")
        let track = workspace.observations.filter { $0.origin.isTrackEvidence }
            .map { RecallConnectorBuilder.TrackSample(time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters) }
        let points = RecallTripPoints.make(photos: photoPoints, fixes: fixes, stops: [], track: track)
        // What the links are made against, as the Mac app's map (RecallTripMapView.connectorRequest): the drawn
        // routes (an owner route's legs as one), the lines drawn here and the train rides.
        let covers = RecallOwnerRouteCoverage.connectorCovers(drawn)
            + online.map { RecallConnectorBuilder.Cover(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1]) }
            + trainRides.map { RecallConnectorBuilder.Cover(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1]) }
        let connectors = connectorCache.connectors(RecallConnectorBuilder.Cover.key(covers)) {
            RecallConnectorBuilder.connectors(points: points, flights: self.flights, unconfirmed: rides, ground: ground, covers: covers,
                infersFlights: !workspace.unusedModes.contains(.flight), grounded: workspace.flightlessDays + ground,
                airports: airports, tickets: tickets)
        }
        trace.step("connectors")
        let photoTimes = workspace.photos.compactMap { away.contains($0.id) ? nil : $0.time }
        // Every map draws the links in day pieces, each on the day it left (RecallDayLinks.work), and keeps those in its days.
        let pieces = RecallConnectorBuilder.dayPieces(connectors, days: days, photoTimes: photoTimes, flights: flights)
        for connector in pieces where scope.contains(connector.start) {
            var line = MapFeatures.line(connector)
            line.day = dayNumber(at: connector.start)
            lines.append(line)
        }

        trace.step("pieces")
        // The turns are read from the lines as the Mac app's map holds them: the links and the lines drawn
        // here joined in runs (RecallMapRuns), the train rides, then the routes drawn, location samples first, in parts.
        let shownLinks = pieces.filter { scope.contains($0.start) }
        let links = RecallMapRuns.join(shownLinks.map { .init(id: $0.id, kind: $0.kind, mode: $0.kind == .flight ? .flight : nil, start: $0.start,
                                                               end: $0.end, parts: $0.parts, pieces: $0.pieces) }, days: days)
        let onlineRuns = RecallMapRuns.join(online.map { .init(id: $0.id, kind: .photoOrder, mode: $0.mode, start: $0.start, end: $0.end,
            parts: [$0.geometry], pieces: [RecallLinePiece(start: $0.start, end: $0.end, movementID: $0.movementID, geometry: $0.geometry)]) }, days: days)
        let ordered = drawn.filter { $0.kind == .sampleTrace } + drawn.filter { $0.kind != .sampleTrace }
        let turnInput = (links + onlineRuns).map { (start: $0.start, geometry: $0.geometry, recorded: false) }
            + trainRides.map { (start: $0.start, geometry: $0.geometry, recorded: false) }
            + ordered.flatMap { layer in layer.mapLineParts.map { (start: layer.start, geometry: $0, recorded: layer.kind == .sampleTrace) } }
        let flights = pieces.filter { $0.kind == .flight && scope.contains($0.start) }.map { RecallEstimateOnLine.Flight(start: $0.start, end: $0.end, parts: $0.parts) }
        trace.step("runs")
        let turns = RecallMapClusterRequest.turnLines(turnInput)
        trace.step("turnLines")
        return (lines, photoFeatures, turns, flights)
    }

    /// The day's photo groups on the map for a camera, as the Mac app's map makes them (`RecallMapClusterRequest`):
    /// photos at an estimated position apart, a day's photos bundled as its itinerary bundles them, and a photo
    /// where a drawn line turns keeping an icon of its own. Nothing is focused, moved or played back.
    func photoGroups(day: TripRecallDay?, projection: RecallMapProjection, previous: RecallMapClusterRequest.Cells,
                     bundles itinerary: RecallItineraryBundles?) throws -> (groups: [RecallPhotoCluster], cells: RecallMapClusterRequest.Cells) {
        var phases = PhaseTrace("map.photoGroups(trip)")
        let scope = RecallMapDayScope(days: days, included: day.map { [$0.id] })
        let photos = workspace.photos.compactMap { photo -> TripPhotoMoment? in
            guard let time = photo.time, scope.contains(time), placement(of: photo) != "unreachable",
                  let coordinate = shownCoordinate(of: photo) else { return nil }
            return TripPhotoMoment(photoID: photo.photoID, time: photo.time, coordinate: coordinate, locationBasis: photo.locationBasis,
                clockRevisionID: photo.clockRevisionID, locationRevisionID: photo.locationRevisionID, manualAnchor: photo.manualAnchor)
        }
        phases.step("photos filter")
        guard !photos.isEmpty else { return ([], previous) }
        var bundles = RecallMapClusterRequest.Bundles.none
        if let itinerary {
            let clustering = itinerary.clustering
            var recorded: [UUID: GeoCoordinate] = [:], accuracy: [UUID: Double] = [:]
            let wanted = Set(clustering.flatMap(\.photoIDs))
            for photo in workspace.photos where wanted.contains(photo.id) {
                if let coordinate = photo.coordinate, !coordinate.isNullIsland { recorded[photo.id] = coordinate }
            }
            for observation in workspace.observations {
                guard let id = observation.recallPhotoID, wanted.contains(id), accuracy[id] == nil, let meters = observation.accuracyMeters else { continue }
                accuracy[id] = meters
            }
            bundles = .init(bundles: clustering, recorded: recorded, accuracy: accuracy)
            phases.step("bundles")
        }
        let request = RecallMapClusterRequest(photos: photos, estimated: estimatedByApp, projection: projection,
                                              key: "\(workspace.revision.id):\(day?.id ?? "all")", lines: turnLineCache.lines(day?.id ?? "all") { drawing(day: day).turnLines }, bundles: bundles)
        phases.step("request")
        defer { phases.step("request.groups") }
        return try request.groups(previous: previous)
    }

    /// A day's itinerary entries, made as the Mac app's itinerary makes them (`RecallDayTimelineView.events`).
    func events(day: TripRecallDay) -> (items: [RecallEvent], warning: String?) {
        let shown = shownPhotos(day: day)
        let placed = RecallDayEvents.placed(shown, placements: placements)
        let catalog = airportCatalog
        return RecallDayEvents.grouped(shown, placed: placed, day: day, workspace: workspace, reviews: reviews,
            reviewedMap: presentation.map, landmarks: landmarks, ticketFlights: placements.ticketFlights) { code in
            catalog?.airport(iata: code)?.displayName ?? code
        }
    }

    /// Where a day's hops stand among its rows, as the Mac app's itinerary places them (`RecallDayTimelineView.hopsBefore`).
    func hops(rows: [RecallReadingRow], day: TripRecallDay) -> RecallHopPlacement.Result<RecallHop> {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else { return .init() }
        return RecallDayHops.before(rows: rows, day: day, planned: plannedRequests,
            open: RecallDayHops.open(day: day, workspace: workspace, analysis: analysis, planned: Set(plannedRequests.map(\.movementID)),
                                     partitioned: partitioned, reviews: reviewsByMove),
            ownerRoutes: ownerRoutes)
    }

    /// The rules a day's rows and their places are made by, over this trip (`RecallReadingRows`).
    var readingRules: RecallReadingRows {
        RecallReadingRows(airports: tripAirports, areaNames: areaNames, estimates: placements.estimates, impossible: placements.impossible,
                          onFlightPath: placements.flown, landmarks: landmarks)
    }

    /// Capture times of the photos a day keeps, shown or hidden: the order its owner's photo blocks follow
    /// (`ArchiveStore.runTimes`).
    func runTimes(day: TripRecallDay) -> [UUID: Date] {
        RecallDayRuns.times(of: RecallDayEvents.dayPhotos(workspace.photos, day: day, placements: dayPlacements))
    }

    /// Capture times of the trip's photos: where the itinerary shows each one (`ArchiveStore.itineraryPhotoTimes`).
    var photoTimes: [UUID: Date] { RecallDayRuns.times(of: workspace.photos) }

    /// The photos a day's itinerary shows (`RecallDayEvents.dayPhotos`, less those hidden as off the route).
    func shownPhotos(day: TripRecallDay) -> [TripPhotoMoment] {
        RecallDayEvents.shown(RecallDayEvents.dayPhotos(workspace.photos, day: day, placements: dayPlacements), hidden: hidden)
    }

    /// A day's heading words as the Mac app's day bar shows them (`RecallDayHeader`): its date, the town most of
    /// it was spent in, and "09:00–21:00 · 사진 120장 · 30 km 이상" when it shows photos.
    func heading(day: TripRecallDay) -> (date: String, town: String?, summary: String?) {
        let home = workspace.revision.trip.timeZoneID
        let shown = shownPhotos(day: day)
        let summary = shown.isEmpty ? nil : RecallWords.daySummary(day, statistics: statistics.day(day.id), photos: shown.count, home: home,
                                                                   routeCurrent: workspace.analysis != nil && !workspace.isAnalysisStale)
        return (RecallWords.date(day.interval.start, zoneID: day.timeZoneID(fallback: home)),
                RecallWords.dayPlace(shown, names: areaNames, estimates: placements.estimates), summary)
    }

    /// Where the photos stand, as `shownCoordinate`, for the trip's bounds.
    func shownCoordinates() -> [GeoCoordinate] { workspace.photos.compactMap { shownCoordinate(of: $0) } }
}
