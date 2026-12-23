import Foundation

/// Value snapshot for cancelable display-only clustering away from the main actor.
public struct RecallMapClusterRequest: Equatable, Sendable {
    public let photos: [TripPhotoMoment]
    /// Photos standing at an estimated position. They are grouped apart from photos at their own
    /// position, so a dashed pin never hides a measured one and the reverse.
    public let estimated: Set<UUID>
    /// The camera the photos are grouped for, in steps: every photo of its wider region is grouped,
    /// with a cell sized for the screen, so a small pan or zoom leaves the request and its groups equal.
    public let projection: RecallMapProjection
    /// What the photos were chosen by, so groups made from other photos are never shown.
    public let key: String
    /// The drawn lines other than recorded tracks, in time order, every point of each: a photo where
    /// one turns keeps an icon at it (`RecallPhotoAnchors`). Empty, no group is split for a turn.
    public let lines: [[GeoCoordinate]]
    /// The lines' identity: two requests with the same key carry the same lines, so the requests
    /// compare by it and the turns read from the lines are kept for it.
    public let linesKey: Int
    /// The day's itinerary bundles (`RecallPhotoClustering.bundleGroups`): their measured photos are
    /// grouped as the itinerary groups them; every other photo by the grid. Empty on the whole-trip map.
    public let bundles: Bundles
    public static let estimatedPrefix = "estimated:"
    /// Split groups of a bundle are named after it, so they never read as estimated ones.
    public static let bundlePrefix = "bundle:"

    /// The bundles with what decides their shape, compared by a key made once.
    public struct Bundles: Equatable, Sendable {
        public let bundles: [RecallPhotoClustering.Bundle]
        /// Where each bundled photo was recorded, and its stated error in metres.
        public let recorded: [UUID: GeoCoordinate]
        public let accuracy: [UUID: Double]
        public let key: Int
        public static let none = Bundles(bundles: [], recorded: [:], accuracy: [:])
        public init(bundles: [RecallPhotoClustering.Bundle], recorded: [UUID: GeoCoordinate], accuracy: [UUID: Double]) {
            self.bundles = bundles; self.recorded = recorded; self.accuracy = accuracy
            var hasher = Hasher()
            hasher.combine(bundles)
            for bundle in bundles {
                for id in bundle.photoIDs {
                    hasher.combine(recorded[id]?.latitude); hasher.combine(recorded[id]?.longitude); hasher.combine(accuracy[id])
                }
            }
            key = hasher.finalize()
        }
        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.bundles == rhs.bundles }
    }

    /// The grid cells the groups were last made with, kept while they still fit the screen.
    public struct Cells: Equatable, Sendable {
        public var measured: Double?
        public var estimated: Double?
        public init(measured: Double? = nil, estimated: Double? = nil) { self.measured = measured; self.estimated = estimated }
    }

    /// `linesKey` names `lines` when the caller already knows them by a key; without one every point
    /// of every line is hashed.
    public init(photos: [TripPhotoMoment], estimated: Set<UUID> = [], projection: RecallMapProjection, key: String = "",
         lines: [[GeoCoordinate]] = [], linesKey: Int? = nil, bundles: Bundles = .none) {
        self.photos = photos; self.estimated = estimated; self.projection = projection; self.key = key; self.lines = lines
        self.bundles = bundles
        self.linesKey = linesKey ?? {
            var hasher = Hasher()
            hasher.combine(lines.count)
            for line in lines {
                hasher.combine(line.count)
                for point in line { hasher.combine(point.latitude); hasher.combine(point.longitude) }
            }
            return hasher.finalize()
        }()
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.linesKey == rhs.linesKey && lhs.key == rhs.key && lhs.projection == rhs.projection
            && lhs.estimated == rhs.estimated && lhs.bundles == rhs.bundles && lhs.photos == rhs.photos
    }

    /// The lines a turn is read from: the drawn lines in time order, without recorded tracks. A track
    /// wanders with every record, and the photos along it are not where the map's line turns.
    public static func turnLines(_ lines: [(start: Date, geometry: [GeoCoordinate], recorded: Bool)]) -> [[GeoCoordinate]] {
        lines.enumerated().filter { !$0.element.recorded && $0.element.geometry.count >= 2 }
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element.geometry)
    }

    public func groups(previous: Cells = Cells()) throws -> (groups: [RecallPhotoCluster], cells: Cells) {
        try Task.checkCancellation()
        let center = try GeoCoordinate(latitude: projection.latitude, longitude: projection.longitude)
        func grid(_ photos: [TripPhotoMoment], prefix: String, cell: Double?) throws -> (cell: Double, groups: [RecallPhotoCluster]) {
            try RecallPhotoClustering.grid(photos, center: center,
                latitudeSpan: min(180, projection.latitudeSpan), longitudeSpan: min(360, projection.longitudeSpan),
                width: max(1, projection.width), height: max(1, projection.height), idPrefix: prefix,
                counting: projection.screen, previousCell: cell)
        }
        let scale = projection.metresPerPoint
        /// What one of the three steps below made.
        enum Step {
            case measured(bundled: RecallPhotoAnchors.Grid?, collapsed: Set<UUID>, grid: (cell: Double, groups: [RecallPhotoCluster]))
            case estimated((cell: Double, groups: [RecallPhotoCluster])?)
            case turns([UUID: Double])
        }
        // The measured photos (the bundles, then the grid), the estimated photos and the turns read
        // nothing of one another: the three at once, joined in this order, so a failure is the one the
        // steps one after another would have met first.
        let steps = try ParallelWork.orderedMap([0, 1, 2]) { step -> Step in
            switch step {
            case 0:
                // The itinerary's bundles first: their measured photos stand as the itinerary groups them.
                var measuredPhotos = photos.filter { !estimated.contains($0.id) }
                var bundled: RecallPhotoAnchors.Grid?, collapsed = Set<UUID>()
                if !bundles.bundles.isEmpty {
                    let made = try RecallPhotoClustering.bundleGroups(bundles.bundles, photos: measuredPhotos, recorded: bundles.recorded,
                        accuracy: bundles.accuracy, metresPerPoint: scale)
                    measuredPhotos.removeAll { made.placed.contains($0.id) }
                    collapsed = made.collapsed
                    bundled = RecallPhotoAnchors.Grid(groups: made.groups, cell: 0, prefix: Self.bundlePrefix, fixed: Set(made.groups.map(\.id)))
                }
                let measured = try grid(measuredPhotos, prefix: "", cell: previous.measured)
                return .measured(bundled: bundled, collapsed: collapsed, grid: measured)
            case 1:
                let placed = estimated.isEmpty ? nil : try grid(photos.filter { estimated.contains($0.id) }, prefix: Self.estimatedPrefix, cell: previous.estimated)
                return .estimated(placed)
            default:
                let read = try self.turns(metresPerPoint: scale)
                return .turns(read)
            }
        }
        guard case let .measured(bundled, collapsed, measured) = steps[0], case let .estimated(placed) = steps[1],
              case let .turns(allTurns) = steps[2] else { preconditionFailure("the steps come back in order") }
        var grids: [RecallPhotoAnchors.Grid] = []
        if let bundled { grids.append(bundled) }
        // Turns are read with the measured and the estimated photos together: the line passes both.
        grids.append(RecallPhotoAnchors.Grid(groups: measured.groups, cell: measured.cell, prefix: ""))
        if let placed { grids.append(.init(groups: placed.groups, cell: placed.cell, prefix: Self.estimatedPrefix)) }
        // A collapsed bundle is one place: the line passes its middle, and no turn takes a photo out of it.
        let turns = allTurns.filter { !collapsed.contains($0.key) }
        let groups = try RecallPhotoAnchors.groups(grids, turns: turns, metresPerPoint: scale, screen: projection.screen, core: projection.core)
        return (groups, Cells(measured: measured.cell, estimated: placed?.cell))
    }

    /// The turns at every photo of the request, not only those near the camera: they depend on the
    /// lines, the photos and the zoom step alone, so a pan reuses them.
    private func turns(metresPerPoint: Double) throws -> [UUID: Double] {
        guard !lines.isEmpty else { return [:] }
        var hasher = Hasher()
        for photo in photos {
            hasher.combine(photo.id); hasher.combine(photo.coordinate?.latitude); hasher.combine(photo.coordinate?.longitude)
        }
        let key = TurnStore.Key(lines: linesKey, photos: hasher.finalize(), metresPerPoint: metresPerPoint)
        return try Self.turnStore.value(key) {
            try RecallPhotoAnchors.turns(lines: lines, photos: photos, metresPerPoint: metresPerPoint)
        }
    }
    private static let turnStore = TurnStore()

    /// The last few turn sets read, shared by the layouts that run away from the main actor.
    private final class TurnStore: @unchecked Sendable {
        struct Key: Hashable {
            let lines: Int
            let photos: Int
            let metresPerPoint: Double
        }
        private let lock = NSLock()
        private var values: [Key: [UUID: Double]] = [:]

        func value(_ key: Key, build: () throws -> [UUID: Double]) throws -> [UUID: Double] {
            if let kept = lock.withLock({ values[key] }) { return kept }
            // A cancelled read throws before it is kept.
            let value = try build()
            lock.withLock {
                if values.count >= 8 { values.removeAll(keepingCapacity: true) }
                values[key] = value
            }
            return value
        }
    }
}

/// Lines of one kind and mode on one day joined where one ends at the next one's start: one stretch per
/// run, as the trip map draws the links and the lines drawn for hops.
public enum RecallMapRuns {
    public struct Line: Sendable {
        public let id: String
        public let kind: RecallConnector.Kind
        public let mode: TravelMode?
        public let start: Date
        public let end: Date
        public let parts: [[GeoCoordinate]]
        public let pieces: [RecallLinePiece]
        public init(id: String, kind: RecallConnector.Kind, mode: TravelMode?, start: Date, end: Date, parts: [[GeoCoordinate]], pieces: [RecallLinePiece]) {
            self.id = id; self.kind = kind; self.mode = mode; self.start = start; self.end = end; self.parts = parts; self.pieces = pieces
        }
    }
    public struct Run: Sendable {
        public let id: String
        public let kind: RecallConnector.Kind
        public let mode: TravelMode?
        public let day: TripRecallDay?
        public let start: Date
        public var end: Date
        public var geometry: [GeoCoordinate]
        /// The lines it was joined from, so a click opens the piece under the pointer.
        public var pieces: [RecallLinePiece]
    }
    /// The runs of `lines`, in time order. A line split at the antimeridian adds its pieces once.
    public static func join(_ lines: [Line], days: [TripRecallDay]) -> [Run] {
        var runs: [Run] = []
        var lastDay: TripRecallDay?
        for line in lines.sorted(by: { $0.start < $1.start }) {
            if lastDay?.contains(line.start) != true { lastDay = days.first { $0.contains(line.start) } }
            for (index, part) in line.parts.enumerated() where part.count >= 2 {
                if var run = runs.last, run.kind == line.kind, run.mode == line.mode, run.day?.id == lastDay?.id, let end = run.geometry.last,
                   let first = part.first, GeoMath.distance(end, first) < 1 {
                    run.geometry.append(contentsOf: part.dropFirst())
                    run.end = max(run.end, line.end)
                    if index == 0 || run.pieces.last != line.pieces.last { run.pieces.append(contentsOf: line.pieces) }
                    runs[runs.count - 1] = run
                } else {
                    runs.append(Run(id: "\(line.id):\(index)", kind: line.kind, mode: line.mode, day: lastDay, start: line.start, end: line.end,
                                    geometry: part, pieces: line.pieces))
                }
            }
        }
        return runs
    }
}
