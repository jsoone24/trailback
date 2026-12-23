import Foundation

/// A read-only civil-day projection. Empty days never create journal/evidence records.
public struct TripRecallDay: Identifiable, Equatable, Sendable {
    public let id: String
    public let number: Int
    public let interval: DateInterval
    public var localTimeZoneID: String? = nil
    public var civilDay: String? = nil
    public var transitions: [TripTimeZoneTransition] = []
    public var displayDate: String { civilDay ?? id }
    public func timeZoneID(at time: Date? = nil, fallback: String) -> String {
        let initial = localTimeZoneID ?? fallback
        guard let time else { return initial }
        return transitions.last(where: { $0.time <= time })?.toTimeZoneID ?? initial
    }

    public func contains(_ date: Date) -> Bool { date >= interval.start && date < interval.end }
    public func overlaps(start: Date, end: Date) -> Bool {
        end == start ? contains(start) : start < interval.end && end > interval.start
    }
    /// The day a clicked line or "?" from `start` to `end` is shown on: the day being looked at when
    /// the span touches it, so a hop across midnight stays on the day it was clicked on; else the day
    /// it starts on, else the day its middle falls in.
    public static func revealDay(start: Date, end: Date, shown: Self?, in days: [Self]) -> Self? {
        let end = max(start, end)
        if let shown, shown.overlaps(start: start, end: end) { return shown }
        let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
        // A line whose time falls between days or outside the trip still opens a day: one it touches,
        // else the trip's first or last day, whichever it lies nearer.
        if let day = days.first(where: { $0.contains(start) }) ?? days.first(where: { $0.contains(middle) })
            ?? days.first(where: { $0.overlaps(start: start, end: end) }) { return day }
        guard let first = days.first, let last = days.last else { return nil }
        return end < first.interval.start ? first : start > last.interval.end ? last
            : days.min { abs($0.interval.start.timeIntervalSince(middle)) < abs($1.interval.start.timeIntervalSince(middle)) }
    }

    public static func days(for trip: TravelTrip) throws -> [Self] {
        guard let zone = TimeZone(identifier: trip.timeZoneID), trip.start <= trip.end,
              trip.start.timeIntervalSince1970.isFinite, trip.end.timeIntervalSince1970.isFinite else {
            throw LibraryError.temporal(String(localized: "여행 기간과 시간대를 확인하세요."))
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let formatter = ZoneFormatter()
        formatter.calendar = calendar; formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd"
        let last = calendar.startOfDay(for: trip.end)
        var cursor = calendar.startOfDay(for: trip.start), days: [Self] = []
        while cursor <= last {
            guard days.count < 3660, let interval = calendar.dateInterval(of: .day, for: cursor),
                  interval.end > cursor else { throw LibraryError.temporal(String(localized: "여행 일차를 표시할 수 없습니다. 기간을 3,660일 이내로 설정하세요.")) }
            days.append(Self(id: formatter.string(from: cursor), number: days.count + 1, interval: interval))
            cursor = interval.end
        }
        return days
    }
}
