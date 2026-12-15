import Foundation

/// Where photo group icons stand on a trip map: at the photos where a drawn line turns, and on the
/// screen when a group has photos there. The same rules in every region; display only.
///
/// A grid group stands at its cell's earliest photo (`RecallPhotoClustering.grid`), so the photo at
/// the tip of a spur, or at a corner of the line, often shares a cell with photos taken elsewhere and
/// has no icon until the owner zooms in. Here:
/// - A turn is a vertex of a drawn line, other than a recorded track, standing on a photo (within a
///   screen point, and at least 5 m), where the line's heading between the points 24 pt back and
///   24 pt on along the line changes by 30° or more. Jitter shorter than that is no turn.
/// - A line's two ends count as tips (180°) when they stand on a photo and the line is at least
///   24 pt long: where a day's walk starts or stops is a place too.
/// - A tip, a turn of 120° or more (the line goes out to the photo and back), whose own group stands
///   more than 12 pt away gets a group of its own: a place the traveller went to is one icon to open.
///   When another group of the same kind already stands within 12 pt of it, the tip's photos go into
///   that group instead, so no second icon stands on top of it.
/// - A corner, 30° up to 120°, gets one only when no group of any kind stands within 12 pt of it: an
///   icon there is enough, so a wandering walk does not become one icon per photo.
/// A photo that gets its own group takes with it the photos of its group taken in a row within 8 pt
/// of it; that group stands at the turn photo itself, so every group still stands at a real photo.
public enum RecallPhotoAnchors {
    public static let tipDegrees = 120.0
    public static let cornerDegrees = 30.0
    /// How far along the line on either side the heading is read, in screen points.
    public static let legPoints = 24.0
    /// An icon closer than this to a turn stands at it.
    public static let reachPoints = 12.0
    /// Photos taken in a row this close to a turn photo go with it.
    public static let stopPoints = 8.0

    /// One grid's groups and how they were made, so a group split from them is named like them.
    public struct Grid: Sendable {
        public let groups: [RecallPhotoCluster]
        public let cell: Double
        public let prefix: String
        /// Groups that stand at their own coordinate wherever the screen is (an itinerary bundle's
        /// middle photo), by id; the others follow the screen as described above.
        public let fixed: Set<String>
        public init(groups: [RecallPhotoCluster], cell: Double, prefix: String, fixed: Set<String> = []) {
            self.groups = groups; self.cell = cell; self.prefix = prefix; self.fixed = fixed
        }
    }

    /// The largest turn, in degrees, the drawn lines make at each photo where they turn by at least
    /// `cornerDegrees`. `lines` are in time order: a line that starts where the previous one ended
    /// continues it, so a turn where a link meets a road counts too.
    public static func turns(lines: [[GeoCoordinate]], photos: [TripPhotoMoment], metresPerPoint: Double) throws -> [UUID: Double] {
        guard metresPerPoint.isFinite, metresPerPoint > 0, !lines.isEmpty, !photos.isEmpty else { return [:] }
        let tolerance = max(5, metresPerPoint), leg = legPoints * metresPerPoint
        let index = Index(photos, cell: tolerance)
        // A chain's turns read only that chain and the photo index: runs of chains are read side by side,
        // each into its own turns, and the runs are folded in order as the one loop would have: a tip
        // sets 180, a corner keeps the larger.
        let chains = chained(lines).filter { $0.count >= 2 }
        let run = max(4, chains.count / (RoutingTuning.workers * 4) + 1)
        let found = try ParallelWork.orderedMap(Array(stride(from: 0, to: chains.count, by: run))) { first -> (turns: [UUID: Double], tips: Set<UUID>) in
            var turns: [UUID: Double] = [:], tips = Set<UUID>()
            for line in chains[first..<min(first + run, chains.count)] {
                try Task.checkCancellation()
                var along = [0.0]
                along.reserveCapacity(line.count)
                for i in 1..<line.count { along.append(along[i - 1] + GeoMath.distance(line[i - 1], line[i])) }
                let length = along[along.count - 1]
                guard length >= leg else { continue }
                // A line's ends are where it goes out to and comes back from: tips.
                for end in [line[0], line[line.count - 1]] {
                    for id in index.photos(near: end, within: tolerance) { turns[id] = 180; tips.insert(id) }
                }
                guard length >= 2 * leg, line.count >= 3 else { continue }
                for i in 1..<(line.count - 1) where along[i] >= leg && length - along[i] >= leg {
                    let near = index.photos(near: line[i], within: tolerance)
                    guard !near.isEmpty, let back = point(on: line, along: along, at: along[i] - leg),
                          let ahead = point(on: line, along: along, at: along[i] + leg),
                          let angle = turn(back, line[i], ahead), angle >= cornerDegrees else { continue }
                    for id in near { turns[id] = max(turns[id] ?? 0, angle) }
                }
            }
            return (turns, tips)
        }
        var turns: [UUID: Double] = [:]
        for part in found {
            // A run that set a tip at a photo started it afresh at 180; otherwise it only adds corners.
            for (id, angle) in part.turns { turns[id] = part.tips.contains(id) ? angle : max(turns[id] ?? 0, angle) }
        }
        return turns
    }

    /// The groups with the turns given their icons (see the type's rules). Every other group stands at
    /// its earliest photo when that is inside `core` (surely on screen); else at its earliest photo
    /// inside `core`; else, with photos inside `screen` (which reaches past the screen's edges), at the
    /// one of them nearest the screen's middle; else at its earliest photo. So a group with photos on
    /// screen keeps an icon there, not one just past an edge. Groups keep their grid's order; each
    /// grid's split groups are named `<prefix><cell>:turn:<first photo id>`.
    public static func groups(_ grids: [Grid], turns: [UUID: Double], metresPerPoint: Double,
                              screen: RecallMapWindow? = nil, core: RecallMapWindow? = nil) throws -> [RecallPhotoCluster] {
        struct Working {
            let id: String
            let grid: Int
            var photos: [TripPhotoMoment]
            /// A split group stands at its turn photo.
            let fixed: GeoCoordinate?
        }
        var working: [Working] = []
        var owner: [UUID: Int] = [:]
        var byID: [UUID: TripPhotoMoment] = [:]
        for (number, grid) in grids.enumerated() {
            for group in grid.groups {
                for photo in group.photos { owner[photo.id] = working.count; byID[photo.id] = photo }
                working.append(.init(id: group.id, grid: number, photos: group.photos, fixed: grid.fixed.contains(group.id) ? group.coordinate : nil))
            }
        }
        func anchor(_ group: Working) -> GeoCoordinate? {
            if let fixed = group.fixed { return fixed }
            guard let first = group.photos.first?.coordinate else { return nil }
            guard let screen else { return first }
            let places = group.photos.compactMap(\.coordinate)
            if let core, let shown = places.first(where: core.contains) { return shown }
            // Nothing surely on screen: `screen` reaches up to a band past each edge, so the photo
            // nearest the middle is the likeliest to be seen, whichever photo came first.
            let inside = places.filter(screen.contains)
            guard inside.count > 1 else { return inside.first ?? first }
            let middle = try? GeoCoordinate(latitude: screen.latitude, longitude: screen.longitude)
            return middle.flatMap { middle in inside.min { GeoMath.distance($0, middle) < GeoMath.distance($1, middle) } } ?? inside[0]
        }
        var anchors = working.map(anchor)
        let scale = metresPerPoint.isFinite && metresPerPoint > 0 ? metresPerPoint : 1
        func points(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double { GeoMath.distance(a, b) / scale }

        /// Moves `photo` and the photos of its group taken in a row within `stopPoints` of it into
        /// `target`, or else a split group: one already standing within that distance, or a new one at the photo.
        func split(_ photo: TripPhotoMoment, at place: GeoCoordinate, into target: Int? = nil) {
            guard let from = owner[photo.id], let position = working[from].photos.firstIndex(where: { $0.id == photo.id }) else { return }
            let photos = working[from].photos
            func close(_ index: Int) -> Bool { photos[index].coordinate.map { points($0, place) <= stopPoints } ?? false }
            var low = position, high = position
            while low > 0, close(low - 1) { low -= 1 }
            while high + 1 < photos.count, close(high + 1) { high += 1 }
            let run = Array(photos[low...high])
            working[from].photos.removeSubrange(low...high)
            anchors[from] = anchor(working[from])
            let grid = working[from].grid
            let to: Int
            if let target {
                working[target].photos += run
                to = target
            } else if let joined = working.indices.first(where: { working[$0].grid == grid && working[$0].fixed.map { points($0, place) <= stopPoints } == true }) {
                working[joined].photos += run
                to = joined
            } else {
                working.append(.init(id: "\(grids[grid].prefix)\(grids[grid].cell):turn:\(run[0].id.uuidString)", grid: grid, photos: run, fixed: place))
                anchors.append(place)
                to = working.count - 1
            }
            for moved in run { owner[moved.id] = to }
        }

        let ordered = turns.compactMap { id, angle in byID[id].flatMap { photo in photo.coordinate.map { (photo, $0, angle) } } }
            .sorted { ($0.0.time ?? .distantFuture, $0.0.id.uuidString) < ($1.0.time ?? .distantFuture, $1.0.id.uuidString) }
        for (photo, place, angle) in ordered where angle >= tipDegrees {
            try Task.checkCancellation()
            guard let group = owner[photo.id], let standing = anchors[group], points(standing, place) > reachPoints else { continue }
            // Another icon of the same kind beside the tip opens the tip's photos too.
            let grid = working[group].grid
            let beside = working.indices.filter { $0 != group && working[$0].grid == grid && !working[$0].photos.isEmpty }
                .compactMap { index in anchors[index].map { (index, points($0, place)) } }
                .filter { $0.1 <= reachPoints }.min { $0.1 < $1.1 }?.0
            split(photo, at: place, into: beside)
        }
        for (photo, place, angle) in ordered where angle < tipDegrees {
            try Task.checkCancellation()
            guard !anchors.contains(where: { $0.map { points($0, place) <= reachPoints } == true }) else { continue }
            split(photo, at: place)
        }

        return grids.indices.flatMap { number in
            working.indices.filter { working[$0].grid == number && !working[$0].photos.isEmpty }.compactMap { index -> RecallPhotoCluster? in
                let group = working[index]
                let photos = group.photos.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }
                return anchors[index].map { RecallPhotoCluster(id: group.id, coordinate: $0, photos: photos) }
            }.sorted { $0.id < $1.id }
        }
    }

    /// Lines that continue one another (one ends within a metre of where the next starts) as one.
    static func chained(_ lines: [[GeoCoordinate]]) -> [[GeoCoordinate]] {
        var chains: [[GeoCoordinate]] = []
        for line in lines where line.count >= 2 {
            if let end = chains.last?.last, GeoMath.distance(end, line[0]) < 1 {
                chains[chains.count - 1].append(contentsOf: line.dropFirst())
            } else {
                chains.append(line)
            }
        }
        return chains
    }

    /// The point `distance` metres along `line` (`along` holds each vertex's distance).
    private static func point(on line: [GeoCoordinate], along: [Double], at distance: Double) -> GeoCoordinate? {
        guard distance >= 0, distance <= along[along.count - 1] else { return nil }
        var low = 0, high = along.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if along[middle] <= distance { low = middle } else { high = middle }
        }
        let span = along[high] - along[low]
        guard span > 0 else { return line[low] }
        let fraction = (distance - along[low]) / span
        let a = line[low], b = line[high]
        var longitude = b.longitude - a.longitude
        if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
        var shifted = a.longitude + longitude * fraction
        if shifted > 180 { shifted -= 360 } else if shifted < -180 { shifted += 360 }
        return try? GeoCoordinate(latitude: a.latitude + (b.latitude - a.latitude) * fraction, longitude: shifted)
    }

    /// The change of heading at `vertex`, in degrees: 0 straight on, 180 straight back.
    private static func turn(_ back: GeoCoordinate, _ vertex: GeoCoordinate, _ ahead: GeoCoordinate) -> Double? {
        let scale = cos(vertex.latitude * .pi / 180)
        func vector(_ a: GeoCoordinate, _ b: GeoCoordinate) -> (Double, Double) {
            var longitude = b.longitude - a.longitude
            if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
            return (longitude * scale, b.latitude - a.latitude)
        }
        let incoming = vector(back, vertex), outgoing = vector(vertex, ahead)
        let lengths = hypot(incoming.0, incoming.1) * hypot(outgoing.0, outgoing.1)
        guard lengths > 0 else { return nil }
        let cosine = (incoming.0 * outgoing.0 + incoming.1 * outgoing.1) / lengths
        return acos(min(1, max(-1, cosine))) * 180 / .pi
    }

    /// Photos by position, in cells about `cell` metres wide.
    private struct Index {
        struct Key: Hashable { let row: Int, column: Int }
        let degrees: Double
        var cells: [Key: [(UUID, GeoCoordinate)]] = [:]

        init(_ photos: [TripPhotoMoment], cell: Double) {
            degrees = cell / 111_320
            for photo in photos {
                guard let coordinate = photo.coordinate else { continue }
                cells[key(coordinate, row: row(coordinate)), default: []].append((photo.id, coordinate))
            }
        }
        func row(_ coordinate: GeoCoordinate) -> Int { Int(floor(coordinate.latitude / degrees)) }
        func key(_ coordinate: GeoCoordinate, row: Int) -> Key {
            let latitude = (Double(row) + 0.5) * degrees
            let scale = max(0.01, cos(min(90, abs(latitude)) * .pi / 180))
            return Key(row: row, column: Int(floor(coordinate.longitude * scale / degrees)))
        }
        func photos(near point: GeoCoordinate, within metres: Double) -> [UUID] {
            let middle = row(point)
            var found: [UUID] = []
            for row in (middle - 1)...(middle + 1) {
                let center = key(point, row: row)
                for column in (center.column - 1)...(center.column + 1) {
                    for (id, coordinate) in cells[Key(row: row, column: column)] ?? [] where GeoMath.distance(point, coordinate) <= metres {
                        found.append(id)
                    }
                }
            }
            return found
        }
    }
}
