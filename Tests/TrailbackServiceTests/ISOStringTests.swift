import Foundation
import Testing
@testable import TrailbackService

@Suite struct ISOStringTests {
    @Test func handMadeMatchesTheFormatter() {
        let formatter = ISO8601DateFormatter()
        var seconds: Double = -2_000_000_000
        var count = 0
        while seconds < 4_100_000_000 {
            for fraction in [0.0, 0.4, 0.999] {
                let date = Date(timeIntervalSince1970: seconds + fraction)
                #expect(MapFeatures.iso(date) == formatter.string(from: date))
            }
            seconds += 86_399 + Double(count % 7) * 3_601; count += 1
        }
        for edge in [-1.0, 0, 951_782_399, 951_782_400, 1_709_251_199, 1_709_251_200, 253_402_300_799] {
            let date = Date(timeIntervalSince1970: edge)
            #expect(MapFeatures.iso(date) == formatter.string(from: date))
        }
    }
}

@Suite struct ClockTextTests {
    @Test func clockMatchesTheFormatter() {
        for zone in ["Asia/Seoul", "America/New_York", "Pacific/Kiritimati", "Asia/Kolkata", "nowhere/none", "Europe/London"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: zone) ?? TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "HH:mm"
            var t: Double = 1_700_000_000
            for _ in 0..<500 {
                let date = Date(timeIntervalSince1970: t)
                #expect(TrailbackService.clock(date, zone: zone) == formatter.string(from: date))
                t += 3_137
            }
        }
    }
}

@Suite struct FilenameTests {
    @Test func lastComponentOfARelativePath() {
        for (path, name) in [("IMG_0001.jpg", "IMG_0001.jpg"), ("a/b/IMG 2.heic", "IMG 2.heic"), ("폴더/사진.jpg", "사진.jpg"), ("x/y.z.jpg", "y.z.jpg")] {
            #expect(URL(fileURLWithPath: path, isDirectory: false).lastPathComponent == name)
        }
    }
}
