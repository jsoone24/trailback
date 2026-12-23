import Foundation

public enum RoadMode: String, Codable, CaseIterable, Hashable, Sendable { case walking, cycling, driving }

public struct NetworkNode: Codable, Equatable, Sendable {
    public let id: Int64
    public let coordinate: GeoCoordinate
    public let tags: [String: String]
}

public struct NetworkWay: Codable, Equatable, Sendable {
    public let id: Int64
    public let nodeIDs: [Int64]
    public let tags: [String: String]
}

public struct NetworkRelation: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Sendable {
        public let type: String
        public let ref: Int64
        public let role: String
    }
    public let id: Int64
    public let members: [Member]
    public let tags: [String: String]
}

public struct RoadNetwork: Codable, Sendable {
    public let nodes: [Int64: NetworkNode]
    public let ways: [NetworkWay]
    public let restrictions: [NetworkRelation]
    public let warnings: [String]
    public var namedPlaceAreas: [NetworkWay]? = nil
    /// Reference geometry only. These ways have no highway and must never enter the routing graph.
    public var indoorReferenceWays: [NetworkWay]? = nil
}

extension RoadNetwork {
    /// This network with its railways alone, its ways in their order: a ride is routed on it as on the whole one
    /// (`TransportNetworkRouter.topology` takes railways only, without restrictions).
    func railwaysOnly() -> RoadNetwork {
        let rails = ways.filter { $0.tags["railway"] != nil }
        var kept: [Int64: NetworkNode] = [:]
        for way in rails { for id in way.nodeIDs where kept[id] == nil { kept[id] = nodes[id] } }
        return RoadNetwork(nodes: kept, ways: rails, restrictions: [], warnings: warnings)
    }

    /// The railways of several stored areas as one network: OSM ids are shared, so the lines join where
    /// the areas overlap. Roads are left out; a ride across many areas needs only the rails.
    static func railways(joining parts: [RoadNetwork]) -> RoadNetwork {
        var ways: [Int64: NetworkWay] = [:], nodes: [Int64: NetworkNode] = [:]
        for part in parts {
            for way in part.ways where way.tags["railway"] != nil && (ways[way.id]?.nodeIDs.count ?? 0) < way.nodeIDs.count {
                ways[way.id] = way
            }
        }
        for way in ways.values {
            for id in way.nodeIDs where nodes[id] == nil {
                if let node = parts.lazy.compactMap({ $0.nodes[id] }).first { nodes[id] = node }
            }
        }
        return RoadNetwork(nodes: nodes, ways: ways.keys.sorted().compactMap { ways[$0] }, restrictions: [], warnings: [])
    }
}
