import Foundation

extension GeoMath {
    /// Distance to a small, closed OSM place ring: zero inside, otherwise to the
    /// nearest minor arc. Gnomonic projection makes these arcs straight for the
    /// crossing test, including at the antimeridian and near the poles.
    static func distanceToPlaceFootprint(_ point: GeoCoordinate, ring: [GeoCoordinate]) -> Double? {
        guard ring.count >= 4, ring.first == ring.last else { return nil }
        let p = SphericalVector(point)
        let lon = point.longitude * .pi / 180
        let east = SphericalVector(x: -sin(lon), y: cos(lon), z: 0)
        let north = p.cross(east)
        func project(_ v: GeoCoordinate) -> (x: Double, y: Double)? {
            let a = SphericalVector(v), denominator = a.dot(p)
            guard denominator > 0 else { return nil }
            return (a.dot(east) / denominator, a.dot(north) / denominator)
        }
        var inside = false, minimum = Double.infinity
        guard var previous = project(ring[0]) else { return nil }
        for i in 1..<ring.count {
            guard let next = project(ring[i]),
                  let edge = GeoMath.project(point, onto: ring[i-1], to: ring[i]) else { return nil }
            minimum = min(minimum, edge.distanceMeters)
            if (previous.y > 0) != (next.y > 0) {
                let crossing = previous.x - previous.y * (next.x - previous.x) / (next.y - previous.y)
                if crossing > 0 { inside.toggle() }
            }
            previous = next
        }
        return inside || minimum < 0.000001 ? 0 : minimum
    }
}
