import Foundation

/// Whether a hop was travelled on the water: most of its positions lie far from every street and path
/// in the downloaded all-street map data, and a photo of it shows water. Such a hop is a boat (a ferry,
/// a harbour cruise), not a drive that the saved roads could follow. The same rule holds in
/// every region; it needs only the map areas the trip already downloaded and the local model's scenes.
public enum RecallWaterHops {
    /// A position at least this far from every street and path is off the land network.
    public static let offStreetMeters = 100.0
    /// Distances beyond this are not needed exactly: a position this far from every street is far.
    public static let searchMeters = 2_000.0

    /// At least half of the hop's photo scenes show water: only then are its positions measured
    /// against the streets, which needs the map areas read. A walk along a quay shows some water.
    public static func mostlyWater(_ scenes: [String]) -> Bool {
        let water = scenes.filter { $0 == "water" }.count
        return water > 0 && water * 2 >= scenes.count
    }

    /// The hop is on the water: most of its photos show water, and of its positions with a known
    /// distance to the streets (nil where no downloaded all-street area covers it), at least two and
    /// more than half lie off the streets.
    public static func onWater(streetMeters: [Double?], scenes: [String]) -> Bool {
        guard mostlyWater(scenes) else { return false }
        let known = streetMeters.compactMap { $0 }
        let off = known.filter { $0 > offStreetMeters }.count
        return off >= 2 && off * 2 > known.count
    }

    // MARK: Crossings

    /// A straight stretch at least this long off every street and path, between two positions taken
    /// minutes apart, is open water: nobody walks or drives it.
    public static let crossingMeters = 300.0
    /// Spacing of the positions measured along the line between two positions.
    public static let sampleMeters = 100.0
    /// Faster than this between two positions is no boat (most ferries run at 15 to 25 knots).
    public static let boatMetersPerSecond = 16.0
    /// Legs shorter than this say nothing of the water; along a mapped crossing, photos taken every
    /// half minute on board are this far apart.
    public static let shortestLegMeters = 100.0
    /// A position this far beside a mapped ferry crossing may still be on board: the way is drawn
    /// straight between the piers, and a boat swings wide with the current.
    public static let ferryBesideMeters = 450.0
    static let joinSeconds: TimeInterval = 5 * 60

    /// Two positions of the trip in time order, with nothing recorded between them.
    public struct Leg: Equatable, Sendable {
        public let start: Date, end: Date
        public let from: GeoCoordinate, to: GeoCoordinate
        public init(start: Date, end: Date, from: GeoCoordinate, to: GeoCoordinate) {
            self.start = start; self.end = end; self.from = from; self.to = to
        }
    }

    /// The positions measured along a leg: both ends and one about every `sampleMeters` between.
    public static func samples(_ leg: Leg) -> [GeoCoordinate] {
        let steps = min(200, Int((GeoMath.distance(leg.from, leg.to) / sampleMeters).rounded(.up)))
        guard steps >= 1 else { return [leg.from] }
        return (0...steps).compactMap { GeoMath.interpolate(leg.from, leg.to, fraction: Double($0) / Double(steps)) }
    }

    /// The leg runs over water: at least half of the line is measured, an unbroken `crossingMeters` of
    /// it lies off every street and path, one of its two ends does too (a photo taken on the water),
    /// and it is faster than a walk (at a walk's pace off the streets is a pier, a beach or a
    /// breakwater). A coastal road photographed from the car has both ends on the road; a bridge is a
    /// street. A leg along a mapped ferry crossing is water at any pace unless the streets measured
    /// hold it the whole way (a quay or a riverside road beside a water-bus line). `streetMeters` is
    /// nil where no downloaded all-street area measures a position.
    public static func isWater(_ leg: Leg, streetMeters: (GeoCoordinate) -> Double?, ferryLines: [[GeoCoordinate]] = []) -> Bool {
        reading(leg, streetMeters: streetMeters, ferryLines: ferryLines) == .water
    }

    /// What a leg says of the water: over it, not over it, or nothing (too short, no time between its
    /// ends, faster than a boat as a jittery reading is, too little of it measured, or off the streets
    /// at a walk's pace). Only a measured leg on the streets is not over the water.
    enum Reading: Equatable { case water, notWater, unsure }

    static func reading(_ leg: Leg, streetMeters: (GeoCoordinate) -> Double?, ferryLines: [[GeoCoordinate]]) -> Reading {
        let seconds = leg.end.timeIntervalSince(leg.start)
        let meters = GeoMath.distance(leg.from, leg.to)
        guard seconds > 0, meters >= shortestLegMeters, meters / seconds <= boatMetersPerSecond else { return .unsure }
        let measured = samples(leg).map(streetMeters)
        let known = measured.compactMap { $0 }
        if ferryLines.contains(where: { follows(leg, $0) }) {
            let onStreets = known.count * 2 >= measured.count && known.allSatisfy { $0 <= offStreetMeters }
            return onStreets ? .notWater : .water
        }
        // Shorter than a crossing off a mapped line, or mostly unmeasured: a deck hop or no area read.
        guard meters >= crossingMeters, known.count * 2 >= measured.count else { return .unsure }
        guard (measured.first ?? nil).map({ $0 > offStreetMeters }) == true || (measured.last ?? nil).map({ $0 > offStreetMeters }) == true
        else { return .notWater }
        let spacing = meters / Double(max(1, measured.count - 1))
        var run = 0, longest = 0
        for value in measured {
            if let value, value > offStreetMeters { run += 1; longest = max(longest, run) } else { run = 0 }
        }
        guard Double(max(0, longest - 1)) * spacing >= crossingMeters - spacing / 2 else { return .notWater }
        return meters / seconds > RecallOnlineRoadPlan.walkingMetersPerSecond ? .water : .unsure
    }

    /// The leg goes along a mapped ferry crossing (`line`, its way from pier to pier): both ends and the
    /// middle lie beside it, and the leg advances along it by most of its own length. A walk on the
    /// quay beside a pier runs across the crossing, not along it.
    public static func follows(_ leg: Leg, _ line: [GeoCoordinate]) -> Bool {
        guard line.count >= 2, let middle = GeoMath.interpolate(leg.from, leg.to, fraction: 0.5) else { return false }
        let origin = line[0]
        let metersPerDegreeLatitude = 111_320.0
        let metersPerDegreeLongitude = max(1_000, metersPerDegreeLatitude * cos(origin.latitude * .pi / 180))
        func local(_ c: GeoCoordinate) -> (x: Double, y: Double) {
            ((c.longitude - origin.longitude) * metersPerDegreeLongitude, (c.latitude - origin.latitude) * metersPerDegreeLatitude)
        }
        let points = line.map(local)
        var lengths = [0.0]
        for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths[lengths.count - 1] + hypot(b.x - a.x, b.y - a.y)) }
        /// How far along the line the nearest place to `c` is, and how far beside it `c` lies.
        func project(_ c: GeoCoordinate) -> (along: Double, beside: Double) {
            let p = local(c)
            var best = (along: 0.0, beside: Double.infinity)
            for index in 0..<(points.count - 1) {
                let a = points[index], b = points[index + 1]
                let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
                let t = length > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length)) : 0
                let beside = hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
                if beside < best.beside { best = (lengths[index] + t * sqrt(length), beside) }
            }
            return best
        }
        let from = project(leg.from), to = project(leg.to), centre = project(middle)
        guard max(from.beside, to.beside, centre.beside) <= ferryBesideMeters else { return false }
        let advance = abs(to.along - from.along)
        return advance >= shortestLegMeters * 0.8 && advance >= 0.6 * GeoMath.distance(leg.from, leg.to)
    }

    /// The version of the rules below: a trip's kept crossings are judged again when it changes.
    public static let rules = 4
    /// The time a dropped step (too short to be a leg) may leave between a crossing and the step beside it.
    static let edgeGapSeconds: TimeInterval = 30

    /// The times the trip spent on the water: runs of legs over water, one after another. Every hop
    /// inside one is a boat whatever its pace, because a crossing's time includes boarding and the
    /// wait at the pier. A measured leg on the streets (a taxi between two boats) ends a run; one that
    /// says nothing (a short deck hop, an unmeasured or jittery leg, or off the streets at a walk's pace)
    /// neither ends nor extends it.
    /// `width` above 1 reads the legs side by side, for a `streetMeters` that may be asked from several
    /// threads at once (one that only reads); the crossings are the same at every width.
    public static func crossings(_ legs: [Leg], streetMeters: (GeoCoordinate) -> Double?, ferryLines: [[GeoCoordinate]] = [],
                                 width: Int = 1) -> [DateInterval] {
        let sorted = legs.sorted(by: { $0.start < $1.start })
        func inTurn() -> [Reading] { sorted.map { reading($0, streetMeters: streetMeters, ferryLines: ferryLines) } }
        let readings = width <= 1 ? inTurn() : ((try? ParallelWork.orderedMap(sorted, width: width, observesTask: false) {
            reading($0, streetMeters: streetMeters, ferryLines: ferryLines)
        }) ?? inTurn())
        var result: [DateInterval] = [], broken = true
        for (leg, read) in zip(sorted, readings) {
            switch read {
            case .unsure: continue
            case .notWater: broken = true
            case .water:
                // Legs a few minutes apart are one crossing: the short steps between are the same boat.
                if !broken, let last = result.last, last.end.addingTimeInterval(joinSeconds) >= leg.start {
                    result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, leg.end))
                } else {
                    result.append(DateInterval(start: leg.start, end: leg.end))
                }
                broken = false
            }
        }
        // The boat pulling out and coming in: short steps that say nothing and run straight into a
        // crossing's first leg or out of its last one (a step under `shortestLegMeters` between them is
        // not a leg, hence `edgeGapSeconds`), within a few minutes of it, are the same boat.
        // A step measured on the streets the whole way is a walk to or from the pier, never the boat.
        func short(_ index: Int) -> Bool {
            let leg = sorted[index]
            guard readings[index] == .unsure, GeoMath.distance(leg.from, leg.to) < crossingMeters else { return false }
            let measured = samples(leg).map(streetMeters), known = measured.compactMap { $0 }
            return !(known.count * 2 >= measured.count && known.allSatisfy { $0 <= offStreetMeters })
        }
        return result.map { crossing in
            var start = crossing.start, end = crossing.end
            if var index = sorted.firstIndex(where: { $0.start == crossing.start }) {
                while index > 0, short(index - 1), sorted[index - 1].end >= sorted[index].start.addingTimeInterval(-edgeGapSeconds),
                      crossing.start.timeIntervalSince(sorted[index - 1].start) <= joinSeconds {
                    index -= 1; start = sorted[index].start
                }
            }
            if var index = sorted.lastIndex(where: { $0.end == crossing.end }) {
                while index + 1 < sorted.count, short(index + 1), sorted[index + 1].start <= sorted[index].end.addingTimeInterval(edgeGapSeconds),
                      sorted[index + 1].end.timeIntervalSince(crossing.end) <= joinSeconds {
                    index += 1; end = sorted[index].end
                }
            }
            return DateInterval(start: start, end: max(start, end))
        }
    }

    /// A hop from `start` to `end` is part of a crossing: at least half of its time lies inside one.
    public static func isCrossing(start: Date, end: Date, in crossings: [DateInterval]) -> Bool {
        let length = max(1, end.timeIntervalSince(start))
        let hop = DateInterval(start: start, end: max(start, end))
        return crossings.contains { ($0.intersection(with: hop)?.duration ?? -1) >= length / 2 || ($0.contains(start) && $0.contains(end)) }
    }

    /// The streets and paths of one area in a grid, so a position's distance to them reads a few cells
    /// instead of every way. Distances beyond `reachMeters` are reported as `reachMeters`.
    public struct StreetIndex: Sendable {
        public static let reachMeters = 400.0
        private static let cellDegrees = 0.004
        private var cells: [Int64: [(GeoCoordinate, GeoCoordinate)]] = [:]
        private static func key(_ row: Int, _ column: Int) -> Int64 { Int64(row) << 32 | Int64(UInt32(bitPattern: Int32(column))) }
        private static func cell(_ c: GeoCoordinate) -> (Int, Int) {
            (Int((c.latitude / cellDegrees).rounded(.down)), Int((c.longitude / cellDegrees).rounded(.down)))
        }
        /// Ways below which a grid is built on the calling thread alone.
        static let partWays = 2_048
        /// Streets, paths and railways by default: a railway across a marsh is land travelled, not water.
        /// A large area is gridded on up to `width` threads: its ways are cut into parts that find their
        /// segments' cells side by side, sorted into groups of cells, and each group of cells is then
        /// filled from the parts in the ways' order, so every cell holds what one pass over the ways puts there.
        public init(_ network: RoadNetwork, width: Int = 1,
                    ways include: (NetworkWay) -> Bool = { RecallWaterHops.isBuilt($0, "highway") || RecallWaterHops.isBuilt($0, "railway") }) {
            typealias Segment = (GeoCoordinate, GeoCoordinate)
            func segments(of ways: ArraySlice<NetworkWay>, _ put: (Int64, Segment) -> Void) {
                for way in ways where include(way) {
                    let points = way.nodeIDs.compactMap { network.nodes[$0]?.coordinate }
                    for (a, b) in zip(points, points.dropFirst()) {
                        let (r0, c0) = Self.cell(a), (r1, c1) = Self.cell(b)
                        for row in min(r0, r1)...max(r0, r1) {
                            for column in min(c0, c1)...max(c0, c1) { put(Self.key(row, column), (a, b)) }
                        }
                    }
                    if points.count == 1 { put(Self.key(Self.cell(points[0]).0, Self.cell(points[0]).1), (points[0], points[0])) }
                }
            }
            let ways = network.ways
            guard width > 1, ways.count >= 2 * Self.partWays else {
                segments(of: ways[...]) { key, segment in cells[key, default: []].append(segment) }
                return
            }
            let part = max(Self.partWays, ways.count / (width * 4) + 1)
            let groups = width * 4
            func group(_ key: Int64) -> Int { Int(UInt64(bitPattern: key &* -7_046_029_254_386_353_131) >> 40) % groups }
            // Each part's segments, by group of cells, in the order the part's ways give them.
            let parts = ParallelWork.mapInOrder(Array(stride(from: 0, to: ways.count, by: part)), width: width) { start -> [[(Int64, Segment)]] in
                var byGroup = [[(Int64, Segment)]](repeating: [], count: groups)
                segments(of: ways[start..<min(ways.count, start + part)]) { key, segment in byGroup[group(key)].append((key, segment)) }
                return byGroup
            }
            // Each group's cells, filled part after part; no two groups share a cell.
            let filled = ParallelWork.mapInOrder(Array(0..<groups), width: width) { index -> [Int64: [Segment]] in
                var cells: [Int64: [Segment]] = [:]
                for byGroup in parts { for (key, segment) in byGroup[index] { cells[key, default: []].append(segment) } }
                return cells
            }
            cells.reserveCapacity(filled.reduce(0) { $0 + $1.count })
            for groupCells in filled { cells.merge(groupCells) { first, _ in first } }
        }

        /// Whether two grids hold the same segments in every cell, in the same order.
        func holdsTheSameAs(_ other: StreetIndex) -> Bool {
            cells.count == other.cells.count && cells.allSatisfy { key, segments in
                guard let theirs = other.cells[key], theirs.count == segments.count else { return false }
                return zip(segments, theirs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            }
        }
        public func meters(from point: GeoCoordinate) -> Double {
            let metersPerDegreeLatitude = 111_320.0
            let metersPerDegreeLongitude = max(1_000, metersPerDegreeLatitude * cos(point.latitude * .pi / 180))
            func local(_ c: GeoCoordinate) -> (x: Double, y: Double) {
                ((c.longitude - point.longitude) * metersPerDegreeLongitude, (c.latitude - point.latitude) * metersPerDegreeLatitude)
            }
            let (row, column) = Self.cell(point)
            let span = Int((Self.reachMeters / (Self.cellDegrees * metersPerDegreeLongitude)).rounded(.up))
            var best = Self.reachMeters
            for r in (row - 1)...(row + 1) {
                for c in (column - span)...(column + span) {
                    for (a, b) in cells[Self.key(r, c)] ?? [] {
                        let start = local(a), end = local(b)
                        let dx = end.x - start.x, dy = end.y - start.y, length = dx * dx + dy * dy
                        let t = length > 0 ? max(0, min(1, -(start.x * dx + start.y * dy) / length)) : 0
                        best = min(best, hypot(start.x + t * dx, start.y + t * dy))
                    }
                }
            }
            return best
        }
    }

    /// Values of a `highway` or `railway` tag for a line that is not there to travel: planned, being
    /// built or gone. A proposed bridge drawn along a ferry crossing is not land.
    public static let unbuilt: Set<String> = ["proposed", "planned", "construction", "abandoned", "razed", "dismantled"]
    /// The way carries `key` (highway or railway) with a value for a line that is there to travel.
    public static func isBuilt(_ way: NetworkWay, _ key: String) -> Bool {
        guard let value = way.tags[key] else { return false }
        return !unbuilt.contains(value)
    }

    /// Whether an all-street area asked for `box` measures `point`: the point lies at least `offStreetMeters`
    /// inside the box, so every street within that distance crosses the box and came with the area.
    static func measures(_ point: GeoCoordinate, in box: OpenStreetMapAreas.Box) -> Bool {
        let latitude = offStreetMeters / 111_320
        let longitude = offStreetMeters / max(1_000, 111_320 * cos(point.latitude * .pi / 180))
        return point.latitude >= box.south + latitude && point.latitude <= box.north - latitude
            && point.longitude >= box.west + longitude && point.longitude <= box.east - longitude
    }

    /// The distance from `point` to the nearest street or path of `network` (any way tagged as a
    /// highway, footways and steps included, not one only proposed or under construction), measured to the segments, not only to their nodes, so a
    /// long bridge with few nodes is still near. At most `searchMeters`.
    public static func streetMeters(from point: GeoCoordinate, in network: RoadNetwork) -> Double {
        // A local flat projection around the point is exact enough at these distances.
        let metersPerDegreeLatitude = 111_320.0
        let metersPerDegreeLongitude = metersPerDegreeLatitude * cos(point.latitude * .pi / 180)
        func local(_ c: GeoCoordinate) -> (x: Double, y: Double) {
            var dLon = c.longitude - point.longitude
            if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
            return (dLon * metersPerDegreeLongitude, (c.latitude - point.latitude) * metersPerDegreeLatitude)
        }
        var best = searchMeters
        for way in network.ways where isBuilt(way, "highway") {
            var previous: (x: Double, y: Double)?
            for id in way.nodeIDs {
                guard let node = network.nodes[id] else { previous = nil; continue }
                let current = local(node.coordinate)
                defer { previous = current }
                guard let start = previous else {
                    best = min(best, hypot(current.x, current.y))
                    continue
                }
                // The point is the origin: the nearest place on the segment from `start` to `current`.
                let dx = current.x - start.x, dy = current.y - start.y
                let length = dx * dx + dy * dy
                let t = length > 0 ? max(0, min(1, -(start.x * dx + start.y * dy) / length)) : 0
                best = min(best, hypot(start.x + t * dx, start.y + t * dy))
            }
        }
        return best
    }
}
