import Foundation
import JourneyCore

/// Camera wall time, geographic civil time and the existing itinerary are independent.
@MainActor enum RecallPhotoClockProjection {
    static func localReadings(at instant: Date, zoneIDs: [String]) -> [String] {
        ClockReadings.localReadings(at: instant, zoneIDs: zoneIDs)
    }
}
