import Foundation

/// A point in integer 1e-7 degrees, as OpenStreetMap stores it.
public struct E7Point: Hashable, Sendable, Codable {
    public var lat: Int32, lon: Int32
    public init(lat: Int32, lon: Int32) { self.lat = lat; self.lon = lon }
    public init(latitude: Double, longitude: Double) {
        lat = Int32(max(-900_000_000, min(900_000_000, (latitude * 1e7).rounded())))
        lon = Int32(max(-1_800_000_000, min(1_800_000_000, (longitude * 1e7).rounded())))
    }
    public var latitude: Double { Double(lat) / 1e7 }
    public var longitude: Double { Double(lon) / 1e7 }
    public var coordinate: GeoCoordinate? { try? GeoCoordinate(latitude: latitude, longitude: longitude) }
}

/// One ring or line of a stored geometry; a ring may be a hole of the outer ring before it.
public struct E7Part: Hashable, Sendable, Codable {
    public var points: [E7Point]
    public var inner: Bool
    public init(points: [E7Point], inner: Bool = false) { self.points = points; self.inner = inner }
}

/// The small, deterministic geometry the place store needs: joining a route's ways into lines, a stop's
/// distance along its line, simplification, polygon area and a point inside it, and distances to a
/// footprint. Distances are in metres on a local equirectangular plane, which is exact enough for the
/// few kilometres any one of these spans.
public enum OfflinePlaceGeometry {
    static let earthRadius = 6_371_008.8
    static let metresPerDegree = earthRadius * .pi / 180

    /// Great-circle distance in metres.
    public static func metres(_ a: E7Point, _ b: E7Point) -> Double {
        let toRadians = Double.pi / 180
        let phi1 = a.latitude * toRadians, phi2 = b.latitude * toRadians
        let dphi = phi2 - phi1, dlambda = wrapped(b.longitude - a.longitude) * toRadians
        let h = pow(sin(dphi / 2), 2) + cos(phi1) * cos(phi2) * pow(sin(dlambda / 2), 2)
        return earthRadius * 2 * atan2(sqrt(max(0, h)), sqrt(max(0, 1 - h)))
    }

    /// A longitude difference folded into −180…180, so a step across the antimeridian is short.
    static func wrapped(_ degrees: Double) -> Double {
        var value = degrees
        while value > 180 { value -= 360 }
        while value < -180 { value += 360 }
        return value
    }

    /// Metres east and north of an origin, on the plane tangent at the origin's latitude.
    struct Plane {
        let origin: E7Point, scaleX: Double
        init(_ origin: E7Point) {
            self.origin = origin
            scaleX = cos(origin.latitude * .pi / 180) * metresPerDegree
        }
        func xy(_ point: E7Point) -> (Double, Double) {
            (wrapped(point.longitude - origin.longitude) * scaleX, (point.latitude - origin.latitude) * metresPerDegree)
        }
    }

    /// The initial bearing from one point to another, in degrees clockwise from north (0…360).
    public static func bearing(from a: E7Point, to b: E7Point) -> Double {
        let toRadians = Double.pi / 180
        let phi1 = a.latitude * toRadians, phi2 = b.latitude * toRadians
        let dlambda = wrapped(b.longitude - a.longitude) * toRadians
        let y = sin(dlambda) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dlambda)
        let degrees = atan2(y, x) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    // MARK: Lines

    /// How a route relation says a member way is travelled.
    public enum Direction: UInt8, Sendable { case either = 0, forward = 1, backward = 2 }

    /// A route's member ways joined in member order: each way is turned to continue from the end of the
    /// line so far (its role names the way it prefers), the first way is turned when the second meets
    /// its start, and a way that meets neither end starts a new part. Parts are never bridged.
    public static func assemble(_ ways: [(points: [E7Point], direction: Direction)]) -> [[E7Point]] {
        var parts: [[E7Point]] = []
        var current: [E7Point] = [], waysInCurrent = 0
        for way in ways where way.points.count >= 2 {
            let along = way.points, reversed = Array(way.points.reversed())
            let preferred = way.direction == .backward ? [reversed, along] : [along, reversed]
            if current.isEmpty {
                current = preferred[0]; waysInCurrent = 1; continue
            }
            if let next = preferred.first(where: { $0.first == current.last }) {
                current += next.dropFirst(); waysInCurrent += 1; continue
            }
            if waysInCurrent == 1, let next = preferred.first(where: { $0.first == current.first }) {
                current = Array(current.reversed()) + next.dropFirst(); waysInCurrent += 1; continue
            }
            parts.append(current)
            current = preferred[0]; waysInCurrent = 1
        }
        if current.count >= 2 { parts.append(current) }
        return parts
    }

    /// The length of a polyline in metres.
    public static func length(_ points: [E7Point]) -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for index in 1..<points.count { total += metres(points[index - 1], points[index]) }
        return total
    }

    /// Where a point falls along a line of parts measured end to end: the part it is nearest, the metres
    /// from the start of the first part to its foot on that part, and its distance from the line.
    public static func project(_ point: E7Point, onto parts: [[E7Point]]) -> (part: Int, along: Double, distance: Double)? {
        var best: (part: Int, along: Double, distance: Double)?
        var offset = 0.0
        for (partIndex, part) in parts.enumerated() {
            guard part.count >= 2 else { continue }
            var walked = 0.0
            for index in 1..<part.count {
                let a = part[index - 1], b = part[index]
                let plane = Plane(a)
                let (bx, by) = plane.xy(b), (px, py) = plane.xy(point)
                let squared = bx * bx + by * by
                let t = squared > 0 ? max(0, min(1, (px * bx + py * by) / squared)) : 0
                let dx = px - t * bx, dy = py - t * by
                let distance = (dx * dx + dy * dy).squareRoot()
                // Measured as `slice` and `length` measure, so a cut falls where the stop is.
                let segment = metres(a, b)
                if best == nil || distance < best!.distance {
                    best = (partIndex, offset + walked + t * segment, distance)
                }
                walked += segment
            }
            offset += walked
        }
        return best
    }

    /// The stretch of a line of parts between two distances along it, in travel order from `from` to `to`
    /// (reversed when `to` comes first). Only the parts it crosses are returned.
    public static func slice(_ parts: [[E7Point]], from: Double, to: Double) -> [[E7Point]] {
        let low = min(from, to), high = max(from, to)
        var result: [[E7Point]] = [], offset = 0.0
        for part in parts where part.count >= 2 {
            var piece: [E7Point] = [], walked = offset
            for index in 1..<part.count {
                let a = part[index - 1], b = part[index]
                let segment = metres(a, b)
                let start = walked, end = walked + segment
                walked = end
                guard end >= low, start <= high, segment > 0 else { continue }
                func at(_ distance: Double) -> E7Point {
                    let t = max(0, min(1, (distance - start) / segment))
                    return E7Point(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                   longitude: a.longitude + wrapped(b.longitude - a.longitude) * t)
                }
                if piece.isEmpty { piece.append(start >= low ? a : at(low)) }
                piece.append(end <= high ? b : at(high))
            }
            offset = walked
            if piece.count >= 2 { result.append(piece) }
        }
        return from <= to ? result : result.reversed().map { Array($0.reversed()) }
    }

    // MARK: Simplification

    /// Douglas–Peucker with a tolerance in metres; the ends are always kept.
    public static func simplify(_ points: [E7Point], tolerance: Double) -> [E7Point] {
        guard points.count > 2, tolerance > 0 else { return points }
        let plane = Plane(points[0])
        let xy = points.map(plane.xy)
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true; keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            let (ax, ay) = xy[first], (bx, by) = xy[last]
            let dx = bx - ax, dy = by - ay, squared = dx * dx + dy * dy
            var farthest = -1.0, index = first
            for middle in (first + 1)..<last {
                let (px, py) = xy[middle]
                let distance: Double
                if squared == 0 { distance = hypot(px - ax, py - ay) } else {
                    let t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / squared))
                    distance = hypot(px - ax - t * dx, py - ay - t * dy)
                }
                if distance > farthest { farthest = distance; index = middle }
            }
            if farthest > tolerance {
                keep[index] = true
                stack.append((first, index)); stack.append((index, last))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// A closed ring simplified as two halves split at its point farthest from the first, so the ring
    /// keeps its shape; nil when it collapses below a triangle.
    public static func simplifyRing(_ ring: [E7Point], tolerance: Double) -> [E7Point]? {
        var points = ring
        if points.count >= 2, points.first == points.last { points.removeLast() }
        guard points.count >= 3 else { return nil }
        let plane = Plane(points[0])
        var split = 1, farthest = -1.0
        for index in 1..<points.count {
            let (x, y) = plane.xy(points[index])
            if hypot(x, y) > farthest { farthest = hypot(x, y); split = index }
        }
        let first = simplify(Array(points[0...split]), tolerance: tolerance)
        let second = simplify(Array(points[split...]) + [points[0]], tolerance: tolerance)
        let closed = first + second.dropFirst()
        guard closed.count >= 4 else { return nil }
        return closed
    }

    /// The tolerance a footprint is simplified with: finer for small places.
    public static func tolerance(forArea area: Double) -> Double {
        area < 1_000_000 ? 3 : area < 10_000_000 ? 10 : 30
    }

    /// The footprint's rings simplified to at most `maximum` vertices in all, coarsening as needed.
    /// Holes that collapse are dropped; nil when every outer ring collapses.
    public static func simplifyFootprint(_ parts: [E7Part], area: Double, maximum: Int = 512) -> [E7Part]? {
        var tolerance = self.tolerance(forArea: area)
        for _ in 0..<24 {
            let rings = parts.compactMap { part in simplifyRing(part.points, tolerance: tolerance).map { E7Part(points: $0, inner: part.inner) } }
            guard rings.contains(where: { !$0.inner }) else { return nil }
            if rings.reduce(0, { $0 + $1.points.count }) <= maximum { return rings }
            tolerance *= 2
        }
        return nil
    }

    // MARK: Polygons

    /// The area in square metres, holes subtracted, on the plane at the footprint's own latitude.
    public static func area(_ parts: [E7Part]) -> Double {
        guard let origin = parts.first(where: { !$0.inner })?.points.first else { return 0 }
        let plane = Plane(origin)
        var total = 0.0
        for part in parts {
            let ring = signedArea(part.points.map(plane.xy))
            total += part.inner ? -abs(ring) : abs(ring)
        }
        return max(0, total)
    }

    static func signedArea(_ xy: [(Double, Double)]) -> Double {
        guard xy.count >= 3 else { return 0 }
        var sum = 0.0
        for index in xy.indices {
            let (x1, y1) = xy[index], (x2, y2) = xy[(index + 1) % xy.count]
            sum += x1 * y2 - x2 * y1
        }
        return sum / 2
    }

    /// The area-weighted centre of the footprint (holes subtracted).
    public static func centroid(_ parts: [E7Part]) -> E7Point? {
        guard let origin = parts.first(where: { !$0.inner })?.points.first else { return nil }
        let plane = Plane(origin)
        var weight = 0.0, cx = 0.0, cy = 0.0
        for part in parts {
            let xy = part.points.map(plane.xy)
            guard xy.count >= 3 else { continue }
            var a = 0.0, x = 0.0, y = 0.0
            for index in xy.indices {
                let (x1, y1) = xy[index], (x2, y2) = xy[(index + 1) % xy.count]
                let cross = x1 * y2 - x2 * y1
                a += cross; x += (x1 + x2) * cross; y += (y1 + y2) * cross
            }
            a /= 2
            guard a != 0 else { continue }
            let sign: Double = (part.inner ? -1 : 1) * (a < 0 ? -1 : 1)
            weight += sign * a
            cx += sign * x / 6; cy += sign * y / 6
        }
        guard weight > 0 else { return nil }
        let x = cx / weight, y = cy / weight
        return E7Point(latitude: origin.latitude + y / metresPerDegree, longitude: origin.longitude + x / plane.scaleX)
    }

    /// Whether a point lies inside the footprint: an odd number of ring crossings, which counts holes
    /// and separate outer rings correctly.
    public static func contains(_ parts: [E7Part], _ point: E7Point) -> Bool {
        var inside = false
        let px = Int64(point.lon), py = Int64(point.lat)
        for part in parts {
            let ring = part.points
            guard ring.count >= 3 else { continue }
            var j = ring.count - 1
            for i in ring.indices {
                let xi = Int64(ring[i].lon), yi = Int64(ring[i].lat), xj = Int64(ring[j].lon), yj = Int64(ring[j].lat)
                if (yi > py) != (yj > py) {
                    // x of the edge at py, compared without division: px < xi + (py - yi)(xj - xi)/(yj - yi).
                    let lhs = (px - xi) * (yj - yi), rhs = (py - yi) * (xj - xi)
                    if yj > yi ? lhs < rhs : lhs > rhs { inside.toggle() }
                }
                j = i
            }
        }
        return inside
    }

    /// Metres from a point to the footprint: zero inside it, else to its nearest edge.
    public static func distance(from point: E7Point, to parts: [E7Part]) -> Double {
        if parts.contains(where: { $0.points.count >= 3 }), contains(parts, point) { return 0 }
        let plane = Plane(point)
        var best = Double.infinity
        for part in parts {
            let xy = part.points.map(plane.xy)
            if xy.count == 1 { best = min(best, hypot(xy[0].0, xy[0].1)); continue }
            for index in xy.indices.dropFirst() {
                let (ax, ay) = xy[index - 1], (bx, by) = xy[index]
                let dx = bx - ax, dy = by - ay, squared = dx * dx + dy * dy
                let t = squared > 0 ? max(0, min(1, (-ax * dx - ay * dy) / squared)) : 0
                best = min(best, hypot(ax + t * dx, ay + t * dy))
            }
        }
        return best
    }

    /// A point certainly inside the footprint: its centroid when that is inside, else the middle of the
    /// widest stretch inside it along the centroid's latitude.
    public static func representativePoint(_ parts: [E7Part]) -> E7Point? {
        guard let centre = centroid(parts) ?? parts.first(where: { !$0.inner })?.points.first else { return nil }
        if contains(parts, centre) { return centre }
        let y = Double(centre.lat) + 0.5
        var crossings: [Double] = []
        for part in parts {
            let ring = part.points
            guard ring.count >= 3 else { continue }
            var j = ring.count - 1
            for i in ring.indices {
                let yi = Double(ring[i].lat), yj = Double(ring[j].lat)
                if (yi > y) != (yj > y) {
                    let xi = Double(ring[i].lon), xj = Double(ring[j].lon)
                    crossings.append(xi + (y - yi) * (xj - xi) / (yj - yi))
                }
                j = i
            }
        }
        crossings.sort()
        var best: (Double, Double)?
        var index = 0
        while index + 1 < crossings.count {
            let width = crossings[index + 1] - crossings[index]
            if best == nil || width > best!.1 - best!.0 { best = (crossings[index], crossings[index + 1]) }
            index += 2
        }
        guard let best else { return centre }
        return E7Point(lat: centre.lat, lon: Int32(((best.0 + best.1) / 2).rounded()))
    }

    /// The bounding box of points as an `E7Box`.
    static func bounds(_ points: [E7Point]) -> E7Box? {
        guard let first = points.first else { return nil }
        var box = E7Box(south: Int64(first.lat), west: Int64(first.lon), north: Int64(first.lat), east: Int64(first.lon))
        for point in points.dropFirst() {
            box.south = min(box.south, Int64(point.lat)); box.north = max(box.north, Int64(point.lat))
            box.west = min(box.west, Int64(point.lon)); box.east = max(box.east, Int64(point.lon))
        }
        return box
    }

    /// The box `metres` around a point, clamped to the globe.
    public static func box(around point: E7Point, metres: Double) -> E7Box {
        let dLat = metres / metresPerDegree
        let dLon = metres / max(1, cos(point.latitude * .pi / 180) * metresPerDegree)
        return E7Box(south: max(-900_000_000, Int64(((point.latitude - dLat) * 1e7).rounded(.down))),
                     west: max(-1_800_000_000, Int64(((point.longitude - min(180, dLon)) * 1e7).rounded(.down))),
                     north: min(900_000_000, Int64(((point.latitude + dLat) * 1e7).rounded(.up))),
                     east: min(1_800_000_000, Int64(((point.longitude + min(180, dLon)) * 1e7).rounded(.up))))
    }

    // MARK: Stored form

    /// Parts as stored: LZ4 of varints (part count; per part a flag, a point count and zigzag deltas of
    /// latitude and longitude, continuing from the previous point), behind a varint of the raw size with
    /// the low bit set when the bytes are compressed.
    public static func encode(_ parts: [E7Part]) throws -> [UInt8] {
        var raw: [UInt8] = []
        OfflineRoadBytes.varint(UInt64(parts.count), &raw)
        var lat: Int64 = 0, lon: Int64 = 0
        for part in parts {
            OfflineRoadBytes.varint(part.inner ? 1 : 0, &raw)
            OfflineRoadBytes.varint(UInt64(part.points.count), &raw)
            for point in part.points {
                OfflineRoadBytes.zigzag(Int64(point.lat) - lat, &raw); OfflineRoadBytes.zigzag(Int64(point.lon) - lon, &raw)
                lat = Int64(point.lat); lon = Int64(point.lon)
            }
        }
        var out: [UInt8] = []
        if raw.count >= 64 {
            let packed = try OfflineRoadBytes.lz4(raw)
            if packed.count < raw.count {
                OfflineRoadBytes.varint(UInt64(raw.count) << 1 | 1, &out)
                return out + packed
            }
        }
        OfflineRoadBytes.varint(UInt64(raw.count) << 1, &out)
        return out + raw
    }

    public static func decode(_ bytes: [UInt8]) throws -> [E7Part] {
        var header = OfflineRoadBytes.Reader(bytes)
        let word = try header.varint()
        let size = Int(word >> 1)
        guard size <= 64 << 20 else { throw OfflinePlaceStore.Unavailable.io }
        let raw: [UInt8]
        if word & 1 == 1 {
            raw = try bytes[header.at...].withUnsafeBytes { try OfflineRoadBytes.unlz4($0, rawSize: size) }
        } else {
            guard bytes.count - header.at == size else { throw OfflinePlaceStore.Unavailable.io }
            raw = Array(bytes[header.at...])
        }
        var reader = OfflineRoadBytes.Reader(raw)
        let count = try reader.count(raw.count)
        var parts: [E7Part] = []
        parts.reserveCapacity(count)
        var lat: Int64 = 0, lon: Int64 = 0
        for _ in 0..<count {
            let flag = try reader.varint()
            let points = try reader.count(raw.count)
            var list: [E7Point] = []
            list.reserveCapacity(points)
            for _ in 0..<points {
                lat += try reader.zigzag(); lon += try reader.zigzag()
                guard abs(lat) <= 900_000_000, abs(lon) <= 1_800_000_000 else { throw OfflinePlaceStore.Unavailable.io }
                list.append(E7Point(lat: Int32(lat), lon: Int32(lon)))
            }
            parts.append(E7Part(points: list, inner: flag & 1 == 1))
        }
        return parts
    }
}
