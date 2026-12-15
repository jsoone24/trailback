import Foundation

/// Only shared, mapped excursion lines live here. Time fits and photo matches are always recomputed.
struct ExcursionLineCache {
    private struct Entry {
        let key: RetainedRoadNetworkKey
        let graph: RoadNetwork
        let cost: Int
    }
    private var entries: [Entry] = []
    private var used = 0
    private static let capacity = 2 * 1024 * 1024

    mutating func value(for key: RetainedRoadNetworkKey) -> RoadNetwork? {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: i)
        entries.append(entry)
        return entry.graph
    }

    mutating func extract(from source: RoadNetwork, key: RetainedRoadNetworkKey) throws -> RoadNetwork {
        let ways = source.ways.filter { (2...4096).contains($0.nodeIDs.count) && ExcursionPassage.isLine($0) }
        var nodes: [Int64: NetworkNode] = [:], cost = 256
        for way in ways {
            try Task.checkCancellation()
            cost += 128 + 8 * way.nodeIDs.count
            for (k,v) in way.tags { cost += 80 + k.utf8.count + v.utf8.count }
            for id in way.nodeIDs where nodes[id] == nil {
                if let n = source.nodes[id] {
                    nodes[id] = NetworkNode(id: id, coordinate: n.coordinate, tags: [:])
                    cost += 96
                }
            }
        }
        let graph = RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: [])
        if cost <= Self.capacity {
            while !entries.isEmpty && (entries.count >= 32 || used + cost > Self.capacity) {
                used -= entries.removeFirst().cost
            }
            entries.append(.init(key: key, graph: graph, cost: cost))
            used += cost
        }
        return graph
    }
}
