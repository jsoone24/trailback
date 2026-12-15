import Foundation

/// Where and when a photo stands once the owner moves it in place: the times photos take in a gap of
/// the itinerary, the place the traveller was at a time, and the time the traveller passed a place.
/// Every result is an estimate: a time is written as `ClockParameters.estimatedCaptureTime`, a place as
/// an estimated `ManualPhotoAnchor`, and both read as estimates on screen. Pure and deterministic;
/// nothing here knows a region.
public enum EditSlot {
    /// One timed position: a track reading, or a located photo at its capture time.
    public struct Point: Equatable, Sendable {
        public let time: Date
        public let coordinate: GeoCoordinate
        public init(time: Date, coordinate: GeoCoordinate) { self.time = time; self.coordinate = coordinate }
    }

    /// The step between photos placed at the start or the end of a day, where only one side has a time.
    public static let edgeStep: TimeInterval = 60
    /// The least step between two placed photos, so their order stays strict.
    public static let leastStep: TimeInterval = 1
    /// Two readings of a route farther apart in time than this do not say where the traveller was between them.
    public static let routeGap: TimeInterval = 30 * 60
    /// A route farther from a point than this did not pass it.
    public static let routeReach: Double = 2_000

    /// The times of `count` photos placed, in order, into the gap between `before` and `after`:
    /// evenly between the two (t1 + i·(t2−t1)/(k+1)); after the last photo of a day one step apart;
    /// before the first photo of a day one step apart, ending one step before it. Times are strictly
    /// increasing: a gap too small to share keeps one second between neighbours, even past `after`.
    /// Empty without a time on either side or for no photos.
    public static func slotTimes(before: Date?, after: Date?, count: Int) -> [Date] {
        guard count > 0 else { return [] }
        switch (before, after) {
        case let (start?, end?):
            let step = end.timeIntervalSince(start) / Double(count + 1)
            if step >= leastStep { return (1...count).map { start.addingTimeInterval(Double($0) * step) } }
            return (1...count).map { start.addingTimeInterval(Double($0) * leastStep) }
        case let (start?, nil):
            return (1...count).map { start.addingTimeInterval(Double($0) * edgeStep) }
        case let (nil, end?):
            return (1...count).map { end.addingTimeInterval(-Double(count + 1 - $0) * edgeStep) }
        case (nil, nil):
            return []
        }
    }

    /// Where the traveller was at `time`, trying in order: the point on the day's `route` at that time
    /// (its readings no more than `routeGap` apart around it); the great-circle point between the nearest
    /// located `photos` before and after it, by time; the nearest located photo in time. Nil with nothing
    /// located. `route` and `photos` need not be sorted.
    public static func slotCoordinate(at time: Date, route: [Point], photos: [Point]) -> GeoCoordinate? {
        if let onRoute = between(time, sorted(route), within: routeGap) { return onRoute }
        let located = sorted(photos)
        if let between = between(time, located, within: .infinity) { return between }
        return located.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }?.coordinate
    }

    /// The inverse of `slotCoordinate`: the time the day's `route` passed nearest `point`, read off the
    /// route's legs no longer than `routeGap`. Nil when no leg comes within `routeReach` of the point.
    /// Of two passes equally near, the earlier.
    public static func routeTime(near point: GeoCoordinate, route: [Point], reach: Double = routeReach) -> Date? {
        let points = sorted(route)
        var best: (meters: Double, time: Date)?
        func consider(_ meters: Double, _ time: Date) {
            if meters <= reach, best.map({ meters < $0.meters }) ?? true { best = (meters, time) }
        }
        if points.count == 1 { consider(GeoMath.distance(points[0].coordinate, point), points[0].time) }
        for (a, b) in zip(points, points.dropFirst()) {
            let span = b.time.timeIntervalSince(a.time)
            guard span <= routeGap else {
                consider(GeoMath.distance(a.coordinate, point), a.time); consider(GeoMath.distance(b.coordinate, point), b.time); continue
            }
            let fraction = nearestFraction(of: point, from: a.coordinate, to: b.coordinate)
            let foot = GeoMath.interpolate(a.coordinate, b.coordinate, fraction: fraction) ?? a.coordinate
            consider(GeoMath.distance(foot, point), a.time.addingTimeInterval(span * fraction))
        }
        return best?.time
    }

    private static func sorted(_ points: [Point]) -> [Point] {
        points.filter { !$0.coordinate.isNullIsland }.sorted { $0.time < $1.time }
    }

    /// The point at `time` between the readings either side of it, when they are at most `gap` apart;
    /// a reading at exactly `time` is itself.
    private static func between(_ time: Date, _ points: [Point], within gap: TimeInterval) -> GeoCoordinate? {
        guard !points.isEmpty else { return nil }
        var low = 0, high = points.count
        while low < high { let mid = (low + high) / 2; if points[mid].time < time { low = mid + 1 } else { high = mid } }
        if low < points.count, points[low].time == time { return points[low].coordinate }
        guard low > 0, low < points.count else { return nil }
        let a = points[low - 1], b = points[low]
        let span = b.time.timeIntervalSince(a.time)
        guard span > 0, span <= gap else { return nil }
        return GeoMath.interpolate(a.coordinate, b.coordinate, fraction: time.timeIntervalSince(a.time) / span)
    }

    /// The fraction (0...1) along the leg from `a` to `b` nearest `point`, on a local flat projection
    /// around the leg, which is exact enough for a leg a traveller covers in half an hour.
    private static func nearestFraction(of point: GeoCoordinate, from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let scale = cos((a.latitude + b.latitude) / 2 * .pi / 180)
        func unwrap(_ longitude: Double) -> Double {
            var delta = longitude - a.longitude
            if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
            return delta * scale
        }
        let bx = unwrap(b.longitude), by = b.latitude - a.latitude
        let px = unwrap(point.longitude), py = point.latitude - a.latitude
        let length = bx * bx + by * by
        guard length > 0 else { return 0 }
        return min(1, max(0, (px * bx + py * by) / length))
    }
}

extension ClockParameters {
    /// `current` moved by `seconds`, keeping what kind of time it is: a typed time stays typed, an
    /// estimate stays an estimate, and a camera clock setting keeps its zone, drift and anchor with the
    /// offset changed. Nil `current` is the camera's own clock.
    public static func shifted(_ current: ClockParameters?, by seconds: TimeInterval) -> ClockParameters {
        guard let current else { return ClockParameters(offsetSeconds: seconds) }
        if let reported = current.reportedCaptureTime {
            return ClockParameters(timeZoneID: current.timeZoneID, reportedCaptureTime: reported.addingTimeInterval(seconds))
        }
        if let estimated = current.estimatedCaptureTime {
            return ClockParameters(timeZoneID: current.timeZoneID, estimatedCaptureTime: estimated.addingTimeInterval(seconds))
        }
        return ClockParameters(timeZoneID: current.timeZoneID, repeatedTime: current.repeatedTime, offsetSeconds: current.offsetSeconds + seconds,
            driftPPM: current.driftPPM, anchor: current.anchor, recordedTimeSetAside: current.recordedTimeSetAside == true)
    }

    /// `current` with its camera clock read in `zoneID` instead, everything else kept. A typed or
    /// estimated time keeps its instant and is only read in the new zone.
    public static func zoned(_ current: ClockParameters?, _ zoneID: String?) -> ClockParameters {
        guard let current else { return ClockParameters(timeZoneID: zoneID) }
        return ClockParameters(timeZoneID: zoneID, repeatedTime: current.repeatedTime, offsetSeconds: current.offsetSeconds,
            driftPPM: current.driftPPM, anchor: current.anchor, reportedCaptureTime: current.reportedCaptureTime,
            estimatedCaptureTime: current.estimatedCaptureTime, recordedTimeSetAside: current.recordedTimeSetAside == true)
    }
}
