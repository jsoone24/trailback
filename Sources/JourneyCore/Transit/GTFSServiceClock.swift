import Foundation

public struct GTFSServiceDay: Codable, Equatable, Hashable, Sendable {
    public let value: String
    let components: DateComponents
    public init(_ value: String) throws {
        guard value.utf8.count == 8, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let year = Int(value.prefix(4)), let month = Int(value.dropFirst(4).prefix(2)), let day = Int(value.suffix(2)), (1900...9999).contains(year) else {
            throw LibraryError.temporal(String(localized: "운항일을 1900년 이후의 연월일 여덟 자리(YYYYMMDD)로 입력하세요."))
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components), calendar.dateComponents([.year, .month, .day], from: date) == components else {
            throw LibraryError.temporal(String(localized: "시간표에 적힌 날짜가 올바르지 않습니다: \(String(describing: value))."))
        }
        self.value = value; self.components = components
    }
    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
    var weekday: Int {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.component(.weekday, from: calendar.date(from: components)!)
    }
}

public enum GTFSServiceClock {
    public static func seconds(_ text: String) throws -> Int {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), let second = Int(parts[2]),
              (0...167).contains(hour), (0...59).contains(minute), (0...59).contains(second) else {
            throw LibraryError.temporal(String(localized: "시간표 시각은 운행 시작 후 7일 이내의 시:분:초 형식이어야 합니다."))
        }
        return hour * 3600 + minute * 60 + second
    }
    public static func instant(day: GTFSServiceDay, seconds: Int, timeZoneID: String) throws -> Date {
        guard (0..<604_800).contains(seconds), let zone = TimeZone(identifier: timeZoneID) else { throw LibraryError.temporal(String(localized: "시간표에 적힌 운영사 시간대와 운행 시각을 확인하세요.")) }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        var components = day.components; components.hour = 12
        guard let noon = calendar.date(from: components), calendar.dateComponents([.year, .month, .day], from: noon) == day.components else {
            throw LibraryError.temporal(String(localized: "운영사의 현지 시간대에 없는 운행 날짜입니다."))
        }
        // GTFS defines elapsed times from local noon minus twelve hours, including DST transitions.
        return noon.addingTimeInterval(Double(seconds) - 43_200)
    }
}
