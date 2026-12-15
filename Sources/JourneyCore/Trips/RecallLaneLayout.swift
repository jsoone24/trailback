import Foundation

/// Passes that run along the same road, drawn side by side like traffic lanes.
///
/// Everything is worked out in screen points of one zoom step: a line's Web Mercator position
/// divided by the step's Mercator units per point (`unit`). That scale does not depend on where the
/// camera is, so panning within a zoom step gives the same lanes (and, with a window, within it), and a lane stays the same few
/// points wide at every latitude.
///
/// Two stretches count as one road where they run within `reach` points of each other, nearly
/// parallel (either way), for at least `minimumPoints` on screen and `minimumMetres` on the ground.
/// The floor is about four lane widths on screen, so it holds at every zoom: the whole-trip map has
/// lanes where passes share a road for that many points (a flight there and back, a long motorway),
/// and a street's zoom has them from the ground floor. A floor of 12 points / 40 metres, or a lower
/// one only between passes that share a longer stretch elsewhere, was tried: it
/// laned more but left more of the shared road overlapping at some zooms, so it was not kept.
/// On such a stretch the passes are drawn one lane width apart, ordered by the time each went there,
/// around the middle of where they run (so two passes a little apart end up a lane apart, not a lane
/// plus their gap); each eases in and out over `transition` points at the stretch's ends. A stretch
/// that no other pass shares is drawn as it was. A line that comes back along itself (out and back)
/// is two passes of that road. Two lines whose times overlap are one movement drawn twice (a
/// recorded track and the route for it), not two passes, and never get lanes against each other.
public enum RecallLaneLayout {
    public struct Line: Equatable, Sendable {
        public let id: String
        public let start: Date
        public let end: Date
        public let geometry: [GeoCoordinate]
        public init(id: String, start: Date, end: Date, geometry: [GeoCoordinate]) {
            self.id = id; self.start = start; self.end = max(start, end); self.geometry = geometry
        }
    }

    public struct Settings: Equatable, Sendable {
        /// Screen points from one lane's middle to the next: a line's width and a little air.
        public var spacing = 3.8
        /// How near two passes run, in points, to be one road.
        public var reach = 3.0
        /// The shortest shared stretch that gets lanes, on screen and on the ground: about four lane
        /// widths, and a little under a city block.
        public var minimumPoints = 16.0
        public var minimumMetres = 60.0
        /// Points over which a lane moves out at a shared stretch's start and back at its end.
        public var transition = 12.0
        /// The cosine of the widest angle between two passes of one road.
        public var parallel = 0.9
        /// Points a line may be simplified by before it is laid out; invisible at this zoom.
        public var simplify = 0.5
        public init() {}
    }

    /// Web Mercator units of the whole world (0...1) per screen point at a projection's zoom step.
    /// The view's longitude span is taken in steps of a quarter doubling and does not change when the
    /// camera pans, so neither does this.
    public static func unit(_ projection: RecallMapProjection) -> Double? {
        guard projection.viewWidth > 0, projection.viewLongitudeSpan > 0 else { return nil }
        return min(360, projection.viewLongitudeSpan) / 360 / projection.viewWidth
    }

    /// The lines that get lanes at this zoom step, with their drawn geometry. Lines left out are
    /// drawn as they are. Deterministic: the same lines, unit and window always give the same points.
    ///
    /// With a `window`, only the passes that run through it are compared: the lines of a whole trip at
    /// a street's zoom would otherwise be far more than can be compared, and none of them would get
    /// lanes. A stretch that crosses the window's edge is laid out up to it and drawn as it was beyond
    /// (the window reaches well past the screen, and a new one is laid out when the camera leaves it).
    public static func lanes(_ lines: [Line], unit: Double, window: RecallMapWindow? = nil, settings: Settings = .init()) -> [String: [GeoCoordinate]] {
        guard unit.isFinite, unit > 0, lines.count >= 1 else { return [:] }
        guard let reference = lines.lazy.compactMap(\.geometry.first).first else { return [:] }
        let referenceX = RecallLineHitIndex.mercator(reference).x
        let box = window.flatMap { boxPoints($0, unit: unit, referenceX: referenceX) }
        // Each line is simplified, and later laid out, on its own: all of them at once, in their order.
        // Laid out away from the main actor; a newer layout cancels this one.
        guard let prepared = try? ParallelWork.orderedMap(lines, { line -> Prepared in
            // A line nowhere near the window is left out before it is simplified.
            if let box, !touches(line.geometry, box: box, unit: unit, referenceX: referenceX) {
                return Prepared(Line(id: line.id, start: line.start, end: line.end, geometry: []), unit: unit, referenceX: referenceX, settings: settings)
            }
            return Prepared(line, unit: unit, referenceX: referenceX, settings: settings)
        }) else { return [:] }
        let pieces = overlaps(prepared, settings: settings, box: box)
        if Task.isCancelled { return [:] }
        guard let drawn = try? ParallelWork.orderedMap(Array(prepared.indices), { index -> [GeoCoordinate]? in
            let line = prepared[index]
            guard let own = pieces[index], !own.isEmpty, line.length > 0 else { return nil }
            let chains = chain(own, index: index, lines: prepared, settings: settings)
            guard !chains.isEmpty else { return nil }
            let values = laneValues(index, chains: chains, lines: prepared, settings: settings)
            guard values.contains(where: { abs($0.value(at: $0.from)) > 1e-9 || abs($0.value(at: $0.to)) > 1e-9 }) else { return nil }
            return draw(line, values: values, unit: unit, settings: settings)
        }) else { return [:] }
        var result: [String: [GeoCoordinate]] = [:]
        for (line, points) in zip(prepared, drawn) { if let points { result[line.id] = points } }
        return result
    }

    /// A window in screen points of the step, widened by a few lane widths; nil for one that covers
    /// the whole world's width (then every line is in it).
    struct Box { let minX: Double, maxX: Double, minY: Double, maxY: Double }

    /// Whether a window leaves anything out: one as wide as the world does not, and a layout in it is
    /// the same wherever it is.
    public static func clips(_ window: RecallMapWindow) -> Bool {
        window.longitudeSpan < 360 && window.latitudeSpan > 0 && window.longitudeSpan > 0
    }

    static func boxPoints(_ window: RecallMapWindow, unit: Double, referenceX: Double) -> Box? {
        guard clips(window) else { return nil }
        func y(_ latitude: Double) -> Double {
            let radians = min(85, max(-85, latitude)) * .pi / 180
            return (1 - log(tan(radians) + 1 / cos(radians)) / .pi) / 2
        }
        var x = (window.longitude + 180) / 360
        while x - referenceX > 0.5 { x -= 1 }
        while x - referenceX < -0.5 { x += 1 }
        let half = window.longitudeSpan / 360 / 2
        let north = y(window.latitude + window.latitudeSpan / 2), south = y(window.latitude - window.latitudeSpan / 2)
        let pad = 32 * unit
        return Box(minX: (x - half - pad) / unit, maxX: (x + half + pad) / unit, minY: (north - pad) / unit, maxY: (south + pad) / unit)
    }

    /// Whether a line's own box meets `box` (points on the line, not the line itself: a conservative test).
    static func touches(_ geometry: [GeoCoordinate], box: Box, unit: Double, referenceX: Double) -> Bool {
        var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
        for coordinate in geometry {
            let m = RecallLineHitIndex.mercator(coordinate)
            var x = m.x
            while x - referenceX > 0.5 { x -= 1 }
            while x - referenceX < -0.5 { x += 1 }
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, m.y); maxY = max(maxY, m.y)
        }
        return minX / unit <= box.maxX && maxX / unit >= box.minX && minY / unit <= box.maxY && maxY / unit >= box.minY
    }

    // MARK: - Lines in screen points

    struct Prepared {
        let id: String
        let start: Double
        let duration: Double
        /// The simplified geometry, and its points in screen points of the zoom step.
        let geometry: [GeoCoordinate]
        let points: [SIMD2<Double>]
        /// Arc length in points up to each point.
        let along: [Double]
        var length: Double { along.last ?? 0 }
        var end: Double { start + duration }
        /// The shortest shared stretch for this line, in points.
        let minimum: Double

        init(_ line: Line, unit: Double, referenceX: Double, settings: Settings) {
            id = line.id
            start = line.start.timeIntervalSince1970
            duration = line.end.timeIntervalSince(line.start)
            let latitude = line.geometry.first?.latitude ?? 0
            let metresPerPoint = unit * 40_075_016.686 * max(0.01, cos(latitude * .pi / 180))
            let simplified = RecallLineSimplifier.simplify(line.geometry, tolerance: settings.simplify * metresPerPoint)
            var geometry: [GeoCoordinate] = [], points: [SIMD2<Double>] = [], along: [Double] = []
            // Each point is unwrapped next to the one before it, so the line stays one line on screen
            // wherever it crosses the world's far side from the reference; then the whole line is moved
            // by whole worlds so its middle lies within half a world of the reference, which puts two
            // passes of one road in the same world.
            let mercator = simplified.map(RecallLineHitIndex.mercator)
            var xs: [Double] = []
            for m in mercator {
                var x = m.x
                if let last = xs.last {
                    while x - last > 0.5 { x -= 1 }
                    while x - last < -0.5 { x += 1 }
                }
                xs.append(x)
            }
            if let low = xs.min(), let high = xs.max() {
                let shift = ((low + high) / 2 - referenceX).rounded()
                xs = xs.map { $0 - shift }
            }
            for (index, coordinate) in simplified.enumerated() {
                let point = SIMD2(xs[index] / unit, mercator[index].y / unit)
                if let last = points.last {
                    let step = Self.distance(last, point)
                    guard step > 1e-9 else { continue }
                    along.append(along[along.count - 1] + step)
                } else {
                    along.append(0)
                }
                points.append(point); geometry.append(coordinate)
            }
            self.geometry = geometry; self.points = points; self.along = along
            minimum = max(settings.minimumPoints, settings.minimumMetres / metresPerPoint)
        }

        /// The time the pass was at `s` points along the line, spread evenly over its length.
        func time(at s: Double) -> Double {
            guard length > 0 else { return start }
            return start + duration * min(1, max(0, s / length))
        }

        static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let d = b - a
            return (d.x * d.x + d.y * d.y).squareRoot()
        }

        /// Whether the two lines cover the same time: one movement drawn twice, not two passes.
        func overlaps(_ other: Prepared) -> Bool {
            max(start, other.start) < min(end, other.end) || (start == other.start && end == other.end)
        }
    }

    // MARK: - Where passes share a road

    /// A stretch of one line that runs along a stretch of another (or of itself further on).
    struct Piece {
        let other: Int
        let same: Bool
        var from: Double, to: Double
        var otherFrom: Double, otherTo: Double
        /// Where the other pass runs beside this line, in points to this line's left, along it:
        /// (points along this line, points to its left), at the piece's ends and every piece joined on.
        var beside: [SIMD2<Double>]
    }

    private struct Segment {
        let line: Int, index: Int
        let a: SIMD2<Double>, b: SIMD2<Double>
        let along: Double, length: Double
        let minX: Double, maxX: Double, minY: Double, maxY: Double
    }

    /// Every piece where a segment runs within reach of, and parallel to, another. Candidate pairs
    /// come from a grid of cells a few lanes wide: each segment is cut into lengths of one cell and
    /// put in the cells they reach, so a long straight segment costs its length, not its box. A day
    /// whose lines would need more than `pairBudget` comparisons at this zoom gets no lanes.
    static func overlaps(_ lines: [Prepared], settings: Settings, box: Box? = nil) -> [Int: [Piece]] {
        var segments: [Segment] = []
        for (lineIndex, line) in lines.enumerated() where line.points.count >= 2 {
            for i in 0..<(line.points.count - 1) {
                let a = line.points[i], b = line.points[i + 1]
                if let box, min(a.x, b.x) > box.maxX || max(a.x, b.x) < box.minX || min(a.y, b.y) > box.maxY || max(a.y, b.y) < box.minY { continue }
                segments.append(Segment(line: lineIndex, index: i, a: a, b: b, along: line.along[i], length: line.along[i + 1] - line.along[i],
                    minX: min(a.x, b.x), maxX: max(a.x, b.x), minY: min(a.y, b.y), maxY: max(a.y, b.y)))
            }
        }
        let reach = settings.reach
        let cell = max(8, reach * 8)
        var grid: [SIMD2<Int64>: [Int32]] = [:]
        var placed = 0
        for (index, segment) in segments.enumerated() {
            let pieces = max(1, Int((segment.length / cell).rounded(.up)))
            var cells = Set<SIMD2<Int64>>()
            for k in 0..<pieces {
                let a = segment.a + (segment.b - segment.a) * (Double(k) / Double(pieces))
                let b = segment.a + (segment.b - segment.a) * (Double(k + 1) / Double(pieces))
                // A long segment is cut to the part inside the window.
                if let box, min(a.x, b.x) > box.maxX || max(a.x, b.x) < box.minX || min(a.y, b.y) > box.maxY || max(a.y, b.y) < box.minY { continue }
                placed += 1
                guard placed <= pairBudget else { return [:] }
                let x0 = Int64(((min(a.x, b.x) - reach) / cell).rounded(.down)), x1 = Int64(((max(a.x, b.x) + reach) / cell).rounded(.down))
                let y0 = Int64(((min(a.y, b.y) - reach) / cell).rounded(.down)), y1 = Int64(((max(a.y, b.y) + reach) / cell).rounded(.down))
                for x in x0...x1 { for y in y0...y1 { cells.insert(SIMD2(x, y)) } }
            }
            for key in cells { grid[key, default: []].append(Int32(index)) }
        }
        // Each pair once, in a fixed order, however many cells the two share. The cells' pairs are listed
        // all cells at once, then sorted and each kept once.
        let shared = grid.values.filter { $0.count > 1 }
        guard shared.reduce(0, { $0 + $1.count * ($1.count - 1) / 2 }) <= pairBudget * 16 else { return [:] }
        let listed = ParallelWork.mapInOrder(Array(stride(from: 0, to: shared.count, by: 256))) { first -> [UInt64] in
            var pairs: [UInt64] = []
            for members in shared[first..<min(first + 256, shared.count)] {
                for i in members.indices { for j in members.indices where j > i {
                    let p = UInt64(min(members[i], members[j])), q = UInt64(max(members[i], members[j]))
                    pairs.append(p << 32 | q)
                } }
            }
            return pairs
        }
        var sorted = Array(listed.joined())
        sorted.sort()
        var kept = 0
        for index in sorted.indices where index == 0 || sorted[index] != sorted[kept - 1] {
            sorted[kept] = sorted[index]; kept += 1
        }
        sorted.removeLast(sorted.count - kept)
        guard sorted.count <= pairBudget * 4 else { return [:] }
        // The pairs are compared in runs, all runs at once; their pieces are kept in the pairs' order.
        let run = 4_096
        let found = ParallelWork.mapInOrder(Array(stride(from: 0, to: sorted.count, by: run))) { first -> [(line: Int, piece: Piece)] in
            var found: [(line: Int, piece: Piece)] = []
            for pair in sorted[first..<min(first + run, sorted.count)] {
                let p = segments[Int(pair >> 32)], q = segments[Int(pair & 0xFFFF_FFFF)]
                guard q.minX <= p.maxX + reach, q.maxX >= p.minX - reach, q.minY <= p.maxY + reach, q.maxY >= p.minY - reach else { continue }
                // A segment and the next along its line meet at one point, unless the line turns back
                // there; then the stretch beyond the shortest gap counts, as for any line come back.
                if p.line == q.line, p.index == q.index { continue }
                let dp = p.b - p.a, dq = q.b - q.a
                let cosine = (dp.x * dq.x + dp.y * dq.y) / (p.length * q.length)
                guard abs(cosine) >= settings.parallel else { continue }
                if let piece = piece(on: p, against: q, lines: lines, reach: reach) { found.append((p.line, piece)) }
                if let piece = piece(on: q, against: p, lines: lines, reach: reach) { found.append((q.line, piece)) }
            }
            return found
        }
        var pieces: [Int: [Piece]] = [:]
        for (line, piece) in found.joined() { pieces[line, default: []].append(piece) }
        return pieces
    }

    /// The most cell pieces a layout places (and a quarter of the pairs it compares).
    static let pairBudget = 400_000

    /// The part of `a` that lies beside `b`: where it projects onto `b` and stays within reach of it.
    private static func piece(on a: Segment, against b: Segment, lines: [Prepared], reach: Double) -> Piece? {
        let da = a.b - a.a, db = b.b - b.a
        let lb2 = db.x * db.x + db.y * db.y
        guard lb2 > 0 else { return nil }
        let lb = lb2.squareRoot()
        let rel = a.a - b.a
        // Where a(t) falls along b (0...1), and how far beside b's line it is, both linear in t.
        let u0 = (rel.x * db.x + rel.y * db.y) / lb2, du = (da.x * db.x + da.y * db.y) / lb2
        let d0 = (db.x * rel.y - db.y * rel.x) / lb, dd = (db.x * da.y - db.y * da.x) / lb
        var low = 0.0, high = 1.0
        func keep(_ c0: Double, _ c1: Double, _ minimum: Double, _ maximum: Double) {
            if abs(c1) < 1e-12 {
                if c0 < minimum || c0 > maximum { high = -1 }
                return
            }
            let t1 = (minimum - c0) / c1, t2 = (maximum - c0) / c1
            low = max(low, min(t1, t2)); high = min(high, max(t1, t2))
        }
        keep(u0, du, 0, 1)
        keep(d0, dd, -reach, reach)
        guard high > low else { return nil }
        if a.line == b.line {
            // A line beside itself only counts where it has come back from far enough along: the part
            // of the piece where the two places on it lie at least the shortest stretch apart.
            let gap = lines[a.line].minimum
            let c0 = a.along - b.along - u0 * b.length, c1 = a.length - du * b.length
            func part(_ minimum: Double, _ maximum: Double) -> (Double, Double) {
                guard abs(c1) > 1e-12 else { return minimum <= c0 && c0 <= maximum ? (low, high) : (1, 0) }
                let t1 = (minimum - c0) / c1, t2 = (maximum - c0) / c1
                return (max(low, min(t1, t2)), min(high, max(t1, t2)))
            }
            let ahead = part(gap, .greatestFiniteMagnitude), behind = part(-.greatestFiniteMagnitude, -gap)
            let kept = ahead.1 - ahead.0 >= behind.1 - behind.0 ? ahead : behind
            guard kept.1 > kept.0 else { return nil }
            (low, high) = kept
        }
        let from = a.along + low * a.length, to = a.along + high * a.length
        let otherFrom = b.along + (u0 + low * du) * b.length, otherTo = b.along + (u0 + high * du) * b.length
        // `d0 + t·dd` is how far right of b's way a(t) lies; b, seen from a, lies as far to a's left
        // when the two go the same way, and to its right when they go opposite ways.
        let way = du > 0 ? 1.0 : -1.0
        let beside = [SIMD2(from, way * (d0 + low * dd)), SIMD2(to, way * (d0 + high * dd))]
        return Piece(other: b.line, same: du > 0, from: from, to: to, otherFrom: otherFrom, otherTo: otherTo, beside: beside)
    }

    /// Pieces joined into the stretches one other pass runs beside this line, kept when they are
    /// long enough on both lines. A line of the same time as this one is the same movement and none
    /// of its pieces count.
    static func chain(_ pieces: [Piece], index: Int, lines: [Prepared], settings: Settings) -> [Piece] {
        let line = lines[index]
        let ordered = pieces.filter { $0.other == index || !line.overlaps(lines[$0.other]) }
            .sorted { ($0.from, $0.other, $0.otherFrom, $0.to) < ($1.from, $1.other, $1.otherFrom, $1.to) }
        var chains: [Piece] = []
        let gap = settings.reach * 2
        for piece in ordered {
            let match = chains.indices.last { index in
                let chain = chains[index]
                guard chain.other == piece.other, chain.same == piece.same, piece.from <= chain.to + gap else { return false }
                return abs(piece.otherFrom - chain.otherTo) <= settings.reach * 3 + max(0, piece.from - chain.to)
            }
            if let match {
                if piece.to > chains[match].to { chains[match].to = piece.to; chains[match].otherTo = piece.otherTo }
                chains[match].beside += piece.beside
            } else {
                chains.append(piece)
            }
        }
        return chains.filter { chain in
            chain.to - chain.from >= line.minimum && abs(chain.otherTo - chain.otherFrom) >= lines[chain.other].minimum
        }.map { chain in
            var chain = chain
            chain.beside.sort { ($0.x, $0.y) < ($1.x, $1.y) }
            return chain
        }
    }

    /// A value given at points along a line, `(s, value)` sorted by `s`, at `s`: straight between
    /// them, held past the ends; zero when none is given.
    static func interpolate(_ samples: [SIMD2<Double>], at s: Double) -> Double {
        guard let first = samples.first, let last = samples.last else { return 0 }
        if s <= first.x { return first.y }
        if s >= last.x { return last.y }
        var low = 0, high = samples.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if samples[mid].x <= s { low = mid } else { high = mid }
        }
        let a = samples[low], b = samples[high]
        return b.x > a.x ? a.y + (b.y - a.y) * (s - a.x) / (b.x - a.x) : (a.y + b.y) / 2
    }

    /// One stretch of the line and how many points to its left it is drawn there: its lane's place
    /// beside the middle of the passes running there, plus where that middle lies.
    struct Stretch: Equatable {
        var from: Double, to: Double
        /// The lane, in points left of the passes' middle; zero where no other pass runs.
        var lane: Double
        /// Where the passes' middle lies, in points to this line's left, as `(s, value)` along the
        /// stretch; empty where no other pass runs (the line's own place).
        var middle: [SIMD2<Double>] = []
        func value(at s: Double) -> Double { lane + RecallLaneLayout.interpolate(middle, at: s) }
    }

    /// The lateral offset along the line, stretch by stretch. Each pass on a shared stretch takes the
    /// lane of its time order, one spacing apart around the middle of where the passes run. Sideways
    /// is measured against the earliest pass's way, so a pass back the other way keeps to its own side.
    static func laneValues(_ index: Int, chains: [Piece], lines: [Prepared], settings: Settings) -> [Stretch] {
        let line = lines[index]
        var breaks = [0.0, line.length]
        for chain in chains { breaks += [min(chain.from, chain.to), max(chain.from, chain.to)].map { min(line.length, max(0, $0)) } }
        breaks = Array(Set(breaks)).sorted()
        var stretches: [Stretch] = []
        for (x, y) in zip(breaks, breaks.dropFirst()) where y - x > 1e-9 {
            let middle = (x + y) / 2
            // Who goes along here: this pass and every other pass beside it, each at its own time.
            var members: [(time: Double, id: String, s: Double, same: Bool, own: Bool, chain: Int?)] = [(line.time(at: middle), line.id, middle, true, true, nil)]
            for (k, chain) in chains.enumerated() where chain.from <= middle && middle <= chain.to {
                let fraction = chain.to > chain.from ? (middle - chain.from) / (chain.to - chain.from) : 0
                let s = chain.otherFrom + (chain.otherTo - chain.otherFrom) * fraction
                let other = lines[chain.other]
                if members.contains(where: { $0.id == other.id && abs($0.s - s) <= settings.reach * 2 }) { continue }
                members.append((other.time(at: s), other.id, s, chain.same, false, k))
            }
            var stretch = Stretch(from: x, to: y, lane: 0)
            if members.count > 1 {
                let beside = members.compactMap(\.chain).map { chains[$0].beside }
                // The middle of the passes here (this one at zero), where each of them was measured.
                var at = Set([x, y])
                for samples in beside { for sample in samples where sample.x > x && sample.x < y { at.insert(sample.x) } }
                stretch.middle = at.sorted().map { s in
                    SIMD2(s, beside.reduce(0) { $0 + interpolate($1, at: s) } / Double(members.count))
                }
                members.sort { ($0.time, $0.id, $0.s) < ($1.time, $1.id, $1.s) }
                let rank = members.firstIndex { $0.own } ?? 0
                let sign = members[0].own || members[0].same ? 1.0 : -1.0
                stretch.lane = sign * (Double(rank) - Double(members.count - 1) / 2) * settings.spacing
            }
            if var last = stretches.last, last.lane == stretch.lane, last.middle.isEmpty, stretch.middle.isEmpty {
                last.to = y; stretches[stretches.count - 1] = last
            } else {
                stretches.append(stretch)
            }
        }
        return stretches
    }

    // MARK: - Drawing the lanes

    /// The offset at `s`: each stretch's value, eased into the next over the transition (or half the
    /// shorter stretch, if that is shorter).
    static func offset(at s: Double, in stretches: [Stretch], transition: Double) -> Double {
        guard let k = stretches.firstIndex(where: { s <= $0.to }) ?? stretches.indices.last else { return 0 }
        let here = stretches[k]
        func half(_ a: Stretch, _ b: Stretch) -> Double { min(transition / 2, (a.to - a.from) / 2, (b.to - b.from) / 2) }
        func ease(_ t: Double) -> Double { let c = min(1, max(0, t)); return c * c * (3 - 2 * c) }
        func blend(_ a: Stretch, _ b: Stretch, _ t: Double) -> Double {
            let e = ease(t), u = a.value(at: s), v = b.value(at: s)
            return u + (v - u) * e
        }
        if k > 0 {
            let before = stretches[k - 1], h = half(before, here)
            if h > 0, s < here.from + h { return blend(before, here, (s - (here.from - h)) / (2 * h)) }
        }
        if k + 1 < stretches.count {
            let after = stretches[k + 1], h = half(here, after)
            if h > 0, s > here.to - h { return blend(here, after, (s - (here.to - h)) / (2 * h)) }
        }
        return here.value(at: s)
    }

    static let easeSteps = 4

    private static func draw(_ line: Prepared, values: [Stretch], unit: Double, settings: Settings) -> [GeoCoordinate] {
        // Where the line is drawn: its own points, and a few along each ease between two lanes.
        var samples = line.along.indices.map { (s: line.along[$0], vertex: Optional($0)) }
        for (before, after) in zip(values, values.dropFirst()) where abs(before.value(at: after.from) - after.value(at: after.from)) > 1e-6 {
            let h = min(settings.transition / 2, (before.to - before.from) / 2, (after.to - after.from) / 2)
            guard h > 0 else { continue }
            for step in 0...easeSteps {
                samples.append((after.from - h + 2 * h * Double(step) / Double(easeSteps), nil))
            }
        }
        samples.sort { ($0.s, $0.vertex ?? -1) < ($1.s, $1.vertex ?? -1) }
        let normals = segmentNormals(line.points)
        var drawn: [GeoCoordinate] = []
        var segment = 0
        for sample in samples {
            let value = offset(at: sample.s, in: values, transition: settings.transition)
            if let vertex = sample.vertex {
                guard abs(value) > 1e-9 else { drawn.append(line.geometry[vertex]); continue }
                let point = line.points[vertex] + vertexNormal(vertex, normals) * value
                if let coordinate = coordinate(point, unit: unit) { drawn.append(coordinate) }
                continue
            }
            while segment + 1 < line.along.count - 1, line.along[segment + 1] < sample.s { segment += 1 }
            let a = line.along[segment], b = line.along[min(segment + 1, line.along.count - 1)]
            let t = b > a ? min(1, max(0, (sample.s - a) / (b - a))) : 0
            let base = line.points[segment] + (line.points[min(segment + 1, line.points.count - 1)] - line.points[segment]) * t
            if let coordinate = coordinate(base + normals[min(segment, normals.count - 1)] * value, unit: unit) { drawn.append(coordinate) }
        }
        return drawn
    }

    /// Each segment's unit normal (its left, as the screen's y grows downward).
    private static func segmentNormals(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        zip(points, points.dropFirst()).map { a, b in
            let d = b - a, length = (d.x * d.x + d.y * d.y).squareRoot()
            return length > 0 ? SIMD2(d.y / length, -d.x / length) : SIMD2(0, 0)
        }
    }

    /// The normal at a point: the mitre of the segments on either side, kept to twice the width at
    /// a sharp corner.
    private static func vertexNormal(_ vertex: Int, _ normals: [SIMD2<Double>]) -> SIMD2<Double> {
        guard !normals.isEmpty else { return .zero }
        if vertex == 0 { return normals[0] }
        if vertex >= normals.count { return normals[normals.count - 1] }
        let a = normals[vertex - 1], b = normals[vertex]
        let sum = a + b, length = (sum.x * sum.x + sum.y * sum.y).squareRoot()
        guard length > 0.2 else { return b }
        let mitre = sum / length
        let cosine = mitre.x * a.x + mitre.y * a.y
        return mitre / max(0.5, cosine)
    }

    private static func coordinate(_ point: SIMD2<Double>, unit: Double) -> GeoCoordinate? {
        let x = point.x * unit, y = point.y * unit
        guard y > 0, y < 1 else { return nil }
        let wrapped = x - x.rounded(.down)
        let latitude = atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi
        return try? GeoCoordinate(latitude: latitude, longitude: min(180, max(-180, wrapped * 360 - 180)))
    }
}
