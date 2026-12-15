import Foundation
import JourneyCore

/// Camera wall time, geographic civil time and the existing itinerary are independent.
@MainActor enum RecallPhotoClockProjection {
    static func localReadings(at instant: Date, zoneIDs: [String]) -> [String] {
        let zones = Set(zoneIDs).compactMap { TimeZone(identifier: $0) }
        return Dictionary(grouping: zones, by: { $0.secondsFromGMT(for: instant) })
            .sorted { $0.key < $1.key }.compactMap { _, group in
                let names = group.map(\.identifier).sorted()
                guard let first = names.first else { return nil }
                return ArchiveTime.local(instant, zoneID: first) + " · " + names.joined(separator: " / ")
            }
    }
}
