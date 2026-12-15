import Foundation

@MainActor
enum ArchiveTime {
    private static var localFormatters: [String: DateFormatter] = [:]
    static func local(_ date: Date?, zoneID: String) -> String {
        guard let date else { return String(localized: "시간 정보 없음") }
        let formatter: DateFormatter
        if let cached = localFormatters[zoneID] { formatter = cached }
        else {
            formatter = DateFormatter()
            formatter.locale = Locale.current
            formatter.timeZone = TimeZone(identifier: zoneID) ?? .gmt
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
            localFormatters[zoneID] = formatter
        }
        return formatter.string(from: date)
    }
    private static let iso = ISO8601DateFormatter()
    static func utc(_ date: Date?) -> String { date.map { iso.string(from: $0) } ?? String(localized: "UTC 시간 정보 없음") }
}
