import Foundation
import Testing
@testable import JourneyCore

@Suite struct PhotoCaptureDayTests {
    @Test func strictCivilDatesKeepInvalidMetadataUnknown() {
        for timestamp in ["", "2025:01:01", "2025:1:01 09:00:00", "2025-01-01 09:00:00",
                          "2025:00:01 09:00:00", "2025:13:01 09:00:00", "2025:04:31 09:00:00",
                          "1900:02:29 00:00:00", "2100:02:29 00:00:00", "2024:02:30 00:00:00",
                          "0000:01:01 00:00:00", "2025:01:00 00:00:00", "2025:01:01 24:00:00",
                          "2025:01:01 00:60:00", "2025:01:01 00:00:60", "２０２５:01:01 09:00:00"] {
            #expect(PhotoMetadata.captureDay(timestamp) == nil, "Accepted invalid EXIF: \(timestamp)")
        }
        #expect(PhotoMetadata.captureDay("2000:02:29 23:59:59") == "2000-02-29")
        #expect(PhotoMetadata.captureDay("2024:02:29 00:00:00") == "2024-02-29")
        #expect(PhotoMetadata.captureDay("2025:12:31 23:59:59+09:00") == "2025-12-31")
        #expect(PhotoMetadata.captureDay("2025:01:01 00:00:00-12:00") == "2025-01-01")
    }

    @Test func matchesFoundationAcrossMonthAndLeapBoundaries() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.isLenient = false
        for year in [1900, 1999, 2000, 2024, 2025, 2100] {
            for month in 1...12 {
                for day in [1, 28, 29, 30, 31, 32] {
                    let timestamp = String(format: "%04d:%02d:%02d 23:59:59", year, month, day)
                    let date = formatter.date(from: timestamp)
                    let expected = date.flatMap { formatter.string(from: $0) == timestamp ? String(timestamp.prefix(10)).replacingOccurrences(of: ":", with: "-") : nil }
                    #expect(PhotoMetadata.captureDay(timestamp) == expected, "Date differs: \(timestamp)")
                }
            }
        }
    }
}
