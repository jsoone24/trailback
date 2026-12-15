import Foundation

/// Where a map stands a photo whose place was estimated between two readings: on the line the map
/// draws between those readings (a road or path the move was matched to, a train ride), at the share
/// of that line's length its time gives, rather than on the straight line between them, which can
/// cross a block, a building or the water the traveller went around.
///
/// Only what the map stands is changed: the estimate kept for the route and every stored position stay
/// as they are, so a drawn line never pulls the estimate it was drawn through. Where no drawn line runs
/// from one reading to the other within the time between them, a walking path between the readings
/// stands the photos when the stored footways and streets give one that fits their time (`walkLines`);
/// where they give none, or one that does not, a photo the straight line would put off every way open on
/// foot stands at the nearer reading (`misfit`); otherwise the straight estimate stays (`PhotoFixFusion.following`),
/// as it does for photos taken at one stop.
public enum RecallEstimateOnLine {
    /// A drawn line over a stretch of time. A line is taken to be travelled at an even pace from its
    /// start to its end, so a moment within it stands at the matching share of its length.
    public struct Line: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public let geometry: [GeoCoordinate]
        public init(start: Date, end: Date, geometry: [GeoCoordinate]) {
            self.start = start; self.end = end; self.geometry = geometry
        }

        /// One line for each drawn part of a route, its time shared out by the parts' lengths, so a
        /// stretch the map leaves undrawn carries no photo.
        public static func parts(_ parts: [[GeoCoordinate]], start: Date, end: Date) -> [Line] {
            let drawn = parts.filter { $0.count >= 2 }
            let lengths = drawn.map(length)
            let total = lengths.reduce(0, +)
            guard end > start, total > 0 else { return [] }
            let span = end.timeIntervalSince(start)
            var done = 0.0
            return zip(drawn, lengths).map { geometry, meters in
                defer { done += meters }
                return Line(start: start.addingTimeInterval(span * done / total),
                            end: start.addingTimeInterval(span * (done + meters) / total), geometry: geometry)
            }
        }
    }

    /// How far a reading may lie from the drawn line and still be one of its ends. A drawn route that
    /// starts farther from its photo than this is joined to it by a separate link (`RecallConnectorBuilder`).
    static let endToleranceMeters = 100.0
    /// A drawn way longer than this many times the straight distance (plus a little) belongs to
    /// another move than the one between the two readings.
    static let maximumDetour = 5.0
    static let detourSlackMeters = 200.0
    /// Lines are read this far either side of the two readings' times, for clocks a little apart.
    static let windowSlack: TimeInterval = 60

    /// A drawn flight line over a stretch of time (its parts as the map draws them).
    public struct Flight: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public let parts: [[GeoCoordinate]]
        public init(start: Date, end: Date, parts: [[GeoCoordinate]]) {
            self.start = start; self.end = end; self.parts = parts
        }
    }

    /// `estimates` with each photo taken in the air (`flown`, by its time) moved onto the flight line the
    /// map draws over that time, at the point of the line nearest its estimate. The estimate is worked
    /// out on the great circle between the readings around it, while the drawn line leaves and reaches
    /// the airports and bends through the readings taken aboard: without this the pin stands beside the
    /// line it was taken on. A photo no drawn flight covers keeps its estimate.
    public static func onFlights(_ estimates: [UUID: GeoCoordinate], flown: [UUID: Date], flights: [Flight]) -> [UUID: GeoCoordinate] {
        guard !flown.isEmpty, !flights.isEmpty else { return estimates }
        var result = estimates
        for (id, time) in flown {
            guard let estimate = estimates[id],
                  let flight = flights.filter({ $0.start <= time && time <= $0.end }).min(by: { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) }),
                  let nearest = nearest(to: estimate, on: flight.parts) else { continue }
            result[id] = nearest
        }
        return result
    }

    /// The point of the drawn `parts` nearest `coordinate`, measured on a plane around it.
    static func nearest(to coordinate: GeoCoordinate, on parts: [[GeoCoordinate]]) -> GeoCoordinate? {
        let plane = LocalPlane(origin: coordinate)
        var best: (distance: Double, x: Double, y: Double)?
        for part in parts {
            let points = part.map(plane.point)
            if points.count == 1, let only = points.first {
                let d = only.x * only.x + only.y * only.y
                if best == nil || d < best!.distance { best = (d, only.x, only.y) }
            }
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
                let t = length > 0 ? min(1, max(0, -(a.x * dx + a.y * dy) / length)) : 0
                let x = a.x + t * dx, y = a.y + t * dy, d = x * x + y * y
                if best == nil || d < best!.distance { best = (d, x, y) }
            }
        }
        return best.flatMap { plane.coordinate(x: $0.x, y: $0.y) }
    }

    /// `placements` as `PhotoFixFusion.following` stands them, each estimate between two readings
    /// moved onto the drawn line between those readings where there is one, else onto the walking path
    /// found between them (`walks`, `walkLines`): a drawn line over part of that time that does not run
    /// from one reading to the other does not keep the photo off the path that does.
    /// Where no drawn line or fitting walk joins two readings (`misfits`, by
    /// their pair, which of the straight line's points lie off every way open on foot): an estimate the
    /// straight line puts off every way (across water) stands at the nearer reading instead (`atNearerReading`).
    public static func placing(_ placements: [UUID: PhotoFixFusion.Placement], moved: [UUID: GeoCoordinate],
        along lines: [Line], walks: [Line] = [], misfits: [WalkPair: [Bool]] = [:]) -> [UUID: GeoCoordinate] {
        var result = PhotoFixFusion.following(placements, moved: moved)
        let drawn = Lines(lines), walked = Lines(walks)
        guard !drawn.usable.isEmpty || !walked.usable.isEmpty else {
            return atNearerReading(result, placements: placements, moved: moved, misfits: misfits, stood: [])
        }
        // Each estimate is stood on its line by itself, from lines that are only read: runs of them side by
        // side, put back by photo, which no order changes.
        let entries = Array(placements)
        let run = max(256, entries.count / (RoutingTuning.workers * 4) + 1)
        let runs = stride(from: 0, to: entries.count, by: run).map { $0..<min($0 + run, entries.count) }
        let found = ParallelWork.mapInOrder(runs) { range -> [(UUID, GeoCoordinate)] in
            range.compactMap { index in
                let (id, placement) = entries[index]
                return (drawn.standing(placement, moved: moved) ?? walked.standing(placement, moved: moved)).map { (id, $0) }
            }
        }
        var stood = Set<UUID>()
        for (id, point) in found.joined() { result[id] = point; stood.insert(id) }
        return atNearerReading(result, placements: placements, moved: moved, misfits: misfits, stood: stood)
    }

    /// Lines ready to stand estimates on (`standing`): the usable ones in time order.
    struct Lines {
        let usable: [Line]
        let starts: [Date]
        let longest: TimeInterval
        init(_ lines: [Line]) {
            usable = lines.filter { $0.end > $0.start && $0.geometry.count >= 2 }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            starts = usable.map(\.start)
            longest = usable.map { $0.end.timeIntervalSince($0.start) }.max() ?? 0
        }
        func standing(_ placement: PhotoFixFusion.Placement, moved: [UUID: GeoCoordinate]) -> GeoCoordinate? {
            usable.isEmpty ? nil : RecallEstimateOnLine.standing(placement, moved: moved, usable: usable, starts: starts, longest: longest)
        }
    }

    /// How far from every way open on foot a point of the straight line between two readings lies before
    /// it is taken for ground nobody walked (water, a closed yard): farther than the middle of a city block.
    public static let offWayMeters = 75.0
    /// How far apart the points of the straight line between two readings are judged (`groundPoints`).
    static let groundSpacingMeters = 25.0

    /// The points of the straight line between the readings of `pair` whose ground is judged, from its
    /// first reading to its second, evenly spaced: the n-th of them stands at the share n / (count - 1).
    public static func groundPoints(_ pair: WalkPair) -> [GeoCoordinate] {
        let count = max(2, Int((GeoMath.distance(pair.from, pair.to) / groundSpacingMeters).rounded(.up)) + 1)
        return (0..<count).map { GeoMath.interpolate(pair.from, pair.to, fraction: Double($0) / Double(count - 1)) ?? pair.from }
    }

    /// `result` with each estimate no line stood (`stood`) whose readings no walking path joins, or only one
    /// their time does not fit (`misfits`, which of `groundPoints` lie off every way open on foot), and that
    /// the straight line puts off every way moved to the nearer of its two readings by time: the readings
    /// are on the ground the ways run over, the straight line between them is not, and no photo is drawn
    /// where nobody walked. One the straight line puts on a street keeps its estimate (a ride between them).
    static func atNearerReading(_ result: [UUID: GeoCoordinate], placements: [UUID: PhotoFixFusion.Placement], moved: [UUID: GeoCoordinate],
        misfits: [WalkPair: [Bool]], stood: Set<UUID>) -> [UUID: GeoCoordinate] {
        guard !misfits.isEmpty else { return result }
        var result = result
        for (id, placement) in placements where !stood.contains(id) && !placement.onFlightPath {
            guard let from = placement.from, let to = placement.to, result[id] != nil, placement.fraction.isFinite else { continue }
            let a = moved[from.id] ?? from.coordinate, b = moved[to.id] ?? to.coordinate
            guard let offWays = misfits[WalkPair(from: a, to: b, start: from.time, end: to.time)], offWays.count >= 2 else { continue }
            let index = Int((min(1, max(0, placement.fraction)) * Double(offWays.count - 1)).rounded())
            guard offWays[index] else { continue }
            result[id] = placement.fraction < 0.5 ? a : b
        }
        return result
    }

    /// Where `placement` stands on the drawn `usable` lines (sorted by start, `starts` their starts,
    /// `longest` the longest one's time), or nil where it keeps its straight estimate.
    static func standing(_ placement: PhotoFixFusion.Placement, moved: [UUID: GeoCoordinate], usable: [Line],
        starts: [Date], longest: TimeInterval) -> GeoCoordinate? {
        // A photo taken in the air stands on the flight line, which none of these follows (a drawn
        // flight is a link, not one of them); where the map draws another way over the hop (one the
        // owner saved, a train ride), it stands on that.
        guard let from = placement.from, let to = placement.to, to.time > from.time else { return nil }
        let a = moved[from.id] ?? from.coordinate, b = moved[to.id] ?? to.coordinate
        let window = DateInterval(start: from.time.addingTimeInterval(-windowSlack), end: to.time.addingTimeInterval(windowSlack))
        let first = lowerBound(starts, window.start.addingTimeInterval(-longest)), last = lowerBound(starts, window.end)
        guard first < last else { return nil }
        // The drawn lines within the time between the readings, in time order; of two that overlap
        // (two guesses for one move) the first.
        var pieces: [[GeoCoordinate]] = []
        var previousEnd: Date?
        for line in usable[first..<last] where line.end > window.start {
            if let previousEnd, line.start < previousEnd.addingTimeInterval(-windowSlack) { continue }
            guard let piece = clipped(line, to: window) else { continue }
            pieces.append(piece)
            previousEnd = line.end
        }
        guard !pieces.isEmpty, let point = point(from: a, to: b, fraction: placement.fraction, pieces: pieces) else { return nil }
        return point
    }

    /// The part of `line` travelled within `window`, at its even pace.
    static func clipped(_ line: Line, to window: DateInterval) -> [GeoCoordinate]? {
        let span = line.end.timeIntervalSince(line.start)
        guard span > 0 else { return nil }
        let from = max(0, window.start.timeIntervalSince(line.start) / span), to = min(1, window.end.timeIntervalSince(line.start) / span)
        guard to > from else { return nil }
        if from == 0, to == 1 { return line.geometry }
        let total = length(line.geometry)
        guard total > 0 else { return nil }
        let begin = from * total, finish = to * total
        var result: [GeoCoordinate] = []
        var walked = 0.0
        for (a, b) in zip(line.geometry, line.geometry.dropFirst()) {
            let meters = GeoMath.distance(a, b)
            let next = walked + meters
            if next >= begin, walked <= finish, meters > 0 {
                if result.isEmpty { result.append(GeoMath.interpolate(a, b, fraction: max(0, (begin - walked) / meters)) ?? a) }
                if next <= finish { result.append(b) }
                else { result.append(GeoMath.interpolate(a, b, fraction: (finish - walked) / meters) ?? b); break }
            }
            walked = next
        }
        return result.count >= 2 ? result : nil
    }

    /// The point `fraction` of the way along the drawn `pieces` from where `a` lies on them to where
    /// `b` lies on them, or nil when the readings are one stop, either lies off the pieces, the way
    /// between them is no move between the two, or the point falls between two pieces (where no line is drawn).
    static func point(from a: GeoCoordinate, to b: GeoCoordinate, fraction: Double, pieces: [[GeoCoordinate]]) -> GeoCoordinate? {
        let straight = GeoMath.distance(a, b)
        guard straight > endToleranceMeters, fraction.isFinite else { return nil }
        let plane = LocalPlane(origin: a)
        // One path through the pieces; `bridge[i]` marks the step into point i as a join between pieces.
        var points: [(x: Double, y: Double)] = [], bridge: [Bool] = []
        for piece in pieces {
            for (index, coordinate) in piece.enumerated() {
                points.append(plane.point(coordinate)); bridge.append(index == 0 && !points.dropLast().isEmpty)
            }
        }
        guard points.count >= 2 else { return nil }
        var along = [0.0]
        for index in 1..<points.count { along.append(along[index - 1] + hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y)) }
        guard let start = nearest(plane.point(a), points, along, after: 0), start.distance <= endToleranceMeters,
              let end = nearest(plane.point(b), points, along, after: start.position), end.distance <= endToleranceMeters else { return nil }
        let length = end.position - start.position
        guard length > 0, length <= maximumDetour * straight + detourSlackMeters else { return nil }
        let target = start.position + min(1, max(0, fraction)) * length
        for index in 1..<points.count where along[index] >= target {
            guard !bridge[index] else { return nil }
            let span = along[index] - along[index - 1]
            let share = span > 0 ? (target - along[index - 1]) / span : 0
            return plane.coordinate(x: points[index - 1].x + (points[index].x - points[index - 1].x) * share,
                                    y: points[index - 1].y + (points[index].y - points[index - 1].y) * share)
        }
        return nil
    }

    // MARK: Walking paths between two readings

    /// Two readings around photos without a position of their own that no drawn line joins: the walking
    /// path between them (`walkLines`) stands those photos where the straight line between the readings
    /// would cross a pond, a block or a bay the traveller walked around.
    public struct WalkPair: Hashable, Sendable {
        public let from: GeoCoordinate
        public let to: GeoCoordinate
        public let start: Date
        public let end: Date
        public init(from: GeoCoordinate, to: GeoCoordinate, start: Date, end: Date) {
            self.from = from; self.to = to; self.start = start; self.end = end
        }
    }

    /// Readings farther apart in time or place than these were not one walk (`PhotoFixFusion.timePlacements`
    /// makes no estimate between them either).
    static let walkPairSeconds: TimeInterval = 30 * 60
    static let walkPairMeters = 3_000.0
    /// Faster than a brisk walk: between such readings the traveller rode, and no walking path speaks for them.
    public static let walkMetersPerSecond = 2.0
    /// The most walking paths looked for in one trip: each is a search of its own.
    public static let mostWalkPairs = 400

    /// The pairs of readings whose estimates (`placements`, readings moved by a drawn road at `moved`) no
    /// drawn `lines` stand: readings no more than half an hour and 3 km apart, farther apart than the
    /// ends of a line may lie, at no more than walking pace, and over no stretch of time in `water` (a
    /// crossing by boat: its photos keep their straight estimate). A photo taken in the air has none.
    public static func walkPairs(_ placements: [UUID: PhotoFixFusion.Placement], moved: [UUID: GeoCoordinate],
        along lines: [Line], water: [DateInterval] = []) -> [WalkPair] {
        let drawn = Lines(lines)
        var seen = Set<WalkPair>(), result: [WalkPair] = []
        for placement in placements.values.sorted(by: { ($0.from?.time ?? .distantPast) < ($1.from?.time ?? .distantPast) }) {
            guard !placement.onFlightPath, let from = placement.from, let to = placement.to, to.time > from.time else { continue }
            let a = moved[from.id] ?? from.coordinate, b = moved[to.id] ?? to.coordinate
            let seconds = to.time.timeIntervalSince(from.time), meters = GeoMath.distance(a, b)
            let pair = WalkPair(from: a, to: b, start: from.time, end: to.time)
            guard !seen.contains(pair), seconds <= walkPairSeconds, meters > endToleranceMeters, meters <= walkPairMeters,
                  meters / seconds <= walkMetersPerSecond,
                  !water.contains(where: { $0.start < to.time && $0.end > from.time }),
                  drawn.standing(placement, moved: moved) == nil else { continue }
            seen.insert(pair); result.append(pair)
        }
        return result
    }

    /// The line a walking `path` between the readings of `pair` gives its photos, or nil when the path
    /// cannot have been walked in the time between them, or wanders too far to be the way between them.
    public static func walkLine(_ pair: WalkPair, path: [GeoCoordinate]) -> Line? {
        let seconds = pair.end.timeIntervalSince(pair.start), meters = length(path)
        guard path.count >= 2, seconds > 0, meters > 0, meters / seconds <= walkMetersPerSecond,
              meters <= maximumDetour * GeoMath.distance(pair.from, pair.to) + detourSlackMeters else { return nil }
        return Line(start: pair.start, end: pair.end, geometry: path)
    }

    /// What was looked for between the readings of a pair: the walking path found (nil where none was), and
    /// which of `groundPoints` lie off every way open on foot (`offWays`; empty where the ground was not judged:
    /// no area of streets holds both readings, or a reading itself lies off every way).
    public struct WalkSearch: Hashable, Sendable {
        public let path: [GeoCoordinate]?
        public let offWays: [Bool]
        public init(path: [GeoCoordinate]?, offWays: [Bool] = []) {
            self.path = path; self.offWays = offWays
        }
    }

    /// Which points of the straight line between the readings of `pair` lie off every way open on foot,
    /// when no path joins them or the one that does is no line for their photos (`walkLine` refuses it), and
    /// some point of that line does: the ground the straight estimates must not be drawn on (`placing`).
    public static func misfit(_ pair: WalkPair, search: WalkSearch) -> [Bool]? {
        guard search.path.map({ walkLine(pair, path: $0) == nil }) ?? true,
              search.offWays.count >= 2, search.offWays.contains(true) else { return nil }
        return search.offWays
    }

    /// The walking paths `router` finds between the readings of each pair (`walkPairs`, at most
    /// `mostWalkPairs`), as lines their photos stand on. Only a path along the stored footways and streets
    /// counts: a pair no path joins, or one that leaves an end far off every path, keeps the straight
    /// estimate.
    public static func walkLines(_ pairs: [WalkPair], router: any RecallRouteLegRouting) async -> [Line] {
        var result: [Line] = []
        for pair in pairs.prefix(mostWalkPairs) {
            if Task.isCancelled { break }
            guard let leg = try? await router.leg(from: pair.from, to: pair.to, mode: .walking), leg.basis == .roads,
                  leg.offRoadStart != true, leg.offRoadEnd != true, let line = walkLine(pair, path: leg.geometry) else { continue }
            result.append(line)
        }
        return result
    }

    /// The point of the path nearest `point` at or beyond `after` metres along it, the earliest of equals.
    private static func nearest(_ point: (x: Double, y: Double), _ points: [(x: Double, y: Double)], _ along: [Double],
        after: Double) -> (position: Double, distance: Double)? {
        var best: (position: Double, distance: Double)?
        for index in 1..<points.count where along[index] >= after {
            let p = points[index - 1], q = points[index]
            let dx = q.x - p.x, dy = q.y - p.y, squared = dx * dx + dy * dy
            var share = squared > 0 ? min(1, max(0, ((point.x - p.x) * dx + (point.y - p.y) * dy) / squared)) : 0
            var position = along[index - 1] + share * (along[index] - along[index - 1])
            if position < after {
                position = after
                share = along[index] > along[index - 1] ? (after - along[index - 1]) / (along[index] - along[index - 1]) : 0
            }
            let distance = hypot(p.x + dx * share - point.x, p.y + dy * share - point.y)
            if best.map({ distance < $0.distance - 0.01 }) ?? true { best = (position, distance) }
        }
        return best
    }

    private static func length(_ geometry: [GeoCoordinate]) -> Double {
        zip(geometry, geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
    }

    private static func lowerBound(_ dates: [Date], _ date: Date) -> Int {
        var low = 0, high = dates.count
        while low < high {
            let middle = (low + high) / 2
            if dates[middle] < date { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Metres east and north of an origin: exact enough for the few kilometres between two readings,
    /// and the longitude is read the short way round, so a move across the antimeridian stays whole.
    private struct LocalPlane {
        let origin: GeoCoordinate
        let metresPerDegreeLatitude = 111_320.0
        var metresPerDegreeLongitude: Double { max(1, metresPerDegreeLatitude * cos(origin.latitude * .pi / 180)) }
        func point(_ coordinate: GeoCoordinate) -> (x: Double, y: Double) {
            var longitude = coordinate.longitude - origin.longitude
            while longitude > 180 { longitude -= 360 }
            while longitude < -180 { longitude += 360 }
            return (longitude * metresPerDegreeLongitude, (coordinate.latitude - origin.latitude) * metresPerDegreeLatitude)
        }
        func coordinate(x: Double, y: Double) -> GeoCoordinate? {
            var longitude = origin.longitude + x / metresPerDegreeLongitude
            while longitude > 180 { longitude -= 360 }
            while longitude < -180 { longitude += 360 }
            return try? GeoCoordinate(latitude: min(90, max(-90, origin.latitude + y / metresPerDegreeLatitude)), longitude: longitude)
        }
    }
}
