import Foundation

enum DrivingTimingProfile {
    static let version = "road-class-speed-v2"
    /// Real drives on open roads often run above the posted or class speed. The profile is the fastest
    /// plausible speed for a time check, so it allows this margin over the limit; without it a long
    /// highway drive that kept slightly above the limit reads as impossible and is left unconnected.
    static let marginOverPostedSpeed = 1.25
    // A broad physical ceiling for pruning only, never an assumed speed on
    // a way with missing data. Do not use this ceiling as a legal limit.
    static let ceilingMetersPerSecond = 200.0 / 3.6

    struct Speed {
        let metersPerSecond: Double
        let estimated: Bool
    }

    static func speed(for tags: [String: String], forward: Bool) -> Speed {
        let directionalKey = forward ? "maxspeed:forward" : "maxspeed:backward"
        if let value = numericSpeed(tags[directionalKey]) ?? numericSpeed(tags["maxspeed"]) {
            return .init(metersPerSecond: min(ceilingMetersPerSecond, value * marginOverPostedSpeed), estimated: false)
        }
        // Engineering assumptions for a time check, not jurisdiction defaults
        // or traffic forecasts. A tagged numeric speed takes precedence.
        let kilometersPerHour: Double = switch tags["highway"] {
        case "motorway": 110
        case "trunk": 90
        case "primary": 70
        case "secondary", "motorway_link": 60
        case "tertiary", "trunk_link": 50
        case "residential", "unclassified", "primary_link", "secondary_link", "tertiary_link": 40
        case "service", "living_street", "track": 20
        default: 30
        }
        return .init(metersPerSecond: kilometersPerHour * marginOverPostedSpeed / 3.6, estimated: true)
    }

    private static func numericSpeed(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = ["km/h", "mph", "knots"].first { text.hasSuffix($0) }
        let value = unit.map { text.dropLast($0.count).trimmingCharacters(in: .whitespaces) } ?? text
        guard let number = Double(value), number.isFinite, number > 0 else { return nil }
        switch unit {
        case "mph": return number * 0.44704
        case "knots": return number * 1852 / 3600
        default: return number / 3.6
        }
    }
}
