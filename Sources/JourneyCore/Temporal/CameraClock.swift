import Foundation

public enum CameraClock {
    public struct Resolution: Equatable, Sendable {
        public let original: Date?
        public let corrected: Date?
        public let timeBasis: String
    }

    public static func resolve(_ metadata: PhotoMetadata, parameters: ClockParameters? = nil) throws -> Resolution {
        if let estimated = parameters?.estimatedCaptureTime {
            guard parameters?.reportedCaptureTime == nil else { throw LibraryError.temporal(String(localized: "직접 지정한 시각과 추정 시각을 함께 적용할 수 없습니다.")) }
            try validateStatedTime(estimated, parameters: parameters)
            let original = try resolve(metadata).original
            return Resolution(original: original, corrected: estimated, timeBasis: "Inferred capture time · estimate, not EXIF")
        }
        if let reported = parameters?.reportedCaptureTime {
            guard reported.timeIntervalSince1970.isFinite, (-62135596800..<253402300800).contains(reported.timeIntervalSince1970) else { throw LibraryError.temporal(String(localized: "유효한 촬영 날짜와 시각을 입력하세요.")) }
            guard parameters?.timeZoneID.map({ TimeZone(identifier:$0) != nil }) ?? true else { throw LibraryError.temporal(String(localized: "입력 시간대의 IANA 이름을 확인하세요.")) }
            var calendar = Calendar(identifier:.gregorian)
            calendar.timeZone = parameters?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .gmt
            let components = calendar.dateComponents([.era,.year],from:reported)
            guard components.era == 1,
                  components.year.map({ (1...9999).contains($0) }) == true,
                  parameters?.offsetSeconds == 0, parameters?.driftPPM == 0, parameters?.anchor == nil,
                  parameters?.timeZoneID.map({ TimeZone(identifier:$0) != nil }) ?? true else {
                throw LibraryError.temporal(String(localized: "직접 지정한 시각은 유효한 날짜·시간대여야 하며 시계 오차·드리프트와 함께 적용할 수 없습니다."))
            }
            let original = try resolve(metadata).original
            return Resolution(original:original,corrected:reported,timeBasis:"Human-reported capture time · not EXIF")
        }
        guard let wall = metadata.capturedAt, PhotoMetadata.captureDay(wall) != nil else {
            return Resolution(original: nil, corrected: nil, timeBasis: "Capture time unknown")
        }
        let original = try instant(wall, zone: offsetZone(metadata.timezoneOffset), repeated: .earlier)
        // A placeholder a tool stamped: what was recorded stays readable, but it is not when the photo was taken.
        if parameters?.setsRecordedTimeAside == true {
            return Resolution(original: original, corrected: nil, timeBasis: Self.setAsideBasis)
        }
        guard let parameters else {
            return Resolution(original: original, corrected: original, timeBasis: original == nil ? "Timezone unknown" : "Embedded UTC offset")
        }
        guard parameters.offsetSeconds.isFinite, parameters.driftPPM.isFinite, abs(parameters.driftPPM) <= 10_000,
              parameters.driftPPM == 0 || parameters.anchor != nil else {
            throw LibraryError.temporal(String(localized: "시차를 숫자로 입력하세요. 시계의 오차율을 적용할 때는 기준 시각을 지정하고 오차율을 1% 이내로 설정하세요."))
        }
        let zone: TimeZone?
        if let id = parameters.timeZoneID {
            guard let explicit = TimeZone(identifier: id) else { throw LibraryError.temporal(String(localized: "시간대 이름을 확인하세요: \(String(describing: id)).")) }
            zone = explicit
        } else { zone = offsetZone(metadata.timezoneOffset) }
        guard let base = try instant(wall, zone: zone, repeated: parameters.repeatedTime) else {
            throw LibraryError.temporal(String(localized: "카메라에 UTC 시차 기록이 없습니다. 촬영할 때 카메라에 설정했던 시간대를 선택하세요."))
        }
        let drift = parameters.anchor.map { base.timeIntervalSince($0) * parameters.driftPPM / 1_000_000 } ?? 0
        return Resolution(original: original, corrected: base.addingTimeInterval(parameters.offsetSeconds + drift),
            timeBasis: parameters.timeZoneID.map { "User timezone: \($0), repeated hour: \(parameters.repeatedTime.rawValue)" } ?? "Embedded offset plus user correction")
    }

    public static let setAsideBasis = "Recorded time set aside"

    /// A whole capture time given instead of read (typed by the owner or inferred): a real Gregorian
    /// date in a known zone, never combined with an offset or drift.
    private static func validateStatedTime(_ time: Date, parameters: ClockParameters?) throws {
        guard time.timeIntervalSince1970.isFinite, (-62135596800..<253402300800).contains(time.timeIntervalSince1970) else { throw LibraryError.temporal(String(localized: "유효한 촬영 날짜와 시각을 입력하세요.")) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = parameters?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .gmt
        let components = calendar.dateComponents([.era, .year], from: time)
        guard components.era == 1, components.year.map({ (1...9999).contains($0) }) == true,
              parameters?.offsetSeconds == 0, parameters?.driftPPM == 0, parameters?.anchor == nil,
              parameters?.timeZoneID.map({ TimeZone(identifier: $0) != nil }) ?? true else {
            throw LibraryError.temporal(String(localized: "추정 시각은 유효한 날짜·시간대여야 하며 시계 오차·드리프트와 함께 적용할 수 없습니다."))
        }
    }

    /// The zone an offset such as "+09:00" names. A trip's photos share a few offsets, and reading one (a regular
    /// expression and a zone object) for every photo cost more than the rest of the photo's time on Windows, so each is read once.
    static func offsetZone(_ offset: String?) -> TimeZone? {
        guard let offset else { return nil }
        zones.lock.lock(); defer { zones.lock.unlock() }
        if let known = zones.byOffset[offset] { return known }
        let zone = readOffsetZone(offset)
        if zones.byOffset.count < 512 { zones.byOffset[offset] = .some(zone) }
        return zone
    }
    private final class OffsetZones: @unchecked Sendable {
        let lock = NSLock()
        var byOffset: [String: TimeZone?] = [:]
    }
    private static let zones = OffsetZones()

    private static func readOffsetZone(_ offset: String) -> TimeZone? {
        guard offset.range(of: #"^[+-][0-9]{2}:[0-9]{2}$"#, options: .regularExpression) != nil,
              let hours = Int(offset.dropFirst().prefix(2)), let minutes = Int(offset.suffix(2)), minutes < 60 else { return nil }
        let seconds = (hours * 3600 + minutes * 60) * (offset.hasPrefix("-") ? -1 : 1)
        guard abs(seconds) <= 14 * 3600 else { return nil }
        return TimeZone(secondsFromGMT: seconds)
    }

    /// An arithmetic key for comparing the *displayed* date and time across midnight.
    /// No time zone is assigned to the photo and this value must never become a route timestamp.
    static func dialKey(_ wall: String?) -> TimeInterval? {
        guard let wall, PhotoMetadata.captureDay(wall) != nil,
              let nominal = try? instant(wall, zone: .gmt, repeated: .earlier) else { return nil }
        return nominal.timeIntervalSinceReferenceDate
    }

    private static func instant(_ wall: String, zone: TimeZone?, repeated: ClockParameters.RepeatedTime) throws -> Date? {
        guard let zone else { return nil }
        // The wall time read in each offset the zone keeps around it: the readings the zone agrees with
        // are the instants it names, the earlier or later of two in a repeated hour. A calendar search
        // per photo is far slower and shares its objects across the threads that resolve photos side by
        // side; a time the zone skips, or one before 1600, is searched for as before.
        if let fast = directInstant(wall, zone: zone, repeated: repeated) {
            if RoutingTuning.verifies {
                let searched = try searchedInstant(wall, zone: zone, repeated: repeated)
                precondition(searched == fast, "wall time placed differently from the calendar")
            }
            return fast
        }
        return try searchedInstant(wall, zone: zone, repeated: repeated)
    }

    private static func directInstant(_ wall: String, zone: TimeZone, repeated: ClockParameters.RepeatedTime) -> Date? {
        guard let seconds = PhotoMetadata.gregorianSeconds(wall) else { return nil }
        let around = Set([-86_400.0, 0, 86_400].map { zone.secondsFromGMT(for: Date(timeIntervalSince1970: seconds + $0)) })
        let named = around.map { seconds - Double($0) }.filter { zone.secondsFromGMT(for: Date(timeIntervalSince1970: $0)) == Int(seconds - $0) }.sorted()
        guard let first = named.first, let last = named.last, named.count <= 2 else { return nil }
        return Date(timeIntervalSince1970: repeated == .earlier ? first : last)
    }

    private static func searchedInstant(_ wall: String, zone: TimeZone, repeated: ClockParameters.RepeatedTime) throws -> Date? {
        let numbers = wall.prefix(19).split(whereSeparator: { $0 == ":" || $0 == " " }).compactMap { Int($0) }
        guard numbers.count == 6 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = zone
        let components = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4], second: numbers[5])
        guard let nominal = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])) else { return nil }
        guard let date = calendar.nextDate(after: nominal.addingTimeInterval(-1), matching: components, matchingPolicy: .strict,
            repeatedTimePolicy: repeated == .earlier ? .first : .last, direction: .forward) else {
            throw LibraryError.temporal(String(localized: "\(String(describing: zone.identifier))에 없는 현지 시각입니다. 서머타임 전환과 카메라의 시간대 설정을 확인하세요."))
        }
        return date
    }
}
