import Foundation

/// "2시간 늦출까요" / "30분 앞당길까요": how far a time moved, in the owner's words.
public enum RecallShiftText {
    public static func text(_ seconds: TimeInterval) -> String {
        let minutes = Int((abs(seconds) / 60).rounded())
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        var parts: [String] = []
        if days > 0 { parts.append(AppLanguage.days(days)) }
        if hours > 0 { parts.append(String(localized: "\(String(describing: hours))시간")) }
        if rest > 0 || parts.isEmpty { parts.append(minutes == 0 ? String(localized: "\(String(describing: Int(abs(seconds).rounded())))초") : String(localized: "\(String(describing: rest))분")) }
        let span = parts.joined(separator: " ")
        return seconds > 0 ? String(localized: "\(String(describing: span)) 늦출까요") : String(localized: "\(String(describing: span)) 앞당길까요")
    }
}

/// The questions asked after a photo's time changed in the itinerary (`ArchiveStore.followTimeChange`): its place,
/// and the same camera's other photos. Pure: the screens pass what they hold of the open trip.
public enum TimeChangeFollowUps {
    /// What a photo's place was before a time edit: an estimate (the app's, or one the owner accepted),
    /// evidence (its own GPS, or a place the owner picked), or neither. Read before the write, since a
    /// reviewed estimate no longer holds once the time changed.
    public enum PlaceKind: Sendable, Equatable {
        case estimated, recorded, none
        public init(_ basis: TripPhotoMoment.LocationBasis) {
            switch basis {
            case .reviewedEstimate: self = .estimated
            case .embedded, .humanAnchor: self = .recorded
            case .unknown: self = .none
            }
        }
    }
    public static func placeKinds(_ ids: [UUID], workspace: TripWorkspace?) -> [UUID: PlaceKind] {
        let wanted = Set(ids)
        return Dictionary(uniqueKeysWithValues: (workspace?.photos ?? []).filter { wanted.contains($0.id) }.map { ($0.id, PlaceKind($0.locationBasis)) })
    }

    public static let placeQuestion = String(localized: "위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요?")

    /// Where the map shows a photo (`ArchiveStore.shownCoordinate`): its own GPS, unless the app moved it to an estimate.
    public static func shownCoordinate(of moment: TripPhotoMoment, estimates: [UUID: GeoCoordinate]) -> GeoCoordinate? {
        guard moment.locationBasis == .embedded, moment.coordinate != nil, let estimate = estimates[moment.id] else { return moment.coordinate }
        return estimate
    }

    /// The day's timed positions a moved photo is placed between (`ArchiveStore.editSlotPoints`): the recorded track and
    /// the photos shown on the map, three hours either side of the day, without the photos being moved or set away.
    public static func slotPoints(on day: TripRecallDay, workspace: TripWorkspace, excluding: Set<UUID>, away: Set<UUID>,
                                  estimates: [UUID: GeoCoordinate]) -> (route: [EditSlot.Point], photos: [EditSlot.Point]) {
        let span = DateInterval(start: day.interval.start.addingTimeInterval(-3 * 3600), end: day.interval.end.addingTimeInterval(3 * 3600))
        let photos = workspace.photos.compactMap { moment -> EditSlot.Point? in
            guard !excluding.contains(moment.id), !away.contains(moment.id), let time = moment.time, span.contains(time),
                  let coordinate = shownCoordinate(of: moment, estimates: estimates) ?? estimates[moment.id] else { return nil }
            return EditSlot.Point(time: time, coordinate: coordinate)
        }
        let track = workspace.observations.lazy.filter { $0.origin.isTrackEvidence && span.contains($0.timestamp) }
            .map { EditSlot.Point(time: $0.timestamp, coordinate: $0.coordinate) }
        return (Array(track) + photos, photos)
    }

    /// 위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요? (`ArchiveStore.offerPlaceFollowUp`): for photos whose place was an
    /// estimate (a photo without its own place follows its new time by itself), or whose own GPS or the owner's place
    /// lies more than a kilometre from where the traveller was at the new time. 맞추기 is the first answer only when
    /// every place it would replace is an estimate (`recommendsAccept`).
    public struct PlaceAsk: Sendable {
        public let site: UUID
        public let question: String
        public let places: [UUID: PhotoPlaceSetting]
        public let recommendsAccept: Bool
    }
    public static func placeAsk(for moments: [TripPhotoMoment], places kinds: [UUID: PlaceKind], days: [TripRecallDay],
                                points: (TripRecallDay, Set<UUID>) -> (route: [EditSlot.Point], photos: [EditSlot.Point]),
                                estimates: [UUID: GeoCoordinate], question: String = placeQuestion) -> PlaceAsk? {
        let moved = Set(moments.map(\.id))
        var targets: [UUID: GeoCoordinate] = [:], recorded = false
        // Each touched day's timed positions are gathered once, for all the photos moved onto it.
        var gathered: [Int: (route: [EditSlot.Point], photos: [EditSlot.Point])] = [:]
        for moment in moments {
            guard let time = moment.time, let day = days.first(where: { $0.contains(time) }) else { continue }
            let dayPoints = gathered[day.number] ?? points(day, moved)
            gathered[day.number] = dayPoints
            guard let slot = EditSlot.slotCoordinate(at: time, route: dayPoints.route, photos: dayPoints.photos) else { continue }
            let kind = kinds[moment.id] ?? .none
            let far = shownCoordinate(of: moment, estimates: estimates).map { GeoMath.distance($0, slot) > 1_000 } ?? false
            guard kind == .estimated || (far && kind == .recorded) else { continue }
            if kind == .recorded { recorded = true }
            targets[moment.id] = slot
        }
        guard let site = moments.first(where: { targets[$0.id] != nil })?.id else { return nil }
        let settings = targets.compactMapValues { coordinate in
            (try? ManualPhotoAnchor(placeName: "", coordinate: coordinate, radiusMeters: nil, reason: String(localized: "바뀐 시간에 맞춰 앞뒤 사진 사이로 짐작한 위치"),
                originalSHA256: nil, estimated: true)).map { PhotoPlaceSetting(anchor: $0) }
        }
        guard !settings.isEmpty else { return nil }
        let asked = settings.count > 1 ? String(localized: "사진 \(String(describing: settings.count))장의 \(String(describing: question))") : question
        return PlaceAsk(site: site, question: asked, places: settings, recommendsAccept: !recorded)
    }

    /// 같은 카메라 사진 100장도 2시간 늦출까요? (`ArchiveStore.offerCameraFollowUp`): the trip's other photos from the same
    /// camera and folder whose time is still the camera's, moved by the same amount.
    public struct CameraAsk: Sendable {
        public let question: String
        public let acceptTitle: String
        public let declineTitle: String
        public let settings: [UUID: ClockParameters?]
    }
    public static func cameraAsk(moved: Set<UUID>, site: UUID, by delta: TimeInterval, workspace: TripWorkspace,
                                 record: (UUID) -> PhotoRecord?, isCameraTime: (UUID) -> Bool, clocks: TemporalSnapshot?) -> CameraAsk? {
        guard let first = record(site), let camera = first.metadata.camera, !camera.isEmpty else { return nil }
        let others = workspace.photos.compactMap { moment -> UUID? in
            guard !moved.contains(moment.id), moment.time != nil, isCameraTime(moment.id), let other = record(moment.id),
                  other.sourceID == first.sourceID, other.metadata.camera == camera else { return nil }
            return moment.id
        }
        guard !others.isEmpty else { return nil }
        let settings = Dictionary(uniqueKeysWithValues: others.map { id in
            (id, Optional(ClockParameters.shifted(clocks?.clockParameters(for: id), by: delta)))
        })
        return CameraAsk(question: String(localized: "같은 카메라 사진 \(String(describing: TripStatistics.grouped(others.count)))장도 \(String(describing: RecallShiftText.text(delta)))?"),
                         acceptTitle: String(localized: "모두 옮기기"),
                         declineTitle: moved.count > 1 ? String(localized: "이 묶음만") : String(localized: "이 사진만"), settings: settings)
    }

    /// 같은 카메라 사진 100장도 이 시간대로 읽을까요? (`ArchiveStore.offerCameraZoneFollowUp`): the same camera's other photos in the
    /// same folder (within the open trip when one is given) that are not read in `zoneID` yet and keep the camera's own time.
    public static func cameraZoneAsk(record: PhotoRecord, zoneID: String?, repeated: ClockParameters.RepeatedTime, photos: [PhotoRecord],
                                     tripPhotoIDs: Set<UUID>?, clocks: TemporalSnapshot?) -> CameraAsk? {
        guard let camera = record.metadata.camera, !camera.isEmpty else { return nil }
        let others = photos.filter { other in
            tripPhotoIDs?.contains(other.id) != false && other.id != record.id && other.sourceID == record.sourceID && other.metadata.camera == camera && other.metadata.capturedAt != nil
                && clocks?.clockParameters(for: other.id)?.timeZoneID != zoneID
                && clocks?.clockParameters(for: other.id)?.reportedCaptureTime == nil && clocks?.clockParameters(for: other.id)?.estimatedCaptureTime == nil
        }
        var settings: [UUID: ClockParameters?] = [:]
        for other in others {
            let current = clocks?.clockParameters(for: other.id), zoned = ClockParameters.zoned(current, zoneID)
            let next = ClockParameters(timeZoneID: zoned.timeZoneID, repeatedTime: repeated, offsetSeconds: zoned.offsetSeconds,
                driftPPM: zoned.driftPPM, anchor: zoned.anchor)
            if (try? CameraClock.resolve(other.metadata, parameters: next))?.corrected != nil { settings[other.id] = next }
        }
        guard !settings.isEmpty else { return nil }
        let zone = zoneID.map { PhotoInfoText.zoneName($0, at: Date()) } ?? String(localized: "사진에 기록된 시간대")
        return CameraAsk(question: String(localized: "같은 카메라 사진 \(String(describing: TripStatistics.grouped(settings.count)))장도 \(String(describing: zone))로 읽을까요?"),
                         acceptTitle: String(localized: "모두 바꾸기"), declineTitle: String(localized: "이 사진만"), settings: settings)
    }

    /// Whether reading the photo's clock in `zoneID` (and `repeated`) changes nothing (`ArchiveStore.changeClockZone`'s first guard).
    public static func keepsZone(current: ClockParameters?, zoneID: String?, repeated: ClockParameters.RepeatedTime?) -> Bool {
        !(current?.timeZoneID != zoneID || (repeated != nil && repeated != current?.repeatedTime))
    }

    /// The clocks a photo takes when read in `zoneID`, or nil when its wall time cannot be read in that zone (a time the zone
    /// skips, or no zone for a photo that recorded none).
    public static func zonedClock(of record: PhotoRecord, current: ClockParameters?, zoneID: String?, repeated: ClockParameters.RepeatedTime?) -> ClockParameters? {
        let zoned = ClockParameters.zoned(current, zoneID)
        let next = repeated.map { ClockParameters(timeZoneID: zoned.timeZoneID, repeatedTime: $0, offsetSeconds: zoned.offsetSeconds,
            driftPPM: zoned.driftPPM, anchor: zoned.anchor) } ?? zoned
        return (try? CameraClock.resolve(record.metadata, parameters: next))?.corrected != nil ? next : nil
    }
}
