import Foundation
import JourneyCore

/// The owner's words for one photo's time and place, in 사진 정보 and 시간 고치기: local times, the
/// trip day and plain names, never UTC strings, raw identifiers or enum values.
enum PhotoInfoText {
    /// "6월 14일 10:00" from the wall-clock reading the library keeps ("2026:06:14 10:00:00"); nil when unreadable.
    static func wallTime(_ stamp: String?) -> String? {
        guard let stamp else { return nil }
        let numbers = stamp.prefix(19).split(whereSeparator: { ":- T".contains($0) }).compactMap { Int($0) }
        guard numbers.count >= 5, (1...12).contains(numbers[1]), (1...31).contains(numbers[2]),
              (0...23).contains(numbers[3]), (0...59).contains(numbers[4]) else { return nil }
        if AppLanguage.isEnglish {
            let months = DateFormatter(); months.locale = AppLanguage.locale
            return months.shortMonthSymbols[numbers[1] - 1] + String(format: " %d %02d:%02d", numbers[2], numbers[3], numbers[4])
        }
        return String(format: "%d월 %d일 %02d:%02d", numbers[1], numbers[2], numbers[3], numbers[4])
    }

    /// "6월 14일 10:00 (현지) · 2일차": `(현지)` only when the time was read in the zone of the place,
    /// "추정" when the app estimated it.
    static func captureLine(_ time: String, isLocal: Bool, dayNumber: Int?, estimated: Bool) -> String {
        [isLocal ? String(localized: "\(String(describing: time)) (현지)") : time, dayNumber.map { String(localized: "\(String(describing: $0))일차") }, estimated ? String(localized: "추정 시각") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// "카메라 시간대 +09:00", from the offset the photo recorded ("+09:00").
    static func cameraZone(_ recordedOffset: String?) -> String {
        guard let recordedOffset, offsetSeconds(recordedOffset) != nil else { return String(localized: "카메라 시간대 미확인") }
        return String(localized: "카메라 시간대 \(String(describing: recordedOffset))")
    }

    /// Seconds east of Greenwich for a recorded offset ("+09:00", "-05:30"); nil when it is not one.
    static func offsetSeconds(_ offset: String) -> Int? {
        guard let match = offset.wholeMatch(of: /([+-])([0-9]{2}):([0-5][0-9])/),
              let hours = Int(match.2), let minutes = Int(match.3), hours <= 14 else { return nil }
        return (hours * 3600 + minutes * 60) * (match.1 == "-" ? -1 : 1)
    }

    /// How a reviewed location estimate was made, for 자세한 정보.
    static func estimateKind(_ kind: LocationEstimate.Kind) -> String {
        switch kind {
        case .recorded: String(localized: "같은 시각에 기록된 위치")
        case .interpolated: String(localized: "앞뒤 위치로 추정한 위치")
        }
    }

    /// "+09:00" for `seconds` east of Greenwich.
    static func offset(_ seconds: Int) -> String {
        let total = abs(seconds)
        return String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", total / 3600, total % 3600 / 60)
    }

    /// "대한민국 시간 · Seoul (+09:00)": the zone's name, its city and its offset at `date`.
    static func zoneName(_ identifier: String, at date: Date) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        let offset = offset(zone.secondsFromGMT(for: date))
        if ["UTC", "GMT", "Etc/UTC", "Etc/GMT"].contains(identifier) || identifier.hasPrefix("Etc/") || identifier.hasPrefix("GMT") {
            return String(localized: "표준시 \(String(describing: offset))")
        }
        let city = identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? identifier
        guard let name = zone.localizedName(for: .generic, locale: AppLanguage.locale) else { return "\(city) (\(offset))" }
        return "\(name) · \(city) (\(offset))"
    }

    /// The zones to offer for a photo: the likely ones first, as given and without repeats, then every
    /// other zone the Mac knows, by offset at `date` and then by name.
    static func zoneChoices(likely: [String], at date: Date) -> (likely: [String], others: [String]) {
        var seen = Set<String>()
        let first = likely.filter { TimeZone(identifier: $0) != nil && seen.insert($0).inserted }
        let others = TimeZone.knownTimeZoneIdentifiers.filter { !seen.contains($0) }
            .map { ($0, TimeZone(identifier: $0)?.secondsFromGMT(for: date) ?? 0) }
            .sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
        return (first, others)
    }
}

/// A clock shift, edited as days, hours and minutes; seconds a stored shift carries beyond whole minutes stay.
struct ClockShift: Equatable {
    var days: Int
    var hours: Int
    var minutes: Int
    var seconds: Double
    init(days: Int = 0, hours: Int = 0, minutes: Int = 0, seconds: Double = 0) {
        self.days = days; self.hours = hours; self.minutes = minutes; self.seconds = seconds
    }
    init(_ total: Double) {
        let whole = Int(total.rounded(.towardZero))
        self.init(days: whole / 86_400, hours: whole % 86_400 / 3600, minutes: whole % 3600 / 60, seconds: total - Double(whole / 60 * 60))
    }
    var total: Double { Double(days * 86_400 + hours * 3600 + minutes * 60) + seconds }
}
