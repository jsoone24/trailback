import Foundation

/// A camera that holds one position for several photos in a row while the traveller moved on: the
/// same exact coordinate on three or more consecutive photos of one device, standing well off the
/// way between that device's positions just before and just after (within 30 minutes), and reached
/// or left faster than 30 km/h. A speed rule misses it, because the held position is reachable;
/// its shape gives it away. It moves nothing and shows nothing: the flagged positions are left out of
/// the context the local model is given, and a position the owner set is never flagged.
public enum PhotoFixRepeat {
    public struct Flag: Equatable, Sendable {
        /// The photos sharing the held coordinate, in time order.
        public let photoIDs: [UUID]
        /// How much longer the way is through the held position than between its neighbours.
        public let detourMeters: Double
    }

    public static let minimumRun = 3, maximumGapSeconds = 30.0 * 60, minimumDetourMeters = 1_000.0, minimumDetourRatio = 1.5
    public static let minimumLegKmh = 30.0

    /// The flagged photos, by id. `devices` names each photo's camera; photos without one are one device.
    public static func flags(photos: [TripPhotoMoment], devices: [UUID: String]) -> [UUID: Flag] {
        var byDevice: [String: [(id: UUID, time: Date, coordinate: GeoCoordinate)]] = [:]
        for photo in photos where photo.locationBasis == .embedded {
            guard let time = photo.time, let coordinate = photo.coordinate else { continue }
            byDevice[devices[photo.id] ?? "", default: []].append((photo.id, time, coordinate))
        }
        func same(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Bool {
            abs(a.latitude - b.latitude) < 0.000_000_5 && abs(a.longitude - b.longitude) < 0.000_000_5
        }
        var result: [UUID: Flag] = [:]
        for device in byDevice.keys.sorted() {
            let fixes = byDevice[device]!.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
            var start = 0
            while start < fixes.count {
                var end = start
                while end + 1 < fixes.count, same(fixes[end + 1].coordinate, fixes[start].coordinate) { end += 1 }
                defer { start = end + 1 }
                guard end - start + 1 >= minimumRun, start > 0, end + 1 < fixes.count else { continue }
                let before = fixes[start - 1], after = fixes[end + 1], held = fixes[start].coordinate
                guard after.time.timeIntervalSince(before.time) <= maximumGapSeconds else { continue }
                let direct = GeoMath.distance(before.coordinate, after.coordinate)
                let through = GeoMath.distance(before.coordinate, held) + GeoMath.distance(held, after.coordinate)
                guard through - direct >= minimumDetourMeters, through >= minimumDetourRatio * direct else { continue }
                // A walk to a place and back holds one position too; a fix left behind is reached at vehicle speed.
                func kmh(_ meters: Double, _ seconds: Double) -> Double { meters / max(seconds, 1) * 3.6 }
                let leg = max(kmh(GeoMath.distance(before.coordinate, held), fixes[start].time.timeIntervalSince(before.time)),
                              kmh(GeoMath.distance(held, after.coordinate), after.time.timeIntervalSince(fixes[end].time)))
                guard leg >= minimumLegKmh else { continue }
                let flag = Flag(photoIDs: fixes[start...end].map(\.id), detourMeters: through - direct)
                for fix in fixes[start...end] { result[fix.id] = flag }
            }
        }
        return result
    }
}
