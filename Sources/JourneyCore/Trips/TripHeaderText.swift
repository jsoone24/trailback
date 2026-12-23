import Foundation

/// The words a trip is named by on every screen: its period, the row in the list of trips and the
/// heading of an open trip. The Mac app (`RecallText`, `SidebarView.tripLine`, `TripRecallWorkspaceView.subtitle`)
/// and `trailbackd` write them alike.
public enum TripHeaderText {
    /// "2030년 1월 5일 ~ 1월 9일": the year once when both ends share it.
    public static func period(_ start: Date, startZone: String, _ end: Date, endZone: String) -> String {
        let english = AppLanguage.isEnglish
        let first = format(start, zoneID: startZone, english ? "MMM d, yyyy" : "yyyy년 M월 d일"), sameYear = format(start, zoneID: startZone, "yyyy") == format(end, zoneID: endZone, "yyyy")
        return first + " ~ " + format(end, zoneID: endZone, english ? (sameYear ? "MMM d" : "MMM d, yyyy") : sameYear ? "M월 d일" : "yyyy년 M월 d일")
    }

    /// "3.2–3.11", for a row in a list of trips.
    public static func shortPeriod(_ start: Date, startZone: String, _ end: Date, endZone: String) -> String {
        format(start, zoneID: startZone, "M.d") + "–" + format(end, zoneID: endZone, "M.d")
    }

    /// "3.2–3.11 · 10일 · 1,200장": a trip's row in the list of trips. `zones` are the zones its first and
    /// last day are in where the trip's days are worked out (the open trip), else the trip's own zone.
    public static func listLine(_ trip: TravelTrip, zones: (start: String, end: String)? = nil) -> String {
        let zones = zones ?? (trip.timeZoneID, trip.timeZoneID)
        var parts = [shortPeriod(trip.start, startZone: zones.start, trip.end, endZone: zones.end)]
        if let days = TripStatistics.dayCount(start: trip.start, startZoneID: zones.start, end: trip.end, endZoneID: zones.end) { parts.append(AppLanguage.days(days)) }
        parts.append(AppLanguage.photos(TripStatistics.grouped(trip.photoIDs.count)))
        return parts.joined(separator: " · ")
    }

    /// "2030년 1월 5일 ~ 1월 9일 · 5일 · 사진 300장 · 이동 400 km 이상": an open trip's heading. With the trip's
    /// `statistics`, its days are theirs and the distance shows while the route is worked out for the trip
    /// as it is now (`routeCurrent`); without them the days are counted from the period.
    public static func subtitle(_ trip: TravelTrip, zones: (start: String, end: String)? = nil, statistics: TripStatistics?,
                                routeCurrent: Bool) -> String {
        let zones = zones ?? (trip.timeZoneID, trip.timeZoneID)
        var parts: [String] = []
        parts.append(period(trip.start, startZone: zones.start, trip.end, endZone: zones.end))
        // The trip's photos, as the list of trips counts them; the last counts stay while new ones are made.
        if let statistics {
            parts.append(AppLanguage.days(statistics.dayCount))
            parts.append(AppLanguage.photos(TripStatistics.grouped(trip.photoIDs.count), prefixed: true))
            if routeCurrent, let distance = TripStatistics.distanceText(statistics.meters) {
                parts.append(String(localized: "이동 \(String(describing: distance))"))
            }
        } else if let days = TripStatistics.dayCount(start: trip.start, startZoneID: zones.start, end: trip.end, endZoneID: zones.end) {
            parts.append(AppLanguage.days(days))
            parts.append(AppLanguage.photos(TripStatistics.grouped(trip.photoIDs.count), prefixed: true))
        }
        return parts.joined(separator: " · ")
    }

    /// The zones of a trip's first and last day, as the open trip's days have them (`ArchiveStore.periodZones`).
    public static func periodZones(_ trip: TravelTrip, days: [TripRecallDay]) -> (start: String, end: String) {
        (days.first?.timeZoneID(fallback: trip.timeZoneID) ?? trip.timeZoneID,
         days.last?.timeZoneID(at: trip.end, fallback: trip.timeZoneID) ?? trip.timeZoneID)
    }

    /// One formatter per zone and pattern, kept and used under a lock: making one costs far more than using it.
    public static func format(_ date: Date, zoneID: String, _ pattern: String) -> String {
        // An unknown zone name leaves the formatter on the computer's own zone, read anew each time.
        guard let zone = TimeZone(identifier: zoneID) else {
            let formatter = ZoneFormatter(); formatter.locale = AppLanguage.locale
            formatter.timeZone = nil; formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
        return formatters.withLock { cache in
            let key = zoneID + "\u{1F}" + pattern
            if let formatter = cache[key] { return formatter.string(from: date) }
            let formatter = ZoneFormatter(); formatter.locale = AppLanguage.locale
            formatter.timeZone = zone; formatter.dateFormat = pattern
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            cache[key] = formatter
            return formatter.string(from: date)
        }
    }
    private static let formatters = FormatterCache()
}

/// `TripHeaderText`'s formatters, used from any thread under a lock.
private final class FormatterCache: @unchecked Sendable {
    private var value: [String: ZoneFormatter] = [:]
    private let lock = NSLock()
    func withLock<Result>(_ body: (inout [String: ZoneFormatter]) -> Result) -> Result {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
}
