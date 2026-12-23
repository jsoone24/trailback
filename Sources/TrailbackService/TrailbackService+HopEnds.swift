import Foundation
import JourneyCore

// 출발 위치 바꾸기 / 도착 위치 바꾸기 (`ArchiveStore+HopEnds`): a move's end changed from its header. The photo at that end goes to the
// place chosen, under its name, as one undo step, and the route is worked out again; an end no photo stands at gets a 위치 at the move's
// time there; a name typed alone renames the end's place block.
extension TrailbackService {
    private func hopEndTarget(_ input: HopEndParams, trip: OpenTrip) throws -> RecallHopEndTarget {
        guard input.side == "start" || input.side == "end" else { throw ServiceError.invalidParams("side is start or end") }
        let end: RecallHopEnd = input.side == "start" ? .start : .end
        let estimates = trip.placements.estimates
        let members = Set(trip.workspace.revision.trip.photoIDs)
        let moments = Dictionary(trip.workspace.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func coordinate(_ id: UUID) -> GeoCoordinate? {
            guard let moment = moments[id] else { return nil }
            return (TimeChangeFollowUps.shownCoordinate(of: moment, estimates: estimates) ?? estimates[id]).flatMap { $0.isNullIsland ? nil : $0 }
        }
        let ends = RecallHopEndTarget.endPhotos(leaving: input.leaving, arriving: input.arriving, start: input.start, end: input.end,
                                                time: { moments[$0]?.time }) { members.contains($0) && coordinate($0) != nil }
        let photo = end.photo(of: ends), other = (end == .start ? RecallHopEnd.end : .start).photo(of: ends)
        let block = try input.block.map { block -> RecallHopEndTarget.Block in
            let place = try block.latitude.flatMap { latitude in try block.longitude.map { try GeoCoordinate(latitude: latitude, longitude: $0) } }
            return RecallHopEndTarget.Block(namerID: block.namerID, start: block.start, coordinate: place)
        }
        return RecallHopEndTarget(rowKey: input.rowKey, end: end, photoID: photo, block: block, coordinate: photo.flatMap(coordinate),
                                  otherCoordinate: other.flatMap(coordinate), time: end == .start ? input.start : input.end, name: input.name)
    }

    func hopEndTargetInfo(_ input: HopEndParams) async throws -> HopEndTargetResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        let target = try hopEndTarget(input, trip: trip)
        let search = target.searchPoint
        return HopEndTargetResult(photoID: target.photoID, latitude: target.coordinate?.latitude, longitude: target.coordinate?.longitude,
                                  otherLatitude: target.otherCoordinate?.latitude, otherLongitude: target.otherCoordinate?.longitude,
                                  searchLatitude: search?.latitude, searchLongitude: search?.longitude,
                                  canRename: target.block.map { $0.namerID != nil || $0.coordinate != nil } ?? false)
    }

    /// The name the owner gave the photo, when it stays with a move to `coordinate` (`ArchiveStore.keptPlaceName`).
    private func keptPlaceName(of id: UUID, movedTo coordinate: GeoCoordinate, snapshot: LibrarySnapshot) -> String {
        guard let anchor = snapshot.temporal.placeSetting(for: id).anchor, !anchor.isEstimate, !anchor.placeName.isEmpty else { return "" }
        let record = snapshot.photos.first { $0.id == id }
        let recorded = record.flatMap { record in
            record.metadata.latitude.flatMap { latitude in record.metadata.longitude.flatMap { try? GeoCoordinate(latitude: latitude, longitude: $0) } }
        }
        guard let from = anchor.coordinate ?? anchor.mapPlace?.coordinate ?? recorded else { return anchor.placeName }
        return GeoMath.distance(from, coordinate) <= 300 ? anchor.placeName : ""
    }

    private static func placeStopSource(_ text: String?) -> TripPlaceStop.Source {
        guard let text else { return .mapPoint }
        if text.hasPrefix("catalog:"), let key = Int64(text.dropFirst(8)) { return .catalog(key: key) }
        if text.hasPrefix("airport:") { return .airport(id: String(text.dropFirst(8))) }
        return .mapPoint
    }

    func changeHopEnd(_ input: HopEndParams) async throws -> EditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let target = try hopEndTarget(input, trip: trip)
        let change: RecallHopEndTarget.Change
        if let place = input.place {
            let coordinate = try GeoCoordinate(latitude: place.latitude, longitude: place.longitude)
            let name = place.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            change = target.change(choosing: coordinate, name: name?.isEmpty == true ? nil : name)
        } else if let text = input.text {
            change = target.change(naming: text)
        } else { throw ServiceError.invalidParams("Send place or text.") }
        let actionName = target.end.actionName
        let session = try openSession()
        let existing = TripPlaceStop.latest(try await session.tripPlaceStopRevisions(tripID: input.tripID))
        let before = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        switch change {
        case .none:
            let name = (input.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            throw ServiceError(kind: "failed", message: name.isEmpty ? String(localized: "이름을 입력하세요") : String(localized: "‘\(String(describing: name))’에 맞는 곳을 찾지 못했습니다 · 목록이나 지도에서 고르세요"))
        case .movePhoto(let id, let coordinate, let name):
            let (snapshot, _) = try await currentSnapshot(refreshing: false)
            let named = name ?? keptPlaceName(of: id, movedTo: coordinate, snapshot: snapshot)
            let anchor = try ManualPhotoAnchor(placeName: named, coordinate: coordinate, radiusMeters: nil, reason: "지도에서 옮긴 위치", originalSHA256: nil)
            var tokens: [UUID] = []
            var result = try await writePlaces([id: PhotoPlaceSetting(anchor: anchor)], name: actionName)
            if let token = result.undoToken { tokens.append(token) }
            // The 위치 naming the end's block is renamed with it when a place was named, so the header says the new place: one step.
            if let namer = target.block?.namerID, let stop = before[namer], stop.isActive {
                let revised = stop.revised(name: name.flatMap { $0.isEmpty ? nil : $0 }, coordinate: target.end == .end ? coordinate : nil)
                if revised != stop {
                    let stops = try await commitPlaceStops(tripID: input.tripID, revisions: [revised], before: before, name: actionName)
                    if let token = stops.undoToken { tokens.append(token) }
                }
            }
            // One photo moved where the day's route passed at another time than the photo's: the time question follows.
            if input.asksTime ?? true, let time = trip.workspace.photos.first(where: { $0.id == id })?.time,
               let day = trip.days.first(where: { $0.contains(time) }) {
                let away = trip.placements.impossible.union(trip.tray).union(trip.choices.filter { $0.value == .hidden }.keys)
                let points = TimeChangeFollowUps.slotPoints(on: day, workspace: trip.workspace, excluding: [id], away: away, estimates: trip.placements.estimates)
                if let passed = EditSlot.routeTime(near: coordinate, route: points.route), abs(passed.timeIntervalSince(time)) > 600 {
                    let zone = day.timeZoneID(at: passed, fallback: trip.workspace.revision.trip.timeZoneID)
                    let info = FollowUpInfo(id: UUID(), tripID: input.tripID, photoID: id,
                        question: String(localized: "이 자리를 지난 때는 \(String(describing: RecallWords.time(passed, zoneID: zone)))쯤입니다. 일정에서 시간도 수정할까요?"),
                        acceptTitle: String(localized: "시간 맞추기"), declineTitle: String(localized: "그대로 두기"),
                        recommendsAccept: !(try await cameraTimePhotos(trip)).contains(id))
                    followUps[info.id] = (info, .clocks([id: ClockParameters(timeZoneID: zone, estimatedCaptureTime: passed)], name: String(localized: "시간 맞추기")))
                    result.followUps = [info]
                }
            }
            // A photo of the 임시 보관함 put on the map leaves it in the same step.
            if trip.tray.contains(id) {
                let out = try await setTray(TraySetParams(tripID: input.tripID, photoIDs: [id], held: false))
                if let token = out.undoToken { tokens.append(token) }
            }
            return together(tokens, result: result, name: actionName)
        case .rename(let block, let name):
            if let namer = block.namerID, let stop = before[namer], stop.isActive {
                return try await commitPlaceStops(tripID: input.tripID, revisions: [stop.revised(name: name)], before: before, name: actionName)
            }
            guard let coordinate = block.coordinate else { throw ServiceError(kind: "failed", message: String(localized: "이 블록의 사진이 놓인 위치를 찾지 못했습니다.")) }
            let stop = TripPlaceStop(tripID: input.tripID, name: name, coordinate: coordinate, time: block.start, timeIsEstimate: true,
                                     kind: .place, source: .mapPoint)
            return try await commitPlaceStops(tripID: input.tripID, revisions: [stop], before: before, name: actionName)
        case .addStop(let time, let coordinate, let name):
            let kind = input.place?.kind.flatMap { TripPlaceStop.Kind(rawValue: $0) } ?? .place
            let stop = TripPlaceStop(tripID: input.tripID, name: name, coordinate: coordinate, time: time, timeIsEstimate: true,
                                     kind: kind, source: Self.placeStopSource(input.place?.source))
            return try await commitPlaceStops(tripID: input.tripID, revisions: [stop], before: before, name: actionName)
        }
    }

    /// The steps taken as one undo step named `name`; the questions the first result asked stay with it.
    private func together(_ tokens: [UUID], result: EditResult, name: String) -> EditResult {
        var combined = result
        switch tokens.count {
        case 0: combined = EditResult(status: name, undoToken: nil)
        case 1: combined = EditResult(status: name, undoToken: tokens[0])
        default:
            let token = UUID(); undoSteps[token] = (name, .together(tokens, withdraws: []))
            combined = EditResult(status: name, undoToken: token)
        }
        combined.followUps = result.followUps; combined.notice = result.notice
        return combined
    }
}
