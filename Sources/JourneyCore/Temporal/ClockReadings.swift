import Foundation

/// How a photo's corrected time is written in a time zone, and the local readings of one instant in
/// several zones (the recording-zone suggestions). The Mac's `ArchiveTime` and
/// `RecallPhotoClockProjection` call these, so every screen words them the same.
public enum ClockReadings {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var localFormatters: [String: ZoneFormatter] = [:]

    /// "2025-11-02 17:55:00 GMT+9" in `zoneID` (UTC when it is unknown).
    public static func local(_ date: Date?, zoneID: String) -> String {
        guard let date else { return String(localized: "시간 정보 없음") }
        return lock.withLock {
            let formatter: ZoneFormatter
            if let cached = localFormatters[zoneID] { formatter = cached }
            else {
                formatter = ZoneFormatter()
                formatter.locale = Locale.current
                formatter.timeZone = TimeZone(identifier: zoneID) ?? .gmt
                formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
                localFormatters[zoneID] = formatter
            }
            return formatter.string(from: date)
        }
    }

    public static func utc(_ date: Date?) -> String {
        date.map { ISO8601DateFormatter().string(from: $0) } ?? String(localized: "UTC 시간 정보 없음")
    }

    /// One line per distinct UTC offset the zones have at `instant`: the local time and the zones that share it.
    public static func localReadings(at instant: Date, zoneIDs: [String]) -> [String] {
        let zones = Set(zoneIDs).compactMap { TimeZone(identifier: $0) }
        return Dictionary(grouping: zones, by: { $0.secondsFromGMT(for: instant) })
            .sorted { $0.key < $1.key }.compactMap { _, group in
                let names = group.map(\.identifier).sorted()
                guard let first = names.first else { return nil }
                return local(instant, zoneID: first) + " · " + names.joined(separator: " / ")
            }
    }
}
