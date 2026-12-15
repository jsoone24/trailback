import Foundation

enum PhotoDateMode: String, CaseIterable { case all, month, day }

enum CalendarPhotoDate {
    static var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = .gmt; return value }
    static func key(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.calendar = calendar; formatter.timeZone = .gmt
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
    static func parse(_ key: String) -> Date? {
        let formatter = DateFormatter(); formatter.calendar = calendar; formatter.timeZone = .gmt
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        return formatter.date(from: key)
    }
}
