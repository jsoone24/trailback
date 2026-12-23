import Foundation
import Testing
@testable import JourneyCore

@Suite struct ZoneFormatterTests {
    private static let patterns = ["HH:mm", "HH:mm:ss", "yyyy년 M월 d일 EEEE", "EEEE, MMM d, yyyy", "MMM d, yyyy", "yyyy", "MMM d", "M.d", "M월 d일",
                                   "yyyy년 M월 d일", "MMM d HH:mm", "M월 d일 HH:mm", "yyyy-MM-dd", "yyyyMMdd", "yyyy-MM-dd HH:mm:ss",
                                   "yyyy-MM-dd HH:mm:ss XXX", "yyyy-MM-dd HH:mm:ss zzz", "VVV"]
    /// Zones Foundation's own formatter stopped the program for on Windows, and some it did not.
    private static let zones = ["Australia/Melbourne", "America/Detroit", "America/Indiana/Knox", "America/Kentucky/Louisville", "America/Argentina/Salta",
                                "America/Boise", "Asia/Kolkata", "Asia/Calcutta", "Asia/Kathmandu", "Asia/Ho_Chi_Minh", "Asia/Yangon", "Europe/Kiev",
                                "Atlantic/Madeira", "Antarctica/Troll", "Asia/Seoul", "America/New_York", "America/St_Johns", "Europe/London", "UTC"]

    @Test func everyZoneIsWrittenInEveryPatternWithoutStopping() {
        for id in Set(TimeZone.knownTimeZoneIdentifiers + Self.zones) {
            guard let zone = TimeZone(identifier: id) else { continue }
            for locale in ["ko_KR", "en_US", "en_US_POSIX"] {
                for pattern in Self.patterns {
                    let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: locale); formatter.timeZone = zone; formatter.dateFormat = pattern
                    #expect(!formatter.string(from: Date(timeIntervalSince1970: 1_690_000_000)).isEmpty, "\(id) \(pattern)")
                }
            }
        }
    }

    @Test func fixedMomentsReadAsTheyDoOnTheMac() {
        func text(_ id: String, _ pattern: String, _ locale: String = "ko_KR", _ time: Double = 1_690_000_000.75) -> String {
            let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: locale); formatter.timeZone = TimeZone(identifier: id); formatter.dateFormat = pattern
            return formatter.string(from: Date(timeIntervalSince1970: time))
        }
        #expect(text("America/Detroit", "yyyy년 M월 d일 EEEE") == "2023년 7월 22일 토요일")
        #expect(text("America/Detroit", "EEEE, MMM d, yyyy", "en_US") == "Saturday, Jul 22, 2023")
        #expect(text("America/Detroit", "HH:mm:ss") == "00:26:40")
        #expect(text("Asia/Kathmandu", "yyyy-MM-dd HH:mm:ss XXX", "en_US_POSIX") == "2023-07-22 10:11:40 +05:45")
        #expect(text("Asia/Seoul", "yyyy-MM-dd HH:mm:ss zzz") == "2023-07-22 13:26:40 GMT+9")
        #expect(text("Australia/Melbourne", "M.d") == "7.22")
        #expect(text("Australia/Melbourne", "VVV") == "멜버른")
        #expect(text("America/Detroit", "VVV", "en_US") == "Detroit")
        #expect(text("Asia/Seoul", "yyyy-MM-dd HH:mm:ss", "en_US_POSIX", -0.5) == "1970-01-01 08:59:59")
    }

    /// Every zone ICU names a city for here has one in the table. The spelling is not compared: it changes with the system's version
    /// ("Sao Paulo", "São Paulo"), and the table keeps that of macOS 27.
    @Test func theCityTableNamesEveryZoneICUNames() {
        var missing: [String] = []
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let zone = TimeZone(identifier: id) else { continue }
            let style = Date.VerbatimFormatStyle(format: "\(timeZone: .exemplarLocation)", locale: Locale(identifier: "ko_KR"),
                                                 timeZone: zone, calendar: Calendar(identifier: .gregorian))
            let city = Date(timeIntervalSince1970: 1_690_000_000).formatted(style)
            if city != "알 수 없는 장소", ZoneCities.table[id] == nil { missing.append("\(id): \(city)") }
        }
        #expect(missing.isEmpty, "\(missing)")
        #expect(ZoneCities.name("America/Sao_Paulo", korean: false) == "São Paulo")
        #expect(ZoneCities.name("UTC", korean: true) == "알 수 없는 장소")
    }

    @Test func aDayIsReadInItsZoneAndOnlyWhenItExists() throws {
        #expect(try CivilDay.interval("2023-07-22", zoneID: "America/Detroit").start == Date(timeIntervalSince1970: 1_689_998_400))
        for wrong in ["2023-02-30", "2023-13-01", "2023-7-222", "20230722xx", "2023-07-2a"] {
            #expect(throws: (any Error).self) { try CivilDay.interval(wrong, zoneID: "Asia/Kolkata") }
        }
    }
}
