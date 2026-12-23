import Foundation
import JourneyCore

@MainActor
enum ArchiveTime {
    static func local(_ date: Date?, zoneID: String) -> String { ClockReadings.local(date, zoneID: zoneID) }
    static func utc(_ date: Date?) -> String { ClockReadings.utc(date) }
}
