import Foundation

/// The photos the itinerary's 사진 strip offers for one gap (틈): first the photos the owner took out of
/// the trip near the gap's time, then other library photos taken between the items either side. Photos
/// in the trip, and photos another trip holds, are never offered. Read-only.
public enum TripGapPhotos {
    public enum Origin: Sendable, Equatable { case takenOut, library }

    public struct Candidate: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let time: Date
        public let origin: Origin
        public init(id: UUID, time: Date, origin: Origin) { self.id = id; self.time = time; self.origin = origin }
    }

    /// `window` is the gap: from the item before it to the item after it (the day's edge where there is
    /// none). A photo taken out counts as near within `near` of the window. Taken-out photos come first,
    /// the nearest in time first; then the library's, in capture order; at most `limit` in all.
    public static func candidates(times: [UUID: Date], members: Set<UUID>, takenOut: Set<UUID>, elsewhere: Set<UUID>,
                                  window: DateInterval, near: TimeInterval = 3600, limit: Int = 40) -> [Candidate] {
        func distance(_ time: Date) -> TimeInterval {
            if time < window.start { return window.start.timeIntervalSince(time) }
            if time > window.end { return time.timeIntervalSince(window.end) }
            return 0
        }
        var removed: [(Candidate, TimeInterval)] = [], library: [Candidate] = []
        for (id, time) in times where !members.contains(id) && !elsewhere.contains(id) {
            if takenOut.contains(id) {
                let away = distance(time)
                if away <= near { removed.append((Candidate(id: id, time: time, origin: .takenOut), away)) }
            } else if window.start < time && time < window.end {
                library.append(Candidate(id: id, time: time, origin: .library))
            }
        }
        let first = removed.sorted { ($0.1, $0.0.time, $0.0.id.uuidString) < ($1.1, $1.0.time, $1.0.id.uuidString) }.map(\.0)
        let then = library.sorted { ($0.time, $0.id.uuidString) < ($1.time, $1.id.uuidString) }
        return Array((first + then).prefix(max(0, limit)))
    }

    /// Whether a photo taken at `time` already stands in the gap by its own time: strictly between the
    /// item before and the item after (either may be missing). Otherwise it takes an estimated time there.
    public static func standsInGap(_ time: Date?, after earlier: Date?, before later: Date?) -> Bool {
        guard let time else { return false }
        if let earlier, time <= earlier { return false }
        if let later, time >= later { return false }
        return true
    }
}
