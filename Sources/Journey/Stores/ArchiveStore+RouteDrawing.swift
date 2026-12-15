import Foundation
import JourneyCore

/// Drawing a route by hand on the day map, between two photos of one day: where it starts (a move of
/// the itinerary or its line on the map, a saved route opened again), and saving, cancelling and handing
/// the time back to the automatic lines. Every save and retraction is appended; nothing stored is
/// changed or removed.
extension ArchiveStore {
    /// The open trip, when a route can be drawn on it: its current revision with a route worked out. A
    /// drawing needs only the photos, their times and where the map shows them, so the last analysis
    /// serves while a photo taken out or a time changed is still being worked out again.
    private var drawableWorkspace: TripWorkspace? {
        guard let workspace = tripWorkspace, workspace.revision.trip.id == selectedTripID, !workspace.isHistorical,
              workspace.analysis != nil else { return nil }
        return workspace
    }

    /// A drawing asked for while the open trip is still being read in, or has no route worked out yet and
    /// work runs that brings one, starts once that work ends, as the status line says, instead of doing
    /// nothing. True when it waits.
    private func drawingWaitsForWork(_ start: @escaping @MainActor (ArchiveStore) -> Void) -> Bool {
        guard drawableWorkspace == nil, ownerWork.isActive(Self.routeChangeWaitsFor), tripWorkspace?.isHistorical != true else { return false }
        let tripID = selectedTripID
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 경로 그리기를 시작합니다…")) { store in
            guard store.selectedTripID == tripID else { return }
            guard store.drawableWorkspace != nil else { store.status = String(localized: "이 여행은 아직 경로가 없어 그릴 수 없습니다"); return }
            start(store)
        }
        return true
    }

    /// A photo a route can start or end at: it has a time and the day map shows it somewhere. With the
    /// trip day it falls on (its local date) and that day's zone at its time.
    func routeDrawingEndpoint(_ photoID: UUID) -> (endpoint: RecallOwnerRouteDraft.Endpoint, dayKey: String, zoneID: String)? {
        guard let workspace = drawableWorkspace, let moment = workspace.photos.first(where: { $0.photoID == photoID }),
              let time = moment.time, !impossiblePhotoIDs.contains(photoID),
              let coordinate = routeDrawing.photoPosition?(photoID) ?? shownCoordinate(of: moment), !coordinate.isNullIsland,
              let days = try? recallDays(for: workspace), let index = TripRecallDay.index(containing: time, in: days) else { return nil }
        let day = days[index]
        return (.init(photoID: photoID, time: time, coordinate: coordinate), day.id,
                day.timeZoneID(at: time, fallback: workspace.revision.trip.timeZoneID))
    }

    /// A photo's time and trip day, when a route can start or end at it: it has a time, a place the
    /// map can show and is not set aside as impossible. Read from one table built per trip state, so a
    /// move's two photos are found without scanning the trip each time; where their icons stand is
    /// worked out only for the two chosen (`routeDrawingEndpoint`).
    private func routeDrawingPhotoDay(_ photoID: UUID) -> (time: Date, dayKey: String)? {
        guard let workspace = drawableWorkspace, !impossiblePhotoIDs.contains(photoID) else { return nil }
        let days = (try? recallDays(for: workspace)) ?? []
        let key = "\(workspace.revision.id):\(tripWorkspaceGeneration):\(recallChronologyKey):\(days.count):\(photoEstimates.count)"
        if routeDrawingPhotoDays?.key != key {
            var table: [UUID: (time: Date, dayKey: String)] = [:]
            for moment in workspace.photos {
                guard let time = moment.time, moment.coordinate != nil || photoEstimates[moment.id] != nil,
                      let index = TripRecallDay.index(containing: time, in: days) else { continue }
                table[moment.photoID] = (time, days[index].id)
            }
            routeDrawingPhotoDays = (key, table)
        }
        return routeDrawingPhotoDays?.days[photoID]
    }

    // MARK: Starting

    /// Starts a drawing between two photos of one day, the earlier one its start. The day map moves to
    /// their day and frames the stretch. Both ends are always known, so the drawing can be saved at once.
    func startRouteDrawing(from startID: UUID, to endID: UUID, mode: TravelMode? = nil, editing: RecallOwnerRoute? = nil) {
        guard let workspace = drawableWorkspace else {
            if drawingWaitsForWork({ $0.startRouteDrawing(from: startID, to: endID, mode: mode, editing: editing) }) { return }
            status = String(localized: "이 여행에서는 경로를 그릴 수 없습니다"); return
        }
        guard let start = routeDrawingEndpoint(startID), let other = routeDrawingEndpoint(endID),
              other.dayKey == start.dayKey, other.endpoint.time != start.endpoint.time, other.endpoint.photoID != start.endpoint.photoID else {
            status = String(localized: "출발·도착 사진이 지도에 없어 경로를 그릴 수 없습니다"); return
        }
        var first = start.endpoint, last = other.endpoint
        if last.time < first.time { swap(&first, &last) }
        closeRouteDrawingForNewOne()
        let chosen = mode ?? routeDrawing.lastMode
        var nodes = [RecallOwnerRouteDraft.Node(id: UUID(), coordinate: first.coordinate, role: .start),
                     RecallOwnerRouteDraft.Node(id: UUID(), coordinate: last.coordinate, role: .end)]
        var modes = [chosen]
        var preloaded: [RecallOwnerRouteDraft.LegKey: RecallOwnerRoute.Leg] = [:]
        if let editing, editing.startPhotoID == first.photoID, editing.endPhotoID == last.photoID,
           editing.legs.count == editing.waypoints.count - 1 {
            // A saved route comes back with its points and its lines: nothing is routed again.
            nodes = editing.waypoints.enumerated().map { index, point in
                .init(id: UUID(), coordinate: point, role: index == 0 ? .start : index == editing.waypoints.count - 1 ? .end : .via)
            }
            modes = editing.legs.map { $0.basis == .straight ? .unknown : $0.mode }
            for (index, leg) in editing.legs.enumerated() {
                preloaded[.init(editing.waypoints[index], editing.waypoints[index + 1], modes[index])] = leg
            }
            first = .init(photoID: first.photoID, time: first.time, coordinate: editing.waypoints[0])
            last = .init(photoID: last.photoID, time: last.time, coordinate: editing.waypoints[editing.waypoints.count - 1])
        }
        let snapshot = RecallOwnerRouteDraft.Snapshot(tripID: workspace.revision.trip.id, dayKey: start.dayKey, zoneID: start.zoneID,
            start: first, end: last, nodes: nodes, modes: modes, selected: nodes[0].id,
            mode: editing.flatMap { $0.legs.first.map { $0.basis == .straight ? .unknown : $0.mode } } ?? chosen,
            editingRouteID: editing?.routeID)
        beginRouteDrawing(snapshot, preloaded: preloaded)
    }

    /// From a hop of the itinerary: from the last photo with a place at or before the hop leaves to the
    /// first at or after it arrives, the first leg routed at once in the hop's mode.
    func startRouteDrawing(movementID: UUID, mode: TravelMode? = nil) {
        guard let workspace = drawableWorkspace else {
            if drawingWaitsForWork({ $0.startRouteDrawing(movementID: movementID, mode: mode) }) { return }
            status = String(localized: "이 여행에서는 경로를 그릴 수 없습니다"); return
        }
        // The hop comes from the analysis the itinerary shows; one replaced in the moment since is gone.
        guard let movement = workspace.analysis?.movements.first(where: { $0.id == movementID }) else {
            status = String(localized: "이 이동은 경로를 다시 찾으며 바뀌었습니다 · 일정에서 다시 고르세요"); return
        }
        let ends = hopEndPhotos(movement, in: workspace)
        guard let before = ends.start else { status = String(localized: "이 구간 앞뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다"); return }
        // A drawing always ends at a photo: a move no photo with a place follows on its day is not drawn.
        guard let after = ends.end else {
            status = String(localized: "이 구간 뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다"); return
        }
        startRouteDrawing(from: before, to: after,
            mode: RecallOwnerRouteDraft.drawingMode(for: mode ?? movement.modeAlternatives.first { $0 != .unknown }))
    }

    /// The two photos a move runs between, the same ones a drawing of it starts and ends at: the last
    /// photo with a place at or before it leaves and the first after it arrives, both on its own day.
    /// Kept per move and trip state, since the day map asks for the lit move's ends on every redraw.
    func hopEndPhotos(movementID: UUID) -> (start: UUID?, end: UUID?) {
        guard let workspace = drawableWorkspace,
              let movement = workspace.analysis?.movements.first(where: { $0.id == movementID }) else { return (nil, nil) }
        let key = "\(movementID):\(workspace.revision.id):\(tripWorkspaceGeneration):\(recallChronologyKey):\(photoEstimates.count):\(impossiblePhotoIDs.hashValue)"
        if let kept = hopEndsCache, kept.key == key { return kept.ends }
        let ends = hopEndPhotos(movement, in: workspace)
        hopEndsCache = (key, ends)
        return ends
    }
    private func hopEndPhotos(_ movement: MovementCandidate, in workspace: TripWorkspace) -> (start: UUID?, end: UUID?) {
        spanEndPhotos(start: movement.start, end: movement.end, in: workspace)
    }
    /// The two photos a stretch from `start` to `end` runs between, as a move's (`hopEnds`), both on the
    /// day it starts: the first hop of a day starts at that day's first photo.
    private func spanEndPhotos(start: Date, end: Date, in workspace: TripWorkspace) -> (start: UUID?, end: UUID?) {
        let days = (try? recallDays(for: workspace)) ?? []
        let hopDay = TripRecallDay.index(containing: start, in: days).map { days[$0].id }
        let timed = workspace.photos.compactMap { photo in photo.time.map { (id: photo.photoID, time: $0) } }.sorted { $0.time < $1.time }
        return Self.hopEnds(timed, start: start, end: end) { [self] id in
            routeDrawingPhotoDay(id).map { $0.dayKey == hopDay } ?? false
        }
    }
    /// The ends of a move leaving at `start` and arriving at `end` among photos sorted by time: the last
    /// usable photo at or before `start` (the first after it, where none is), and the first usable one at
    /// or after `end` other than that. Read outward from the two times, so thousands of photos check only a few.
    nonisolated static func hopEnds(_ timed: [(id: UUID, time: Date)], start: Date, end: Date,
                                    usable: (UUID) -> Bool) -> (start: UUID?, end: UUID?) {
        let split = timed.firstIndex { $0.time > start } ?? timed.count
        guard let before = timed[..<split].reversed().lazy.first(where: { usable($0.id) }) ?? timed[split...].lazy.first(where: { usable($0.id) }) else {
            return (nil, nil)
        }
        let after = timed.lazy.first { $0.time >= end && $0.id != before.id && usable($0.id) }
        return (before.id, after?.id)
    }

    /// 경로 그리기 on a move, from its row's menu, 여행 > 선택한 이동 or a double click on its line on the
    /// day map: the route drawn over its time opened again to be changed, else a new drawing between its
    /// two photos in the mode chosen for it.
    func drawHop(movementID: UUID, start: Date, end: Date, mode: TravelMode? = nil) {
        if let owner = ownerRoute(covering: start, end: end) { editOwnerRoute(routeID: owner); return }
        startRouteDrawing(movementID: movementID, mode: mode ?? hopModeHistory(movementID: movementID)?.current)
    }

    /// 경로 그리기 on a line that stands for several moves (a ride, `RecallItineraryGroups.rides`): the route
    /// drawn over its whole time opened again to be changed, else a new drawing between the photos the whole
    /// stretch runs between (`spanEndPhotos`), in the mode its moves agree on.
    func drawSpan(start: Date, end: Date, mode: TravelMode? = nil) {
        if let owner = ownerRoute(covering: start, end: end) { editOwnerRoute(routeID: owner); return }
        guard let workspace = drawableWorkspace else {
            if drawingWaitsForWork({ $0.drawSpan(start: start, end: end, mode: mode) }) { return }
            status = String(localized: "이 여행에서는 경로를 그릴 수 없습니다"); return
        }
        let ends = spanEndPhotos(start: start, end: end, in: workspace)
        guard let before = ends.start else { status = String(localized: "이 구간 앞뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다"); return }
        guard let after = ends.end else {
            status = String(localized: "이 구간 뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다"); return
        }
        startRouteDrawing(from: before, to: after, mode: RecallOwnerRouteDraft.drawingMode(for: mode))
    }

    /// 경로 in a gap of the itinerary, where no move's line stands: a new drawing from the photo before the
    /// gap to the one after it (`RecallGapRoute.Table`), in the mode last drawn, or the route drawn over
    /// that time opened again.
    func drawGapRoute(from startID: UUID, to endID: UUID, span: DateInterval) {
        if let owner = ownerRoute(covering: span.start, end: span.end) { editOwnerRoute(routeID: owner); return }
        startRouteDrawing(from: startID, to: endID)
    }

    /// 경로 지우기 on the itinerary's line of a route drawn where the app found no move: the route is handed
    /// back, appended, and ⌘Z draws it again.
    func eraseOwnerRoute(routeID: UUID, undoManager: UndoManager?) {
        retractOwnerRoute({ routeID }, undoManager: undoManager, name: String(localized: "경로 지우기"))
    }

    /// Opens a saved route again with its points, to change it.
    func editOwnerRoute(routeID: UUID) {
        guard let session else { return }
        guard let workspace = drawableWorkspace else {
            if drawingWaitsForWork({ $0.editOwnerRoute(routeID: routeID) }) { return }
            status = String(localized: "이 여행에서는 경로를 그릴 수 없습니다"); return
        }
        let tripID = workspace.revision.trip.id
        Task { [weak self] in
            let latest = try? await session.recallOwnerRouteHistory(tripID: tripID).last { $0.routeID == routeID }
            // A revision saved meanwhile (a photo taken out) keeps the route: it is keyed by its photos.
            guard let self, self.session === session, self.selectedTripID == tripID else { return }
            guard let latest, !latest.isRetracted else { self.status = String(localized: "이 경로는 이미 자동 경로로 되돌렸습니다"); return }
            self.startRouteDrawing(from: latest.startPhotoID, to: latest.endPhotoID, editing: latest)
        }
    }

    private func beginRouteDrawing(_ snapshot: RecallOwnerRouteDraft.Snapshot, preloaded: [RecallOwnerRouteDraft.LegKey: RecallOwnerRoute.Leg]) {
        // The router kept for this library routes at once; another library's never does.
        let held = ownerRouteRouter.flatMap { held in session.map { held.library == ObjectIdentifier($0) } == true ? held.router : nil }
        routeDrawing.router = held
        // A drawing and 옮기기 상태 never stand together; the moves made stay.
        endMapPlacing()
        routeDrawing.begin(snapshot, preloaded: preloaded)
        // Looking back by time hides what is drawn after the cursor; a drawing needs all of the day.
        // The owner's choice comes back when the drawing closes.
        if routeDrawingTimeFilter == nil { routeDrawingTimeFilter = recallDayPresentation.timeFilter }
        recallDayPresentation.timeFilter = false
        guard let session else { return }
        let tripID = snapshot.tripID
        routeDrawingAskedLegs = []
        routeDrawing.onUnroutedLegs = { [weak self] in self?.pullRouteDrawingAreas() }
        let pull = UUID()
        routeDrawingAreaPull = pull
        Task { [weak self] in
            defer { self?.endRouteDrawingAreaPull(pull) }
            let router = await self?.ownerRouteLegRouter(session: session)
            guard let self, let router, self.session === session, self.routeDrawing.session?.tripID == tripID else { return }
            self.routeDrawing.router = router
            // The day's areas the library lacks, taken from the offline map and the hosted road pack and never
            // from the public server, as a one-day 경로 다시 찾기 does; the legs then follow their roads. A
            // route search under way takes them itself.
            guard !self.isRefiningRoute, case let source = await Self.mapDataSource().holdingPublicServerWhileBlocked().withoutPublicServer(), source.answersWithoutPublicServer,
                  let workspace = self.tripWorkspace, workspace.revision.trip.id == tripID,
                  let day = (try? self.recallDays(for: workspace))?.first(where: { $0.id == snapshot.dayKey }),
                  let fetched = try? await session.fetchOpenStreetMapAreas(tripID: tripID, restrictingTo: day, source: source),
                  fetched.added > 0 else { return }
            let widened = await self.ownerRouteLegRouter(session: session)
            guard self.session === session, self.routeDrawing.session?.tripID == tripID else { return }
            self.routeDrawing.router = widened
        }
    }

    /// The day's areas follow the automatic moves, not where the owner clicks: a leg drawn away from
    /// them, or longer than one streets area, can find no stored road. The areas around each such leg
    /// are taken from the offline map or the hosted road pack too (never from the public server), and
    /// the router over them joins the leg if a road does. One take at a time, a
    /// moment after the last click, and each leg asked about once: a leg still faint afterwards has no
    /// road either of them holds, and stays a faint straight link.
    func pullRouteDrawingAreas() {
        guard routeDrawingAreaPull == nil, let session, let tripID = routeDrawing.session?.tripID,
              routeDrawing.unroutedRoadLegs().contains(where: { !routeDrawingAskedLegs.contains($0.key) }) else { return }
        let pull = UUID()
        routeDrawingAreaPull = pull
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            // A route search under way takes the areas itself; the legs are asked about at the next click.
            guard let self, self.session === session, self.routeDrawing.session?.tripID == tripID, !self.isRefiningRoute else {
                if self?.routeDrawingAreaPull == pull { self?.routeDrawingAreaPull = nil }
                return
            }
            defer { self.endRouteDrawingAreaPull(pull) }
            let legs = self.routeDrawing.unroutedRoadLegs().filter { !self.routeDrawingAskedLegs.contains($0.key) }
            guard !legs.isEmpty else { return }
            self.routeDrawingAskedLegs.formUnion(legs.map(\.key))
            guard case let source = await Self.mapDataSource().holdingPublicServerWhileBlocked().withoutPublicServer(), source.answersWithoutPublicServer,
                  let fetched = try? await session.fetchOpenStreetMapAreas(alongDrawnLegs: legs.map { ($0.from, $0.to, $0.mode) },
                      source: source), fetched.added > 0 else { return }
            let widened = await self.ownerRouteLegRouter(session: session)
            guard self.session === session, self.routeDrawing.session?.tripID == tripID else { return }
            self.routeDrawing.router = widened
        }
    }
    /// A take ended: the legs left faint meanwhile (clicked while it ran) are asked about next.
    private func endRouteDrawingAreaPull(_ pull: UUID) {
        guard routeDrawingAreaPull == pull else { return }
        routeDrawingAreaPull = nil
        pullRouteDrawingAreas()
    }

    /// Looks for the walking paths between the readings of `pairs` in the stored road areas
    /// (`LibrarySession.estimateWalkPath`), once per set of pairs (`key`), and keeps them for the maps
    /// (`recallEstimateWalks`), and, where no path or none that fits its pair's time is found, the ground off every way the
    /// straight line between the readings crosses, on which no photo stands.
    /// No area is fetched: a pair no stored area holds keeps its straight estimate.
    /// Each pair's path is kept while the library's areas stay the same, so a new set of pairs, or a search
    /// stopped by one, looks only for the pairs not looked for yet.
    func findEstimateWalks(_ pairs: [RecallEstimateOnLine.WalkPair], key: Int) async {
        guard recallEstimateWalks.key != key, let session else { return }
        guard !pairs.isEmpty else { recallEstimateWalks = (key, [], [:]); return }
        let library = ObjectIdentifier(session)
        let areas = Set(((try? await session.ownerRouteAreas()) ?? []).map { "\($0.id.uuidString)|\($0.digest)" })
        guard self.session === session else { return }
        if estimateWalkPaths.library != library || estimateWalkPaths.areas != areas || estimateWalkPaths.paths.count > Self.mostKeptEstimateWalks {
            estimateWalkPaths = (library, areas, [:])
        }
        let wanted = Array(pairs.prefix(RecallEstimateOnLine.mostWalkPairs))
        let unknown = wanted.filter { estimateWalkPaths.paths[$0] == nil }
        // A few dozen pairs at a time, each run taken area by area; stopped, the runs found so far stay kept for the next set.
        for start in stride(from: 0, to: unknown.count, by: Self.estimateWalkRun) {
            let run = Array(unknown[start..<min(start + Self.estimateWalkRun, unknown.count)])
            let found: [RecallEstimateOnLine.WalkPair: RecallEstimateOnLine.WalkSearch]
            do { found = try await session.estimateWalks(run) } catch { return }
            guard self.session === session, estimateWalkPaths.library == library else { return }
            estimateWalkPaths.paths.merge(found) { _, new in new }
        }
        var lines: [RecallEstimateOnLine.Line] = [], misfits: [RecallEstimateOnLine.WalkPair: [Bool]] = [:]
        for pair in wanted {
            guard let search = estimateWalkPaths.paths[pair] else { continue }
            if let path = search.path, let line = RecallEstimateOnLine.walkLine(pair, path: path) { lines.append(line) }
            else if let misfit = RecallEstimateOnLine.misfit(pair, search: search) { misfits[pair] = misfit }
        }
        guard !Task.isCancelled else { return }
        recallEstimateWalks = (key, lines, misfits)
    }
    /// The most walking paths kept between sets of pairs before they are all let go.
    static let mostKeptEstimateWalks = 4_000
    /// How many pairs one search on the library takes at a time (`LibrarySession.estimateWalks`).
    static let estimateWalkRun = 32

    /// The leg router over the library's stored road areas, kept while the areas stay the same. When
    /// the areas cannot be read every leg falls back to its straight unknown link.
    private func ownerRouteLegRouter(session: LibrarySession) async -> OwnerRouteLegRouter {
        let areas = (try? await session.ownerRouteAreas()) ?? []
        if let held = ownerRouteRouter, held.library == ObjectIdentifier(session), held.router.areas == areas { return held.router }
        let router = OwnerRouteLegRouter(areas: areas) { [session] id in try await session.rawNetwork(datasetID: id) }
        ownerRouteRouter = (ObjectIdentifier(session), router)
        return router
    }

    // MARK: Closing

    /// Return or 저장: the route as drawn, one appended revision. The draft stays on the map until the
    /// refreshed lines arrive, so the old automatic line does not flash back. ⌘Z afterwards takes the
    /// save back ("경로 저장"): a new route is handed back to the automatic lines, an edited one drawn
    /// as it was before. While other work runs (photos taken out, the route worked out again) the save
    /// is taken at once and lands after that work, and its ⌘Z is there at once too.
    func saveRouteDrawing(undoManager: UndoManager?) {
        guard session != nil, let drawing = routeDrawing.session, !routeDrawing.isSaving else { return }
        // The drawing's own steps end here: an undo meanwhile would change what is being saved.
        routeDrawing.undoManager?.removeAllActions(withTarget: routeDrawing)
        routeDrawing.setSaving(true)
        let undoManager = undoManager ?? routeDrawing.undoManager
        let opened = routeDrawing.startToken, library = session
        let save = OwnerRouteSave()
        if let undoManager {
            if let routeID = drawing.editingRouteID {
                registerOwnerRevision({ save.previous }, routeID: routeID, undoing: { save.saved }, name: String(localized: "경로 저장"), undoManager: undoManager)
            } else {
                undoManager.registerUndo(withTarget: self) { store in
                    store.retractOwnerRoute({ save.routeID }, undoManager: undoManager, name: String(localized: "경로 저장"))
                }
                undoManager.setActionName(String(localized: "경로 저장"))
            }
        }
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 직접 그린 경로를 저장합니다…")) { store in
            // Another drawing opened meanwhile is not this one: nothing is saved for it.
            guard let session = store.session, store.routeDrawing.startToken == opened, store.routeDrawing.isSaving else {
                if store.routeDrawing.startToken == opened { store.routeDrawing.setSaving(false) }
                if store.session === library { store.status = String(localized: "그리던 경로가 그 사이 닫혀 저장하지 않았습니다") }
                return
            }
            store.saveRouteDrawing(save, session: session)
        }
    }

    private func saveRouteDrawing(_ save: OwnerRouteSave, session: LibrarySession) {
        perform(activity: String(localized: "직접 그린 경로 저장 중…")) {
            do {
                await self.routeDrawing.settle(timeout: .seconds(5))
                guard let current = self.routeDrawing.snapshot() else { self.routeDrawing.setSaving(false); return }
                let legs = self.routeDrawing.legs()
                let day = self.tripWorkspace.flatMap { try? self.recallDays(for: $0) }?.first { $0.id == current.dayKey }?.interval
                var previous: RecallOwnerRoute?
                if let id = current.editingRouteID {
                    previous = try await session.recallOwnerRouteHistory(tripID: current.tripID).last { $0.routeID == id && !$0.isRetracted }
                }
                let saved = try await session.saveRecallOwnerRoute(tripID: current.tripID, startPhotoID: current.start.photoID, endPhotoID: current.end.photoID,
                    waypoints: current.nodes.map(\.coordinate), legs: legs, editing: current.editingRouteID, day: day)
                save.routeID = saved.routeID; save.previous = previous?.id; save.saved = saved.id
                try await self.refreshTripWorkspaceIfLoaded()
                self.journalState = try await session.journalSnapshot()
                self.closeRouteDrawing()
                self.status = String(localized: "직접 그린 경로를 저장했습니다")
            } catch {
                if self.routeDrawing.session != nil { self.routeDrawing.setSaving(false) }
                throw error
            }
        }
    }

    /// 취소 or Esc: closes without asking. Unsaved points come back with ⌘Z ("경로 그리기 취소").
    func cancelRouteDrawing() {
        guard let snapshot = routeDrawing.snapshot(), !routeDrawing.isSaving else { return }
        let undoManager = routeDrawing.undoManager
        closeRouteDrawing()
        guard snapshot.edited, let undoManager else { return }
        registerDrawingReopen(snapshot, undoManager: undoManager)
    }

    private func registerDrawingReopen(_ snapshot: RecallOwnerRouteDraft.Snapshot, undoManager: UndoManager) {
        undoManager.registerUndo(withTarget: self) { store in
            // Only on the trip it was drawn on.
            guard store.selectedTripID == snapshot.tripID else { return }
            store.closeRouteDrawingForNewOne()
            store.beginRouteDrawing(snapshot, preloaded: [:])
            undoManager.registerUndo(withTarget: store) { again in again.cancelRouteDrawing() }
        }
        undoManager.setActionName(String(localized: "경로 그리기 취소"))
    }

    /// Another drawing opens or the day changes: the one open now closes as with 취소, and the status
    /// line says how to get it back.
    func closeRouteDrawingForNewOne() {
        if routeDrawing.hasUnsavedChanges {
            let undoable = routeDrawing.undoManager != nil
            cancelRouteDrawing()
            if undoable { status = String(localized: "그리던 경로를 닫았습니다 · ⌘Z로 되살립니다") }
        } else { closeRouteDrawing() }
    }

    /// Closes the drawing with its own undo steps: they cannot act on a drawing no longer open. The
    /// time filter the drawing turned off comes back.
    func closeRouteDrawing() {
        if let undoManager = routeDrawing.undoManager { undoManager.removeAllActions(withTarget: routeDrawing) }
        routeDrawing.end()
        if let filter = routeDrawingTimeFilter {
            routeDrawingTimeFilter = nil
            if recallDayPresentation.timeFilter != filter { recallDayPresentation.timeFilter = filter }
        }
    }

    // MARK: Saved routes

    /// The owner route whose time covers a stretch, if any.
    func ownerRoute(covering start: Date, end: Date) -> UUID? {
        ownerRouteSpans.first { RecallOwnerRouteCoverage.covers(start: start, end: end, spans: [$0.value]) }?.key
    }

    /// An earlier hand-drawn or pinned route that the map draws over this stretch.
    func hasEarlierDrawnRoute(start: Date, end: Date) -> Bool {
        (recallMapState?.map.layers ?? []).contains { layer in
            layer.ownerRouteID == nil && layer.kind == .reviewedHypothesis
                && (layer.title == RecallOwnerRoute.title || layer.title.hasPrefix("사용자 핀"))
                && layer.start < end && layer.end > start
        }
    }

    /// ⌘Z of a new route's save: the route's time goes back to the automatic lines. Appended; ⌘Z draws it
    /// again and ⇧⌘Z hands it back once more. The inverse step is registered before the work starts, so
    /// an undo registers its redo and a redo its undo; while other work runs, each lands after it.
    /// The route is named by a closure: the save ⌘Z takes back may still be waiting to land, and its
    /// route is known only then. One that never landed has nothing to take back.
    private func retractOwnerRoute(_ route: @escaping @MainActor () -> UUID?, undoManager: UndoManager?, name: String) {
        guard session != nil else { return }
        if let routeID = route(), routeDrawing.session?.editingRouteID == routeID { closeRouteDrawing() }
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { store in store.restoreOwnerRoute(route, undoManager: undoManager, name: name) }
            undoManager.setActionName(name)
        }
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 자동 경로로 되돌립니다…")) { store in
            guard let session = store.session, let routeID = route() else { return }
            store.perform(activity: String(localized: "자동 경로로 되돌리는 중…")) {
                if store.routeDrawing.session?.editingRouteID == routeID { store.closeRouteDrawing() }
                _ = try await session.retractRecallOwnerRoute(routeID: routeID)
                try await store.refreshAfterRouteChange(session)
                store.status = String(localized: "자동 경로로 되돌렸습니다")
            }
        }
    }

    /// Draws a handed-back route again as it was last drawn.
    private func restoreOwnerRoute(_ route: @escaping @MainActor () -> UUID?, undoManager: UndoManager, name: String) {
        guard session != nil else { return }
        undoManager.registerUndo(withTarget: self) { store in store.retractOwnerRoute(route, undoManager: undoManager, name: name) }
        undoManager.setActionName(name)
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 직접 그린 경로를 다시 그립니다…")) { store in
            guard let session = store.session, let routeID = route() else { return }
            store.perform(activity: String(localized: "직접 그린 경로를 다시 그리는 중…")) {
                _ = try await session.restoreRecallOwnerRoute(routeID: routeID)
                try await store.refreshAfterRouteChange(session)
                store.status = String(localized: "직접 그린 경로를 다시 그렸습니다")
            }
        }
    }

    /// Registers drawing revision `revisionID` of a route again as the step that undoes `other`; its own
    /// undo draws `other` again. Used for taking back the save of an edited route, and redoing it. Both
    /// are read when the step runs, after the save they come from has landed.
    private func registerOwnerRevision(_ revisionID: @escaping @MainActor () -> UUID?, routeID: UUID, undoing other: @escaping @MainActor () -> UUID?,
                                       name: String, undoManager: UndoManager) {
        undoManager.registerUndo(withTarget: self) { store in
            store.registerOwnerRevision(other, routeID: routeID, undoing: revisionID, name: name, undoManager: undoManager)
            store.afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 직접 그린 경로를 다시 그립니다…")) { store in
                guard let session = store.session, let revisionID = revisionID() else { return }
                store.perform(activity: String(localized: "직접 그린 경로를 다시 그리는 중…")) {
                    if store.routeDrawing.session?.editingRouteID == routeID { store.closeRouteDrawing() }
                    _ = try await session.restoreRecallOwnerRoute(revisionID: revisionID)
                    try await store.refreshAfterRouteChange(session)
                }
            }
        }
        undoManager.setActionName(name)
    }

    /// 자동 경로로 되돌리기 on a hop (`revertHop`): every part in `parts` is taken back in one go, each appended
    /// so its history stays: the owner's route drawn over the move, the earlier pinned or hand-drawn route
    /// standing for it, its saved stages (the pin before the stages under it, which it goes with) and the mode
    /// saved on its move. The ⌘Z putting all of them back (`putBackHop`) is registered at once, before any of
    /// it is written. A pinned route or stages belong to the analysis they were saved on and are carried to the
    /// next, so while other work runs, or the analysis waits to be worked out again, they are looked for
    /// afterwards, by the hop's time.
    func takeBackHop(_ parts: HopRevertParts, undoManager: UndoManager?) {
        guard session != nil, drawableWorkspace != nil else { return }
        parts.takenBack = true
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { store in store.putBackHop(parts, undoManager: undoManager) }
            undoManager.setActionName(Self.revertActionName)
        }
        if let mode = parts.mode {
            saveHopModeAgain(tripID: parts.tripID, analysisID: parts.analysisID, movementID: parts.movementID, mode: nil, name: nil,
                replacing: (mode.mode, mode.name), previewID: parts.previewID, undoManager: nil, actionName: nil)
        }
        guard parts.ownerRouteID != nil || parts.pinID != nil || parts.partitionID != nil || parts.looksForPins || parts.looksForStages else { return }
        let tripID = parts.tripID
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 자동 경로로 되돌립니다…"), untilAnalyzed: tripID) { store in
            // A ⌘Z pressed before this landed has already asked for the parts to stand: nothing is taken back.
            guard let session = store.session, store.selectedTripID == tripID, parts.takenBack, !parts.landed else { return }
            parts.landed = true
            store.perform(activity: String(localized: "자동 경로로 되돌리는 중…")) {
                if let routeID = parts.ownerRouteID {
                    if store.routeDrawing.session?.editingRouteID == routeID { store.closeRouteDrawing() }
                    _ = try await session.retractRecallOwnerRoute(routeID: routeID)
                }
                // Rows put back on an analysis the trip has since been worked out again from were carried to the new
                // one: they are looked for there.
                if let rows = parts.rowsAnalysisID, rows != store.tripWorkspace?.analysis?.id {
                    parts.looksForPins = parts.looksForPins || parts.pinID != nil
                    parts.looksForStages = parts.looksForStages || parts.partitionID != nil
                    parts.pinID = nil; parts.partitionID = nil
                }
                if parts.looksForPins {
                    parts.pinID = try await session.activeRecallPinnedRouteID(tripID: tripID, movementID: parts.movementID,
                        start: parts.start, end: parts.end)
                }
                if parts.looksForStages {
                    let partitions = store.recallRoutePartitions.map(\.revision)
                    parts.partitionID = (partitions.first { $0.movementID == parts.movementID }
                        ?? partitions.first { $0.start <= parts.start && $0.end >= parts.end })?.id
                }
                // Looked for once: ⇧⌘Z takes back the very rows ⌘Z put back.
                parts.looksForPins = false; parts.looksForStages = false
                if let pinID = parts.pinID {
                    let row = try await session.retractRecallPinnedRoute(id: pinID, reason: "일정에서 자동 경로로 되돌림")
                    parts.pinID = row.id; parts.rowsAnalysisID = row.analysisID
                }
                if let partitionID = parts.partitionID {
                    let row = try await session.retractRecallRoutePartition(id: partitionID, reason: "일정에서 자동 경로로 되돌림")
                    parts.partitionID = row.id; parts.rowsAnalysisID = row.analysisID
                }
                try await store.refreshAfterRouteChange(session)
                store.status = String(localized: "자동 경로로 되돌렸습니다")
            }
        }
    }

    /// ⌘Z of 자동 경로로 되돌리기: what it took back stands again, in the reverse order (the stages before the
    /// pin over them), each appended once more. Its ⇧⌘Z takes it all back again.
    func putBackHop(_ parts: HopRevertParts, undoManager: UndoManager) {
        guard session != nil else { return }
        parts.takenBack = false
        undoManager.registerUndo(withTarget: self) { store in store.takeBackHop(parts, undoManager: undoManager) }
        undoManager.setActionName(Self.revertActionName)
        if let mode = parts.mode {
            saveHopModeAgain(tripID: parts.tripID, analysisID: parts.analysisID, movementID: parts.movementID, mode: mode.mode, name: mode.name,
                replacing: (nil, nil), previewID: nil, undoManager: nil, actionName: nil)
        }
        // The take-back may not have landed yet: what it takes back, and whether it did, is read when this runs.
        guard parts.ownerRouteID != nil || parts.pinID != nil || parts.partitionID != nil || parts.looksForPins || parts.looksForStages
        else { return }
        let tripID = parts.tripID
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 경로를 다시 그립니다…"), untilAnalyzed: tripID) { store in
            // A take-back that never landed (this ⌘Z came first, or another trip was open) has nothing to put back,
            // and a ⇧⌘Z pressed meanwhile wants it taken back still.
            guard let session = store.session, store.selectedTripID == tripID, !parts.takenBack, parts.landed else { return }
            parts.landed = false
            guard parts.ownerRouteID != nil || parts.pinID != nil || parts.partitionID != nil else { return }
            store.perform(activity: String(localized: "경로를 다시 그리는 중…")) {
                // On the analysis standing now: one worked out again since the revert gets them on the same move.
                if let partitionID = parts.partitionID {
                    let row = try await session.restoreRecallRoutePartition(id: partitionID, reason: "자동 경로로 되돌리기를 취소함")
                    parts.partitionID = row.id; parts.rowsAnalysisID = row.analysisID
                }
                if let pinID = parts.pinID {
                    let row = try await session.restoreRecallPinnedRoute(id: pinID, reason: "자동 경로로 되돌리기를 취소함")
                    parts.pinID = row.id; parts.rowsAnalysisID = row.analysisID
                }
                if let routeID = parts.ownerRouteID { _ = try await session.restoreRecallOwnerRoute(routeID: routeID) }
                try await store.refreshAfterRouteChange(session)
                store.status = String(localized: "되돌리기 전의 경로를 다시 그렸습니다")
            }
        }
    }

    /// What a change to a drawn route waits for: a library task (photos taken out, the route worked out
    /// again) and a trip being read in.
    static let routeChangeWaitsFor: Set<OwnerWork.Kind> = [.libraryTask, .tripOpening]

    /// Whether the analysis of `tripID`, open now, is still to be worked out again by a pass to come: one
    /// queued (`recalculateSoon`), or an in-place time or place edit, or a stop, still written or waiting out
    /// the pause before it queues its pass. The analysis goes stale at such a write, a moment before its pass
    /// is queued; a choice on a move made then waits for that pass instead of finding no current move.
    func routePassComing(for tripID: UUID) -> Bool {
        guard let workspace = tripWorkspace, workspace.revision.trip.id == tripID else { return false }
        if inPlaceEdits.queuesPass { return true }
        guard workspace.isAnalysisStale else { return false }
        return !itinerary.daysToRecalculate.isEmpty || itinerary.photosToRecalculate != nil
            || (placeStopState.tripID == tripID && (placeStopState.writes != nil || !placeStopState.changedTimes.isEmpty))
    }

    /// Runs `action` at once when no such work runs. Otherwise the owner's step is taken now: the status
    /// line says what follows, and it runs once that work ends, on the same library. Steps taken one after
    /// another run in the order they were taken. `untilAnalyzed`: while a pass is to come for that trip's
    /// analysis (`routePassComing`), that pass goes first too.
    func afterOwnerWork(_ waiting: String, untilAnalyzed tripID: UUID? = nil, _ action: @escaping @MainActor (ArchiveStore) -> Void) {
        let kinds = Self.routeChangeWaitsFor
        func waits(_ store: ArchiveStore) -> Bool {
            store.ownerWork.isActive(kinds) || tripID.map(store.routePassComing) == true
        }
        guard waits(self) else { action(self); return }
        status = waiting
        let session = self.session
        Task { @MainActor [weak self] in
            while let self, waits(self) {
                // The queued pass starts a moment after the last change; it then holds the library task.
                if self.ownerWork.isActive(kinds) { _ = await self.ownerWork.idle(of: kinds) }
                else { try? await Task.sleep(for: .milliseconds(200)) }
            }
            guard let self, self.session === session else { return }
            action(self)
        }
    }

    private func refreshAfterRouteChange(_ session: LibrarySession) async throws {
        try await refreshTripWorkspaceIfLoaded()
        journalState = try await session.journalSnapshot()
    }
}

/// A save of a drawn route whose ⌘Z can come before it lands: the route and the revisions it went from
/// and to, set once it is saved.
@MainActor private final class OwnerRouteSave {
    var routeID: UUID?
    var previous: UUID?
    var saved: UUID?
}

/// What one 자동 경로로 되돌리기 took back on a hop, filled in as each part lands, so its ⌘Z puts back exactly
/// those parts and its ⇧⌘Z takes them back again. A pin's and the stages' ids are the rows standing now: the
/// retracting row while taken back, the restoring one while put back.
@MainActor final class HopRevertParts {
    let tripID: UUID, analysisID: UUID, movementID: UUID, start: Date, end: Date
    var ownerRouteID: UUID?
    var pinID: UUID?, partitionID: UUID?
    /// The pin and the stages are looked for when the step first lands, on the analysis standing then.
    var looksForPins = false, looksForStages = false
    /// What the owner asked for last (taken back by the revert or its ⇧⌘Z, put back by its ⌘Z), and what
    /// landed last. Each step is queued behind other work and decides when it runs, so a ⌘Z pressed before
    /// the revert landed cancels it rather than finding nothing to put back.
    var takenBack = false, landed = false
    /// The analysis the pin's and the stages' rows were last written on.
    var rowsAnalysisID: UUID?
    /// The mode saved on the move and its 기타 name, and the request whose preview the save drops.
    var mode: (mode: TravelMode, name: String?)?
    var previewID: String?
    init(tripID: UUID, analysisID: UUID, movementID: UUID, start: Date, end: Date) {
        self.tripID = tripID; self.analysisID = analysisID; self.movementID = movementID; self.start = start; self.end = end
    }
}
