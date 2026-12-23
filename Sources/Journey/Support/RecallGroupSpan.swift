import Foundation
import JourneyCore

/// The time a photo group spans, for its heading: "09:12–10:40" and "1시간 28분" (`RecallWords`).
enum RecallGroupSpan {
    static func times(_ first: Date?, _ last: Date?, zoneID: String) -> String? { RecallWords.spanTimes(first, last, zoneID: zoneID) }
    static func times(_ first: Date?, _ last: Date?, zoneID: String, home: String?) -> String? {
        RecallWords.spanTimes(first, last, zoneID: zoneID, home: home)
    }
    static func length(_ first: Date?, _ last: Date?) -> String? { RecallWords.spanLength(first, last) }
}
