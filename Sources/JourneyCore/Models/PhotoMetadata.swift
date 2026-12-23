import Foundation

public struct PhotoMetadata: Codable, Equatable, Sendable {
    public let capturedAt: String?
    public let timezoneOffset: String?
    public let camera: String?
    public let lens: String?
    public let width: Int
    public let height: Int
    public let orientation: Int
    public let latitude: Double?
    public let longitude: Double?
    /// EXIF GPS tag 31, in metres. Older archives omitted this optional field.
    public internal(set) var horizontalPositioningErrorMeters: Double? = nil
    /// EXIF GPS date and time, which are UTC: "yyyy:MM:dd HH:mm:ss". An empty string means the
    /// original was read and has none. Older archives omitted this optional field.
    public internal(set) var gpsTimestamp: String? = nil
    var hasValidHorizontalError: Bool {
        horizontalPositioningErrorMeters.map { $0.isFinite && $0 >= 0 && latitude != nil && longitude != nil } ?? true
    }
    /// (0, 0) is what a camera writes when it has no fix: no position, not a place in the sea.
    public static func isNoFix(latitude: Double?, longitude: Double?) -> Bool {
        guard let latitude, let longitude else { return false }
        return abs(latitude) < 0.000_01 && abs(longitude) < 0.000_01
    }
    public var dayKey: String? { Self.captureDay(capturedAt) }
    /// What read the photo's own metadata: Image I/O on the Mac, the core's own reader elsewhere.
    public var provenance: String {
        #if canImport(ImageIO)
        "Embedded metadata · Image I/O"
        #else
        "Embedded metadata"
        #endif
    }

    public static func captureDay(_ timestamp: String?) -> String? {
        guard let timestamp else { return nil }
        // EXIF's fixed-width civil time needs no locale or time-zone conversion.
        // Keep validation here: malformed dates must remain unknown in every caller.
        let bytes = Array(timestamp.utf8.prefix(19))
        guard bytes.count == 19, bytes[4] == 58, bytes[7] == 58, bytes[10] == 32,
              bytes[13] == 58, bytes[16] == 58 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                guard (48...57).contains(bytes[index]) else { return nil }
                value = value * 10 + Int(bytes[index] - 48)
            }
            return value
        }
        guard let year = number(0..<4), year > 0,
              let month = number(5..<7), (1...12).contains(month),
              let day = number(8..<10), day > 0,
              let hour = number(11..<13), hour < 24,
              let minute = number(14..<16), minute < 60,
              let second = number(17..<19), second < 60 else { return nil }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let monthDays = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= monthDays[month - 1] else { return nil }
        var key = Array(bytes.prefix(10))
        key[4] = 45; key[7] = 45
        return String(decoding: key, as: UTF8.self)
    }
}

extension PhotoMetadata {
    /// Seconds since 1970 of a valid "yyyy:MM:dd HH:mm:ss" (`captureDay`) read as UTC, for years
    /// from 1600 (before then calendars disagree on the day); nil otherwise.
    static func gregorianSeconds(_ text: String) -> Double? {
        guard captureDay(text) != nil else { return nil }
        let bytes = Array(text.utf8.prefix(19))
        func number(_ range: Range<Int>) -> Int { range.reduce(0) { $0 * 10 + Int(bytes[$1] - 48) } }
        let year = number(0..<4), month = number(5..<7), day = number(8..<10)
        guard year >= 1600 else { return nil }
        // Days from 1970-01-01 to the civil date (proleptic Gregorian).
        let y = month <= 2 ? year - 1 : year
        let era = y / 400, yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return Double(days * 86_400 + number(11..<13) * 3_600 + number(14..<16) * 60 + number(17..<19))
    }
}

extension PhotoMetadata {
    /// The same metadata without a (0, 0) position: a photo kept with one before this was checked
    /// has no position, so no export, menu or route ever treats it as a recorded place.
    func droppingNoFix() -> PhotoMetadata {
        guard Self.isNoFix(latitude: latitude, longitude: longitude) else { return self }
        return PhotoMetadata(capturedAt: capturedAt, timezoneOffset: timezoneOffset, camera: camera, lens: lens,
            width: width, height: height, orientation: orientation, latitude: nil, longitude: nil)
    }
}
