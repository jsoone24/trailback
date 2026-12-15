import AppKit
import Foundation
import JourneyCore
import MapKit

/// The open trip's 위치 (places without a photo) and 제안 행 (landmarks and airports the app proposes).
/// Every finished gesture is kept at once and is one ⌘Z step; the days it touched are worked out
/// again once the edits pause, so a stop becomes a place the route passes through.
extension ArchiveStore {
    /// The stops of the open trip, in time order.
    var placeStops: [TripPlaceStop] {
        placeStopState.tripID == tripWorkspace?.revision.trip.id ? placeStopState.stops : []
    }

    /// Reads the open trip's stops from the library; a write still on its way keeps what is shown.
    func loadPlaceStops(tripID: UUID?) {
        guard let session, let tripID else { placeStopState.reset(tripID: nil, revisions: []); return }
        Task { [weak self] in
            let revisions = (try? await session.tripPlaceStopRevisions(tripID: tripID)) ?? []
            guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
            if self.placeStopState.tripID != tripID || self.placeStopState.writes == nil {
                self.placeStopState.reset(tripID: tripID, revisions: revisions)
            }
        }
    }

    // MARK: Stops

    /// Puts a new 위치 in the gap `slot`: at `time` (else ≈ the gap's middle, kept as an estimate) and
    /// at `coordinate` (else on the line between the items either side). Returns the new stop's id.
    @discardableResult
    func addPlaceStop(after slot: RecallPlaceStopSlot, name: String, coordinate: GeoCoordinate? = nil, time: Date? = nil,
                      timeIsEstimate: Bool? = nil, kind: TripPlaceStop.Kind = .place, source: TripPlaceStop.Source = .mapPoint, suggestionKey: String? = nil,
                      id: UUID = UUID(), actionName: String = String(localized: "위치 추가"), undoManager: UndoManager?) -> UUID? {
        guard let tripID = editableTripID, let at = time ?? slot.time,
              let place = coordinate ?? slot.coordinate(at: at) ?? slot.afterCoordinate ?? slot.beforeCoordinate else { return nil }
        let stop = TripPlaceStop(id: id, tripID: tripID, name: name, coordinate: place, time: at, timeIsEstimate: timeIsEstimate ?? (time == nil),
                                 kind: kind, source: source, suggestionKey: suggestionKey)
        commitPlaceStops([stop], actionName: actionName, undoManager: undoManager)
        return stop.id
    }

    /// Changes a stop's name, place, time or kind: one ⌘Z step named `actionName`. A stop kept here
    /// only (`unsaved`) is kept in the library from this change on, and the step adds it (위치 추가).
    func updatePlaceStop(_ id: UUID, name: String? = nil, coordinate: GeoCoordinate? = nil, time: Date? = nil, timeIsEstimate: Bool? = nil,
                         kind: TripPlaceStop.Kind? = nil, source: TripPlaceStop.Source? = nil, actionName: String, undoManager: UndoManager?) {
        guard let stop = placeStopState.stop(id), stop.isActive else { return }
        let next = stop.revised(name: name, coordinate: coordinate, time: time, timeIsEstimate: timeIsEstimate, kind: kind, source: source)
        let adding = placeStopState.unsaved.remove(id) != nil
        guard adding || next.name != stop.name || next.coordinate != stop.coordinate || next.time != stop.time
                || next.timeIsEstimate != stop.timeIsEstimate || next.kind != stop.kind || next.source != stop.source else { return }
        commitPlaceStops([next], actionName: adding ? String(localized: "위치 추가") : actionName, undoManager: undoManager, adding: adding ? [id] : [])
    }
    func movePlaceStop(_ id: UUID, to coordinate: GeoCoordinate, undoManager: UndoManager?) {
        updatePlaceStop(id, coordinate: coordinate, actionName: String(localized: "위치 옮기기"), undoManager: undoManager)
    }
    func renamePlaceStop(_ id: UUID, to name: String, undoManager: UndoManager?) {
        updatePlaceStop(id, name: name, actionName: String(localized: "위치 이름 바꾸기"), undoManager: undoManager)
    }
    /// A time the owner typed: no longer an estimate.
    func setPlaceStopTime(_ id: UUID, _ time: Date, undoManager: UndoManager?) {
        updatePlaceStop(id, time: time, timeIsEstimate: false, actionName: String(localized: "시간 바꾸기"), undoManager: undoManager)
    }
    /// Takes a stop out of the itinerary (일정에서 빼기). A stop made from a suggestion makes it a
    /// suggestion again.
    func removePlaceStop(_ id: UUID, undoManager: UndoManager?) {
        guard let stop = placeStopState.stop(id), stop.isActive else { return }
        if placeStopState.unsaved.contains(id) { discardUnsavedPlaceStop(id); return }
        placeStopState.provisional.remove(id)
        if placeStopState.naming == id { placeStopState.naming = nil }
        if placeStopState.placing?.stopID == id { placeStopState.placing = nil }
        commitPlaceStops([stop.revised(state: .removed)], actionName: String(localized: "위치 빼기"), undoManager: undoManager)
    }

    /// Keeps the revisions at once, as one undo step whose undo keeps each stop's revision before them
    /// (a stop that was not there, or was kept here only, `adding`, is removed), and works the days they
    /// touched out again. Revisions of stops kept here only stay here: no step, no write.
    func commitPlaceStops(_ revisions: [TripPlaceStop], actionName: String, undoManager: UndoManager?, adding: Set<UUID> = []) {
        guard let session, let tripID = revisions.first?.tripID, tripID == editableTripID else { return }
        if revisions.allSatisfy({ placeStopState.unsaved.contains($0.id) }) { placeStopState.append(revisions); return }
        let before = revisions.map { revision in adding.contains(revision.id) ? nil : placeStopState.stop(revision.id) }
        if let undo = undoManager ?? NSApp.keyWindow?.undoManager {
            // Registered now, so that while an undo runs this registration becomes its redo. The undo's
            // revisions are made when it runs: dated then, they are the newest of their stops.
            undo.registerUndo(withTarget: self) { store in
                guard store.placeStopState.tripID == tripID else { return }
                let inverse = zip(revisions, before).map { revision, old in
                    old.map { $0.revised() } ?? revision.revised(state: .removed)
                }
                store.commitPlaceStops(inverse, actionName: actionName, undoManager: undo)
            }
            undo.setActionName(actionName)
        }
        // The step that made a stop, while it is the last: Esc in its name field undoes it.
        placeStopState.lastAdded = revisions.count == 1 && before[0] == nil && revisions[0].isActive ? revisions[0].id : nil
        placeStopState.append(revisions)
        placeStopState.changedTimes += revisions.map(\.time) + before.compactMap { $0?.time }
        savePlaceStopRevisions(revisions, session: session, tripID: tripID)
    }

    /// Writes revisions after the ones before them, then works the touched days out again.
    private func savePlaceStopRevisions(_ revisions: [TripPlaceStop], session: LibrarySession, tripID: UUID) {
        let previous = placeStopState.writes
        placeStopState.writeCount &+= 1
        let token = placeStopState.writeCount
        placeStopState.writes = Task { [weak self] in
            await previous?.value
            do { _ = try await session.savePlaceStops(revisions) }
            catch {
                guard let self else { return }
                self.reportOnStatusLine("위치를 저장하지 못했습니다", error)
                if self.placeStopState.writeCount == token { self.placeStopState.writes = nil; self.loadPlaceStops(tripID: tripID) }
                return
            }
            guard let self else { return }
            if self.placeStopState.writeCount == token { self.placeStopState.writes = nil }
            self.schedulePlaceStopRecalculation(tripID: tripID)
        }
    }

    /// About a second after the last change: the days the changes touched are worked out again on the
    /// status line, with the window usable, in the pass other edits made meanwhile queue (`recalculateSoon`);
    /// it runs once other work has ended. Their moves lose their roads when the analysis the stops made
    /// stale is worked out again, and only those are matched; every other road stays.
    private func schedulePlaceStopRecalculation(tripID: UUID) {
        placeStopState.recalculation?.cancel()
        placeStopState.recalculation = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self, self.selectedTripID == tripID, let workspace = self.tripWorkspace,
                  workspace.revision.trip.id == tripID, !workspace.isHistorical,
                  let days = try? self.recallDays(for: workspace) else { return }
            let times = self.placeStopState.changedTimes
            self.placeStopState.changedTimes = []
            let touched = days.filter { day in times.contains { day.contains($0) } }
            guard !touched.isEmpty else { return }
            self.recalculateSoon(photos: [], days: touched, tripID: tripID)
        }
    }

    private var editableTripID: UUID? {
        guard let workspace = tripWorkspace, !workspace.isHistorical else { return nil }
        return workspace.revision.trip.id
    }

    // MARK: Suggestions

    /// The 제안 행 of a day (of the whole trip without one), in time order: its unanswered landmark
    /// visits and the airports of its flights the photos were taken away from.
    func placeSuggestions(on day: TripRecallDay?) -> [RecallPlaceSuggestion] {
        guard let workspace = tripWorkspace, !workspace.isHistorical else { return [] }
        let all = RecallPlaceSuggestions.landmarks(recallLandmarkVisits) + airportSuggestions
        return all.filter { day?.contains($0.time) ?? true }.sorted { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }
    }
    /// The airport suggestions of the open trip, worked out behind the screen (`refreshAirportSuggestions`),
    /// without those a run of flights the owner chose only flew over (`RecallPlaceSuggestions.withoutFlownOver`):
    /// the runs are read as they are drawn now, so one joined or parted later is followed at once.
    var airportSuggestions: [RecallPlaceSuggestion] {
        guard placeStopState.tripID == tripWorkspace?.revision.trip.id else { return [] }
        let directions = appleRecallDirections
        // The runs are not observed; they change with `hopRevision`, which is.
        _ = directions.hopRevision
        let joined = directions.joinedFlights.map {
            RecallPlaceSuggestions.FlownRun(span: DateInterval(start: $0.start, end: max($0.start, $0.end)), from: $0.from, to: $0.to)
        }
        return RecallPlaceSuggestions.withoutFlownOver(placeStopState.airports, joined: joined)
            .filter { !placeStopState.answeredSuggestions.contains($0.id) }
    }

    /// Works out which airports the open trip's flights left from and reached, when the trip's photos,
    /// stops, flights or airport catalog changed since the last time.
    func refreshAirportSuggestions() {
        guard let workspace = tripWorkspace, !workspace.isHistorical, let catalog = recallAirportCatalog,
              placeStopState.tripID == workspace.revision.trip.id else { return }
        let key = "\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? ""):\(workspace.photos.count):\(placeStopState.mapKey)"
            + ":\(catalog.sourceDigest):\(photoEstimates.count):\(mapAwayPhotoIDs.count)"
            + ":" + ticketFlights.map { "\($0.ticket.readingID(5)):\($0.tookOff.timeIntervalSince1970):\($0.landed.timeIntervalSince1970)" }.joined(separator: ",")
        guard placeStopState.airportKey != key else { return }
        placeStopState.airportKey = key
        let points = placeStopLinkPoints(workspace)
        let flights = savedFlightIntervals(workspace), infers = !workspace.unusedModes.contains(.flight), grounded = workspace.flightlessDays
        let tripID = workspace.revision.trip.id, tickets = ticketFlights
        placeStopState.airportTask?.cancel()
        placeStopState.airportTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                // Every one, answered or not: `airportSuggestions` leaves out the answered ones as they change.
                RecallPlaceSuggestions.airportsAndFlights(points: points, catalog: catalog, flights: flights, infersFlights: infers,
                                                          grounded: grounded, tickets: tickets)
            }.value
            guard let self, !Task.isCancelled, self.placeStopState.tripID == tripID else { return }
            if self.placeStopState.airports != found.suggestions { self.placeStopState.airports = found.suggestions }
            if self.placeStopState.flights != found.flights { self.placeStopState.flights = found.flights }
        }
    }

    /// The trip's located photos where the map shows them, and its stops: the points its links pass.
    func placeStopLinkPoints(_ workspace: TripWorkspace) -> [RecallConnectorBuilder.Point] {
        let away = mapAwayPhotoIDs
        let photos = workspace.photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard let time = photo.time, let coordinate = shownCoordinate(of: photo), !coordinate.isNullIsland, !away.contains(photo.id) else { return nil }
            return .init(time: time, coordinate: coordinate, pinned: photo.locationBasis == .humanAnchor)
        }
        return photos + placeStopConnectorPoints
    }
    /// The stops as points the map's links pass through: positions the owner set, kept against the
    /// impossible-trip check like a photo the owner placed.
    var placeStopConnectorPoints: [RecallConnectorBuilder.Point] {
        placeStops.compactMap { stop in
            guard !placeStopState.unsaved.contains(stop.id) else { return nil }
            return stop.coordinate.map { .init(time: stop.time, coordinate: $0, pinned: true) }
        }
    }
    private func savedFlightIntervals(_ workspace: TripWorkspace) -> [DateInterval] {
        guard let analysis = workspace.analysis else { return [] }
        let latest = Dictionary((snapshot?.trips.reviews ?? []).filter { $0.analysisID == analysis.id }.map { ($0.candidateID, $0) },
            uniquingKeysWith: { _, newer in newer })
        return analysis.movements.filter { movement in
            guard let review = latest[movement.id] else { return false }
            return review.decision == .accepted && review.mode == .flight && movement.end > movement.start
        }.map { DateInterval(start: $0.start, end: $0.end) }
    }

    /// [+ 일정에 추가]: a landmark becomes the itinerary's heading for its photos (명소 추가); an airport
    /// becomes a 위치 at its estimated time (제안 추가).
    func acceptSuggestion(_ suggestion: RecallPlaceSuggestion, undoManager: UndoManager?) {
        switch suggestion.kind {
        case .landmark(let visitID):
            guard let visit = recallLandmarkVisits?.visit(visitID) else { return }
            answerLandmarkVisit(visit, .confirmed, undoManager: undoManager)
        case .airport(let airportID, _):
            guard let coordinate = suggestion.coordinate else { return }
            let id = TripPlaceStop.id(forSuggestion: suggestion.id)
            if let old = placeStopState.stop(id) {
                commitPlaceStops([old.revised(name: suggestion.title, coordinate: coordinate, time: suggestion.time, timeIsEstimate: true,
                                              state: .active)], actionName: String(localized: "제안 추가"), undoManager: undoManager)
            } else {
                addPlaceStop(after: RecallPlaceStopSlot(), name: suggestion.title, coordinate: coordinate, time: suggestion.time,
                             timeIsEstimate: true, kind: .airportTerminal, source: .airport(id: airportID), suggestionKey: suggestion.id,
                             id: id, actionName: String(localized: "제안 추가"), undoManager: undoManager)
            }
        }
    }

    /// [×]: a landmark is not this place (추천 지우기); an airport is not offered again (제안 지우기).
    /// The photos stay as they are.
    func dismissSuggestion(_ suggestion: RecallPlaceSuggestion, undoManager: UndoManager?) {
        switch suggestion.kind {
        case .landmark(let visitID):
            guard let visit = recallLandmarkVisits?.visit(visitID) else { return }
            answerLandmarkVisit(visit, .rejected, undoManager: undoManager)
        case .airport(let airportID, _):
            guard let tripID = editableTripID, let coordinate = suggestion.coordinate else { return }
            let id = TripPlaceStop.id(forSuggestion: suggestion.id)
            let dismissed = placeStopState.stop(id)?.revised(state: .dismissed)
                ?? TripPlaceStop(id: id, tripID: tripID, name: suggestion.title, coordinate: coordinate, time: suggestion.time, timeIsEstimate: true,
                                 kind: .airportTerminal, source: .airport(id: airportID), suggestionKey: suggestion.id, state: .dismissed)
            commitPlaceStops([dismissed], actionName: String(localized: "제안 지우기"), undoManager: undoManager)
        }
    }

    /// 모두 추가: every suggestion of the day at once, as one ⌘Z step.
    func acceptAllSuggestions(on day: TripRecallDay, undoManager: UndoManager?) {
        let suggestions = placeSuggestions(on: day)
        guard !suggestions.isEmpty else { return }
        let undo = undoManager ?? NSApp.keyWindow?.undoManager
        undo?.beginUndoGrouping()
        for suggestion in suggestions { acceptSuggestion(suggestion, undoManager: undo) }
        undo?.setActionName(String(localized: "제안 모두 추가"))
        undo?.endUndoGrouping()
    }

    // MARK: Placing on the map

    /// The gap's 위치 (one click, no dialog): a provisional stop at ≈ the gap's middle, on the line between
    /// its neighbours, with its name field open and the map placing it. Kept here only, out of the
    /// library and the route, until it is named or placed; Esc in the field takes it out again, leaving
    /// no ⌘Z step. A gap with no located neighbour waits for a click on the map to make the stop.
    @discardableResult func beginPlaceStop(in slot: RecallPlaceStopSlot, undoManager: UndoManager?) -> UUID? {
        // A gap whose neighbours have no place starts where the day's route or photos put its time, so the
        // row and its name field still open here, in the gap, rather than only a hint on the status line.
        // Between two places far apart (a flight, a long drive) the middle of the line is nowhere the owner
        // stood: the stop starts where they were just before, and a click on the map moves it.
        let farApart = if let a = slot.afterCoordinate, let b = slot.beforeCoordinate { GeoMath.distance(a, b) > 5_000 } else { false }
        guard let tripID = editableTripID, let time = slot.time,
              let place = (farApart ? slot.afterCoordinate : slot.coordinate(at: time)) ?? slotCoordinate(at: time, excluding: []) else {
            beginPlacingStop(.new(slot)); return nil
        }
        let stop = TripPlaceStop(tripID: tripID, name: "", coordinate: place, time: time, timeIsEstimate: true, kind: .place, source: .mapPoint)
        placeStopState.unsaved.insert(stop.id)
        placeStopState.append([stop])
        placeStopState.provisional.insert(stop.id)
        placeStopState.naming = stop.id
        beginPlacingStop(.stop(stop.id))
        return stop.id
    }

    /// The map's `.placing(.placeStop)`: the next click on the day map makes the new stop there, or
    /// moves the stop. The status line says so; Esc (`cancelPlacingStop`), the stop's name field or
    /// another day (`placeStopDayChanged`) ends it.
    func beginPlacingStop(_ placing: RecallPlaceStopPlacing) {
        guard editableTripID != nil else { return }
        endMapPlacing()
        placeStopState.placing = placing
        // A move's end says so in its own row, in its name's place: the status line says it once only.
        if case .hopEnd = placing {} else { status = String(localized: "지도를 클릭해 위치를 정하세요") }
        // The day map closes in on the stop, so where it stands now, and where a click puts it, is in view.
        if let id = placing.stopID, let coordinate = placeStopState.stop(id)?.coordinate {
            showPlaceOnMap(markID: "stop:\(id)", coordinate: coordinate)
        }
        if case .hopEnd(let target) = placing, let point = target.searchPoint {
            showPlaceOnMap(markID: "hop-end:\(target.rowKey)", coordinate: point)
        }
    }
    func endPlacingStop() {
        guard placeStopState.placing != nil else { return }
        placeStopState.placing = nil
        if status.hasPrefix("지도를 클릭해 위치를") || status.hasPrefix("이 이동의 날 지도를")
            || status == String(localized: "지도를 클릭해 위치를 정하세요") || status == String(localized: "이 이동의 날 지도를 클릭하세요 · Esc: 그만두기") { status = "" }
    }
    /// Esc or 그만두기 while placing: a stop made a moment ago goes again, as it does from its name field.
    func cancelPlacingStop(undoManager: UndoManager?) {
        if let id = placeStopState.placing?.stopID, placeStopState.naming == id { cancelNamingPlaceStop(id, undoManager: undoManager) }
        endPlacingStop()
    }
    /// Another day on screen: a click on its map no longer places anything.
    func placeStopDayChanged() { endPlacingStop() }
    /// A click on the map while placing: one undo step, then the mode ends. A new stop is named from the
    /// place store where it has a name for the point, else "지도에서 찍은 자리", and its name field opens.
    /// A stop is only moved on its own day's map.
    func placeStopTapped(at coordinate: GeoCoordinate, on day: TripRecallDay?, undoManager: UndoManager?) {
        guard let placing = placeStopState.placing else { return }
        // A move's end is placed only on the map of the move's day (a move's end on the day before is its
        // row's day too); a click on another day's map leaves it waiting for one on its own.
        if case .hopEnd(let target) = placing, let day, !day.contains(target.time), !target.rowKey.hasSuffix("@" + day.id) {
            status = String(localized: "이 이동의 날 지도를 클릭하세요 · Esc: 그만두기")
            return
        }
        placeStopState.placing = nil
        if status.hasPrefix("지도를 클릭해 위치를") || status.hasPrefix("이 이동의 날 지도를")
            || status == String(localized: "지도를 클릭해 위치를 정하세요") || status == String(localized: "이 이동의 날 지도를 클릭하세요 · Esc: 그만두기") { status = "" }
        switch placing {
        case .stop(let id):
            guard let stop = placeStopState.stop(id), day?.contains(stop.time) ?? true else { return }
            movePlaceStop(id, to: coordinate, undoManager: undoManager)
        case .hopEnd(let target):
            changeHopEnd(target, to: target.change(choosing: coordinate, name: nil), undoManager: undoManager)
        case .new(let slot):
            guard let id = addPlaceStop(after: slot, name: RecallHopEndTarget.mapPointName, coordinate: coordinate, undoManager: undoManager) else { return }
            placeStopState.provisional.insert(id)
            placeStopState.naming = id
            nameStopFromPlaceStore(id, at: coordinate)
        }
    }
    /// A stop made by a click on the map is named from the place store where it has a name for the
    /// point, as part of the same gesture: the name joins the stop's revision, not a step of its own.
    func nameStopFromPlaceStore(_ id: UUID, at coordinate: GeoCoordinate) {
        Task { [weak self] in
            let source = await Self.placeSource()
            self?.noteStoreBlock(source.block)
            // Without the store file the hosted place pack names the point: what its name reads is
            // fetched first, for two seconds at most.
            let name = await Task.detached(priority: .userInitiated) { try? await source.naming(coordinate, within: .seconds(2))?.placeName(at: coordinate) }.value
            guard let self, let name, self.placeStopState.stop(id)?.name == RecallHopEndTarget.mapPointName else { return }
            if let stop = self.placeStopState.stop(id) {
                let named = stop.revised(name: name.name, kind: name.placeClass.isLandmark ? .landmark : .place, source: .catalog(key: name.key))
                self.placeStopState.append([named])
                if let session = self.session { self.savePlaceStopRevisions([named], session: session, tripID: stop.tripID) }
            }
        }
    }

    /// Whether a stop at `time` is by a flight: between the last photo before one and the first after it,
    /// or within two hours of either. Its name field then offers the airports around it first.
    func placeStopIsByFlight(at time: Date) -> Bool {
        placeStopState.flights.contains { $0.start.addingTimeInterval(-7200) <= time && time <= $0.end.addingTimeInterval(7200) }
    }

    // MARK: Names

    /// What the 위치 field offers for `query` around `point`. Before anything is typed: the airports
    /// around a flight's stop, and the place store's name for the point itself. Typed: the trip screen's
    /// one place search (`placeSearch`: the place store, the trip's own places and its airports, Apple
    /// only when Settings allows it for this trip), ranked around the point. Last, the point itself under
    /// the typed name. Nothing leaves the Mac unless Apple is allowed.
    func placeStopCandidates(_ query: String, near point: GeoCoordinate?, byFlight: Bool) async -> [RecallPlaceStopCandidate] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var found: [RecallPlaceStopCandidate] = []
        if let point, text.isEmpty {
            if byFlight, let catalog = recallAirportCatalog {
                for airport in (try? catalog.nearby(point, radius: 50_000, limit: 3)) ?? [] {
                    found.append(Self.airportCandidate(airport.airport))
                }
            }
            // Nothing typed: the store's name for the point itself, when the store opens in time (or the
            // hosted place pack gives what the name reads in time); the airports and the map point never
            // wait on a drive macOS is still asking about, nor on a host for more than two seconds.
            let source = await Self.placeSource(within: .seconds(2))
            noteStoreBlock(source.block)
            let named = await Task.detached(priority: .userInitiated) { try? await source.naming(point, within: .seconds(2))?.placeName(at: point) }.value
            if let named {
                let shown = named.names.shown ?? named.name
                found.append(.init(id: "offline:\(named.key)", name: shown, detail: named.placeClass.isLandmark ? String(localized: "명소") : String(localized: "장소"),
                    coordinate: point, kind: named.placeClass.isLandmark ? .landmark : .place, source: .catalog(key: named.key), origin: .offline,
                    original: named.names.original(beside: shown)))
            }
        }
        if !text.isEmpty { found += await searchedPlaceStops(text, near: point) }
        if let point {
            found.append(.init(id: "map", name: text.isEmpty ? RecallHopEndTarget.mapPointName : text, detail: String(localized: "지도에서 찍은 자리"),
                               coordinate: point, kind: .place, source: .mapPoint, origin: .mapPoint))
        }
        return found
    }

    /// The places `placeSearch` finds for `text`, best first, as 위치 candidates: around `point` (where the
    /// stop starts, between its neighbours' places) and the trip, with the trip's airports among them.
    private func searchedPlaceStops(_ text: String, near point: GeoCoordinate?) async -> [RecallPlaceStopCandidate] {
        let trip = placeStopSearchTrip()
        // The trip's airport catalog answers too, near the stop (it is there with no place store connected).
        let airports: [PlaceSearchCandidate] = point.flatMap { point in
            (try? recallAirportCatalog?.search(text, limit: 6))?.filter { GeoMath.distance($0.coordinate, point) <= 300_000 }.map { airport in
                PlaceSearchCandidate(id: "catalog-airport:\(airport.id)", names: [airport.displayName, airport.name] + [airport.iata].compactMap { $0 },
                    title: airport.displayName, kind: .airport, coordinate: airport.coordinate, importance: 70, detail: airport.iata,
                    placeNames: airport.names)
            }
        } ?? []
        let region = point.map { MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude),
                                                    latitudinalMeters: 60_000, longitudinalMeters: 60_000) }
        let query = PlaceSearchQuery(text, context: PlaceSearchContext(viewCenter: point, viewSpanMetres: 50_000, tripPoints: trip.samplePoints))
        guard query.isSearchable,
              let response = try? await placeSearch(tripPlaces: trip.places, extra: airports, region: region).results(for: query) else { return [] }
        var result: [RecallPlaceStopCandidate] = [], airportNames = Set<String>()
        for found in response.results.prefix(8) {
            let place = found.place
            if place.kind == .airport {
                // One airport once, whichever list found it.
                guard airportNames.insert(place.detail ?? place.title).inserted else { continue }
                result.append(.init(id: "search:\(place.id)", name: place.title, detail: String(localized: "공항") + (place.detail.map { " · \($0)" } ?? ""),
                    coordinate: place.coordinate, kind: .airportTerminal, source: .airport(id: place.detail ?? place.id),
                    origin: place.id.hasPrefix("catalog-airport:") ? .airport : .offline, original: place.placeNames?.original(beside: place.title)))
                continue
            }
            let landmark = place.kind == .landmark || place.kind == .visit || place.placeClass?.isLandmark == true
            // A place of the store keeps its key; a station or a name of the trip's own stands as its point.
            let source: TripPlaceStop.Source = place.kind == .apple ? .apple
                : place.id.hasPrefix("place:") ? Int64(place.id.dropFirst(6)).map { .catalog(key: $0) } ?? .mapPoint : .mapPoint
            result.append(.init(id: "search:\(place.id)", name: place.title, detail: found.kindLabel + (place.detail.map { " · \($0)" } ?? ""),
                coordinate: place.coordinate, kind: landmark ? .landmark : .place, source: source, origin: place.kind == .apple ? .apple : .offline,
                original: place.placeNames?.original(beside: place.title)))
        }
        return point.map { Self.nearFirst(result, around: $0) } ?? result
    }

    /// Search results around the end being changed: one row per name and spot (the same place found by two
    /// lists, or twice by one, shows once), each saying how far it is, and the places within 50 km before
    /// those farther off, so a name that also exists across the country is not taken by accident. A row
    /// keeps the original name it came with.
    nonisolated static func nearFirst(_ candidates: [RecallPlaceStopCandidate], around point: GeoCoordinate) -> [RecallPlaceStopCandidate] {
        var seen = Set<String>(), near: [RecallPlaceStopCandidate] = [], far: [RecallPlaceStopCandidate] = []
        for candidate in candidates {
            let metres = GeoMath.distance(candidate.coordinate, point)
            let key = "\(candidate.name.lowercased())|\(Int(candidate.coordinate.latitude * 500))|\(Int(candidate.coordinate.longitude * 500))"
            guard seen.insert(key).inserted else { continue }
            let away = metres < 1_000 ? "\(Int(metres.rounded()))m" : String(format: "%.1fkm", metres / 1_000)
            let shown = RecallPlaceStopCandidate(id: candidate.id, name: candidate.name, detail: candidate.detail + " · " + away,
                coordinate: candidate.coordinate, kind: candidate.kind, source: candidate.source, origin: candidate.origin, original: candidate.original)
            if metres <= 50_000 { near.append(shown) } else { far.append(shown) }
        }
        return near + far
    }

    /// The trip's own places for the 위치 search, made once per trip and map generation.
    private func placeStopSearchTrip() -> RecallMapSearchTrip {
        guard let workspace = tripWorkspace else { return .empty }
        let key = "\(workspace.revision.id):\(recallMapGeneration)"
        if placeStopState.searchTrip.key != key {
            placeStopState.searchTrip = RecallMapSearchTrip.make(key: key, store: self, workspace: workspace, pins: [])
        }
        return placeStopState.searchTrip
    }

    private static func airportCandidate(_ airport: AirportPlace) -> RecallPlaceStopCandidate {
        .init(id: "airport:\(airport.id)", name: airport.displayName, detail: String(localized: "공항") + (airport.iata.map { " · \($0)" } ?? ""),
              coordinate: airport.coordinate, kind: .airportTerminal, source: .airport(id: airport.id), origin: .airport, original: airport.originalName)
    }

    /// Takes a candidate for a stop: its name, place and kind, as one step (위치 추가 for a stop kept
    /// here only until now).
    func choosePlaceStopCandidate(_ candidate: RecallPlaceStopCandidate, for id: UUID, undoManager: UndoManager?) {
        placeStopState.provisional.remove(id)
        placeStopState.naming = nil
        updatePlaceStop(id, name: candidate.name, coordinate: candidate.origin == .mapPoint ? nil : candidate.coordinate,
                        kind: candidate.kind, source: candidate.origin == .mapPoint ? nil : candidate.source,
                        actionName: String(localized: "위치 이름 바꾸기"), undoManager: undoManager)
    }
    /// Esc in a stop's name field: a stop made a moment ago goes again, and leaves no ⌘Z step (its 위치
    /// 추가 is undone); another keeps its name.
    func cancelNamingPlaceStop(_ id: UUID, undoManager: UndoManager?) {
        if placeStopState.naming == id { placeStopState.naming = nil }
        guard placeStopState.provisional.remove(id) != nil else { return }
        if placeStopState.placing?.stopID == id { endPlacingStop() }
        if placeStopState.unsaved.contains(id) { discardUnsavedPlaceStop(id); return }
        // Made by a click on the map: its 위치 추가 is the last step, unless something came after it.
        if placeStopState.lastAdded == id, let undo = undoManager ?? NSApp.keyWindow?.undoManager, undo.canUndo,
           undo.undoActionName == String(localized: "위치 추가") {
            undo.undo()
            if placeStopState.stop(id)?.isActive != true { return }
        }
        guard let stop = placeStopState.stop(id), stop.isActive, let session else { return }
        let removed = stop.revised(state: .removed)
        placeStopState.append([removed])
        placeStopState.changedTimes.append(stop.time)
        savePlaceStopRevisions([removed], session: session, tripID: stop.tripID)
    }
    /// A stop kept here only that was neither named nor placed: gone, as if it was never made.
    func discardUnsavedPlaceStop(_ id: UUID) {
        guard placeStopState.unsaved.contains(id), let stop = placeStopState.stop(id) else { return }
        placeStopState.append([stop.revised(state: .removed)])
        placeStopState.unsaved.remove(id)
        placeStopState.provisional.remove(id)
        if placeStopState.naming == id { placeStopState.naming = nil }
        if placeStopState.placing?.stopID == id { endPlacingStop() }
    }
}
