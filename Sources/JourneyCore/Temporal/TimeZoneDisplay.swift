import Foundation

/// A readable name for a stored time zone. The IANA identifier is kept verbatim beside the
/// offset, except fixed-offset `Etc/GMT±N` zones, whose inverted sign confuses readers.
public enum TimeZoneDisplay {
    public static func name(_ identifier: String, at date: Date = Date()) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        if ["Etc/GMT", "GMT", "UTC", "Etc/UTC"].contains(identifier) { return "UTC" }
        let offset = utcOffset(zone.secondsFromGMT(for: date))
        if identifier.hasPrefix("Etc/GMT") || identifier.hasPrefix("GMT") { return offset }
        return "\(identifier) (\(offset))"
    }

    static func utcOffset(_ seconds: Int) -> String {
        let sign = seconds < 0 ? "-" : "+", total = abs(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60
        return minutes == 0 ? "UTC\(sign)\(hours)" : String(format: "UTC%@%d:%02d", sign, hours, minutes)
    }
}
