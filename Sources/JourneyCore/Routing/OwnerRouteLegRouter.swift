import Foundation

/// Finds the line of one leg of a route the owner draws: from one clicked point to the next.
public protocol RecallRouteLegRouting: Sendable {
    func leg(from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode) async throws -> RecallOwnerRoute.Leg
    /// The stored areas it routes in, as "id|digest"; nil when it cannot tell. A road leg found in an
    /// area not among them was found in an older copy of the roads and is found again.
    var areaKeys: Set<String>? { get }
}
public extension RecallRouteLegRouting {
    var areaKeys: Set<String>? { nil }
}
public extension RecallOwnerRoute.Leg {
    /// "id|digest" of the area a road leg was found in.
    var areaKey: String? { datasetID.map { "\($0.uuidString)|\(datasetDigest ?? "")" } }
}

/// Routes drawn legs along the stored road areas, fast enough to follow every click: each area is read
/// and parsed once, and its snap index and routing graph are built once per mode and kept. Only the
/// leg asked for is searched. No area is fetched: a leg no stored area holds, or that no road joins,
/// comes back as an unrouted straight link. Separate from the library actor, so drawing never waits
/// behind a running route computation once its areas are read.
///
/// A leg is looked for first in one area holding both its ends. A leg longer than one streets area, or
/// whose road leaves the narrow band of streets kept along it, is then looked for in the areas along its
/// own line joined into one network (their ways share OpenStreetMap ids, so they meet where the areas
/// overlap). A walk or a ride that no path open to it joins (a bridge or an airport reached only by a
/// motorway) is last looked for along every road, the fast ones included.
public actor OwnerRouteLegRouter: RecallRouteLegRouting {
    public typealias Bytes = @Sendable (UUID) async throws -> Data
    /// How far a clicked point may lie from a road it is joined to.
    static let reach = 150.0
    /// A point dropped in the water beside a waterfront road, or in a field or a block with no street mapped
    /// through it, is joined to one of the nearest roads this far away, so its legs still follow the
    /// roads instead of falling back to a faint straight link. Such a leg starts (or ends) where it meets
    /// that road, not at the point: the drawing sets a clicked point there, and joins a photo to it with
    /// a straight piece. Farther than this, the owner meant somewhere no road goes.
    public static let farReach = 500.0
    /// A photo taken inside a large site (an airport, a port, a park, a campus) can lie farther than
    /// `farReach` from any road open to the leg's mode. Its leg is joined to one of the nearest roads
    /// this far away; the leg's line then starts (or ends) on that road and the straight piece to the
    /// point is drawn as an unknown link, never as part of the road.
    public static let siteReach = 2_000.0
    /// The most areas, and road nodes, one joined network for a leg holds.
    static let mostJoinedAreas = 12
    static let mostJoinedNodes = 1_500_000
    /// How many joined networks are kept ready: a click reroutes the two legs at the point.
    static let keptJoined = 4
    private struct Prepared: Sendable {
        let index: NetworkSnapper.Index
        let navigator: RoadRouter.Navigator
    }
    private struct Area {
        let network: RoadNetwork
        var prepared: [RoadMode: Prepared] = [:]
    }
    public nonisolated let areas: [OwnerRouteArea]
    public nonisolated var areaKeys: Set<String>? { Set(areas.map { "\($0.id.uuidString)|\($0.digest)" }) }
    private let bytes: Bytes
    private let maximumAreas: Int
    private let maximumNodes: Int
    private var parsed: [UUID: Area] = [:]
    private var order: [UUID] = []
    private var loading: [UUID: Task<RoadNetwork, Error>] = [:]
    /// The snap index and routing graph being built, by "area|mode": two legs asking at once share one build.
    private var preparing: [String: Task<Prepared, Error>] = [:]
    private var unreadable = Set<UUID>()
    /// Joined networks of several areas, by "ids|mode|any", the most recently used last.
    private var joined: [String: Prepared] = [:]
    private var joinedOrder: [String] = []
    /// How many areas were parsed, for tests.
    public private(set) var parseCount = 0

    public init(areas: [OwnerRouteArea], maximumAreas: Int = 16, maximumNodes: Int = 4_000_000, bytes: @escaping Bytes) {
        self.areas = areas; self.bytes = bytes
        self.maximumAreas = max(1, maximumAreas); self.maximumNodes = maximumNodes
    }

    static func roadMode(_ mode: TravelMode) -> RoadMode? {
        switch mode {
        case .walking: .walking
        case .cycling: .cycling
        case .road: .driving
        default: nil
        }
    }

    /// The areas a leg can be found in, best first: each holds both ends with a margin; the most detailed
    /// first, and for a walk or a ride a streets area before a main-roads one.
    nonisolated func candidates(from: GeoCoordinate, to: GeoCoordinate, mode: RoadMode) -> [OwnerRouteArea] {
        Self.candidates(areas, from: from, to: to, mode: mode)
    }
    static func candidates(_ areas: [OwnerRouteArea], from: GeoCoordinate, to: GeoCoordinate, mode: RoadMode) -> [OwnerRouteArea] {
        areas.filter { $0.extent.contains(from, marginMeters: Self.farReach) && $0.extent.contains(to, marginMeters: Self.farReach) }
            .sorted { a, b in
                let pa = mode != .driving && a.includesTransportWays, pb = mode != .driving && b.includesTransportWays
                if pa != pb { return !pa }
                return a.density == b.density ? a.id.uuidString < b.id.uuidString : a.density > b.density
            }
    }

    /// The areas the leg's own line passes through or near, joined to route a leg no one area holds: streets
    /// areas first, nearest the leg's middle first, then main-roads ones, up to `mostJoinedAreas` and
    /// `mostJoinedNodes`. An area counts when it lies within the corridor margin of a point along the line.
    nonisolated func corridor(from: GeoCoordinate, to: GeoCoordinate) -> [OwnerRouteArea] {
        let meters = GeoMath.distance(from, to)
        let margin = min(10_000, max(Self.siteReach, meters / 4))
        let steps = max(1, min(64, Int(meters / 1_000)))
        let samples = (0...steps).compactMap { step -> GeoCoordinate? in
            step == 0 ? from : step == steps ? to : GeoMath.interpolate(from, to, fraction: Double(step) / Double(steps))
        }
        let middle = GeoMath.interpolate(from, to, fraction: 0.5) ?? from
        func distance(_ area: OwnerRouteArea) -> Double {
            let longitude = (area.extent.west + area.extent.longitudeSpan / 2 + 180).truncatingRemainder(dividingBy: 360) - 180
            guard let center = try? GeoCoordinate(latitude: (area.extent.south + area.extent.north) / 2, longitude: longitude) else { return .infinity }
            return GeoMath.distance(center, middle)
        }
        let near = areas.filter { area in samples.contains { area.extent.contains($0, marginMeters: margin) } }
            .map { (area: $0, distance: distance($0)) }
            .sorted { a, b in
                if a.area.includesTransportWays != b.area.includesTransportWays { return !a.area.includesTransportWays }
                return a.distance == b.distance ? a.area.id.uuidString < b.area.id.uuidString : a.distance < b.distance
            }
        var chosen: [OwnerRouteArea] = [], nodes = 0
        for (area, _) in near where chosen.count < Self.mostJoinedAreas && nodes + area.nodeCount <= Self.mostJoinedNodes {
            chosen.append(area); nodes += area.nodeCount
        }
        return chosen
    }

    /// Runs off the actor: only reading and preparing an area waits on it.
    public nonisolated func leg(from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode) async throws -> RecallOwnerRoute.Leg {
        guard let roadMode = Self.roadMode(mode) else { return .straight(from, to) }
        try Task.checkCancellation()
        // The networks tried, in order: one area holding both ends, the areas along the leg joined into
        // one, and for a walk or a ride every road among them.
        var tries: [(area: OwnerRouteArea, prepared: () async throws -> Prepared?)] =
            candidates(from: from, to: to, mode: roadMode).prefix(2).map { area in (area, { try await self.prepare(area.id, mode: roadMode) }) }
        let along = corridor(from: from, to: to)
        if !along.isEmpty {
            // The area the leg is kept under: the first along it that holds its start, else the first along it.
            let named = along.first { $0.extent.contains(from, marginMeters: Self.farReach) } ?? along[0]
            for anyRoad in roadMode == .driving ? [false] : [false, true] {
                tries.append((named, { try await self.prepareJoined(along, mode: roadMode, anyRoad: anyRoad) }))
            }
        }
        for (index, entry) in tries.enumerated() {
            // The last and widest network also tries every way within reach of an end, not only the nearest.
            if let geometry = try await attempt(from: from, to: to, mode: roadMode, widest: index == tries.count - 1, entry.prepared) {
                return RecallOwnerRoute.Leg(mode: mode, basis: .roads, geometry: geometry, datasetID: entry.area.id, datasetDigest: entry.area.digest)
            }
        }
        try Task.checkCancellation()
        return .unrouted(from, to, mode: mode)
    }

    /// The leg's line in one prepared network; nil when it cannot be read or no road joins the ends.
    private nonisolated func attempt(from: GeoCoordinate, to: GeoCoordinate, mode: RoadMode, widest: Bool,
                                     _ prepared: () async throws -> Prepared?) async throws -> [GeoCoordinate]? {
        let ready: Prepared
        do {
            guard let value = try await prepared() else { return nil }
            ready = value
        } catch is CancellationError { throw CancellationError() }
        catch { return nil }
        try Task.checkCancellation()
        do { return try Self.route(from: from, to: to, mode: mode, index: ready.index, navigator: ready.navigator, widest: widest) }
        catch is CancellationError { throw CancellationError() }
        catch { return nil }
    }

    /// `widest`: when the nearest ways of the ends join no road, every way within `siteReach` of each end
    /// is tried, a farther one costing more the farther it is; among them the nearest way of every
    /// connected piece of the network that comes that near both ends (the ways nearest a photo inside a
    /// terminal may all be its own paths, cut off from the roads).
    static func route(from: GeoCoordinate, to: GeoCoordinate, mode: RoadMode, index: NetworkSnapper.Index, navigator base: RoadRouter.Navigator,
                      widest: Bool) throws -> [GeoCoordinate]? {
        let splice = try index.splice([from, to], maximumDistance: 60, wideningWays: [0: siteReach, 1: siteReach], limit: 6,
            commonComponents: widest)
        func choices(_ slot: Int, all: Bool) -> [Int64: Double] {
            let found = splice.snaps[slot].filter { $0.distanceMeters <= siteReach }
            let near = found.filter { $0.distanceMeters <= reach }
            // The few nearest, not the one: the nearest may be a pier or a path that leads nowhere.
            let kept = all ? found : near.isEmpty ? Array(found.sorted { ($0.distanceMeters, $0.nodeID) < ($1.distanceMeters, $1.nodeID) }.prefix(3)) : near
            return Dictionary(kept.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min)
        }
        let navigator = try base.spliced(splice)
        var first: [Int64: Double] = [:], last: [Int64: Double] = [:]
        var found: RoadRouter.Navigator.Route?
        for all in widest ? [false, true] : [false] {
            let (a, b) = (choices(0, all: all), choices(1, all: all))
            guard !a.isEmpty, !b.isEmpty, !all || a != first || b != last else { continue }
            (first, last) = (a, b)
            do {
                found = try navigator.route(through: [first, last], objective: mode == .driving ? .time : .distance,
                    maximumVisitedStates: 400_000)
            } catch is RoadRouter.SearchLimitExceeded { found = nil }
            if found != nil { break }
        }
        guard let found, let start = found.nodeIDs.first, let end = found.nodeIDs.last else { return nil }
        // An end joined from beyond the usual reach is left off: the leg starts or ends on its road.
        var geometry = (first[start] ?? 0) > reach ? [] : [from]
        for node in found.nodeIDs {
            guard let point = navigator.coordinate(node) else { return nil }
            if geometry.last != point { geometry.append(point) }
        }
        if (last[end] ?? 0) <= reach, geometry.last != to { geometry.append(to) }
        return geometry.count >= 2 ? geometry : nil
    }

    /// The network of several areas as one: each way once (its longest copy: an area holds a way whole
    /// when any of its nodes lies inside), every node and turn restriction once.
    static func joining(_ parts: [RoadNetwork]) -> RoadNetwork {
        var ways: [Int64: NetworkWay] = [:], nodes: [Int64: NetworkNode] = [:], restrictions: [Int64: NetworkRelation] = [:]
        for part in parts {
            for way in part.ways where (ways[way.id]?.nodeIDs.count ?? 0) < way.nodeIDs.count { ways[way.id] = way }
            for (id, node) in part.nodes where nodes[id] == nil { nodes[id] = node }
            for relation in part.restrictions where restrictions[relation.id] == nil { restrictions[relation.id] = relation }
        }
        return RoadNetwork(nodes: nodes, ways: ways.keys.sorted().compactMap { ways[$0] },
            restrictions: restrictions.keys.sorted().compactMap { restrictions[$0] }, warnings: [])
    }

    /// The network with every road cars use open to a walk or a ride: motorways and trunk roads, and roads
    /// tagged closed to people on foot or on a bicycle (a city may tag most of its avenues so). The last
    /// try for a leg no path open to it joins, so its line still follows the roads it can only have gone
    /// along. A road closed to everyone (access=no, private) stays closed.
    static func openingEveryRoad(_ network: RoadNetwork) -> RoadNetwork {
        let fast = ["motorway": "primary", "trunk": "primary", "motorway_link": "primary_link", "trunk_link": "primary_link"]
        let roads: Set<String> = ["primary", "primary_link", "secondary", "secondary_link", "tertiary", "tertiary_link", "unclassified",
            "residential", "living_street", "service", "road", "track"]
        let closed: Set<String> = ["no", "use_sidepath", "discouraged"]
        let ways = network.ways.map { way -> NetworkWay in
            guard let highway = way.tags["highway"], fast[highway] != nil || roads.contains(highway) else { return way }
            var tags = way.tags
            if let opened = fast[highway] { tags["highway"] = opened }
            for key in ["foot", "bicycle"] where closed.contains(tags[key]?.lowercased() ?? "") { tags[key] = nil }
            return tags == way.tags ? way : NetworkWay(id: way.id, nodeIDs: way.nodeIDs, tags: tags)
        }
        return RoadNetwork(nodes: network.nodes, ways: ways, restrictions: network.restrictions, warnings: network.warnings)
    }

    private func prepareJoined(_ parts: [OwnerRouteArea], mode: RoadMode, anyRoad: Bool) async throws -> Prepared? {
        let key = parts.map(\.id.uuidString).sorted().joined(separator: ",") + "|\(mode.rawValue)" + (anyRoad ? "|any" : "")
        if let ready = joined[key] { touchJoined(key); return ready }
        // Every area is read and parsed side by side; an area that cannot be read is left out.
        for part in parts { startLoading(part.id) }
        var networks: [RoadNetwork] = []
        for part in parts {
            try Task.checkCancellation()
            if let network = try? await network(part.id) { networks.append(network) }
        }
        guard !networks.isEmpty else { return nil }
        if let ready = joined[key] { touchJoined(key); return ready }
        let task: Task<Prepared, Error>
        if let running = preparing[key] { task = running }
        else {
            let held = networks
            task = Task.detached(priority: .userInitiated) { () throws -> Prepared in
                var network = Self.joining(held)
                if anyRoad { network = Self.openingEveryRoad(network) }
                try Task.checkCancellation()
                let index = try NetworkSnapper.Index(network: network, mode: mode, selection: .componentCoverage)
                return Prepared(index: index, navigator: try RoadRouter.Navigator(network: index.indexedNetwork, mode: mode))
            }
            preparing[key] = task
        }
        let built: Prepared
        do { built = try await task.value } catch { preparing[key] = nil; throw error }
        preparing[key] = nil
        joined[key] = built
        touchJoined(key)
        while joinedOrder.count > Self.keptJoined { joined[joinedOrder.removeFirst()] = nil }
        return built
    }

    private func touchJoined(_ key: String) {
        joinedOrder.removeAll { $0 == key }
        joinedOrder.append(key)
    }

    /// Starts reading and parsing the area unless it is parsed or under way.
    @discardableResult private func startLoading(_ id: UUID) -> Task<RoadNetwork, Error>? {
        guard !unreadable.contains(id), parsed[id] == nil else { return nil }
        if let running = loading[id] { return running }
        guard let area = areas.first(where: { $0.id == id }) else { return nil }
        let read = bytes, transport = area.includesTransportWays
        let task = Task.detached(priority: .userInitiated) {
            let data = try await read(id)
            try Task.checkCancellation()
            return try OSMNetworkParser.parse(data, includeTransportWays: transport)
        }
        loading[id] = task
        return task
    }

    /// The area's parsed network, read and parsed once while kept.
    private func network(_ id: UUID) async throws -> RoadNetwork? {
        guard !unreadable.contains(id) else { return nil }
        if let held = parsed[id]?.network { touch(id); return held }
        guard let task = startLoading(id) else { return nil }
        let network: RoadNetwork
        do { network = try await task.value }
        catch {
            loading[id] = nil
            if !(error is CancellationError) { unreadable.insert(id) }
            throw error
        }
        loading[id] = nil
        if parsed[id] == nil {
            parseCount += 1
            parsed[id] = Area(network: network)
            touch(id)
            evict()
        }
        return network
    }

    private func prepare(_ id: UUID, mode: RoadMode) async throws -> Prepared? {
        if let ready = parsed[id]?.prepared[mode] { touch(id); return ready }
        guard let network = try await network(id) else { return nil }
        if let ready = parsed[id]?.prepared[mode] { return ready }
        let key = "\(id.uuidString)|\(mode.rawValue)"
        let task: Task<Prepared, Error>
        if let running = preparing[key] { task = running }
        else {
            task = Task.detached(priority: .userInitiated) { () throws -> Prepared in
                let index = try NetworkSnapper.Index(network: network, mode: mode, selection: .componentCoverage)
                return Prepared(index: index, navigator: try RoadRouter.Navigator(network: index.indexedNetwork, mode: mode))
            }
            preparing[key] = task
        }
        let built: Prepared
        do { built = try await task.value } catch { preparing[key] = nil; throw error }
        preparing[key] = nil
        parsed[id]?.prepared[mode] = built
        return built
    }

    private func touch(_ id: UUID) {
        order.removeAll { $0 == id }
        order.append(id)
    }

    private func evict() {
        func nodes() -> Int { parsed.values.reduce(0) { $0 + $1.network.nodes.count } }
        while order.count > 1, order.count > maximumAreas || nodes() > maximumNodes {
            let oldest = order.removeFirst()
            parsed[oldest] = nil
        }
    }
}
