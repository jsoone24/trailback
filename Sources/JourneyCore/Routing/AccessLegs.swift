import Foundation

/// The walk to the road a vehicle leg starts on, and from the road it ends on to where the photo was
/// taken: a car, taxi or bus stops at the kerb, and a photo at a monument, a beach or a square is often
/// a few hundred metres from any road a car may use while it stands on a footway. Without these walks the
/// vehicle's road could not reach the photo, and the hop was drawn as a straight line.
///
/// Rules, the same everywhere (no region, place or dataset is named):
/// - An end wants a walk when the nearest road the vehicle may use is more than `triggerExcessMeters`
///   farther from it than the nearest way open on foot, and that way is within `walkingSnapMeters`.
/// - From that end a walk of at most `farthestWalkMeters` along ways open on foot reaches the roads the
///   vehicle may use. A boarding point must be on a road people may walk on: never a motorway, a motorway
///   link or a road closed on foot (the hop's other end, already in the vehicle, needs no such point).
/// - One search chooses the boarding and alighting points together, by the walking time at
///   `walkingMetersPerSecond` plus the vehicle's least time under its speed profile.
/// - The whole must fit the time between the photos with `slackSeconds` to spare; otherwise there is no
///   plan and the hop falls through to the next rule of the ladder (its straight line).
/// - A walk shorter than `shortestLegMeters` is not drawn as a leg: the faint join to the photo covers it.
/// Every leg is inferred and drawn in the dashed inferred style; nothing here is observed.
public enum AccessLegs {
    /// Written on the rows these rules were applied to, so rows of earlier rules are looked at again.
    /// v2: an area that reaches an end neither on foot nor by road no longer answers that no walk is
    /// wanted (`Outcome.notReached`); the empty rows v1 saved from such an area are looked for again.
    public static let version = "access-legs-v2"
    public static let walkingMetersPerSecond = 1.4
    public static let farthestWalkMeters = OwnerRouteLegRouter.farReach
    public static let walkingSnapMeters = 150.0
    public static let triggerExcessMeters = 60.0
    public static let shortestLegMeters = 60.0
    public static let slackSeconds = 20.0
    /// How far around an end the ways are gathered for its walk.
    static let neighbourhoodMeters = farthestWalkMeters + walkingSnapMeters + 100
    /// How far out the vehicle's nearest road is looked for to decide whether an end wants a walk.
    static let vehicleLookupMeters = 1_000.0
    /// The most boarding points offered to the vehicle search at each end (the nearest on each road first).
    static let mostBoardingPoints = 12

    // MARK: Walk, then ride (R2)

    /// Whether a hop planned as a walk may be split into a walk, a ride and a walk. Off: a walk stays a walk.
    /// Off since replaying recorded trips: it took brisk walks of 1.5 to 1.6 m/s over 1 to 3 km for rides,
    /// and it did not take the fast walk it was meant for, whose ride ran twice as far as the footpath.
    public static let splitsFastWalks = false
    /// A walking pace kept up over a long way. A walk along the footpaths faster than this, over more than
    /// `splitWalkMeters`, was most likely partly a ride.
    public static let sustainedWalkingMetersPerSecond = 1.5
    public static let splitWalkMeters = 1_000.0

    /// Whether a walk `meters` long along the footpaths in `seconds` is too fast to have been walked all
    /// the way. A judgement, not a fitted value: the owner's 도보 overrides it.
    public static func isTooFastForAWalk(meters: Double, seconds: Double) -> Bool {
        meters > splitWalkMeters && seconds > 0 && meters / seconds > sustainedWalkingMetersPerSecond
    }

    // MARK: Plan

    public struct Plan: Equatable, Sendable {
        /// From the start photo to the boarding point; empty when none is drawn.
        public let startWalk: [GeoCoordinate]
        public let drive: [GeoCoordinate]
        /// From the alighting point to the end photo; empty when none is drawn.
        public let endWalk: [GeoCoordinate]
        public let driveWayIDs: [Int64]
        /// Metres walked, drawn or not (a walk under `shortestLegMeters` still takes its time).
        public let startWalkMeters: Double
        public let driveMeters: Double
        public let endWalkMeters: Double
        /// The vehicle's least time under its speed profile.
        public let driveSeconds: Double
        /// Whether each end walks to or from the road (drawn or not): the vehicle's line then begins or ends
        /// at a boarding point, not where the vehicle's road passes nearest the photo.
        public var walksAtStart = false
        public var walksAtEnd = false

        public var seconds: Double { (startWalkMeters + endWalkMeters) / AccessLegs.walkingMetersPerSecond + driveSeconds }
        /// Metres of the walks drawn as legs.
        public var drawnStartWalkMeters: Double { startWalk.isEmpty ? 0 : startWalkMeters }
        public var drawnEndWalkMeters: Double { endWalk.isEmpty ? 0 : endWalkMeters }
        /// The whole line, walk, ride and walk, each shared point once.
        public var geometry: [GeoCoordinate] {
            var line = startWalk
            for part in [drive, endWalk] {
                for point in part where line.last.map({ GeoMath.distance($0, point) >= 0.01 }) ?? true { line.append(point) }
            }
            return line
        }
        public var distanceMeters: Double { drawnStartWalkMeters + driveMeters + drawnEndWalkMeters }
    }

    public enum Outcome: Equatable, Sendable {
        /// Neither end wants a walk: the vehicle's own road reaches both.
        case notWanted
        /// An end wants a walk, and no walk and ride fits (none reaches a road, or it is too slow).
        case unfit
        /// The area reaches an end neither on foot (no way open on foot within `walkingSnapMeters`) nor by
        /// the vehicle's road (none within the vehicle's snap, or `walkingSnapMeters` when that is less): it holds too little ground there to tell
        /// whether a walk is wanted, and another area may.
        case notReached
        case planned(Plan)
        public var plan: Plan? { if case .planned(let plan) = self { plan } else { nil } }
    }

    /// The ways with a node within `radius` of any of `points`, whole, and their nodes.
    static func neighbourhood(_ network: RoadNetwork, around points: [GeoCoordinate], radius: Double) -> RoadNetwork {
        let boxes = points.map { point -> (south: Double, north: Double, west: Double, east: Double) in
            let latitude = radius / 111_195, longitude = radius / (111_195 * max(0.01, cos(point.latitude * .pi / 180)))
            return (point.latitude - latitude, point.latitude + latitude, point.longitude - longitude, point.longitude + longitude)
        }
        func near(_ coordinate: GeoCoordinate) -> Bool {
            zip(points, boxes).contains { point, box in
                coordinate.latitude >= box.south && coordinate.latitude <= box.north && coordinate.longitude >= box.west
                    && coordinate.longitude <= box.east && GeoMath.distance(point, coordinate) <= radius
            }
        }
        var nodes: [Int64: NetworkNode] = [:], ways: [NetworkWay] = []
        for way in network.ways where way.tags["highway"] != nil {
            guard way.nodeIDs.contains(where: { network.nodes[$0].map { near($0.coordinate) } ?? false }) else { continue }
            ways.append(way)
            for id in way.nodeIDs { if let node = network.nodes[id] { nodes[id] = node } }
        }
        let kept = Set(ways.map(\.id))
        return RoadNetwork(nodes: nodes, ways: ways, restrictions: network.restrictions.filter { relation in
            relation.members.contains { $0.type == "way" && kept.contains($0.ref) }
        }, warnings: [])
    }

    /// The least distance from a point to a line, on a local flat projection (a few kilometres at most).
    public static func distance(from point: GeoCoordinate, to line: [GeoCoordinate]) -> Double {
        guard let first = line.first else { return .infinity }
        guard line.count > 1 else { return GeoMath.distance(point, first) }
        let scale = cos(point.latitude * .pi / 180) * 111_195
        func xy(_ c: GeoCoordinate) -> (Double, Double) { ((c.longitude - point.longitude) * scale, (c.latitude - point.latitude) * 111_195) }
        var best = Double.infinity
        for (a, b) in zip(line, line.dropFirst()) {
            let (ax, ay) = xy(a), (bx, by) = xy(b)
            let dx = bx - ax, dy = by - ay, length = dx * dx + dy * dy
            let t = length > 0 ? max(0, min(1, -(ax * dx + ay * dy) / length)) : 0
            best = min(best, hypot(ax + t * dx, ay + t * dy))
        }
        return best
    }

    /// A road a vehicle may be boarded or left on: open to the vehicle, open on foot, and no motorway.
    static func isBoardable(_ way: NetworkWay, vehicle: RoadMode) -> Bool {
        let highway = way.tags["highway"] ?? ""
        return !["motorway", "motorway_link"].contains(highway) && !NetworkAccess.directions(tags: way.tags, mode: vehicle).isEmpty
            && !NetworkAccess.directions(tags: way.tags, mode: .walking).isEmpty
    }

    /// The nearest distance from `point` to a road of the index's mode, within `within`; nil when none.
    static func nearestRoad(_ index: NetworkSnapper.Index, _ point: GeoCoordinate, within: Double) -> Double? {
        (try? index.splice([point], maximumDistance: min(1_000, within), wideningWays: [:]))?.snaps.first?.map(\.distanceMeters).min()
    }

    /// The walk, ride and walk between two photos `availableSeconds` apart.
    /// - Parameters:
    ///   - vehicleIndex: the vehicle's snap index; its network must hold the ways open on foot as well.
    ///   - vehicleNavigator: the vehicle's graph over that network.
    ///   - vehicleSnapMeters: how far an end that wants no walk may be from the vehicle's road.
    ///   - walks: which ends may have a walk at all (an end placed by the journey before has none).
    ///   - forcing: treats both allowed ends as wanting a walk (a walk then ride, `isTooFastForAWalk`).
    static func plan(vehicleIndex: NetworkSnapper.Index, vehicleNavigator: RoadRouter.Navigator, from: GeoCoordinate, to: GeoCoordinate,
                            availableSeconds: Double, vehicleSnapMeters: Double = 100, walks: (start: Bool, end: Bool) = (true, true),
                            forcing: Bool = false) throws -> Outcome {
        let vehicle = vehicleNavigator.mode
        guard vehicle != .walking, availableSeconds > 0 else { return .notWanted }
        let ends = [from, to]
        let network = vehicleIndex.indexedNetwork
        let local = neighbourhood(network, around: ends.enumerated().filter { [walks.start, walks.end][$0.offset] }.map(\.element),
            radius: neighbourhoodMeters)
        guard !local.ways.isEmpty else { return .notReached }
        let walkIndex = try NetworkSnapper.Index(network: local, mode: .walking, selection: .componentCoverage)
        let walkNavigator = try RoadRouter.Navigator(network: local, mode: .walking)
        // Which ends want a walk.
        var wants = [false, false], walkSnaps: [[NetworkSnap]] = [[], []]
        var splices: [NetworkSplice?] = [nil, nil]
        var unreached = false
        for slot in 0..<2 where [walks.start, walks.end][slot] {
            guard let splice = try? walkIndex.splice([ends[slot]], maximumDistance: walkingSnapMeters, wideningWays: [:]),
                  let walking = splice.snaps.first?.map(\.distanceMeters).min() else {
                // No way open on foot near the end: only the vehicle's own road can reach it here, and only
                // within a walk's snap. The vehicle's snap widens with a long hop, and an area holding just
                // the fringe of its streets near the end would then still seem to reach it.
                if nearestRoad(vehicleIndex, ends[slot], within: min(vehicleSnapMeters, walkingSnapMeters)) == nil { unreached = true }
                continue
            }
            let road = nearestRoad(vehicleIndex, ends[slot], within: vehicleLookupMeters)
            if forcing || road.map({ $0 - walking > triggerExcessMeters }) ?? true {
                wants[slot] = true; walkSnaps[slot] = splice.snaps[0]; splices[slot] = splice
            }
        }
        guard wants.contains(true) else { return unreached ? .notReached : .notWanted }
        // Each walking end: how far every node is on foot, and the roads it reaches.
        let wayByNode: [Int64: [NetworkWay]] = local.ways.reduce(into: [:]) { map, way in
            for id in Set(way.nodeIDs) { map[id, default: []].append(way) }
        }
        var reached: [[Int64: (meters: Double, previous: Int64?)]] = [[:], [:]]
        var walkers: [RoadRouter.Navigator?] = [nil, nil]
        var choices: [[Int64: Double]] = [[:], [:]]
        for slot in 0..<2 where wants[slot] {
            guard let splice = splices[slot] else { return .unfit }
            let walker = try walkNavigator.spliced(splice)
            let starts = Dictionary(walkSnaps[slot].map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min)
            let reach = walker.reach(from: starts, within: farthestWalkMeters)
            // The nearest point on each road the vehicle may be boarded on, nearest first.
            var nearestOnWay: [Int64: (node: Int64, meters: Double)] = [:]
            for (node, found) in reach where local.nodes[node] != nil && vehicleNavigator.coordinate(node) != nil {
                for way in wayByNode[node] ?? [] where isBoardable(way, vehicle: vehicle) {
                    if nearestOnWay[way.id].map({ (found.meters, node) < ($0.meters, $0.node) }) ?? true { nearestOnWay[way.id] = (node, found.meters) }
                }
            }
            let offered = nearestOnWay.values.sorted { ($0.meters, $0.node) < ($1.meters, $1.node) }
            var picked: [Int64: Double] = [:]
            for entry in offered where picked.count < mostBoardingPoints { picked[entry.node] = min(picked[entry.node] ?? .infinity, entry.meters) }
            guard !picked.isEmpty else { return .unfit }
            reached[slot] = reach; walkers[slot] = walker; choices[slot] = picked
        }
        // The ends that want no walk are joined to the vehicle's road as usual.
        var navigator = vehicleNavigator
        let plain = (0..<2).filter { !wants[$0] }
        if !plain.isEmpty {
            let splice = try vehicleIndex.splice(plain.map { ends[$0] }, maximumDistance: min(1_000, vehicleSnapMeters), wideningWays: [:])
            navigator = try vehicleNavigator.spliced(splice)
            for (offset, slot) in plain.enumerated() {
                choices[slot] = Dictionary(splice.snaps[offset].filter { $0.distanceMeters <= vehicleSnapMeters }.map { ($0.nodeID, $0.distanceMeters) },
                    uniquingKeysWith: min)
                if choices[slot].isEmpty { return .unfit }
            }
        }
        // Walking time and the vehicle's time, in one measure: a metre on foot costs as long as it takes.
        let route: RoadRouter.Navigator.Route?
        do {
            route = try navigator.route(through: choices, objective: .time, snapWeight: navigator.fastest / walkingMetersPerSecond,
                maximumVisitedStates: 400_000)
        } catch is RoadRouter.SearchLimitExceeded { return .unfit }
        guard let route, let board = route.chosen.first, let alight = route.chosen.last else { return .unfit }
        var drive: [GeoCoordinate] = []
        for node in route.nodeIDs {
            guard let point = navigator.coordinate(node) else { return .unfit }
            if drive.last != point { drive.append(point) }
        }
        guard drive.count >= 2 else { return .unfit }
        /// The walk from the photo of `slot` to `node`, photo first; and its metres.
        func walk(_ slot: Int, to node: Int64) -> (line: [GeoCoordinate], meters: Double)? {
            guard wants[slot], let walker = walkers[slot], let meters = reached[slot][node]?.meters else { return nil }
            var chain: [GeoCoordinate] = [], cursor: Int64? = node
            while let id = cursor, let step = reached[slot][id] {
                if let point = walker.coordinate(id), chain.last != point { chain.append(point) }
                cursor = step.previous
            }
            if chain.last != ends[slot] { chain.append(ends[slot]) }
            return (Array(chain.reversed()), meters)
        }
        let first = walk(0, to: board), last = walk(1, to: alight).map { (line: Array($0.line.reversed()), meters: $0.meters) }
        func drawn(_ leg: (line: [GeoCoordinate], meters: Double)?) -> [GeoCoordinate] {
            guard let leg, leg.meters >= shortestLegMeters, leg.line.count >= 2 else { return [] }
            return leg.line
        }
        let plan = Plan(startWalk: drawn(first), drive: drive, endWalk: drawn(last), driveWayIDs: route.wayIDs,
            startWalkMeters: first?.meters ?? 0, driveMeters: route.meters, endWalkMeters: last?.meters ?? 0, driveSeconds: route.seconds)
        var walked = plan
        walked.walksAtStart = wants[0]; walked.walksAtEnd = wants[1]
        guard walked.seconds <= availableSeconds + slackSeconds else { return .unfit }
        return .planned(walked)
    }
}

extension AccessLegs {
    /// One leg of a move as its itinerary line tells it: walked, or by the move's vehicle.
    public struct Leg: Equatable, Sendable {
        public let walks: Bool
        public let meters: Double
        public init(walks: Bool, meters: Double) { self.walks = walks; self.meters = meters }
    }

    /// A walk no longer than this, and shorter than `foldedWalkSeconds` at walking pace, is told as part of
    /// the ride: getting out at the door is not a leg of its own.
    public static let foldedWalkMeters = 150.0
    public static let foldedWalkSeconds = 120.0

    /// The legs of a move whose drawn line of `meters` walks `walk` at its ends and between its rides
    /// (`NetworkPath.AccessWalk.inner`): a walk, the ride, a walk, in order along the line; a short walk
    /// (`foldedWalkMeters`, `foldedWalkSeconds`) is counted in the ride beside it. A line with no walk to
    /// tell is one leg.
    public static func legs(meters: Double, walk: NetworkPath.AccessWalk?) -> [Leg] {
        guard let walk else { return [Leg(walks: false, meters: meters)] }
        func told(_ walked: Double) -> Bool {
            walked > foldedWalkMeters || walked / walkingMetersPerSecond >= foldedWalkSeconds
        }
        let start = told(walk.startMeters) ? walk.startMeters : 0, end = told(walk.endMeters) ? walk.endMeters : 0
        let inner = (walk.inner ?? []).filter { told($0.meters) }.sorted { $0.alongMeters < $1.alongMeters }
        var legs = start > 0 ? [Leg(walks: true, meters: start)] : []
        var at = start
        for walked in inner {
            legs.append(Leg(walks: false, meters: max(0, walked.alongMeters - at)))
            legs.append(Leg(walks: true, meters: walked.meters))
            at = walked.alongMeters + walked.meters
        }
        legs.append(Leg(walks: false, meters: max(0, meters - end - at)))
        return legs + (end > 0 ? [Leg(walks: true, meters: end)] : [])
    }
}
