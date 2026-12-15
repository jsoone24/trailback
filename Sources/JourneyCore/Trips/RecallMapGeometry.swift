import Foundation

/// Display-only line geometry for the trip maps. Neither type moves a point: a simplified line keeps
/// a subset of the recorded points, and a hit test only answers which drawn line is near the pointer.
public enum RecallLineSimplifier {
    /// Douglas-Peucker on a local flat projection. The first and last points always stay, and every
    /// dropped point lies within `tolerance` metres of the line that replaces it.
    public static func simplify(_ points: [GeoCoordinate], tolerance: Double) -> [GeoCoordinate] {
        guard points.count > 2, tolerance.isFinite, tolerance > 0 else { return points }
        let origin = points[0]
        let scale = cos(origin.latitude * .pi / 180) * 111_320
        let xs = points.map { unwrapped($0.longitude, near: origin.longitude) * scale }
        let ys = points.map { $0.latitude * 110_540 }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true; keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        let limit = tolerance * tolerance
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            var farthest = first, distance = -1.0
            for index in (first + 1)..<last {
                let d = squaredDistance(xs[index], ys[index], xs[first], ys[first], xs[last], ys[last])
                if d > distance { distance = d; farthest = index }
            }
            guard distance > limit else { continue }
            keep[farthest] = true
            stack.append((first, farthest)); stack.append((farthest, last))
        }
        return points.indices.compactMap { keep[$0] ? points[$0] : nil }
    }

    /// The tolerance for a whole-trip map zoomed in: never coarser than the trip's own tolerance,
    /// and never more than one screen point at the shown scale, so a line seen up close still
    /// follows its streets. The scale is taken in steps of sixteen: each step swaps every line of the
    /// map for another, which MapKit pays for line by line, so it happens only a few times between the
    /// whole trip and a street. Below 2 m every point is drawn.
    public static func zoomedTolerance(trip: Double, metresPerPoint: Double?) -> Double {
        zoomedTolerance(trip: trip, step: zoomStep(metresPerPoint: metresPerPoint))
    }

    /// The same, from a scale step already taken (`zoomStep`); without one the trip's tolerance holds.
    public static func zoomedTolerance(trip: Double, step: Double?) -> Double {
        guard trip > 0 else { return 0 }
        guard let step else { return trip }
        let tolerance = min(trip, step)
        return tolerance < 2 ? 0 : tolerance
    }

    /// The shown metres per screen point rounded down to a power of sixteen. The step in use
    /// (`previous`) is kept until the scale is twice past either end of its range, so zooming back and
    /// forth across a boundary, or panning north and south along it, does not swap every line each
    /// time. A kept step is at most two screen points coarse.
    public static func zoomStep(metresPerPoint: Double?, previous: Double? = nil) -> Double? {
        guard let metresPerPoint, metresPerPoint.isFinite, metresPerPoint > 0 else { return nil }
        if let previous, previous > 0, metresPerPoint >= previous / 2, metresPerPoint < previous * 32 { return previous }
        return pow(16, floor(log(metresPerPoint) / log(16)))
    }

    /// The tolerance for a day map: about a screen point at the shown zoom step (`zoomStep`), as the
    /// whole-trip map has once zoomed in. A day's long road lines carry thousands of points that lie
    /// within a point of one another at the zoom a day opens at, and MapKit dashes every one. Steps are
    /// powers of sixteen: without a step, or at a step under 16 m a point (zoom step 1, about 1 to 16 m
    /// a point, street level), every point is drawn.
    public static func dayTolerance(step: Double?) -> Double {
        guard let step, step.isFinite, step >= 16 else { return 0 }
        return step
    }

    /// The tolerance for the whole trip seen at once: about one five-thousandth of its extent, so
    /// a line seen across the whole trip loses no visible bend. Zoomed in, `zoomedTolerance` refines it.
    public static func overviewTolerance(_ coordinates: [GeoCoordinate]) -> Double {
        guard let first = coordinates.first else { return 0 }
        var minLat = first.latitude, maxLat = first.latitude, minLon = 0.0, maxLon = 0.0
        for coordinate in coordinates {
            minLat = min(minLat, coordinate.latitude); maxLat = max(maxLat, coordinate.latitude)
            let lon = unwrapped(coordinate.longitude, near: first.longitude) - first.longitude
            minLon = min(minLon, lon); maxLon = max(maxLon, lon)
        }
        let meanLatitude = (minLat + maxLat) / 2 * .pi / 180
        let extent = max((maxLat - minLat) * 110_540, (maxLon - minLon) * 111_320 * cos(meanLatitude))
        return min(5_000, max(2, extent / 5_000))
    }

    static func unwrapped(_ longitude: Double, near reference: Double) -> Double {
        var value = longitude
        while value - reference > 180 { value -= 360 }
        while value - reference < -180 { value += 360 }
        return value
    }

    static func squaredDistance(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax, dy = by - ay
        let length = dx * dx + dy * dy
        let t = length > 0 ? min(1, max(0, ((px - ax) * dx + (py - ay) * dy) / length)) : 0
        let x = ax + t * dx - px, y = ay + t * dy - py
        return x * x + y * y
    }
}

/// The parts of a long line worth handing the map at a deep zoom. MapKit walks a dashed line's whole
/// length to draw any tile of it, so a long road seen up close costs as much off the screen as on
/// it. Only the segments that may reach `window` are kept, each with the points at both its ends, so
/// a kept part runs past the window's edge exactly as the line does. What is drawn is cut; what is
/// pointed at, placed or laid out keeps the whole line.
public enum RecallLineClipper {
    /// Outside runs this short are kept, so a line along the window's edge stays one part.
    public static let joinedGap = 8

    /// The index ranges of `count` points to draw for `window`, in order, or nil when every segment
    /// may reach it (draw the line whole). Empty when none does. A segment is kept when its box in
    /// latitude and longitude meets the window's; longitudes are read along the line, so a line
    /// across the date line is cut like any other. A window of half the world or more cuts nothing.
    public static func ranges(count: Int, window: RecallMapWindow,
                              point: (Int) -> (latitude: Double, longitude: Double)) -> [ClosedRange<Int>]? {
        guard count >= 2, window.longitudeSpan < 180, window.latitudeSpan < 90 else { return nil }
        let south = window.latitude - window.latitudeSpan / 2, north = window.latitude + window.latitudeSpan / 2
        let half = window.longitudeSpan / 2
        func wrapped(_ value: Double) -> Double {
            var value = value.truncatingRemainder(dividingBy: 360)
            if value > 180 { value -= 360 } else if value < -180 { value += 360 }
            return value
        }
        func meets(_ low: Double, _ high: Double) -> Bool {
            for shift in [0.0, 360, -360] where high + shift >= -half && low + shift <= half { return true }
            return false
        }
        var ranges: [ClosedRange<Int>] = []
        var start: Int?
        var previous = point(0)
        var x = wrapped(previous.longitude - window.longitude)
        var whole = true
        for index in 1..<count {
            let next = point(index)
            let nextX = x + wrapped(next.longitude - previous.longitude)
            let kept = max(previous.latitude, next.latitude) >= south && min(previous.latitude, next.latitude) <= north
                && meets(min(x, nextX), max(x, nextX))
            if kept {
                if start == nil { start = index - 1 }
            } else {
                whole = false
                if let first = start { ranges.append(first...(index - 1)); start = nil }
            }
            previous = next
            x = wrapped(nextX)
        }
        if let first = start { ranges.append(first...(count - 1)) }
        guard !whole else { return nil }
        // Short gaps are kept: a part per wiggle across the edge would cost more overlays than points.
        var joined: [ClosedRange<Int>] = []
        for range in ranges {
            if let last = joined.last, range.lowerBound - last.upperBound <= joinedGap {
                joined[joined.count - 1] = last.lowerBound...range.upperBound
            } else { joined.append(range) }
        }
        return joined
    }
}

/// Which drawn line is under the pointer. Segments are packed into a tree of bounding boxes
/// (sort-tile-recursive), so a query opens only the boxes within reach of the pointer, at any
/// zoom: a city-zoom query inside a continent-wide trip looks at the few segments near it, not
/// at the whole day's track. Distances are in Web Mercator units (0...1 across the world).
public struct RecallLineHitIndex: Sendable {
    public struct Line: Equatable, Sendable {
        public let id: String
        public let dayNumber: Int?
        public let geometry: [GeoCoordinate]
        public init(id: String, dayNumber: Int?, geometry: [GeoCoordinate]) {
            self.id = id; self.dayNumber = dayNumber; self.geometry = geometry
        }
    }
    public struct Hit: Equatable, Sendable {
        public let id: String
        public let dayNumber: Int?
    }
    /// Every pass of a drawn line near a point (`hits(near:radius:)`): a line that comes back along
    /// itself is near it twice. `heading` is the way the line goes there, in Mercator units.
    public struct PassHit: Equatable, Sendable {
        public let id: String
        public let dayNumber: Int?
        /// The nearest segment of this pass, counted along its line.
        public let segment: Int
        public let heading: SIMD2<Double>
        /// Squared distance in Mercator units.
        public let distance: Double
        /// The nearest place is the line's first or last point: the pointer is past its end, as where
        /// one line hands over to the next.
        public var atEnd = false
        /// The nearest place on the pass, in Mercator units (x across, y southward).
        public var foot = SIMD2<Double>(0, 0)
        /// Whether this pass goes the same way as `other` (both taken where they are nearest).
        public func sameWay(as other: PassHit) -> Bool {
            heading.x * other.heading.x + heading.y * other.heading.y >= 0
        }
        /// Whether the two run along one road here, either way: within about 25° of each other.
        public func alongside(_ other: PassHit) -> Bool {
            let dot = heading.x * other.heading.x + heading.y * other.heading.y
            let lengths = (heading.x * heading.x + heading.y * heading.y).squareRoot() * (other.heading.x * other.heading.x + other.heading.y * other.heading.y).squareRoot()
            return lengths > 0 && abs(dot) >= 0.9 * lengths
        }
        /// How far beside `other`'s way this pass runs where both are nearest, in Mercator units.
        public func gap(to other: PassHit) -> Double {
            var d = foot - other.foot
            if d.x > 0.5 { d.x -= 1 } else if d.x < -0.5 { d.x += 1 }
            let length = (other.heading.x * other.heading.x + other.heading.y * other.heading.y).squareRoot()
            guard length > 0 else { return (d.x * d.x + d.y * d.y).squareRoot() }
            return abs(other.heading.x * d.y - other.heading.y * d.x) / length
        }
    }
    private struct Segment: Sendable { let ax, ay, bx, by: Double; let line: Int32; let ordinal: Int32 }
    /// A box over a contiguous range of the level below (segments, for the lowest level).
    private struct Node: Sendable { var minX, minY, maxX, maxY: Double; let start, count: Int32 }
    private static let fanout = 16
    private let lines: [Hit]
    /// Each line's last segment, counted along it.
    private let lastSegment: [Int32]
    private let segments: [Segment]
    /// Lowest level first; the last level holds the single root.
    private let levels: [[Node]]
    public var segmentCount: Int { segments.count }

    /// Building stops with `CancellationError` once its task is cancelled.
    public init(lines input: [Line]) throws {
        // A line's segments read only that line: runs of lines are cut side by side, each into its own
        // segments, and the runs are joined in order.
        let run = max(16, input.count / (RoutingTuning.workers * 4) + 1)
        var segments = try ParallelWork.orderedMap(Array(stride(from: 0, to: input.count, by: run))) { first -> [Segment] in
            var segments: [Segment] = []
            for index in first..<min(first + run, input.count) {
                try Task.checkCancellation()
                let points = input[index].geometry.map(Self.mercator)
                for (ordinal, (a, b)) in zip(points, points.dropFirst()).enumerated() {
                    // A line split at the antimeridian never draws the wrap; neither does the index.
                    guard abs(a.x - b.x) < 0.5 else { continue }
                    segments.append(Segment(ax: a.x, ay: a.y, bx: b.x, by: b.y, line: Int32(index), ordinal: Int32(ordinal)))
                }
            }
            return segments
        }.flatMap { $0 }
        lines = input.map { Hit(id: $0.id, dayNumber: $0.dayNumber) }
        lastSegment = input.map { Int32(max(0, $0.geometry.count - 2)) }
        // The segments themselves are ordered into tiles, then each level's boxes in turn.
        try Self.tile(&segments) { (($0.ax + $0.bx) / 2, ($0.ay + $0.by) / 2) }
        var nodes = try Self.group(segments.count) { range in
            var node = Node(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity, start: Int32(range.lowerBound), count: Int32(range.count))
            for segment in segments[range] {
                node.minX = min(node.minX, segment.ax, segment.bx); node.maxX = max(node.maxX, segment.ax, segment.bx)
                node.minY = min(node.minY, segment.ay, segment.by); node.maxY = max(node.maxY, segment.ay, segment.by)
            }
            return node
        }
        var levels: [[Node]] = []
        while nodes.count > 1 {
            try Self.tile(&nodes) { (($0.minX + $0.maxX) / 2, ($0.minY + $0.maxY) / 2) }
            levels.append(nodes)
            let below = nodes
            nodes = try Self.group(below.count) { range in
                var node = Node(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity, start: Int32(range.lowerBound), count: Int32(range.count))
                for child in below[range] {
                    node.minX = min(node.minX, child.minX); node.maxX = max(node.maxX, child.maxX)
                    node.minY = min(node.minY, child.minY); node.maxY = max(node.maxY, child.maxY)
                }
                return node
            }
        }
        if !nodes.isEmpty { levels.append(nodes) }
        self.segments = segments
        self.levels = levels
    }

    /// The nearest line within `radius` (Mercator units) of the point, or nil.
    public func nearest(to coordinate: GeoCoordinate, radius: Double) -> Hit? {
        var examined = 0
        return nearest(to: coordinate, radius: radius, examined: &examined)
    }

    /// The same query, counting the segments it measured.
    func nearest(to coordinate: GeoCoordinate, radius: Double, examined: inout Int) -> Hit? {
        guard !segments.isEmpty, let root = levels.last, radius.isFinite, radius > 0 else { return nil }
        let point = Self.mercator(coordinate)
        var limit = radius * radius
        var best: Int32?
        func reach(_ node: Node) -> Double {
            let dx = max(node.minX - point.x, 0, point.x - node.maxX), dy = max(node.minY - point.y, 0, point.y - node.maxY)
            return dx * dx + dy * dy
        }
        // (level, index) pairs still to open; level -1 marks a range of segments.
        var stack: [(level: Int, index: Int)] = root.indices.map { (levels.count - 1, $0) }
        while let (level, index) = stack.popLast() {
            let node = levels[level][index]
            guard reach(node) <= limit else { continue }
            let range = Int(node.start)..<Int(node.start + node.count)
            if level == 0 {
                for segment in segments[range] {
                    examined += 1
                    let d = RecallLineSimplifier.squaredDistance(point.x, point.y, segment.ax, segment.ay, segment.bx, segment.by)
                    if d <= limit { limit = d; best = segment.line }
                }
            } else {
                for child in range { stack.append((level - 1, child)) }
            }
        }
        return best.map { lines[Int($0)] }
    }

    /// Every pass within `radius` (Mercator units) of the point, nearest first. The segments of one
    /// line in reach are taken as one pass while they follow one another along it; a line that is in
    /// reach again further along (it came back this way) is another pass.
    public func hits(near coordinate: GeoCoordinate, radius: Double) -> [PassHit] {
        guard !segments.isEmpty, let root = levels.last, radius.isFinite, radius > 0 else { return [] }
        let point = Self.mercator(coordinate)
        let limit = radius * radius
        func reach(_ node: Node) -> Double {
            let dx = max(node.minX - point.x, 0, point.x - node.maxX), dy = max(node.minY - point.y, 0, point.y - node.maxY)
            return dx * dx + dy * dy
        }
        var near: [(line: Int32, ordinal: Int32, distance: Double, heading: SIMD2<Double>, atEnd: Bool, foot: SIMD2<Double>)] = []
        var stack: [(level: Int, index: Int)] = root.indices.map { (levels.count - 1, $0) }
        while let (level, index) = stack.popLast() {
            let node = levels[level][index]
            guard reach(node) <= limit else { continue }
            let range = Int(node.start)..<Int(node.start + node.count)
            if level == 0 {
                for segment in segments[range] {
                    let d = RecallLineSimplifier.squaredDistance(point.x, point.y, segment.ax, segment.ay, segment.bx, segment.by)
                    guard d <= limit else { continue }
                    let dx = segment.bx - segment.ax, dy = segment.by - segment.ay, length = dx * dx + dy * dy
                    let t = length > 0 ? ((point.x - segment.ax) * dx + (point.y - segment.ay) * dy) / length : 0
                    let atEnd = (segment.ordinal == 0 && t <= 0) || (segment.ordinal == lastSegment[Int(segment.line)] && t >= 1)
                    let c = min(1, max(0, t))
                    near.append((segment.line, segment.ordinal, d, SIMD2(dx, dy), atEnd, SIMD2(segment.ax + c * dx, segment.ay + c * dy)))
                }
            } else {
                for child in range { stack.append((level - 1, child)) }
            }
        }
        // Runs of segments that follow one another along a line, each one pass, at its nearest segment.
        near.sort { ($0.line, $0.ordinal) < ($1.line, $1.ordinal) }
        var passes: [PassHit] = []
        var previous: (line: Int32, ordinal: Int32)?
        for item in near {
            let continues = previous.map { $0.line == item.line && item.ordinal - $0.ordinal <= 3 } ?? false
            previous = (item.line, item.ordinal)
            let hit = PassHit(id: lines[Int(item.line)].id, dayNumber: lines[Int(item.line)].dayNumber, segment: Int(item.ordinal),
                heading: item.heading, distance: item.distance, atEnd: item.atEnd, foot: item.foot)
            if continues, let last = passes.last {
                if item.distance < last.distance { passes[passes.count - 1] = hit }
            } else {
                passes.append(hit)
            }
        }
        return passes.sorted { ($0.distance, $0.id, $0.segment) < ($1.distance, $1.id, $1.segment) }
    }

    public static func mercator(_ coordinate: GeoCoordinate) -> (x: Double, y: Double) {
        let latitude = min(85, max(-85, coordinate.latitude)) * .pi / 180
        return ((coordinate.longitude + 180) / 360, (1 - log(tan(latitude) + 1 / cos(latitude)) / .pi) / 2)
    }

    /// Sort-tile-recursive order: vertical slices by x, each sorted by y, so every run of
    /// `fanout` items is a compact tile.
    private static func tile<Item>(_ items: inout [Item], center: (Item) -> (x: Double, y: Double)) throws {
        guard items.count > fanout else { return }
        try Task.checkCancellation()
        let tiles = (items.count + fanout - 1) / fanout
        let slices = Int(Double(tiles).squareRoot().rounded(.up))
        let perSlice = slices * fanout
        items.sort { center($0).x < center($1).x }
        var start = 0
        while start < items.count {
            try Task.checkCancellation()
            let end = min(items.count, start + perSlice)
            items[start..<end].sort { center($0).y < center($1).y }
            start = end
        }
    }

    private static func group(_ count: Int, node: (Range<Int>) -> Node) throws -> [Node] {
        try Task.checkCancellation()
        return stride(from: 0, to: count, by: fanout).map { node($0..<min(count, $0 + fanout)) }
    }
}

/// One stretch of a drawn line that stands for its own time: a link between two photos, or one road,
/// train ride or route the line joins with its neighbours. A click on the line opens the stretch under
/// the pointer, not the line's whole time.
public struct RecallLinePiece: Equatable, Sendable {
    public let start: Date
    public let end: Date
    /// The move the stretch was drawn for, when it was drawn for one.
    public let movementID: UUID?
    public let geometry: [GeoCoordinate]
    public init(start: Date, end: Date, movementID: UUID? = nil, geometry: [GeoCoordinate]) {
        self.start = start; self.end = max(start, end); self.movementID = movementID; self.geometry = geometry
    }
}

extension RecallLineHitIndex {
    /// The piece of one drawn line nearest `coordinate`, measured in Web Mercator units. Pieces within
    /// `tolerance` of the nearest (a line that comes back along itself, drawn a lane apart) are told
    /// apart by `along`, how far along the line the pointer is (0 at its start, 1 at its end): the
    /// pieces lie end to end in their order, each as long as its own geometry, and the one that holds
    /// that place wins, else the one nearest it. Time plays no part, so legs of unequal speed still
    /// open their own piece.
    public static func nearestPiece(_ pieces: [RecallLinePiece], to coordinate: GeoCoordinate, tolerance: Double = 0, along: Double? = nil) -> RecallLinePiece? {
        let point = mercator(coordinate)
        let distances = pieces.map { piece -> Double in
            let points = piece.geometry.map(mercator)
            guard let first = points.first else { return .infinity }
            var best = Double.infinity
            if points.count == 1 { best = (first.x - point.x) * (first.x - point.x) + (first.y - point.y) * (first.y - point.y) }
            for (a, b) in zip(points, points.dropFirst()) where abs(a.x - b.x) < 0.5 {
                best = min(best, RecallLineSimplifier.squaredDistance(point.x, point.y, a.x, a.y, b.x, b.y))
            }
            return best.squareRoot()
        }
        guard let nearest = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[nearest].isFinite else { return nil }
        guard let along else { return pieces[nearest] }
        // Each piece's stretch of the joined line, by its own length.
        var ends = [0.0]
        for piece in pieces { ends.append(ends[ends.count - 1] + length(of: piece.geometry)) }
        let place = min(max(0, along), 1) * ends[ends.count - 1]
        let reach = distances[nearest] + max(0, tolerance)
        func apart(_ index: Int) -> Double {
            place < ends[index] ? ends[index] - place : place > ends[index + 1] ? place - ends[index + 1] : 0
        }
        return distances.indices.filter { distances[$0] <= reach }
            .min { (apart($0), distances[$0]) < (apart($1), distances[$1]) }
            .map { pieces[$0] }
    }

    /// How far along a drawn line the middle of its segment `segment` lies, as a share of its length
    /// (0 at its start, 1 at its end).
    public static func fraction(atSegment segment: Int, of geometry: [GeoCoordinate]) -> Double {
        guard geometry.count >= 2 else { return 0 }
        let lengths = zip(geometry, geometry.dropFirst()).map { GeoMath.distance($0, $1) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return 0 }
        let k = min(max(0, segment), lengths.count - 1)
        return (lengths.prefix(k).reduce(0, +) + lengths[k] / 2) / total
    }

    static func length(of geometry: [GeoCoordinate]) -> Double {
        zip(geometry, geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
    }
}
