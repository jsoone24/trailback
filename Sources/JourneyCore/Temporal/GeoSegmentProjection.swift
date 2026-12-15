import Foundation

public struct GeoSegmentProjection: Sendable {
    public let coordinate: GeoCoordinate
    public let fraction: Double
    public let distanceMeters: Double
    public let isUnique: Bool
}

extension GeoMath {
    /// Shared minor-arc projection. Nonunique arcs remain explicit to inference consumers.
    public static func project(_ point: GeoCoordinate, onto a: GeoCoordinate, to b: GeoCoordinate) -> GeoSegmentProjection? {
        guard [point, a, b].allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite && (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) }) else { return nil }
        let av = SphericalVector(a), bv = SphericalVector(b), p = SphericalVector(point)
        let normal = av.cross(bv), length = normal.norm, angle = atan2(length, av.dot(bv))
        let distanceA = distance(point, a), distanceB = distance(point, b)
        var fraction = distanceA <= distanceB ? 0.0 : 1.0
        var unique = angle < 1e-10
        if length > 1e-10, angle < .pi - 1e-8 {
            let n = normal.scaled(1 / length), amount = p.dot(n)
            let projection = SphericalVector(x: p.x - n.x * amount, y: p.y - n.y * amount, z: p.z - n.z * amount)
            if projection.norm > 1e-10 {
                let q = projection.scaled(1 / projection.norm)
                let along = atan2(n.dot(av.cross(q)), av.dot(q))
                if along >= 0, along <= angle { fraction = along / angle; unique = true }
                else { unique = abs(distanceA - distanceB) > 1e-6 }
            }
        }
        guard let coordinate = fraction == 0 ? a : (fraction == 1 ? b : interpolate(a, b, fraction: fraction)) else { return nil }
        return GeoSegmentProjection(coordinate: coordinate, fraction: fraction, distanceMeters: distance(point, coordinate), isUnique: unique)
    }
}

struct SphericalVector {
    static let radius = 6_371_008.8
    let x: Double; let y: Double; let z: Double
    init(_ coordinate: GeoCoordinate) {
        let lat = coordinate.latitude * .pi / 180, lon = coordinate.longitude * .pi / 180
        x = cos(lat) * cos(lon); y = cos(lat) * sin(lon); z = sin(lat)
    }
    init(x: Double, y: Double, z: Double) { self.x = x; self.y = y; self.z = z }
    func dot(_ b: Self) -> Double { x * b.x + y * b.y + z * b.z }
    func cross(_ b: Self) -> Self { Self(x: y * b.z - z * b.y, y: z * b.x - x * b.z, z: x * b.y - y * b.x) }
    func scaled(_ factor: Double) -> Self { Self(x: x * factor, y: y * factor, z: z * factor) }
    var norm: Double { sqrt(dot(self)) }
    subscript(_ axis: Int) -> Double { axis == 0 ? x : (axis == 1 ? y : z) }
}
