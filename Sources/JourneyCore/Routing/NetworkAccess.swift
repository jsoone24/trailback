import Foundation

/// Conservative archive-routing profile. A conditional rule on the access or direction of the mode
/// routed closes the way: it never implies permission. Conditional rules about anything else (speed,
/// weight, lanes, parking, other vehicle classes) leave the way as its plain tags describe it.
public enum NetworkAccess {
    public enum Direction: String, Codable, Hashable, Sendable { case forward, reverse }
    // A mode allowance does not establish the traveler's permit. Airport
    // movement areas also belong to aviation evidence, not the road graph.
    static func requiresUnverifiedAccess(_ tags: [String: String], mode: RoadMode) -> Bool {
        if let aeroway = tags["aeroway"], aviationAreas.contains(aeroway) { return true }
        let keys: [String]
        switch mode {
        case .driving: keys = ["access", "vehicle", "motor_vehicle", "motorcar"]
        case .cycling: keys = ["access", "vehicle", "bicycle"]
        case .walking: keys = ["access", "foot"]
        }
        return keys.contains { tags[$0]?.lowercased() == "permit" }
    }
    private static let aviationAreas: Set<String> = ["runway", "taxiway", "taxilane", "apron", "parking_position"]
    private static let closedHighways: Set<String> = ["construction", "proposed", "abandoned", "services"]
    private static let fastHighways: Set<String> = ["motorway", "motorway_link", "trunk", "trunk_link"]
    private static let roadHighways: Set<String> = ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link", "secondary", "secondary_link",
        "tertiary", "tertiary_link", "unclassified", "residential", "living_street", "service", "road", "track"]
    private static let walkingHighways: Set<String> = ["footway", "pedestrian", "path", "steps"]
    private static let cyclingHighways: Set<String> = ["cycleway", "path"]
    private static let permittingValues: Set<String> = ["yes", "designated", "permissive", "official"]
    public static func directions(tags: [String: String], mode: RoadMode) -> Set<Direction> {
        guard let highway = tags["highway"], tags["attraction"] != "boat_ride", tags["area"] != "yes", !closedHighways.contains(highway),
              !hasConditionalRule(tags, on: conditionalAccessKeys(mode)), !requiresUnverifiedAccess(tags, mode: mode) else { return [] }
        let road = Self.roadHighways
        let defaults: Bool
        switch mode {
        case .driving: defaults = road.contains(highway)
        case .walking: defaults = !fastHighways.contains(highway) && (road.contains(highway) || Self.walkingHighways.contains(highway))
        case .cycling: defaults = !fastHighways.contains(highway) && (road.contains(highway) || Self.cyclingHighways.contains(highway))
        }
        let rule = accessRule(tags, mode: mode)
        let permitted = rule.map(permits) ?? defaults
        guard permitted, !(mode == .cycling && highway == "steps") else { return [] }
        let specific: String?
        switch mode {
        case .walking: specific = tags["oneway:foot"]
        case .cycling: specific = tags["oneway:bicycle"] ?? tags["oneway"]
        case .driving: specific = tags["oneway:motorcar"] ?? tags["oneway:motor_vehicle"] ?? tags["oneway"]
        }
        let direction = specific ?? (mode == .walking ? "no" : (tags["junction"] == "roundabout" || highway == "motorway" ? "yes" : "no"))
        switch direction.lowercased() {
        case "yes", "true", "1": return [.forward]
        case "-1": return [.reverse]
        case "no", "false", "0": return [.forward, .reverse]
        default: return []
        }
    }

    /// The keys whose conditional rules can close a way to the mode or change its direction.
    static func conditionalAccessKeys(_ mode: RoadMode) -> Set<String> {
        switch mode {
        case .driving: drivingConditionalKeys
        case .cycling: cyclingConditionalKeys
        case .walking: walkingConditionalKeys
        }
    }
    private static let drivingConditionalKeys: Set<String> = ["access", "vehicle", "motor_vehicle", "motorcar", "oneway",
        "oneway:motorcar", "oneway:motor_vehicle", "oneway:vehicle"]
    private static let cyclingConditionalKeys: Set<String> = ["access", "vehicle", "bicycle", "oneway", "oneway:bicycle", "oneway:vehicle"]
    private static let walkingConditionalKeys: Set<String> = ["access", "foot", "oneway:foot"]

    /// The key a conditional rule restricts, without its `conditional` part and a trailing direction
    /// (`motor_vehicle:backward:conditional` restricts `motor_vehicle`); nil for a key that holds no
    /// conditional rule.
    static func conditionalBase(_ key: String) -> String? {
        // Avoid Foundation substring search for common, colon-free ASCII keys.
        guard key.utf8.contains(where: { $0 == 58 || $0 >= 128 }), key.contains(":conditional") else { return nil }
        var parts = key.split(separator: ":", omittingEmptySubsequences: false).filter { $0 != "conditional" }
        if let last = parts.last, ["forward", "backward", "both_ways"].contains(last) { parts.removeLast() }
        return parts.joined(separator: ":")
    }

    /// The keys whose conditional rules can close a rail, ferry or boat-ride line or change its
    /// direction: the access and direction keys those lines are checked by.
    static let conditionalLineKeys: Set<String> = ["access", "oneway"]

    /// Whether the element holds a conditional rule on one of `keys`.
    static func hasConditionalRule(_ tags: [String: String], on keys: Set<String>) -> Bool {
        tags.keys.contains { conditionalBase($0).map(keys.contains) ?? false }
    }

    /// The most specific access value for the mode, if the element states one.
    private static func accessRule(_ tags: [String: String], mode: RoadMode) -> String? {
        let keys: [String]
        switch mode {
        case .driving: keys = ["motorcar", "motor_vehicle", "vehicle", "access"]
        case .cycling: keys = ["bicycle", "vehicle", "access"]
        case .walking: keys = ["foot", "access"]
        }
        return keys.lazy.compactMap { tags[$0]?.lowercased() }.first
    }
    private static func permits(_ rule: String) -> Bool { permittingValues.contains(rule) }

    /// Raise when `directions` or `nodeAllows` changes (which ways and nodes a mode may use, rail and
    /// ferry lines included). It is part of the route-first inputs, so those matches are made again;
    /// of the earlier per-movement proposals only those that found no road are tried again. One that
    /// has a road keeps it, though it was routed under the rules of its own version.
    static let nodeRulesVersion = "conditional-access-by-mode-v2"

    /// Barriers every mode passes by default (OSM): only the node's own access tags close them.
    private static let passableBarriers: Set<String> = ["no", "toll_booth", "border_control", "entrance", "cattle_grid", "kerb",
        "height_restrictor", "sally_port"]
    /// Barriers that stop vehicles by default but let people on foot (and bicycles) through.
    private static let vehicleBarriers: Set<String> = ["bollard", "cycle_barrier", "block", "jersey_barrier", "log", "chain", "rope",
        "bus_trap", "motorcycle_barrier", "planter", "debris"]
    /// Barriers only people on foot pass by default.
    private static let footBarriers: Set<String> = ["stile", "turnstile", "kissing_gate", "full-height_turnstile", "horse_stile"]

    static func nodeAllows(_ node: NetworkNode, mode: RoadMode) -> Bool {
        // Untagged junctions have no node-level access or barrier override.
        // Their edges still pass the complete way and turn checks.
        guard !node.tags.isEmpty else { return true }
        var tags = node.tags
        tags["highway"] = "residential"
        guard !directions(tags: tags, mode: mode).isEmpty else { return false }
        guard let barrier = node.tags["barrier"]?.lowercased() else { return true }
        // Past the check above, a stated rule for the mode is a permission.
        let permitted = accessRule(node.tags, mode: mode).map(permits) ?? false
        if passableBarriers.contains(barrier) { return true }
        if vehicleBarriers.contains(barrier) { return mode != .driving || permitted }
        if footBarriers.contains(barrier) { return mode == .walking || permitted }
        // Gates and barriers of unknown kind need the node to open them for the mode.
        return permitted
    }
}

extension NetworkAccess {
    /// Access values that close a way to the public but let in those holding a permit or the owner's leave.
    static let openableAtEnds: Set<String> = ["permit", "private"]
    /// The keys whose access value decides a mode's way (`accessRule`), most specific first.
    static func accessKeys(_ mode: RoadMode) -> [String] {
        switch mode {
        case .driving: ["motorcar", "motor_vehicle", "vehicle", "access"]
        case .cycling: ["bicycle", "vehicle", "access"]
        case .walking: ["foot", "access"]
        }
    }
}

extension RoadNetwork {
    /// The network with the ways and nodes closed to the mode only by a permit or a private rule
    /// (`NetworkAccess.openableAtEnds`) opened where every node of them lies within
    /// `meters` of one of `ends`: the first or last stretch of a move the owner says was made this way,
    /// whose road starts or ends on such a way. Nothing farther off is opened. Nil when nothing near
    /// the ends is closed that way, so there is nothing new to look for; else the network and the ways opened.
    static func openingRestrictedAccess(_ network: RoadNetwork, near ends: [GeoCoordinate], within meters: Double,
                                        mode: RoadMode) -> (network: RoadNetwork, ways: Set<Int64>)? {
        guard meters > 0, !ends.isEmpty else { return nil }
        let keys = NetworkAccess.accessKeys(mode)
        func near(_ id: Int64) -> Bool {
            guard let node = network.nodes[id] else { return false }
            return ends.contains { GeoMath.distance($0, node.coordinate) <= meters }
        }
        func closedAtEnds(_ value: String?) -> Bool { value.map { NetworkAccess.openableAtEnds.contains($0.lowercased()) } ?? false }
        func opened(_ tags: [String: String]) -> [String: String]? {
            guard keys.contains(where: { closedAtEnds(tags[$0]) }) else { return nil }
            var tags = tags
            for key in keys where closedAtEnds(tags[key]) { tags[key] = "yes" }
            return tags
        }
        var ways = network.ways, changed = false, openedWays = Set<Int64>()
        for index in ways.indices {
            let way = ways[index]
            guard way.tags["highway"] != nil, let tags = opened(way.tags), way.nodeIDs.allSatisfy(near) else { continue }
            ways[index] = NetworkWay(id: way.id, nodeIDs: way.nodeIDs, tags: tags)
            changed = true; openedWays.insert(way.id)
        }
        var nodes = network.nodes
        for (id, node) in network.nodes where !node.tags.isEmpty {
            guard let tags = opened(node.tags), near(id) else { continue }
            nodes[id] = NetworkNode(id: node.id, coordinate: node.coordinate, tags: tags)
            changed = true
        }
        guard changed else { return nil }
        return (RoadNetwork(nodes: nodes, ways: ways, restrictions: network.restrictions, warnings: network.warnings,
            namedPlaceAreas: network.namedPlaceAreas, indoorReferenceWays: network.indoorReferenceWays), openedWays)
    }
}
