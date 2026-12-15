import AppKit
import JourneyCore

/// 옮기기 상태 on the day map: photos' places are changed where they are shown, by dragging their
/// pins (or clicking a pin and then the place), with the arrow keys, from the place search in the edit
/// row, or by dropping photos from the itinerary on the map. No window opens for a place. Each finished
/// move is one undo step written at once (`setPhotoPlaces`), then the time is asked about (이어서 묻기).
extension ArchiveStore {
    /// What the day map is being edited for. A route being drawn and 옮기기 상태 never stand together.
    var mapEditMode: RecallMapEditMode {
        if routeDrawing.isActive { return .drawingRoute(routeDrawing) }
        if let scope = mapPlacing.scope { return .placing(scope) }
        return .none
    }

    /// Where 지도에서 위치 옮기기 frames the map for a photo of the open trip (`PhotoPlaceEditStart`);
    /// empty when nothing around it is located. Photos set aside as unreachable or taken out of the route
    /// stand nowhere on the map, so they are no neighbours here either.
    func placeEditStart(for photoID: UUID) -> [GeoCoordinate] {
        let excluded = mapAwayPhotoIDs.union(photoPlacementChoices.filter { $0.value == .hidden }.keys)
        return PhotoPlaceEditStart.coordinates(for: photoID, moments: tripWorkspace?.photos ?? [], estimates: photoEstimates,
                                               excluded: excluded)
    }

    /// Whether photos of the open trip can be moved on its map now (사진 위치 옮기기, ⇧⌘L).
    var canPlacePhotosOnMap: Bool { placeableWorkspace != nil }
    /// The open trip, when its places can be changed.
    private var placeableWorkspace: TripWorkspace? {
        guard navigation == "trips", let workspace = tripWorkspace, !workspace.isHistorical,
              workspace.revision.trip.id == selectedTripID else { return nil }
        return workspace
    }

    /// 지도에서 위치 옮기기: only these photos' pins wobble on their day's map; a photo the map shows
    /// nowhere stands as a "?" pin between the photos around it (or at `near`). The first is the one
    /// the keyboard moves, and a click on the map puts it there.
    func beginMapPlacing(_ ids: [UUID], near: GeoCoordinate? = nil) {
        guard let workspace = placeableWorkspace else { return }
        // The photo clicked first is the one the keyboard moves.
        let chosen = Set(ids.filter { tripPhotoIDs.contains($0) })
        guard let first = ids.first(where: chosen.contains) else { return }
        flushMapNudge()
        leaveRouteDrawingForPlacing()
        inPlaceEdits.clear()
        itinerary.newRun.cancel()
        let days = (try? recallDays(for: workspace)) ?? []
        let time = workspace.photos.first { $0.id == first }?.time
        let dayKey = time.flatMap { time in days.first { $0.contains(time) }?.id }
        var starts: [UUID: GeoCoordinate] = [:], frame: [GeoCoordinate] = []
        for id in [first] + chosen.subtracting([first]).prefix(199) {
            let around = placeEditStart(for: id)
            frame += around
            if let start = near ?? RecallMapPlacing.start(around) { starts[id] = start }
        }
        if let near { frame.append(near) }
        mapPlacing.begin(.photos(chosen), dayKey: dayKey, frame: frame, starts: starts, picked: [first])
        selectedPhotoID = first
    }
    /// 사진 위치 옮기기 (여행 편집): every photo icon of the day map wobbles; a bundle moves as a whole.
    func beginMapPlacingAll() {
        guard placeableWorkspace != nil else { return }
        flushMapNudge()
        leaveRouteDrawingForPlacing()
        inPlaceEdits.clear()
        itinerary.newRun.cancel()
        mapPlacing.begin(.all, dayKey: nil, frame: [], starts: [:], picked: [])
    }
    /// Whether every pin of the day map wobbles now (사진 위치 옮기기 in 여행 편집, ⇧⌘L).
    var isPlacingAllPhotos: Bool { mapPlacing.scope == .all }
    /// 사진 위치 옮기기 in 여행 편집 is a switch: the same item starts the wobble and ends it.
    func toggleMapPlacingAll() {
        if isPlacingAllPhotos { endMapPlacing() } else { beginMapPlacingAll() }
    }
    /// 완료, Return, Esc, or a click on empty map: the mode ends, and every move made stays.
    func endMapPlacing() {
        guard mapPlacing.isActive else { return }
        flushMapNudge()
        mapPlacing.end()
    }
    /// A route drawing and 옮기기 상태 never stand together: the drawing closes as 취소 would (⌘Z opens it again).
    /// A 위치 being placed ends too: one click on the map means one thing.
    private func leaveRouteDrawingForPlacing() {
        if routeDrawing.isActive { cancelRouteDrawing() }
        endPlacingStop()
    }
    /// The lit move's two end photos, whose pins the day map lets the owner drag at once, with no mode to
    /// enter: only while nothing else edits the map (a drawing's own 출발 and 도착 marks win) and where
    /// photos of the trip can be moved at all, as for 지도에서 위치 옮기기.
    var litHopEndPhotoIDs: [UUID] {
        guard let hop = itinerary.selectedHop, placeableWorkspace != nil, !mapEditMode.isActive,
              placeStopState.placing == nil else { return [] }
        let ends = hopEndPhotos(movementID: hop.movementID)
        return [ends.start, ends.end].compactMap { $0 }.filter { tripPhotoIDs.contains($0) }
    }

    /// 지도에서 위치 옮기기 from the menu bar (⇧⌘L): the selected photo and those picked with it, or with
    /// nothing selected, every photo of the day map.
    func placeMenuPhotosOnMap() {
        let ids = menuPhotoIDs
        if ids.isEmpty { beginMapPlacingAll() } else { beginMapPlacing(Array(ids)) }
    }

    // MARK: Moves

    /// A click on a pin or an icon in 옮기기 상태: those photos are the ones the keyboard moves now. The
    /// arrow keys' move under way is written first, for the photos it was moving.
    func pickPhotosOnMap(_ ids: [UUID]) {
        flushMapNudge()
        mapPlacing.pick(ids)
    }

    /// Puts photos where they were let go of on the map, at once and as one undo step "위치 옮기기".
    /// A place is the owner's own: it reads as chosen, never as recorded GPS. A name the owner gave a
    /// photo stays with it over a short move (`placeNameReach`); `placeName` names the place instead.
    /// One photo moved where the day's route passed at another time than the photo's is followed by
    /// the time question, unless `asksTime` is false. A photo of the 임시 보관함 leaves it.
    func movePhotosOnMap(_ places: [UUID: GeoCoordinate], name: String = String(localized: "위치 옮기기"), placeName: String? = nil,
                         mapPlace: PhotoMapPlaceReference? = nil, asksTime: Bool = true, undoManager: UndoManager?) {
        // The keys' move of other photos is written first; these photos' own is part of this move.
        flushMapNudge(except: Set(places.keys))
        var settings: [UUID: PhotoPlaceSetting] = [:]
        for (id, coordinate) in places {
            let named = placeName ?? keptPlaceName(of: id, movedTo: coordinate)
            guard let anchor = try? ManualPhotoAnchor(placeName: named, coordinate: coordinate, radiusMeters: nil,
                reason: "지도에서 옮긴 위치", originalSHA256: nil, mapPlace: mapPlace) else { continue }
            settings[id] = PhotoPlaceSetting(anchor: anchor)
        }
        guard !settings.isEmpty else { return }
        let single = places.count == 1 ? places.first : nil
        let edit = inPlaceEdits.begin(photo: single?.key)
        let ids = Set(settings.keys)
        if mapPlacing.isActive { mapPlacing.put(places.filter { settings[$0.key] != nil }) }
        else { mapPlacing.hold(places.filter { settings[$0.key] != nil }) }
        let undo = undoManager ?? NSApp?.keyWindow?.undoManager
        let placed = setPhotoPlaces(settings, name: name, undoManager: undo) { [weak self] in
            guard let self else { return }
            self.mapPlacing.settled(ids)
            guard asksTime, self.inPlaceEdits.isCurrent(edit), let single else { return }
            self.offerRouteTimeFollowUp(of: single.key, at: single.value)
        }
        // A lit move's end pin let go of stands where it was put until the write is done, and goes
        // back to where the library has the photo should the write fail.
        if !mapPlacing.isActive {
            if placed == nil { mapPlacing.settled(ids) }
            else { enqueueEdit(failure: "", outcome: EditWriteOutcome(), unless: nil) { [weak self] in self?.mapPlacing.settled(ids) } }
        }
        // A photo of the 임시 보관함 put on the map leaves it in the same step, once it stands there: a
        // place that could not be written leaves it in the tray.
        let held = trayPhotos(among: Array(ids))
        if !held.isEmpty { setTrayHeld(held, held: false, name: name, undoManager: undo, unless: placed) }
    }
    /// Delete in 옮기기 상태 (원래 위치로): the picked photos go back to their own GPS, or to the app's
    /// estimate where they have none, as one undo step.
    func restorePickedPhotosOnMap(undoManager: UndoManager?) {
        flushMapNudge()
        // A move still on its way to the library counts: Delete right after a drag takes it back.
        let ids = mapPlacing.picked.filter { pendingPlaceSetting(for: $0)?.anchor != nil }
        guard !ids.isEmpty else { status = String(localized: "이미 원래 위치에 있습니다"); return }
        _ = inPlaceEdits.begin(photo: nil)
        mapPlacing.settled(ids)
        setPhotoPlaces(Dictionary(uniqueKeysWithValues: ids.map { ($0, PhotoPlaceSetting.recorded) }), name: String(localized: "원래 위치로"), undoManager: undoManager)
    }
    /// An arrow key in 옮기기 상태: the picked pins move 2 points (10 with ⇧). A burst of keys is one
    /// undo step: its first key is written at once with that step, and the rest once the keys rest for
    /// 0.6 s, or sooner when the owner picks, drags, clicks, deletes or leaves. ⌘Z meanwhile takes the
    /// whole burst back, and nothing of it is written afterwards.
    func nudgePickedPhotosOnMap(_ step: CGSize, undoManager: UndoManager?) {
        let ids = mapPlacing.picked
        guard !ids.isEmpty, let convert = mapPlacing.convert else { return }
        if mapPlacing.nudgeIDs != ids { flushMapNudge() }
        if mapPlacing.nudgeBurst == nil {
            let places = Self.nudged(ids, by: step, convert)
            guard !places.isEmpty else { return }
            let undo = undoManager ?? NSApp?.keyWindow?.undoManager, burst = UUID()
            undo?.registerUndo(withTarget: self) { $0.mapPlacing.cancelNudge(burst) }
            movePhotosOnMap(places, undoManager: undo)
            mapPlacing.startNudge(burst, ids: ids, undo: undo)
        } else {
            mapPlacing.addNudge(step)
        }
        mapPlacing.nudgeCommit?.cancel()
        mapPlacing.nudgeCommit = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushMapNudge()
        }
    }
    /// Writes the rest of the arrow keys' burst for the photos it was moving (not `excluded`, whose
    /// move takes it in), within the undo step its first key registered.
    func flushMapNudge(except excluded: Set<UUID> = []) {
        guard let burst = mapPlacing.takeBurst() else { return }
        guard burst.offset != .zero, let convert = mapPlacing.convert else { return }
        let places = Self.nudged(burst.ids.filter { !excluded.contains($0) }, by: burst.offset, convert)
        guard !places.isEmpty else { return }
        let undo = burst.undo ?? UndoManager()
        undo.disableUndoRegistration()
        defer { undo.enableUndoRegistration() }
        movePhotosOnMap(places, undoManager: undo)
    }
    private static func nudged(_ ids: [UUID], by offset: CGSize, _ convert: (UUID, CGSize) -> GeoCoordinate?) -> [UUID: GeoCoordinate] {
        Dictionary(ids.compactMap { id in convert(id, offset).map { (id, $0) } }) { first, _ in first }
    }
    /// How far a photo the owner named can be moved and keep the name: a nudge or a fine-tune of the pin
    /// stays at the place named; a move farther is to another place, which the old name would misname.
    static let placeNameReach = 300.0
    /// The name the owner gave the photo, when it stays with a move to `coordinate`. The map place the
    /// name came from stays behind: it stands at its own point, not the new one.
    private func keptPlaceName(of id: UUID, movedTo coordinate: GeoCoordinate) -> String {
        guard let anchor = pendingPlaceSetting(for: id)?.anchor, !anchor.isEstimate, !anchor.placeName.isEmpty else { return "" }
        let recorded = photo(id).flatMap { record in
            record.metadata.latitude.flatMap { latitude in record.metadata.longitude.flatMap { try? GeoCoordinate(latitude: latitude, longitude: $0) } }
        }
        guard let from = anchor.coordinate ?? anchor.mapPlace?.coordinate ?? recorded else { return anchor.placeName }
        return GeoMath.distance(from, coordinate) <= Self.placeNameReach ? anchor.placeName : ""
    }
    /// A place chosen in the day map's search (`PlaceSearch`) while exactly one photo is moved: the photo
    /// goes there under the place's name. False, and nothing moves, otherwise.
    @discardableResult
    func placeFromSearch(_ place: PlaceSearchCandidate, undoManager: UndoManager?) -> Bool {
        guard case .photos(let ids)? = mapPlacing.scope, ids.count == 1, let id = ids.first else { return false }
        movePhotosOnMap([id: place.coordinate], placeName: place.title, undoManager: undoManager)
        return true
    }
    /// Photos dragged from the itinerary or the 임시 보관함 and let go of on the map: they stand there (and
    /// leave the tray), as one undo step.
    /// The time question is asked only where it can show (`asksTime`: the drop was on the day map).
    func dropPhotosOnMap(_ ids: [UUID], at coordinate: GeoCoordinate, asksTime: Bool = true, undoManager: UndoManager?) -> Bool {
        guard placeableWorkspace != nil else { return false }
        let inTrip = ids.filter { tripPhotoIDs.contains($0) }
        guard !inTrip.isEmpty else { return false }
        movePhotosOnMap(Dictionary(inTrip.map { ($0, coordinate) }) { first, _ in first }, asksTime: asksTime, undoManager: undoManager)
        return true
    }

    /// 이 자리를 지난 때는 13:25쯤입니다. 일정에서 시간도 수정할까요? — asked when the day's route passed
    /// the new place more than ten minutes from the photo's time. The answer is written as an estimate.
    /// 시간 맞추기 comes first only when the photo's time is not its camera's own (that is evidence).
    private func offerRouteTimeFollowUp(of id: UUID, at coordinate: GeoCoordinate) {
        guard let workspace = tripWorkspace, let moment = workspace.photos.first(where: { $0.id == id }), let time = moment.time,
              let passed = routeTime(near: coordinate, around: time, excluding: [id]),
              abs(passed.timeIntervalSince(time)) > 600 else { return }
        let zone = recallDisplayZone(at: passed, in: workspace)
        inPlaceEdits.offer(EditFollowUp(site: .map, question: String(localized: "이 자리를 지난 때는 \(String(describing: RecallText.time(passed, zoneID: zone)))쯤입니다. 일정에서 시간도 수정할까요?"),
            acceptTitle: String(localized: "시간 맞추기"), declineTitle: String(localized: "그대로 두기"), recommendsAccept: !isCameraTime(id)) { [weak self] undo in
            self?.setCaptureTimes([id: ClockParameters(timeZoneID: zone, estimatedCaptureTime: passed)], name: String(localized: "시간 맞추기"), undoManager: undo)
        })
    }
}
