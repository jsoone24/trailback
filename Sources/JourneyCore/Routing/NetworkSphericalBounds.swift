import Foundation

/// Conservative ECEF bounds shared by edge snapping and source-extent checks.
/// The chord sagitta margin contains the complete minor great-circle arc.
struct NetworkSphericalBounds: Codable, Equatable, Sendable {
    let low: [Double]
    let high: [Double]

    var isUsable: Bool {
        low.count == 3 && high.count == 3 &&
        zip(low, high).allSatisfy { pair in pair.0.isFinite && pair.1.isFinite && pair.0 <= pair.1 }
    }

    static func point(_ coordinate: GeoCoordinate) -> Self {
        let value = SphericalVector(coordinate)
        return Self(low: (0..<3).map { value[$0] * SphericalVector.radius - 0.01 },
            high: (0..<3).map { value[$0] * SphericalVector.radius + 0.01 })
    }
    static func segment(from a: GeoCoordinate, to b: GeoCoordinate) -> Self {
        let av = SphericalVector(a), bv = SphericalVector(b)
        let angle = acos(min(1, max(-1, av.dot(bv))))
        let margin = SphericalVector.radius * (1 - cos(angle / 2)) + 0.01
        return Self(low: (0..<3).map { min(av[$0], bv[$0]) * SphericalVector.radius - margin },
            high: (0..<3).map { max(av[$0], bv[$0]) * SphericalVector.radius + margin })
    }
    func intersects(_ center: SphericalVector, radius: Double) -> Bool {
        (0..<3).allSatisfy { center[$0] * SphericalVector.radius + radius >= low[$0] && center[$0] * SphericalVector.radius - radius <= high[$0] }
    }
    static func union<S: Sequence>(_ bounds: S) -> Self where S.Element == Self {
        var iterator = bounds.makeIterator()
        guard let first = iterator.next() else { return Self(low: [0,0,0], high: [0,0,0]) }
        var low = first.low, high = first.high
        while let b = iterator.next() {
            for a in 0..<3 {
                low[a] = min(low[a], b.low[a])
                high[a] = max(high[a], b.high[a])
            }
        }
        return Self(low: low, high: high)
    }
    func union(_ other: Self) -> Self {
        Self(low: (0..<3).map { min(low[$0], other.low[$0]) }, high: (0..<3).map { max(high[$0], other.high[$0]) })
    }
}
