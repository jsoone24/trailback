import Foundation
import JourneyCore

/// The time a photo group spans, for its heading: "09:12–10:40" and "1시간 28분".
enum RecallGroupSpan {
    /// The first and last capture times in `zoneID`; one time when they share a minute, nil without times.
    static func times(_ first: Date?, _ last: Date?, zoneID: String) -> String? {
        guard let first, let last else { return nil }
        let start = RecallText.time(first, zoneID: zoneID), end = RecallText.time(last, zoneID: zoneID)
        return start == end ? start : "\(start)–\(end)"
    }
    /// `times`, and away from home the home zone's times beside them: "17:02–19:47 (도쿄 18:02–20:47)".
    static func times(_ first: Date?, _ last: Date?, zoneID: String, home: String?) -> String? {
        guard let local = times(first, last, zoneID: zoneID) else { return nil }
        guard let home, let first, RecallText.homeTime(first, zoneID: zoneID, home: home) != nil,
              let there = times(first, last, zoneID: home) else { return local }
        return local + " (" + RecallText.zoneName(home, at: first) + " " + there + ")"
    }
    /// How long from the first photo to the last, in whole minutes; nil under a minute.
    static func length(_ first: Date?, _ last: Date?) -> String? {
        guard let first, let last else { return nil }
        let minutes = Int(last.timeIntervalSince(first) / 60)
        guard minutes >= 1 else { return nil }
        let hours = minutes / 60, rest = minutes % 60
        return hours == 0 ? String(localized: "\(String(describing: rest))분") : rest == 0 ? String(localized: "\(String(describing: hours))시간") : String(localized: "\(String(describing: hours))시간 \(String(describing: rest))분")
    }
}
