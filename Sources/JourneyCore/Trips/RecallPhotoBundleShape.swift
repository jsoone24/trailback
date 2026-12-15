import Foundation

/// Whether the photos of one itinerary bundle stand on the map as one place or as the walk they were
/// taken along, from time, position and stated error alone (no place data, any region).
///
/// - Collapsed: the photos keep close together for their error (`radius ≤ max(60 m, 2.5 × error)`), or
///   a quarter or more of them were recorded away and straight back (`snappedShare`, the noise of a
///   phone indoors or on a summit), or a broad fix wanders to and fro (`wander ≥ 4` with an error of
///   25 m or more). Neither of the last two gathers photos taken far apart: the photos thrown away
///   stay within `max(300 m, 4 × error)` and a wandering bundle within `max(150 m, 4 × error)`, so an
///   out-and-back walk along a waterfront is never one place, whatever its error.
///   One icon, at the photo nearest the bundle's middle.
/// - Spread: the photos in time order, a new part starting past `max(50 m, 2 × error)` from the first
///   photo of the part before: an open plaza walked with a good fix.
///
/// The values are starting points to tune on real trips; synthetic fixtures pin them.
public enum RecallPhotoBundleShape {
    public enum Shape: String, Equatable, Sendable { case collapsed, spread }

    public struct Point: Equatable, Sendable {
        public let id: UUID
        public let time: Date?
        public let coordinate: GeoCoordinate
        /// Horizontal error in metres, when the photo states one.
        public let accuracyMeters: Double?
        public init(id: UUID, time: Date?, coordinate: GeoCoordinate, accuracyMeters: Double? = nil) {
            self.id = id; self.time = time; self.coordinate = coordinate; self.accuracyMeters = accuracyMeters
        }
    }

    public static let collapseMeters = 60.0
    public static let collapseErrors = 2.5
    public static let snappedShare = 0.25
    public static let wanderRatio = 4.0
    public static let broadFixMeters = 25.0
    /// The farthest the noise rules gather photos from the middle: fixes thrown away and back
    /// (`snappedMeters`), and a broad fix wandering to and fro (`wanderMeters`), or 4 × the error.
    public static let snappedMeters = 300.0
    public static let wanderMeters = 150.0
    public static let noiseErrors = 4.0
    public static let partMeters = 50.0
    public static let partErrors = 2.0

    /// The bundle's typical stated error: the median of the errors its photos state, 0 when none does.
    public static func error(_ points: [Point]) -> Double {
        let errors = points.compactMap(\.accuracyMeters).filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !errors.isEmpty else { return 0 }
        return errors[errors.count / 2]
    }

    /// The photo nearest the median latitude and longitude: the bundle's middle, always a real photo.
    public static func centre(_ points: [Point]) -> Point? {
        guard !points.isEmpty else { return nil }
        let latitudes = points.map(\.coordinate.latitude).sorted()
        let longitudes = points.map(\.coordinate.longitude).sorted()
        let middle = (try? GeoCoordinate(latitude: latitudes[latitudes.count / 2], longitude: longitudes[longitudes.count / 2])) ?? points[0].coordinate
        return points.min { a, b in
            let da = GeoMath.distance(a.coordinate, middle), db = GeoMath.distance(b.coordinate, middle)
            return da == db ? a.id.uuidString < b.id.uuidString : da < db
        }
    }

    public static func shape(_ points: [Point]) -> Shape {
        let ordered = inTimeOrder(points)
        guard ordered.count > 1, let centre = centre(ordered) else { return .collapsed }
        let error = error(ordered), reach = max(collapseMeters, collapseErrors * error)
        let distances = ordered.map { GeoMath.distance($0.coordinate, centre.coordinate) }
        // Nine photos in ten lie within the radius: one stray fix does not spread a bundle.
        let radius = distances.sorted()[Int((Double(distances.count - 1) * 0.9).rounded(.down))]
        if radius <= reach { return .collapsed }
        // Away and straight back: a photo recorded out of reach while the photos either side are back.
        let noise = noiseErrors * error
        if ordered.count >= 3, (distances.max() ?? 0) <= max(snappedMeters, noise) {
            var snapped = 0
            for index in 1..<(ordered.count - 1) where distances[index] > reach && distances[index - 1] <= reach && distances[index + 1] <= reach {
                snapped += 1
            }
            if Double(snapped) / Double(ordered.count) >= snappedShare { return .collapsed }
        }
        if error >= broadFixMeters, radius <= max(wanderMeters, noise) {
            var path = 0.0
            for index in 1..<ordered.count { path += GeoMath.distance(ordered[index - 1].coordinate, ordered[index].coordinate) }
            if path / max(radius, 1) >= wanderRatio { return .collapsed }
        }
        return .spread
    }

    /// The parts the bundle stands as: the whole bundle when it collapses, else the time-ordered walk cut
    /// wherever a photo lies past `max(50 m, 2 × error)` from the first photo of its part.
    public static func parts(_ points: [Point], shape: Shape? = nil) -> [[Point]] {
        let ordered = inTimeOrder(points)
        guard !ordered.isEmpty else { return [] }
        guard (shape ?? self.shape(ordered)) == .spread else { return [ordered] }
        let reach = max(partMeters, partErrors * error(ordered))
        var parts: [[Point]] = []
        for point in ordered {
            if let first = parts.last?.first, GeoMath.distance(first.coordinate, point.coordinate) <= reach {
                parts[parts.count - 1].append(point)
            } else {
                parts.append([point])
            }
        }
        return parts
    }

    static func inTimeOrder(_ points: [Point]) -> [Point] {
        points.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }
    }
}
