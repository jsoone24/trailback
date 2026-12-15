import Foundation

enum CivilDay {
    static func interval(_ value: String, zoneID: String) throws -> DateInterval {
        guard let zone = TimeZone(identifier: zoneID), value.utf8.count == 10 else { throw LibraryError.temporal(String(localized: "유효한 날짜와 시간대를 선택하세요.")) }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { throw LibraryError.temporal(String(localized: "날짜는 유효한 YYYY-MM-DD 형식이어야 합니다.")) }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        guard let interval = calendar.dateInterval(of: .day, for: date) else { throw LibraryError.temporal(String(localized: "해당 시간대에서 날짜 범위를 구할 수 없습니다.")) }
        return interval
    }
}
