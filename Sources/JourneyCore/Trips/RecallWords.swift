import Foundation

/// The itinerary's words for times and photo groups, written the same on every screen (the Mac app's
/// `RecallText.time`, `RecallGroupSpan`, `RecallItineraryLook.galleryName`, `RecallPhotoGallery.episodeTitle`).
public enum RecallWords {
    public static func time(_ date: Date, zoneID: String, showsSeconds: Bool = false) -> String {
        TripHeaderText.format(date, zoneID: zoneID, showsSeconds ? "HH:mm:ss" : "HH:mm")
    }
    /// "06:17 (도쿄 14:17)": the local time, and the home zone's (the trip's own) beside it when its clock
    /// reads otherwise at that moment.
    public static func time(_ date: Date, zoneID: String, home: String?, showsSeconds: Bool = false) -> String {
        let local = time(date, zoneID: zoneID, showsSeconds: showsSeconds)
        guard let home, let away = homeTime(date, zoneID: zoneID, home: home, showsSeconds: showsSeconds) else { return local }
        return local + " (" + away + ")"
    }
    /// "도쿄 14:17" when the home zone's clock differs from the local one at `date`, else nil.
    public static func homeTime(_ date: Date, zoneID: String, home: String, showsSeconds: Bool = false) -> String? {
        guard let here = TimeZone(identifier: zoneID), let there = TimeZone(identifier: home),
              here.secondsFromGMT(for: date) != there.secondsFromGMT(for: date) else { return nil }
        return zoneName(home, at: date) + " " + time(date, zoneID: home, showsSeconds: showsSeconds)
    }
    /// The zone's city ("도쿄"), or its offset ("UTC+9") for a zone without one.
    public static func zoneName(_ zoneID: String, at date: Date) -> String {
        let city = TripHeaderText.format(date, zoneID: zoneID, "VVV"), unknown = TripHeaderText.format(date, zoneID: "UTC", "VVV")
        if !city.isEmpty, city != unknown, !city.contains("/") { return city }
        let seconds = TimeZone(identifier: zoneID)?.secondsFromGMT(for: date) ?? 0
        let hours = seconds / 3600, minutes = abs(seconds % 3600) / 60
        return "UTC" + (seconds >= 0 ? "+" : "-") + "\(abs(hours))" + (minutes == 0 ? "" : String(format: ":%02d", minutes))
    }

    // MARK: A group's span

    /// The first and last capture times in `zoneID`; one time when they share a minute, nil without times.
    public static func spanTimes(_ first: Date?, _ last: Date?, zoneID: String) -> String? {
        guard let first, let last else { return nil }
        let start = time(first, zoneID: zoneID), end = time(last, zoneID: zoneID)
        return start == end ? start : "\(start)–\(end)"
    }
    /// `spanTimes`, and away from home the home zone's times beside them: "17:02–19:47 (도쿄 18:02–20:47)".
    public static func spanTimes(_ first: Date?, _ last: Date?, zoneID: String, home: String?) -> String? {
        guard let local = spanTimes(first, last, zoneID: zoneID) else { return nil }
        guard let home, let first, homeTime(first, zoneID: zoneID, home: home) != nil,
              let there = spanTimes(first, last, zoneID: home) else { return local }
        return local + " (" + zoneName(home, at: first) + " " + there + ")"
    }
    /// How long from the first photo to the last, in whole minutes; nil under a minute.
    public static func spanLength(_ first: Date?, _ last: Date?) -> String? {
        guard let first, let last else { return nil }
        let minutes = Int(last.timeIntervalSince(first) / 60)
        guard minutes >= 1 else { return nil }
        let hours = minutes / 60, rest = minutes % 60
        return hours == 0 ? String(localized: "\(String(describing: rest))분") : rest == 0 ? String(localized: "\(String(describing: hours))시간") : String(localized: "\(String(describing: hours))시간 \(String(describing: rest))분")
    }

    // MARK: A photo group's line

    /// The name a photo group's own line gives it, or nil for the time alone. `area` is the name of the
    /// area the photos were taken in, read only when it is used. A group taken during a move was taken on
    /// the way, so it names no area around it: a move's context says its own title, else the time alone.
    public static func galleryName(_ kind: RecallPhotoEpisode.Kind, inMove: Bool, placeHeadingAbove: Bool = false,
                                   groupTitle: String? = nil, placeName: String? = nil, area: () -> String?) -> String? {
        switch kind {
        // The place's name stands right above, as the heading of its groups.
        case _ where placeHeadingAbove: nil
        // A move's context names its mode, not where the photos are: the area they were taken in, else the time alone.
        case .context: groupTitle ?? (inMove ? nil : area().map(around))
        case .humanPlace: placeName
        // The area the photos were taken in, not a claim about a venue visited.
        case .nearbyPhotos: inMove ? nil : area().map(around)
        case .unlocated: nil
        }
    }
    static func around(_ area: String) -> String { String(localized: "\(String(describing: area)) 주변") }

    /// Whether a group is named by the area it was taken in: nearby photos, and those of a move's context with no place of its own.
    public static func namedByArea(_ episode: RecallPhotoEpisode?) -> Bool {
        switch episode?.kind {
        case .nearbyPhotos: true
        case .context: episode?.context?.placeTitle == nil
        default: false
        }
    }

    /// The group's one line: its place and the time it spans, such as "해돋이 언덕 · 09:12–10:40". Without
    /// a name the time alone; a group outside the itinerary (a saved photo group) says how many photos.
    /// - Parameters:
    ///   - showsTimeRange: false for a group moved here from another day, which keeps its own times.
    ///   - home: the trip's own zone, whose times stand beside the local ones away from home.
    public static func groupTitle(_ photos: [TripPhotoMoment], episode: RecallPhotoEpisode?, inMove: Bool, placeHeadingAbove: Bool,
                                  showsTimeRange: Bool, zoneID: String, home: String?, area: () -> String?) -> String {
        guard let episode else { return AppLanguage.photos(photos.count, prefixed: true) }
        let name = galleryName(episode.kind, inMove: inMove, placeHeadingAbove: placeHeadingAbove,
                               groupTitle: episode.context?.groupTitle, placeName: episode.placeName, area: area)
        let span = showsTimeRange ? spanTimes(photos.first?.time, photos.last?.time, zoneID: zoneID, home: home) : nil
        let parts = [name, span].compactMap { $0 }
        return parts.isEmpty ? AppLanguage.photos(photos.count, prefixed: true) : parts.joined(separator: " · ")
    }

    /// Under it: how many photos, and how long from the first to the last. Nil where the line already says how many.
    public static func groupDetail(_ photos: [TripPhotoMoment], episode: RecallPhotoEpisode?, title: String, showsTimeRange: Bool) -> String? {
        guard episode != nil, title != AppLanguage.photos(photos.count, prefixed: true) else { return nil }
        let length = showsTimeRange ? spanLength(photos.first?.time, photos.last?.time) : nil
        return [AppLanguage.photos(photos.count, prefixed: true), length].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Days and time zones

    /// "2030년 3월 6일 수요일" / "Wednesday, Mar 6, 2030".
    public static func date(_ date: Date, zoneID: String) -> String {
        TripHeaderText.format(date, zoneID: zoneID, AppLanguage.isEnglish ? "EEEE, MMM d, yyyy" : "yyyy년 M월 d일 EEEE")
    }

    /// A time zone as the owner reads it: its main city where Foundation names one ("파리"), otherwise its
    /// offset from UTC at that moment ("UTC−3").
    public static func zoneCity(_ identifier: String, at date: Date) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        let city = TripHeaderText.format(date, zoneID: identifier, "VVV")
        // Foundation answers a zone with no city (UTC, Etc/GMT+3) with its word for an unknown place.
        let unknown = TripHeaderText.format(date, zoneID: "UTC", "VVV")
        if !(city.isEmpty || city == unknown || city.contains("/")) { return city }
        return zoneOffset(seconds: zone.secondsFromGMT(for: date))
    }
    /// "UTC", "UTC+9", "UTC−3:30".
    public static func zoneOffset(seconds: Int) -> String {
        guard seconds != 0 else { return "UTC" }
        let minutes = abs(seconds) / 60
        return "UTC" + (seconds < 0 ? "−" : "+") + String(minutes / 60) + (minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60))
    }
    /// How far the clock moves going into the new zone: "−8시간", "+5시간 30분", "시차 없음".
    public static func zoneShift(seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        guard minutes > 0 else { return String(localized: "시차 없음") }
        let hours = minutes / 60, rest = minutes % 60
        return (seconds < 0 ? "−" : "+") + (hours > 0 ? String(localized: "\(String(describing: hours))시간") : "") + (hours > 0 && rest > 0 ? " " : "") + (rest > 0 ? String(localized: "\(String(describing: rest))분") : "")
    }
    /// A time zone change's two lines in the itinerary: "시간대 이동 · 서울 → 파리 (−8시간)", and the date and
    /// time on either side of it.
    public static func timeZoneChange(_ transition: TripTimeZoneTransition) -> (title: String, detail: String) {
        let from = TimeZone(identifier: transition.fromTimeZoneID), to = TimeZone(identifier: transition.toTimeZoneID)
        let shift = from.flatMap { from in to.map { zoneShift(seconds: $0.secondsFromGMT(for: transition.time) - from.secondsFromGMT(for: transition.time)) } }
        let title = String(localized: "시간대 이동 · \(zoneCity(transition.fromTimeZoneID, at: transition.time)) → \(zoneCity(transition.toTimeZoneID, at: transition.time))\(shift.map { " (\($0))" } ?? "")")
        let before = date(transition.time, zoneID: transition.fromTimeZoneID), after = date(transition.time, zoneID: transition.toTimeZoneID)
        let detail = "\(before) \(time(transition.time, zoneID: transition.fromTimeZoneID)) → \(after) \(time(transition.time, zoneID: transition.toTimeZoneID))"
        return (title, detail)
    }

    // MARK: A day's heading

    /// "09:00–21:00 · 사진 120장 · 30 km 이상": the first and last photo times of the day (`statistics`) and,
    /// while the route is current (`routeCurrent`), the day's distance as a lower bound. `photos` the day shows.
    public static func daySummary(_ day: TripRecallDay, statistics: TripStatistics.Day?, photos: Int, home: String, routeCurrent: Bool) -> String {
        var parts: [String] = []
        if let first = statistics?.firstPhoto, let last = statistics?.lastPhoto {
            let startZone = day.timeZoneID(at: first, fallback: home), endZone = day.timeZoneID(at: last, fallback: home)
            let start = time(first, zoneID: startZone), end = time(last, zoneID: endZone)
            var span = start == end ? start : "\(start)–\(end)"
            // Away from home, the home zone's times beside the local ones.
            if homeTime(first, zoneID: startZone, home: home) != nil || homeTime(last, zoneID: endZone, home: home) != nil {
                let a = time(first, zoneID: home), b = time(last, zoneID: home)
                span += " (" + zoneName(home, at: first) + " " + (a == b ? a : "\(a)–\(b)") + ")"
            }
            parts.append(span)
        }
        parts.append(AppLanguage.photos(TripStatistics.grouped(photos), prefixed: true))
        if routeCurrent, let meters = statistics?.meters, let distance = TripStatistics.distanceText(meters) {
            parts.append(distance)
        }
        return parts.joined(separator: " · ")
    }

    /// The town a day is named by (`OfflinePlaceNameSet.dayName`), in the app's language as the day's own
    /// spots in it keep it (`Entry.shownSettlement`), so that another town kept by the same name elsewhere
    /// never lends it its names; else the kept name itself. Nil when no town holds enough of the day.
    public static func dayTown(_ located: [(time: Date, coordinate: GeoCoordinate)], names: [String: OfflinePlaceNameSet.Entry]) -> String? {
        let entries = located.map { (time: $0.time, entry: names[OfflinePlaceNameSet.key($0.coordinate)]) }
        guard let town = OfflinePlaceNameSet.dayName(entries.map { ($0.time, $0.entry?.settlement) }) else { return nil }
        return entries.lazy.compactMap(\.entry).first { $0.settlement == town && $0.settlementNames != nil }?.shownSettlement ?? town
    }

    /// The town most of a day was spent in, from the photos it shows where the itinerary stands them, when the
    /// place data named the day's spots (the Mac app's `ArchiveStore.dayPlace`).
    public static func dayPlace(_ photos: [TripPhotoMoment], names: [String: OfflinePlaceNameSet.Entry], estimates: [UUID: GeoCoordinate]) -> String? {
        guard !names.isEmpty else { return nil }
        return dayTown(photos.compactMap { photo in
            guard let time = photo.time, let coordinate = RecallDayEvents.shownCoordinate(of: photo, estimates: estimates) else { return nil }
            return (time, coordinate)
        }, names: names)
    }
}
