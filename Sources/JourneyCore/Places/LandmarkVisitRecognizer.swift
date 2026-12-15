import Foundation

/// A landmark or sight the offline place store has near a trip, kept in the library at 다시 계산 so
/// that the visits can be worked out again, and the owner's answers applied, without the store.
public struct RecallLandmarkCandidate: Codable, Hashable, Sendable {
    /// The place store's key: OpenStreetMap id × 4 + type.
    public let key: Int64
    /// The store's names; renamed only when the store is built again (`LibrarySession.renameLandmarks`).
    public internal(set) var names: OfflineNames
    public let placeClass: OfflinePlaceClass
    public let rank: Int
    /// A point inside the footprint (the place's own point when it has none).
    public let latitude: Double, longitude: Double
    public let areaSquareMetres: Int
    /// The footprint simplified to at most `footprintVertices` points, as `OfflinePlaceGeometry.encode`
    /// stores it; nil for a place mapped only as a point.
    public let footprint: Data?

    public static let footprintVertices = 128

    public init(key: Int64, names: OfflineNames, placeClass: OfflinePlaceClass, rank: Int, point: E7Point,
                areaSquareMetres: Int, footprint parts: [E7Part]?) {
        self.key = key; self.names = names; self.placeClass = placeClass; self.rank = rank
        let simplified = parts.flatMap {
            OfflinePlaceGeometry.simplifyFootprint($0, area: Double(areaSquareMetres), maximum: Self.footprintVertices)
        }
        let inside = simplified.flatMap(OfflinePlaceGeometry.representativePoint) ?? point
        latitude = inside.latitude; longitude = inside.longitude
        self.areaSquareMetres = areaSquareMetres
        footprint = simplified.flatMap { try? Data(OfflinePlaceGeometry.encode($0)) }
    }

    public init(_ landmark: LandmarkFootprint) {
        self.init(key: landmark.key, names: landmark.names, placeClass: landmark.placeClass, rank: landmark.rank,
                  point: landmark.point, areaSquareMetres: landmark.areaSquareMetres, footprint: landmark.footprint)
    }

    /// The name shown: Korean, else English, else the local name.
    public var title: String { names.preferred() ?? String(localized: "이름 없는 명소") }
    public var point: E7Point { E7Point(latitude: latitude, longitude: longitude) }
    var parts: [E7Part]? { footprint.flatMap { try? OfflinePlaceGeometry.decode([UInt8]($0)) }?.filter { $0.points.count >= 3 }.nilIfEmpty }

    /// Whether the store's landmark may be a visit at all: a landmark or a named square, not a region
    /// (over 10 km²), not a historic area over 1 km² (a former township, a conservation district).
    public static func isVisitable(_ landmark: LandmarkFootprint) -> Bool {
        guard landmark.placeClass.isLandmark || landmark.placeClass == .square, !landmark.isRegion,
              landmark.names.preferred() != nil else { return false }
        // A historic district or a former estate is an area to name places by, not a sight.
        return !(landmark.placeClass == .historic && landmark.areaSquareMetres > 50_000)
    }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}

/// Works out which landmarks a trip's photos were taken at, from the evidence alone: positions that
/// lie in or near the landmark's footprint (within their own error), the time spent there, how many
/// photos, how well known the place is, and, when the photos carry one, where the camera pointed.
/// Passing by on a road or a train, a single photo from afar, or being near something for a moment
/// makes no visit. Photos are never moved; a visit only names a group of them.
///
/// Deterministic: the same input gives the same visits.
public enum LandmarkVisitRecognizer {
    /// 4: a photo reading the map sets aside joins a visit as an estimate, never makes one (`LibrarySession.landmarkEvidence`).
    public static let version = 4
    /// Score needed to show a visit; between `grayBand` and this only a local vision answer can show it.
    public static let acceptScore = 55.0, grayBand = 45.0

    /// One position the evidence holds.
    public struct Sample: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case photo(UUID), fix }
        public let time: Date
        public let point: E7Point
        /// Horizontal error in metres, when known.
        public let error: Double?
        public let kind: Kind
        /// Where the camera pointed (degrees from north), when the photo says.
        public let heading: Double?
        public init(time: Date, point: E7Point, error: Double?, kind: Kind, heading: Double? = nil) {
            self.time = time; self.point = point; self.error = error; self.kind = kind; self.heading = heading
        }
        var photoID: UUID? { if case .photo(let id) = kind { id } else { nil } }
    }

    /// A photo whose position the app or the owner estimated: it may join a visit by its time, never make one.
    public struct EstimatedPhoto: Sendable, Equatable {
        public let id: UUID, time: Date, point: E7Point
        /// A photo whose own reading the map set aside (a camera repeating an old position): taken with its
        /// position source on, at that moment, so it counts as a photo of the stay it joins, as a photo
        /// with its own reading there would. Other estimates only join.
        public let setAside: Bool
        public init(id: UUID, time: Date, point: E7Point, setAside: Bool = false) {
            self.id = id; self.time = time; self.point = point; self.setAside = setAside
        }
    }

    public struct Evidence: Codable, Equatable, Sendable {
        /// First to last position at the landmark, photos and location records together.
        public var dwellSeconds: Double
        /// Photos with their own GPS at the landmark.
        public var photos: Int
        /// The share of positions inside the footprint.
        public var insideFraction: Double
        /// Photos whose camera pointed at the landmark.
        public var headingHits: Int
        /// What the local vision model read in the photos, when it was asked and was sure enough: true
        /// when they show the landmark (it raises the guess), false when they show somewhere else (the
        /// guess is kept but demoted: it reads more quietly and gives way to another guess about as good).
        public var vision: Bool?
    }

    public struct Alternative: Codable, Equatable, Sendable {
        public let key: Int64
        /// Korean first, like a visit's `title`: the name an answer records.
        public internal(set) var name: String
        public let latitude: Double, longitude: Double
        public let score: Int
        /// Every name the store keeps for it; nil in alternatives kept before they were recorded.
        public internal(set) var names: OfflineNames? = nil
        /// The name offered on screen: in the reader's language, else its own (local) name
        /// (`OfflineNames.shown`); else `name`.
        public var shownName: String { names?.shown ?? name }
    }

    public struct Visit: Equatable, Sendable {
        public let key: Int64
        /// In time order.
        public let memberPhotoIDs: [UUID]
        public let start: Date, end: Date
        public let score: Double
        public let evidence: Evidence
        public let alternatives: [Alternative]
    }

    public struct Input: Sendable {
        public var candidates: [RecallLandmarkCandidate]
        /// Positions with their own evidence: photos' embedded GPS and location records.
        public var samples: [Sample]
        public var estimated: [EstimatedPhoto]
        /// Stretches the trip moved faster than 5 m/s for over two minutes: rides, drives, flights.
        public var fast: [DateInterval]
        /// The trip's days; a visit never spans two.
        public var days: [DateInterval]
        /// Stays that run past the end of a day: where the trip slept. Time spent there beside a sight is
        /// not a visit to it.
        public var nights: [DateInterval]
        public init(candidates: [RecallLandmarkCandidate], samples: [Sample], estimated: [EstimatedPhoto] = [],
                    fast: [DateInterval] = [], days: [DateInterval] = [], nights: [DateInterval] = []) {
            self.candidates = candidates; self.samples = samples; self.estimated = estimated; self.fast = fast; self.days = days
            self.nights = nights
        }
    }

    /// Whether a stay's photos (all of them, in time order) show a landmark, as the local vision model
    /// read it: yes, no, or nil when it cannot tell, was not asked or is not there. Asked of every stay
    /// a reading could change (from the gray band up, and every one-photo stay, but not a shown stay
    /// mostly inside a place one walks into); it never makes one.
    public typealias Vision = @Sendable (RecallLandmarkCandidate, [UUID]) -> Bool?

    // MARK: Shapes

    struct Shape {
        let candidate: RecallLandmarkCandidate
        let parts: [E7Part]?
        /// How far from its point the landmark reaches at least: a place mapped only as a point stands for
        /// a disc this wide, and a statue, obelisk or tower is stood around, not in.
        let disc: Double
        let point: E7Point
        let rank: Int
        let extraTolerance: Double
        let minimumDwell: Double
        let south: Int32, north: Int32, west: Int32, east: Int32

        init(_ candidate: RecallLandmarkCandidate) {
            self.candidate = candidate
            parts = candidate.parts
            point = candidate.point
            let kind = candidate.placeClass
            disc = parts == nil ? Self.discRadius(kind) : Self.reach(kind)
            rank = parts == nil ? max(0, candidate.rank - 10) : candidate.rank
            extraTolerance = Self.isIndoor(kind) ? 25 : 0
            minimumDwell = Self.minimumDwell(kind)
            let points = parts?.flatMap(\.points) ?? [point]
            south = points.map(\.lat).min()!; north = points.map(\.lat).max()!
            west = points.map(\.lon).min()!; east = points.map(\.lon).max()!
        }
        /// Metres from a position to the landmark; zero inside it.
        func distance(_ position: E7Point) -> Double {
            let around = max(0, OfflinePlaceGeometry.metres(position, point) - disc)
            guard let parts else { return around }
            let footprint = OfflinePlaceGeometry.distance(from: position, to: parts)
            return disc > 0 ? min(footprint, around) : footprint
        }
        /// Whether a position is inside the mapped footprint itself; never for a place mapped as a point.
        func holds(_ position: E7Point) -> Bool { parts.map { OfflinePlaceGeometry.contains($0, position) } ?? false }
        /// The same, a point-only place counting its disc.
        func isInside(_ position: E7Point) -> Bool { parts == nil ? OfflinePlaceGeometry.metres(position, point) <= disc : holds(position) }
        /// A statue, fountain, plaque or other small thing: it names a stay only when it is as well
        /// known as the place it stands in.
        var isSmallObject: Bool {
            guard parts != nil, area >= 2_000 else { return true }
            return false
        }
        func tolerance(_ error: Double?) -> Double { min(80, max(15, error ?? 30)) + extraTolerance }
        /// How far a position inside a stay may drift and still belong to it (observation decks, indoors).
        func absorbRadius(_ error: Double?) -> Double { 2 * tolerance(error) + 150 }
        var area: Double { parts == nil ? 0 : Double(candidate.areaSquareMetres) }
        /// Whether `self` lies at least 90% inside `parent`.
        func isNested(in parent: Shape) -> Bool {
            guard let outer = parent.parts, candidate.key != parent.candidate.key, area < parent.area else { return false }
            let points = parts?.filter { !$0.inner }.flatMap(\.points) ?? [point]
            guard !points.isEmpty else { return false }
            let inside = points.filter { OfflinePlaceGeometry.contains(outer, $0) }.count
            return Double(inside) >= 0.9 * Double(points.count)
        }

        static func discRadius(_ kind: OfflinePlaceClass) -> Double {
            switch kind {
            case .memorial, .artwork: 40
            case .monument, .obelisk, .tower, .lighthouse, .viewpoint, .square: 60
            case .peak, .volcano: 150
            default: 50
            }
        }
        /// The same for a landmark with a footprint: only things seen from around them reach past it.
        static func reach(_ kind: OfflinePlaceClass) -> Double {
            switch kind {
            case .memorial, .artwork: 40
            case .monument, .obelisk, .tower, .lighthouse: 60
            default: 0
            }
        }
        static func isIndoor(_ kind: OfflinePlaceClass) -> Bool {
            switch kind {
            case .museum, .gallery, .placeOfWorship, .cathedral, .church, .temple, .mosque, .shrine, .synagogue,
                 .tower, .lighthouse, .observatory, .castle, .palace: true
            default: false
            }
        }
        /// A building is only visited by going in; grounds take a walk round.
        static func minimumDwell(_ kind: OfflinePlaceClass) -> Double {
            switch kind {
            case .museum, .gallery, .placeOfWorship, .cathedral, .church, .temple, .mosque, .shrine, .synagogue,
                 .castle, .palace, .theatre, .artsCentre: 600
            case .park, .garden, .zoo, .themePark, .stadium, .waterPark, .aquarium: 900
            default: 0
            }
        }
    }

    // MARK: Runs

    /// Positions at one landmark in one stretch of time.
    struct Run {
        let shape: Int
        var at: [Int]
        var absorbed: [Int]
        var members: [UUID] = []
        var start: Date, end: Date
        var score = 0.0
        var evidence = Evidence(dwellSeconds: 0, photos: 0, insideFraction: 0, headingHits: 0, vision: nil)
        var passes = false
    }

    /// Positions bucketed by about 550 m, so a landmark only measures the positions near it.
    struct Grid {
        static let cell = 50_000 // 0.005° in E7
        var buckets: [Int64: [Int]] = [:]
        init(_ samples: [Sample]) {
            for (index, sample) in samples.enumerated() { buckets[Self.key(sample.point.lat, sample.point.lon), default: []].append(index) }
        }
        static func key(_ lat: Int32, _ lon: Int32) -> Int64 {
            Int64(Int(floor(Double(lat) / Double(cell)))) << 32 | Int64(UInt32(bitPattern: Int32(floor(Double(lon) / Double(cell)))))
        }
        func near(_ shape: Shape, metres: Double) -> [Int] {
            let dLat = metres / OfflinePlaceGeometry.metresPerDegree * 1e7
            let dLon = dLat / max(0.05, cos(shape.point.latitude * .pi / 180))
            let south = Int(floor((Double(shape.south) - dLat) / Double(Self.cell))), north = Int(floor((Double(shape.north) + dLat) / Double(Self.cell)))
            let west = Int(floor((Double(shape.west) - dLon) / Double(Self.cell))), east = Int(floor((Double(shape.east) + dLon) / Double(Self.cell)))
            guard (north - south + 1) * (east - west + 1) <= 40_000 else { return buckets.values.flatMap { $0 } }
            var found: [Int] = []
            for y in south...north {
                for x in west...east {
                    found += buckets[Int64(y) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: x)))] ?? []
                }
            }
            return found
        }
    }

    /// The landmarks that have any position within their tolerance, with the days (indexes into
    /// `input.days`, -1 outside them) those positions fall on; the only ones worth keeping.
    public static func touched(_ input: Input) -> [Int64: Set<Int>] { touched(input, width: RoutingTuning.workers) }

    /// `transform` of each item in order, `width` at a time; `width` 1 is the plain loop. Only for the
    /// pure geometry below, which neither throws nor looks at the task, so the answers are the same at every width.
    static func eachInOrder<Item, Value>(_ items: [Item], width: Int, _ transform: (Item) -> Value) -> [Value] {
        guard width > 1, items.count > 1 else { return items.map(transform) }
        return (try? ParallelWork.orderedMap(items, width: width, observesTask: false, transform)) ?? items.map(transform)
    }

    /// The same, the landmarks measured `width` at a time (each one's positions are its own question).
    static func touched(_ input: Input, width: Int) -> [Int64: Set<Int>] {
        let samples = input.samples.sorted { $0.time < $1.time }
        let grid = Grid(samples)
        func day(_ time: Date) -> Int { input.days.firstIndex { $0.start <= time && time < $0.end } ?? -1 }
        let days = eachInOrder(input.candidates, width: width) { candidate -> Set<Int>? in
            let shape = Shape(candidate)
            let near = grid.near(shape, metres: shape.disc + 105).filter { shape.distance(samples[$0].point) <= shape.tolerance(samples[$0].error) }
            return near.isEmpty ? nil : Set(near.map { day(samples[$0].time) })
        }
        var keys: [Int64: Set<Int>] = [:]
        for (candidate, found) in zip(input.candidates, days) { if let found { keys[candidate.key] = found } }
        return keys
    }

    public static func recognize(_ input: Input, vision: Vision? = nil) -> [Visit] {
        recognize(input, vision: vision, width: RoutingTuning.workers)
    }

    /// `width`: how many threads the landmarks are worked on by (1: the calling thread alone). The visits,
    /// and the order `vision` is asked in, are the same at every width.
    public static func recognize(_ input: Input, width: Int, vision: Vision? = nil) -> [Visit] {
        recognize(input, vision: vision, width: width)
    }

    /// The same, the geometry of each landmark (the positions near it, what lies inside it, what holds
    /// a position) worked out `width` landmarks at a time and taken in landmark order; the stays are
    /// then decided in turn as before.
    static func recognize(_ input: Input, vision: Vision?, width: Int) -> [Visit] {
        let samples = input.samples.filter { $0.time.timeIntervalSince1970.isFinite }.sorted {
            $0.time != $1.time ? $0.time < $1.time : ($0.photoID?.uuidString ?? "") < ($1.photoID?.uuidString ?? "")
        }
        guard !samples.isEmpty else { return [] }
        let grid = Grid(samples)
        let days = input.days.sorted { $0.start < $1.start }
        let dayOf = samples.map { sample in days.firstIndex { $0.start <= sample.time && sample.time < $0.end } ?? -1 }
        let fast = input.fast.filter { $0.duration > 120 }

        // Only the landmarks some position comes close to; smaller first, so a museum is decided before its park.
        var shapes: [Shape] = [], near: [[Int: Double]] = []
        let measured = eachInOrder(input.candidates.sorted(by: { $0.key < $1.key }), width: width) { candidate -> (Shape, [Int: Double])? in
            let shape = Shape(candidate)
            var distances: [Int: Double] = [:]
            for index in grid.near(shape, metres: shape.disc + 2 * 105 + 150) {
                let distance = shape.distance(samples[index].point)
                if distance <= shape.absorbRadius(samples[index].error) { distances[index] = distance }
            }
            guard distances.contains(where: { $0.value <= shape.tolerance(samples[$0.key].error) }) else { return nil }
            return (shape, distances)
        }
        for case let (shape, distances)? in measured { shapes.append(shape); near.append(distances) }
        let order = shapes.indices.sorted { shapes[$0].area != shapes[$1].area ? shapes[$0].area < shapes[$1].area : shapes[$0].candidate.key < shapes[$1].candidate.key }
        var children: [Int: [Int]] = [:], carvers: [Int: [Int]] = [:]
        // The best-known place each small object stands in: a statue less known than its park names nothing.
        var outranked: [Int: Int] = [:]
        let parents = shapes.indices.filter { shapes[$0].parts != nil }
        let nestedIn = eachInOrder(parents, width: width) { parent in
            shapes.indices.filter { boxesMeet(shapes[$0], shapes[parent]) && shapes[$0].isNested(in: shapes[parent]) }
        }
        for (parent, inside) in zip(parents, nestedIn) {
            for child in inside {
                children[parent, default: []].append(child)
                // A museum in a park is the visit, the park only what is left; a minor statue in a famous
                // square is not, and the two are weighed against each other instead.
                if !shapes[child].isSmallObject || shapes[child].rank >= shapes[parent].rank { carvers[parent, default: []].append(child) }
                if shapes[child].isSmallObject { outranked[child] = max(outranked[child] ?? 0, shapes[parent].rank) }
            }
        }
        func nested(_ a: Int, _ b: Int) -> Bool { children[a]?.contains(b) == true || children[b]?.contains(a) == true }
        // A position inside a building or a small square is there, not at another place it is merely near.
        var holders: [Int: [Int]] = [:]
        let holding = shapes.indices.filter { shapes[$0].parts != nil && shapes[$0].area <= 50_000 }
        let held = eachInOrder(holding, width: width) { index in
            near[index].filter { $0.value == 0 && shapes[index].holds(samples[$0.key].point) }.map(\.key)
        }
        for (index, inside) in zip(holding, held) {
            for sample in inside { holders[sample, default: []].append(index) }
        }
        func heldElsewhere(_ sample: Int, from shape: Int) -> Bool {
            holders[sample]?.contains { $0 != shape && children[$0]?.contains(shape) != true } == true
        }

        // The stays at one landmark, before they are scored: `carved` holds its children's accepted stays.
        func stays(_ index: Int, carved: [Run]) -> [Run] {
            let shape = shapes[index]
            func isCarved(_ sample: Int) -> Bool { carved.contains { $0.start <= samples[sample].time && samples[sample].time <= $0.end } }
            // Going into another building or square on the way is leaving, however close it is.
            func breaks(_ sample: Int) -> Bool { isCarved(sample) || (!shape.holds(samples[sample].point) && heldElsewhere(sample, from: index)) }
            let distances = near[index]
            let at = distances.filter {
                $0.value <= shape.tolerance(samples[$0.key].error) && !isCarved($0.key)
                    && (shape.holds(samples[$0.key].point) || !heldElsewhere($0.key, from: index))
            }.map(\.key).sorted()
            var runs: [Run] = []
            var current: Run?
            for sample in at {
                guard var run = current, let last = run.at.last else {
                    current = Run(shape: index, at: [sample], absorbed: [], start: samples[sample].time, end: samples[sample].time); continue
                }
                let between = Array((last + 1)..<sample)
                if samples[sample].time.timeIntervalSince(samples[last].time) <= 90 * 60, dayOf[last] == dayOf[sample],
                   let absorbed = absorb(between, from: last, to: sample, samples: samples, shape: shape, distances: distances, carved: breaks) {
                    run.absorbed += absorbed; run.at.append(sample); run.end = samples[sample].time
                    current = run
                } else {
                    runs.append(run)
                    current = Run(shape: index, at: [sample], absorbed: [], start: samples[sample].time, end: samples[sample].time)
                }
            }
            if let current { runs.append(current) }
            return runs
        }
        func gated(_ index: Int, _ runs: [Run], leftover: Bool) -> [Gates] {
            runs.map { gates($0, shape: shapes[index], samples: samples, distances: near[index], estimated: input.estimated,
                             fast: fast, nights: input.nights, leftover: leftover) }
        }
        // A landmark no child carves (most of them) reads nothing another landmark decides: its stays and
        // their gates are worked out on all cores, in runs of landmarks taken in order. Only the vision
        // answers wait for the landmark's turn below, so they are asked in the same order at every width.
        let leaves = order.filter { carvers[$0] == nil }
        var leafGates: [Int: [Gates]] = [:]
        if width > 1, leaves.count >= 16 {
            let part = max(8, leaves.count / (width * 4) + 1)
            let parts = stride(from: 0, to: leaves.count, by: part).map { Array(leaves[$0..<min(leaves.count, $0 + part)]) }
            let found = ParallelWork.mapInOrder(parts, width: width) { part in part.map { gated($0, stays($0, carved: []), leftover: false) } }
            for (index, runs) in zip(leaves, found.joined()) { leafGates[index] = runs }
        }

        var runsOf: [Int: [Run]] = [:]
        for index in order {
            let shape = shapes[index]
            // A child's accepted stay is carved out of its parent: those positions were in the child.
            let carved = (carvers[index] ?? []).flatMap { child in (runsOf[child] ?? []).filter { $0.passes && $0.score >= acceptScore } }
            let isParent = !(carvers[index] ?? []).isEmpty
            let runs = (leafGates.removeValue(forKey: index) ?? gated(index, stays(index, carved: carved), leftover: isParent)).map { gates in
                var run = decided(gates, shape: shape, vision: vision)
                if let rank = outranked[index], shape.rank < rank { run.passes = false }
                return run
            }
            // What is left of a parent next to a child's stay goes with the child, when it is close to it.
            if isParent {
                for run in runs where !run.passes {
                    for child in carvers[index] ?? [] {
                        guard var childRuns = runsOf[child] else { continue }
                        for (position, childRun) in childRuns.enumerated() where childRun.passes && childRun.score >= acceptScore {
                            let joining = (run.at + run.absorbed).filter { sampleIndex in
                                guard let id = samples[sampleIndex].photoID, !childRun.members.contains(id) else { return false }
                                let time = samples[sampleIndex].time
                                let close = time >= childRun.start.addingTimeInterval(-600) && time <= childRun.end.addingTimeInterval(600)
                                return close && shapes[child].distance(samples[sampleIndex].point) <= shapes[child].absorbRadius(samples[sampleIndex].error)
                            }
                            guard !joining.isEmpty else { continue }
                            var grown = childRun
                            grown.members = (grown.members + joining.compactMap { samples[$0].photoID }).sorted { a, b in
                                time(of: a, samples: samples, estimated: input.estimated) < time(of: b, samples: samples, estimated: input.estimated)
                            }
                            for sampleIndex in joining {
                                grown.start = min(grown.start, samples[sampleIndex].time); grown.end = max(grown.end, samples[sampleIndex].time)
                            }
                            childRuns[position] = grown
                        }
                        runsOf[child] = childRuns
                    }
                }
            }
            runsOf[index] = runs
        }

        // Two unrelated landmarks that explain the same photos (half or more in common) about equally
        // well: neither is sure.
        let all = runsOf.values.flatMap { $0 }
        let gated = all.filter(\.passes)
        var final: [Run] = []
        for run in gated {
            var adjusted = run
            let mine = Set(run.members)
            if gated.contains(where: { other in
                guard other.shape != run.shape, !nested(other.shape, run.shape), other.start <= run.end, run.start <= other.end,
                      abs(other.score - run.score) <= 8 else { return false }
                let theirs = Set(other.members)
                return Double(mine.intersection(theirs).count) >= 0.5 * Double(mine.union(theirs).count)
            }) { adjusted.score -= 10 }
            if adjusted.score >= acceptScore { final.append(adjusted) }
        }
        // A stay the model read as somewhere else is kept, but gives its photos to another landmark that
        // explains them about as well (within the 8 points two guesses count as equal above); a clearly
        // better-placed guess keeps them.
        func standing(_ run: Run) -> Double { run.score - (run.evidence.vision == false ? 8 : 0) }
        final.sort {
            if standing($0) != standing($1) { return standing($0) > standing($1) }
            if ($0.evidence.vision == false) != ($1.evidence.vision == false) { return $1.evidence.vision == false }
            if $0.score != $1.score { return $0.score > $1.score }
            if shapes[$0.shape].area != shapes[$1.shape].area { return shapes[$0.shape].area < shapes[$1.shape].area }
            return shapes[$0.shape].candidate.key < shapes[$1.shape].candidate.key
        }
        var taken = Set<UUID>(), visits: [Visit] = []
        for run in final {
            // A photo is at one landmark: a stay sharing a few photos with a better one keeps the rest of
            // its own, one that is mostly the same photos gives way.
            let members = run.members.filter { !taken.contains($0) }
            guard !members.isEmpty, 2 * members.count >= run.members.count else { continue }
            taken.formUnion(members)
            // Another place the same photos could be at, once by name (the same place is often mapped twice).
            var seen: Set<String> = [shapes[run.shape].candidate.title]
            let alternatives = all.filter { $0.shape != run.shape && $0.start <= run.end && run.start <= $0.end }
                .sorted { $0.score != $1.score ? $0.score > $1.score : shapes[$0.shape].candidate.key < shapes[$1.shape].candidate.key }
                .compactMap { other -> Alternative? in
                    let candidate = shapes[other.shape].candidate
                    guard seen.insert(candidate.title).inserted else { return nil }
                    return Alternative(key: candidate.key, name: candidate.title, latitude: candidate.latitude, longitude: candidate.longitude,
                                       score: Int(other.score.rounded()), names: candidate.names.isEmpty ? nil : candidate.names)
                }
            visits.append(Visit(key: shapes[run.shape].candidate.key, memberPhotoIDs: members, start: run.start, end: run.end,
                                score: run.score, evidence: run.evidence, alternatives: Array(alternatives.prefix(3))))
        }
        let shapeOf = Dictionary(shapes.indices.map { (shapes[$0].candidate.key, $0) }, uniquingKeysWith: { a, _ in a })
        // Whether every position between two times is within 400 m of a landmark.
        func close(_ key: Int64, _ from: Date, _ to: Date) -> Bool {
            guard let index = shapeOf[key] else { return false }
            return samples.allSatisfy { $0.time <= from || $0.time >= to || shapes[index].distance($0.point) <= 400 }
        }
        return routine(joined(visits.sorted { $0.start != $1.start ? $0.start < $1.start : $0.key < $1.key }, days: days, close: close), days: days)
    }

    /// A landmark the trip came back to on four days or more is on its daily way (near where it stayed,
    /// worked or studied): only the first day's visit is kept.
    static func routine(_ visits: [Visit], days: [DateInterval]) -> [Visit] {
        func day(_ date: Date) -> Int { days.firstIndex { $0.start <= date && date < $0.end } ?? Int(date.timeIntervalSince1970 / 86_400) }
        let daysOf = Dictionary(grouping: visits, by: \.key).mapValues { Set($0.map { day($0.start) }) }
        return visits.filter { visit in
            guard let seen = daysOf[visit.key], seen.count >= 4 else { return true }
            return day(visit.start) == seen.min()
        }
    }

    /// Back-to-back stays at one landmark on one day, under 20 minutes apart with no other landmark
    /// between them and never further than 400 m from it, are one visit; the photos between stay outside it.
    static func joined(_ visits: [Visit], days: [DateInterval], close: (Int64, Date, Date) -> Bool) -> [Visit] {
        func day(_ date: Date) -> Int { days.firstIndex { $0.start <= date && date < $0.end } ?? -1 }
        var result: [Visit] = []
        for visit in visits {
            if let last = result.last, last.key == visit.key, visit.start.timeIntervalSince(last.end) <= 20 * 60,
               day(last.start) == day(visit.start), close(visit.key, last.end, visit.start) {
                let photos = last.evidence.photos + visit.evidence.photos
                let inside = (last.evidence.insideFraction * Double(last.evidence.photos) + visit.evidence.insideFraction * Double(visit.evidence.photos))
                    / Double(max(1, photos))
                let evidence = Evidence(dwellSeconds: max(last.end, visit.end).timeIntervalSince(last.start), photos: photos,
                    insideFraction: inside, headingHits: last.evidence.headingHits + visit.evidence.headingHits,
                    vision: last.evidence.vision ?? visit.evidence.vision)
                var seen = Set(last.alternatives.map(\.key))
                let alternatives = last.alternatives + visit.alternatives.filter { seen.insert($0.key).inserted }
                result[result.count - 1] = Visit(key: last.key, memberPhotoIDs: last.memberPhotoIDs + visit.memberPhotoIDs, start: last.start,
                    end: max(last.end, visit.end), score: max(last.score, visit.score), evidence: evidence, alternatives: Array(alternatives.prefix(3)))
            } else {
                result.append(visit)
            }
        }
        return result
    }

    static func boxesMeet(_ a: Shape, _ b: Shape) -> Bool {
        a.south <= b.north && b.south <= a.north && a.west <= b.east && b.west <= a.east
    }

    private static func time(of id: UUID, samples: [Sample], estimated: [EstimatedPhoto]) -> Date {
        samples.first { $0.photoID == id }?.time ?? estimated.first { $0.id == id }?.time ?? .distantFuture
    }

    /// The positions between two at the landmark, when they belong to the same stay: none, or a short
    /// excursion (under 10 minutes) that stays close (an observation deck, drift indoors) or jumps out and
    /// straight back (faster than 3 m/s both ways). Nil when it is leaving: going further, or slowly.
    static func absorb(_ between: [Int], from: Int, to: Int, samples: [Sample], shape: Shape,
                       distances: [Int: Double], carved: (Int) -> Bool) -> [Int]? {
        guard let first = between.first, let last = between.last else { return [] }
        guard !between.contains(where: carved), samples[last].time.timeIntervalSince(samples[first].time) < 600 else { return nil }
        let far = between.filter { index in
            guard let distance = distances[index] else { return true }
            return distance > shape.absorbRadius(samples[index].error)
        }
        if let firstFar = far.first, let lastFar = far.last {
            func speed(_ a: Int, _ b: Int) -> Double {
                let seconds = samples[b].time.timeIntervalSince(samples[a].time)
                let metres = OfflinePlaceGeometry.metres(samples[a].point, samples[b].point)
                return seconds > 0 ? metres / seconds : (metres > 0 ? .infinity : 0)
            }
            guard speed(firstFar - 1, firstFar) > 3, speed(lastFar, lastFar + 1) > 3 else { return nil }
        }
        return between
    }

    /// Gates and score of one stay.
    static func evaluate(_ input: Run, shape: Shape, samples: [Sample], distances: [Int: Double], estimated: [EstimatedPhoto],
                         fast: [DateInterval], nights: [DateInterval] = [], leftover: Bool, vision: Vision?) -> Run {
        decided(gates(input, shape: shape, samples: samples, distances: distances, estimated: estimated, fast: fast, nights: nights,
                      leftover: leftover), shape: shape, vision: vision)
    }

    /// A stay's gates and score before the local vision model is asked about it.
    struct Gates {
        var run: Run
        let score: Double, passes: Bool, single: Bool, unchangeable: Bool
        let inside: Double, fixDwell: Double
    }

    static func gates(_ input: Run, shape: Shape, samples: [Sample], distances: [Int: Double], estimated: [EstimatedPhoto],
                      fast: [DateInterval], nights: [DateInterval], leftover: Bool) -> Gates {
        var run = input
        let atPhotos = run.at.compactMap { index in samples[index].photoID.map { (index, $0) } }
        let absorbedPhotos = run.absorbed.compactMap { samples[$0].photoID }
        let dwell = run.end.timeIntervalSince(run.start)
        let photoTimes = atPhotos.map { samples[$0.0].time }
        let photoSpan = (photoTimes.max() ?? run.start).timeIntervalSince(photoTimes.min() ?? run.start)
        let fixTimes = run.at.filter { samples[$0].photoID == nil }.map { samples[$0].time }
        let fixDwell = (fixTimes.max() ?? run.start).timeIntervalSince(fixTimes.min() ?? run.start)
        var speeds: [Double] = []
        for (a, b) in zip(run.at, run.at.dropFirst()) {
            let seconds = samples[b].time.timeIntervalSince(samples[a].time)
            if seconds > 0 { speeds.append(OfflinePlaceGeometry.metres(samples[a].point, samples[b].point) / seconds) }
        }
        let median = speeds.isEmpty ? 0 : speeds.sorted()[speeds.count / 2]
        let inside = Double(run.at.filter { shape.isInside(samples[$0].point) }.count) / Double(max(1, run.at.count))
        var headingHits = 0
        for index in run.at + run.absorbed {
            guard let heading = samples[index].heading, !shape.isInside(samples[index].point) else { continue }
            let bearing = OfflinePlaceGeometry.bearing(from: samples[index].point, to: shape.point)
            let difference = abs(((heading - bearing).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
            if difference <= 30 { headingHits += 1 }
        }
        let photoIDs = atPhotos.map(\.1) + absorbedPhotos

        // Estimated photos join by their time, close to the landmark; they never make a stay.
        let joining = estimated.filter { photo in
            photo.time >= run.start && photo.time <= run.end && !photoIDs.contains(photo.id) && shape.distance(photo.point) <= shape.absorbRadius(nil)
        }
        let photos = atPhotos.count + absorbedPhotos.count + joining.filter(\.setAside).count
        let times = Dictionary((run.at + run.absorbed).compactMap { index in samples[index].photoID.map { ($0, samples[index].time) } }
            + joining.map { ($0.id, $0.time) }, uniquingKeysWith: { first, _ in first })
        run.members = times.keys.sorted { times[$0]! != times[$1]! ? times[$0]! < times[$1]! : $0.uuidString < $1.uuidString }

        let minutes = dwell / 60
        var score = 0.25 * Double(shape.rank) + 25 * min(1, log(1 + minutes) / log(21)) + Double(min(photos, 8)) * 2.5 + 15 * inside
        if headingHits > 0 { score += 5 }
        run.evidence = Evidence(dwellSeconds: dwell, photos: photos, insideFraction: inside, headingHits: headingHits, vision: nil)

        let rides = fast.contains { interval in
            photoTimes.contains { $0 > interval.start.addingTimeInterval(60) && $0 < interval.end.addingTimeInterval(-60) }
        }
        let stays = dwell >= 300 || (atPhotos.count >= 3 && photoSpan >= 120)
        let moving = leftover && median > 0.8 && OfflinePlaceGeometry.metres(samples[run.at.first!].point, samples[run.at.last!].point) > 400
        // A place mapped only as a point names a stay only when it is well known.
        let known = shape.parts != nil || shape.candidate.rank >= 40
        // An hour beside a statue, or outside a building, with hardly a photo of it was spent at something
        // else nearby (a hotel, a café).
        let idle = (shape.isSmallObject || inside < 0.5) && dwell > 1800 && Double(photos) * 600 < dwell
        // Mostly the night's stay beside it, never inside it: where the trip slept, not a visit.
        let slept = inside < 0.5
            && 2 * run.at.filter { index in nights.contains { $0.contains(samples[index].time) } }.count > run.at.count
        let passes = !atPhotos.isEmpty && stays && dwell >= shape.minimumDwell && median <= 2 && !rides && !moving && known && !idle && !slept
        let single = photos == 1
        // A shown stay whose positions are mostly inside a place one walks into is not asked: a no is
        // outweighed (below) and a yes would change nothing that shows.
        let unchangeable = !single && score >= acceptScore && !shape.isSmallObject && inside >= 0.5
        return Gates(run: run, score: score, passes: passes, single: single, unchangeable: unchangeable, inside: inside, fixDwell: fixDwell)
    }

    /// The stay once the local vision model, when it may change it, was asked.
    static func decided(_ gates: Gates, shape: Shape, vision: Vision?) -> Run {
        var run = gates.run, score = gates.score, passes = gates.passes
        if passes, let vision, !gates.unchangeable, score >= grayBand || gates.single {
            var answer = vision(shape.candidate, run.members)
            // Positions mostly inside a place one walks into outweigh a no: three photos of its grounds or
            // a corner of it can look like anywhere. A statue, a fountain or a place mapped as a point is
            // not seen from the positions alone.
            if answer == false, !shape.isSmallObject, gates.inside >= 0.5 { answer = nil }
            run.evidence.vision = answer
            // Yes raises the guess (a gray-band stay shows); no keeps the score, so a shown guess is kept,
            // only demoted, and a gray-band one stays hidden.
            if answer == true { score += 10 }
        }
        if gates.single {
            passes = passes && shape.rank >= 60 && gates.fixDwell >= 300 && (run.evidence.headingHits > 0 || run.evidence.vision == true)
        }
        run.score = score
        run.passes = passes
        return run
    }
}
