import Foundation

/// A human-drawn local exclusion, not a measured place boundary. The same
/// geometry predicate filters snap candidates and every final network edge.
public struct RouteExclusionArea: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let vertices: [GeoCoordinate]
    public init(id: UUID = UUID(), title: String, vertices: [GeoCoordinate]) throws {
        self.id = id; self.title = title; self.vertices = vertices
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case id, title, vertices }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), title: c.decode(String.self, forKey: .title),
            vertices: c.decode([GeoCoordinate].self, forKey: .vertices))
    }
    public func validate() throws {
        guard (3...128).contains(vertices.count), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.count <= 200 else { throw LibraryError.temporal(String(localized: "제외 구역은 이름과3~128개의 꼭짓점으로 지정하세요.")) }
        for point in vertices { _ = try GeoCoordinate(latitude: point.latitude, longitude: point.longitude) }
        let points = vertices.map(xy)
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max(),
              maxX - minX > 1e-8, maxY - minY > 1e-8, maxX - minX <= 20, maxY - minY <= 20 else {
            throw LibraryError.temporal(String(localized: "제외 구역을 겹치지 않는 지역 범위로 작게 지정하세요."))
        }
        for i in points.indices {
            let nextI = (i + 1) % points.count
            for j in points.indices where j > i {
                let nextJ = (j + 1) % points.count
                if i == j || nextI == j || nextJ == i { continue }
                guard !Self.crosses(points[i], points[nextI], points[j], points[nextJ]) else {
                    throw LibraryError.temporal(String(localized: "제외 구역의 경계가 서로 교차합니다. 다시 지정하세요."))
                }
            }
        }
    }
    public func contains(_ point: GeoCoordinate) -> Bool {
        let point = xy(point), polygon = vertices.map(xy)
        var inside = false
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if Self.onSegment(point, a, b) { return true }
            if (a.y > point.y) != (b.y > point.y), point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
        }
        return inside
    }
    public func intersectsSegment(from: GeoCoordinate, to: GeoCoordinate) -> Bool {
        if contains(from) || contains(to) { return true }
        let polygon = vertices.map(xy)
        // Subdivide long spherical edges. If the declared bound is exceeded,
        // exclude conservatively instead of approving an unchecked crossing.
        let steps = max(1, Int(ceil(GeoMath.distance(from, to) / 500)))
        if steps > 512 { return true }
        var previous = from
        for index in 1...steps {
            guard let next = GeoMath.interpolate(from, to, fraction: Double(index) / Double(steps)) else { return true }
            let a = xy(previous); var b = xy(next)
            if b.x - a.x > 180 { b.x -= 360 }
            if b.x - a.x < -180 { b.x += 360 }
            for i in polygon.indices where Self.crosses(a, b, polygon[i], polygon[(i + 1) % polygon.count]) { return true }
            previous = next
        }
        return false
    }
    private struct Point { var x: Double; var y: Double }
    private func xy(_ point: GeoCoordinate) -> Point {
        let origin = vertices.first?.longitude ?? 0
        var x = (point.longitude - origin).truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }; if x < -180 { x += 360 }
        return .init(x: x, y: point.latitude)
    }
    private static func orientation(_ a: Point, _ b: Point, _ c: Point) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
    private static func onSegment(_ p: Point, _ a: Point, _ b: Point) -> Bool {
        abs(orientation(a, b, p)) <= 1e-10 && p.x >= min(a.x, b.x) - 1e-10 && p.x <= max(a.x, b.x) + 1e-10 &&
            p.y >= min(a.y, b.y) - 1e-10 && p.y <= max(a.y, b.y) + 1e-10
    }
    private static func crosses(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool {
        let first = orientation(a, b, c), second = orientation(a, b, d), third = orientation(c, d, a), fourth = orientation(c, d, b)
        return (first * second < 0 && third * fourth < 0) || onSegment(a, c, d) || onSegment(b, c, d) || onSegment(c, a, b) || onSegment(d, a, b)
    }
}
