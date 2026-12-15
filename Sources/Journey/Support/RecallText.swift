import Foundation
import JourneyCore
import SwiftUI

enum RecallText {
    /// A place's name as shown, and its own (local) name after it in a quieter style: "토르미에 광장  Plaza Tormié".
    /// With no original, the name alone. One text, so a line too short for both cuts the original first.
    /// The original stands in first-strong isolates, so one written right to left keeps its place after
    /// the name and does not reorder the words around it (the "→" of a move's line).
    static func paired(_ shown: String, original: String?, quiet: AnyShapeStyle = AnyShapeStyle(.secondary)) -> Text {
        guard let original, !original.isEmpty else { return Text(verbatim: shown) }
        return Text("\(Text(verbatim: shown))  \(Text(verbatim: "\u{2068}" + original + "\u{2069}").foregroundStyle(quiet))")
    }
    /// The same pair in plain words, for a tooltip or a spoken label: "토르미에 광장, Plaza Tormié".
    static func pairedWords(_ shown: String, original: String?) -> String {
        guard let original, !original.isEmpty else { return shown }
        return shown + ", " + original
    }
    static func time(_ date: Date, zoneID: String, showsSeconds: Bool = false) -> String {
        format(date, zoneID: zoneID, showsSeconds ? "HH:mm:ss" : "HH:mm")
    }
    /// "06:17 (도쿄 14:17)": the local time, and the home zone's (the trip's own) beside it when its clock
    /// reads otherwise at that moment.
    static func time(_ date: Date, zoneID: String, home: String?, showsSeconds: Bool = false) -> String {
        let local = time(date, zoneID: zoneID, showsSeconds: showsSeconds)
        guard let home, let away = homeTime(date, zoneID: zoneID, home: home, showsSeconds: showsSeconds) else { return local }
        return local + " (" + away + ")"
    }
    /// "도쿄 14:17" when the home zone's clock differs from the local one at `date`, else nil.
    static func homeTime(_ date: Date, zoneID: String, home: String, showsSeconds: Bool = false) -> String? {
        guard let here = TimeZone(identifier: zoneID), let there = TimeZone(identifier: home),
              here.secondsFromGMT(for: date) != there.secondsFromGMT(for: date) else { return nil }
        return zoneName(home, at: date) + " " + time(date, zoneID: home, showsSeconds: showsSeconds)
    }
    /// The zone's city ("도쿄"), or its offset ("UTC+9") for a zone without one.
    static func zoneName(_ zoneID: String, at date: Date) -> String {
        let city = format(date, zoneID: zoneID, "VVV"), unknown = format(date, zoneID: "UTC", "VVV")
        if !city.isEmpty, city != unknown, !city.contains("/") { return city }
        let seconds = TimeZone(identifier: zoneID)?.secondsFromGMT(for: date) ?? 0
        let hours = seconds / 3600, minutes = abs(seconds % 3600) / 60
        return "UTC" + (seconds >= 0 ? "+" : "-") + "\(abs(hours))" + (minutes == 0 ? "" : String(format: ":%02d", minutes))
    }
    /// Whether a day record's title is the one the app gave it ("여행 · 5일차 · 2030-03-15", or without the
    /// day's number), whatever number the day had then: the days are counted again when the trip's dates
    /// change, so an old number is no title of the owner's.
    static func isAutomaticDayTitle(_ title: String, tripTitle: String, date: String) -> Bool {
        let prefix = tripTitle + " · ", suffix = " · " + date
        if title == tripTitle + suffix { return true }
        guard title.hasPrefix(prefix), title.hasSuffix(suffix), title.count > prefix.count + suffix.count else { return false }
        let middle = title.dropFirst(prefix.count).dropLast(suffix.count)
        guard middle.hasSuffix("일차") else { return false }
        let number = middle.dropLast(2)
        return !number.isEmpty && number.allSatisfy(\.isASCII) && number.allSatisfy(\.isNumber)
    }
    /// "3월 6일 18:43", for one photo's capture time.
    static func dayAndTime(_ date: Date, zoneID: String) -> String {
        format(date, zoneID: zoneID, AppLanguage.isEnglish ? "MMM d HH:mm" : "M월 d일 HH:mm")
    }
    static func date(_ date: Date, zoneID: String) -> String {
        format(date, zoneID: zoneID, AppLanguage.isEnglish ? "EEEE, MMM d, yyyy" : "yyyy년 M월 d일 EEEE")
    }
    /// "2030년 1월 5일 ~ 1월 9일": the year once when both ends share it.
    static func period(_ start: Date, startZone: String, _ end: Date, endZone: String) -> String {
        let english = AppLanguage.isEnglish
        let first = format(start, zoneID: startZone, english ? "MMM d, yyyy" : "yyyy년 M월 d일"), sameYear = format(start, zoneID: startZone, "yyyy") == format(end, zoneID: endZone, "yyyy")
        return first + " ~ " + format(end, zoneID: endZone, english ? (sameYear ? "MMM d" : "MMM d, yyyy") : sameYear ? "M월 d일" : "yyyy년 M월 d일")
    }
    /// "3.2–3.11", for a row in a list of trips.
    static func shortPeriod(_ start: Date, startZone: String, _ end: Date, endZone: String) -> String {
        format(start, zoneID: startZone, "M.d") + "–" + format(end, zoneID: endZone, "M.d")
    }
    /// A day in the strip from its civil date ("2024-06-17"): "6.17" and its weekday, "월".
    static func stripDate(_ civilDay: String) -> (day: String, weekday: String) {
        cache.withLock { cache in
            if let known = cache.stripDates[civilDay] { return known }
            let value: (day: String, weekday: String)
            if let date = civilParser.date(from: civilDay) {
                value = (civilDayFormatter.string(from: date), civilWeekdayFormatter.string(from: date))
            } else {
                value = (String(civilDay.dropFirst(5)).replacingOccurrences(of: "-", with: "."), "")
            }
            if cache.stripDates.count >= 4096 { cache.stripDates.removeAll(keepingCapacity: true) }
            cache.stripDates[civilDay] = value
            return value
        }
    }
    nonisolated(unsafe) private static let civilParser = utc("yyyy-MM-dd", locale: "en_US_POSIX")
    nonisolated(unsafe) private static let civilDayFormatter = utc("M.d", locale: AppLanguage.locale.identifier)
    nonisolated(unsafe) private static let civilWeekdayFormatter = utc("E", locale: AppLanguage.locale.identifier)
    private static func utc(_ pattern: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: locale)
        formatter.timeZone = TimeZone(identifier: "UTC"); formatter.dateFormat = pattern
        return formatter
    }
    /// Making a date formatter costs far more than using one, and the itinerary and the map format times
    /// for every group they draw: one formatter per zone and pattern is kept and used under a lock.
    private static func format(_ date: Date, zoneID: String, _ pattern: String) -> String {
        // An unknown zone name leaves the formatter on the Mac's own zone, read anew each time.
        guard let zone = TimeZone(identifier: zoneID) else {
            let formatter = DateFormatter(); formatter.locale = AppLanguage.locale
            formatter.timeZone = nil; formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
        return cache.withLock { cache in
            let key = zoneID + "\u{1F}" + pattern
            if let formatter = cache.formatters[key] { return formatter.string(from: date) }
            let formatter = DateFormatter(); formatter.locale = AppLanguage.locale
            formatter.timeZone = zone; formatter.dateFormat = pattern
            if cache.formatters.count >= 256 { cache.formatters.removeAll(keepingCapacity: true) }
            cache.formatters[key] = formatter
            return formatter.string(from: date)
        }
    }
    private struct Cache {
        var formatters: [String: DateFormatter] = [:]
        var stripDates: [String: (day: String, weekday: String)] = [:]
    }
    private static let cache = RecallTextCache(Cache())
}

/// `RecallText`'s formatters and strip dates, used from any thread under a lock.
private final class RecallTextCache<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
}
