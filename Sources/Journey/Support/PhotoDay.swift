import Foundation
import JourneyCore

struct PhotoDay: Identifiable {
    let id: String
    let photos: [PhotoRecord]
    var title: String { ArchiveDate.title(id) }
}

enum ArchiveDate {
    static func title(_ key: String) -> String {
        guard key != "undated" else { return String(localized: "날짜 없음") }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: key) else { return key }
        let display = DateFormatter()
        display.timeZone = TimeZone(secondsFromGMT: 0)
        display.locale = AppLanguage.locale
        display.dateStyle = .long
        return display.string(from: date)
    }
}
