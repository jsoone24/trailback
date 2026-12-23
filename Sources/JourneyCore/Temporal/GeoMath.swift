import Foundation

public enum GeoMath {
    public static func distance(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double {
        let toRadians = Double.pi / 180
        let phi1 = a.latitude * toRadians, phi2 = b.latitude * toRadians
        let dphi = phi2 - phi1, dlambda = (b.longitude - a.longitude) * toRadians
        let haversine = pow(sin(dphi / 2), 2) + cos(phi1) * cos(phi2) * pow(sin(dlambda / 2), 2)
        return 6_371_008.8 * 2 * atan2(sqrt(max(0, haversine)), sqrt(max(0, 1 - haversine)))
    }
    public static func interpolate(_ a: GeoCoordinate, _ b: GeoCoordinate, fraction: Double) -> GeoCoordinate? {
        guard (0...1).contains(fraction) else { return nil }
        // One sincos call per angle, which is what an optimised build emits for a sin and cos of the same
        // angle anyway. Separate calls can differ in the last bit, so a debug build would place estimates
        // a hair apart from a release build and see the stored photo-GPS bundle as changed.
        func vector(_ c: GeoCoordinate) -> [Double] {
            var sinLat = 0.0, cosLat = 0.0, sinLon = 0.0, cosLon = 0.0
            #if canImport(Darwin)
            __sincos(c.latitude * .pi / 180, &sinLat, &cosLat)
            __sincos(c.longitude * .pi / 180, &sinLon, &cosLon)
            #else
            sinLat = sin(c.latitude * .pi / 180); cosLat = cos(c.latitude * .pi / 180)
            sinLon = sin(c.longitude * .pi / 180); cosLon = cos(c.longitude * .pi / 180)
            #endif
            return [cosLat * cosLon, cosLat * sinLon, sinLat]
        }
        let lhs = vector(a), rhs = vector(b)
        let angle = acos(min(1, max(-1, zip(lhs, rhs).reduce(0) { $0 + $1.0 * $1.1 })))
        if angle < 1e-10 { return a }
        guard abs(sin(angle)) > 1e-8 else { return nil }
        let f1 = sin((1 - fraction) * angle) / sin(angle), f2 = sin(fraction * angle) / sin(angle)
        let v = zip(lhs, rhs).map { f1 * $0.0 + f2 * $0.1 }
        return try? GeoCoordinate(latitude: atan2(v[2], hypot(v[0], v[1])) * 180 / .pi, longitude: atan2(v[1], v[0]) * 180 / .pi)
    }
    /// The part of a line between two fractions of its length (0...1), its ends placed along the line.
    public static func portion(_ line: [GeoCoordinate], from low: Double, to high: Double) -> [GeoCoordinate] {
        let low = min(1, max(0, low)), high = min(1, max(0, high))
        guard line.count >= 2, high > low else { return [] }
        var along = [0.0]
        for (a, b) in zip(line, line.dropFirst()) { along.append(along[along.count - 1] + distance(a, b)) }
        guard let total = along.last, total > 0 else { return [] }
        func place(_ s: Double) -> (index: Int, point: GeoCoordinate) {
            let index = min(line.count - 2, max(0, (along.firstIndex { $0 > s } ?? line.count) - 1))
            let length = along[index + 1] - along[index]
            let fraction = length > 0 ? min(1, max(0, (s - along[index]) / length)) : 0
            return (index, interpolate(line[index], line[index + 1], fraction: fraction) ?? line[index])
        }
        let start = place(low * total), end = place(high * total)
        guard start.index <= end.index else { return [] }
        return [start.point] + line[(start.index + 1)..<(end.index + 1)] + [end.point]
    }
}
