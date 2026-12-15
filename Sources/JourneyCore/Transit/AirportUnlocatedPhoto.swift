import Foundation

/// Read-only comparison. A circle bounds displacement from a measured reference under
/// stated assumptions; its centre is the reference photo, never the target's geotag.
public struct AirportUnlocatedPhoto: Identifiable, Sendable {
    public struct Target: Identifiable, Sendable {
        public let id: UUID
        public let time: Date
        public let clock: String
    }
    public let target: Target
    public let before, after: AirportCameraPassage.Sample
    public var id: UUID { target.id }
    public var earlierSeconds: Double { target.time.timeIntervalSince(before.time) }
    public var laterSeconds: Double { after.time.timeIntervalSince(target.time) }
    public var limitingPhoto: AirportCameraPassage.Sample { earlierSeconds <= laterSeconds ? before : after }

    /// Same clock, same travelling camera, speed <= 420 m/s, reference fix within 200 m.
    /// The other reference could further narrow this area. It is not a probability interval.
    public var radiusMeters: Double? {
        let nearest = min(earlierSeconds, laterSeconds)
        guard nearest > 0, nearest <= 900,
              GeoMath.distance(before.coordinate, after.coordinate) <= (earlierSeconds + laterSeconds) * 420 + 400
        else { return nil }
        return 200 + 420 * nearest
    }

    static func comparisons(targets: [Target], ordered: [AirportCameraPassage.Sample], passage: ArraySlice<AirportCameraPassage.Sample>) throws -> [Self] {
        guard let first = passage.first?.time, let last = passage.last?.time else { return [] }
        var result: [Self] = []
        for target in targets where first < target.time && target.time < last {
            try Task.checkCancellation()
            var lo = passage.startIndex, hi = passage.endIndex
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if ordered[mid].time < target.time { lo = mid + 1 } else { hi = mid }
            }
            guard lo > 0, lo < ordered.count, ordered[lo].time > target.time else { continue }
            let a = ordered[lo-1], b = ordered[lo]
            // Same-time duplicates can straddle the edge of the selected passage.
            // Don't arbitrarily choose between simultaneous conflicting fixes.
            var left = lo-1, right = lo
            while left > 0 && ordered[left-1].time == a.time && ordered[left-1].coordinate == a.coordinate { left -= 1 }
            while right+1 < ordered.count && ordered[right+1].time == b.time && ordered[right+1].coordinate == b.coordinate { right += 1 }
            guard left == 0 || ordered[left-1].time != a.time, right+1 == ordered.count || ordered[right+1].time != b.time else { continue }
            result.append(.init(target: target, before: a, after: b))
        }
        return result.sorted { ($0.target.time, $0.id.uuidString) < ($1.target.time, $1.id.uuidString) }
    }
}
