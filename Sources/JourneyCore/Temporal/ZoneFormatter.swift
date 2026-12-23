import Foundation

#if canImport(Darwin)
/// A formatter holding the zone of a trip, a day or a photo. On the Mac it is Foundation's own.
public typealias ZoneFormatter = DateFormatter
#else
/// Off the Mac, Foundation's `DateFormatter` stops the whole program (illegal instruction, which no `try` catches) for about a quarter
/// of the world's time zones: Melbourne, Detroit, Kolkata and Kathmandu among them. This stands in for it with the few properties and
/// patterns the core uses, made from the zone's offset at the moment, and writes the same text (`ZoneFormatterTests`).
/// `DateFormatter` itself is used only with GMT (`NoFoundationFileSwapTests` reads the sources for it).
public final class ZoneFormatter: @unchecked Sendable {
    public var locale: Locale! = .current
    public var timeZone: TimeZone! = .current
    public var calendar: Calendar! = Calendar(identifier: .gregorian)
    public var isLenient = false
    public var dateFormat: String! = ""
    public init() {}

    public var shortMonthSymbols: [String] { isKorean ? (1...12).map { "\($0)월" } : Self.months }
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let koreanWeekdays = ["일요일", "월요일", "화요일", "수요일", "목요일", "금요일", "토요일"]
    private var isKorean: Bool { (locale ?? .current).identifier.hasPrefix("ko") }
    private var zone: TimeZone { timeZone ?? .current }

    /// The pattern cut into runs of one letter ("yyyy") and the text between them.
    private enum Part { case field(Character, Int), text(String) }
    private var parts: [Part] {
        var parts: [Part] = [], quoted = false
        for character in dateFormat ?? "" {
            if character == "'" { quoted.toggle(); continue }
            if !quoted, character.isASCII, character.isLetter {
                if case .field(character, let count)? = parts.last { parts[parts.count - 1] = .field(character, count + 1) }
                else { parts.append(.field(character, 1)) }
            } else if case .text(let text)? = parts.last { parts[parts.count - 1] = .text(text + String(character)) }
            else { parts.append(.text(String(character))) }
        }
        return parts
    }

    public func string(from date: Date) -> String {
        let zone = zone, offset = zone.secondsFromGMT(for: date)
        guard date.timeIntervalSince1970.isFinite, abs(date.timeIntervalSince1970) < 1e14 else { return "" }
        let local = Int(date.timeIntervalSince1970.rounded(.down)) + offset
        let day = Int((Double(local) / 86_400).rounded(.down)), second = local - day * 86_400
        let civil = Self.civil(fromDays: day), weekday = ((day % 7) + 11) % 7   // 1970-01-01 was a Thursday; 0 = Sunday.
        func padded(_ value: Int, _ width: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        var result = ""
        for part in parts {
            switch part {
            case .text(let text): result += text
            case .field("y", let width): result += padded(civil.year, width)
            case .field("M", 3): result += shortMonthSymbols[civil.month - 1]
            case .field("M", let width): result += padded(civil.month, width)
            case .field("d", let width): result += padded(civil.day, width)
            case .field("H", let width): result += padded(second / 3600, width)
            case .field("m", let width): result += padded(second % 3600 / 60, width)
            case .field("s", let width): result += padded(second % 60, width)
            case .field("E", 4): result += (isKorean ? Self.koreanWeekdays : Self.weekdays)[weekday]
            case .field("V", 3): result += ZoneCities.name(zone.identifier, korean: isKorean)
            case .field("X", 3): result += offset == 0 ? "Z" : Self.signed(offset, hours: 2)
            case .field("z", 3): result += Self.shortName(zone, offset: offset, locale: locale ?? .current, at: date)
            case .field(let letter, let width):
                assertionFailure("ZoneFormatter does not write \(letter)×\(width)")
            }
        }
        return result
    }

    /// Reads "yyyy-MM-dd" (the only pattern read in an owner's zone): midnight there. Nil for anything else, and as
    /// Foundation's strict reading has it, for a day whose clock skips midnight.
    public func date(from string: String) -> Date? {
        guard dateFormat == "yyyy-MM-dd" else { assertionFailure("ZoneFormatter reads only yyyy-MM-dd"); return nil }
        let fields = string.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.map(\.count) == [4, 2, 2], fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]), year >= 1, (1...12).contains(month) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return back.year == year && back.month == month && back.day == day && back.hour == 0 && back.minute == 0 ? date : nil
    }

    /// "+09:00", "-3:30".
    private static func signed(_ offset: Int, hours width: Int) -> String {
        let total = abs(offset), hours = String(total / 3600), minutes = total % 3600 / 60
        let seconds = total % 60
        func two(_ value: Int) -> String { value < 10 ? ":0\(value)" : ":\(value)" }
        let tail = (width == 1 && minutes == 0 && seconds == 0 ? "" : two(minutes)) + (width == 1 && seconds != 0 ? two(seconds) : "")
        return (offset < 0 ? "-" : "+") + String(repeating: "0", count: max(0, width - hours.count)) + hours + tail
    }
    /// "GMT+9", and where the locale has a name for the zone, that ("EST" in American English).
    private static func shortName(_ zone: TimeZone, offset: Int, locale: Locale, at date: Date) -> String {
        if locale.identifier.hasPrefix("ko") {
            if offset == 0 { return ["UTC", "Etc/UTC", "Etc/UCT", "Etc/Universal", "Etc/Zulu"].contains(zone.identifier) ? "UTC" : "GMT" }
            return "GMT" + signed(offset, hours: 1)
        }
        // This way of writing goes to ICU directly, not through the part of Foundation that stops.
        return date.formatted(Date.VerbatimFormatStyle(format: "\(timeZone: .specificName(.short))", locale: locale, timeZone: zone,
                                                       calendar: Calendar(identifier: .gregorian)))
    }

    /// The Gregorian date of a day count from 1970-01-01.
    static func civil(fromDays days: Int) -> (year: Int, month: Int, day: Int) {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPart = (5 * dayOfYear + 2) / 153
        let month = monthPart < 10 ? monthPart + 3 : monthPart - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * monthPart + 2) / 5 + 1)
    }
}
#endif
