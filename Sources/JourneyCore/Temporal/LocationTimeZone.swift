import Foundation

/// The time zone of a place, approximated by the nearest principal city of each zone listed in the
/// system's own time zone table (`zone.tab`, shipped with macOS). Nothing leaves the Mac. Near a
/// zone border the nearest city can be across it, so it never overrules a photo's own recorded offset.
public enum LocationTimeZone {
    struct City { let coordinate: GeoCoordinate; let identifier: String }

    /// A copy of `zone.tab` that travels with the app, for a system that has none (Windows). Set before the first lookup.
    nonisolated(unsafe) public static var bundledTable: String?

    static let cities: [City] = {
        for path in ["/usr/share/zoneinfo/zone.tab", "/var/db/timezone/zoneinfo/zone.tab"] + [bundledTable].compactMap({ $0 }) {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let rows = text.split(separator: "\n").compactMap { line -> City? in
                guard !line.hasPrefix("#") else { return nil }
                let fields = line.split(separator: "\t")
                guard fields.count >= 3, TimeZone(identifier: String(fields[2])) != nil,
                      let coordinate = parse(String(fields[1])) else { return nil }
                return City(coordinate: coordinate, identifier: String(fields[2]))
            }
            if !rows.isEmpty { return rows }
        }
        return []
    }()

    /// ISO 6709 as used by zone.tab: ±DDMM±DDDMM or ±DDMMSS±DDDMMSS.
    static func parse(_ text: String) -> GeoCoordinate? {
        let characters = Array(text)
        guard let split = characters.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func value(_ part: ArraySlice<Character>, degreeDigits: Int) -> Double? {
            guard let sign = part.first, sign == "+" || sign == "-" else { return nil }
            let digits = String(part.dropFirst())
            guard digits.count == degreeDigits + 2 || digits.count == degreeDigits + 4, digits.allSatisfy(\.isNumber) else { return nil }
            let d = Double(digits.prefix(degreeDigits))!, m = Double(digits.dropFirst(degreeDigits).prefix(2))!
            let s = digits.count == degreeDigits + 4 ? Double(digits.suffix(2))! : 0
            return (sign == "-" ? -1 : 1) * (d + m / 60 + s / 3600)
        }
        guard let latitude = value(characters[..<split], degreeDigits: 2), let longitude = value(characters[split...], degreeDigits: 3) else { return nil }
        return try? GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    /// The zone of the nearest listed city, when one is within `limitMeters` (not far out at sea).
    public static func identifier(near point: GeoCoordinate, limitMeters: Double = 1_500_000) -> String? {
        guard let nearest = cities.min(by: { GeoMath.distance($0.coordinate, point) < GeoMath.distance($1.coordinate, point) }),
              GeoMath.distance(nearest.coordinate, point) <= limitMeters else { return nil }
        return nearest.identifier
    }
}

extension LocationTimeZone {
    /// A time zone as the owner reads it: its city in Korean and its offset from UTC at `date`,
    /// for example "파리 (UTC+1)" or "콜카타 (UTC+5:30)". The city comes from the system's own
    /// time zone names, so it works for every zone without a list of places. A zone with no city
    /// is shown by its offset alone; an unknown identifier is returned as it is.
    public static func displayName(_ identifier: String, at date: Date = Date()) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        let offset = offsetText(zone.secondsFromGMT(for: date))
        let formatter = ZoneFormatter()
        formatter.locale = AppLanguage.locale
        formatter.timeZone = zone
        formatter.dateFormat = "VVV"
        let city = formatter.string(from: date)
        // ICU names a zone without a city (UTC, Etc/GMT+3) "알 수 없는 장소", or falls back to an offset.
        guard !city.isEmpty, city != "알 수 없는 장소", city != "Unknown City", !city.hasPrefix("GMT"), !city.hasPrefix("UTC") else { return offset }
        return "\(city) (\(offset))"
    }

    /// "UTC+1", "UTC-5", "UTC+5:30", "UTC".
    static func offsetText(_ seconds: Int) -> String {
        guard seconds != 0 else { return "UTC" }
        let minutes = abs(seconds) / 60
        let text = minutes % 60 == 0 ? "\(minutes / 60)" : String(format: "%d:%02d", minutes / 60, minutes % 60)
        return "UTC\(seconds < 0 ? "-" : "+")\(text)"
    }
}
