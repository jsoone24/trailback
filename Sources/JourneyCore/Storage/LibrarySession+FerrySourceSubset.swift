import Foundation

/// Transient projection of the parsed OSM source; relation-derived ferry ways
/// are already resolved by OSMNetworkParser. Preserve access and direction tags.
struct FerrySourceSubset {
    let graph: RoadNetwork?
    let extent: NetworkCoverageExtent?
    let cost: Int

    init(_ source: RoadNetwork) throws {
        let ways = source.ways.filter { $0.tags["route"] == "ferry" }
        guard !ways.isEmpty else { graph = nil; extent = nil; cost = 1; return }
        let ids = Set(ways.flatMap(\.nodeIDs))
        var nodes = [Int64: NetworkNode]()
        for id in ids {
            if let node = source.nodes[id] { nodes[id] = NetworkNode(id: id, coordinate: node.coordinate, tags: [:]) }
        }
        // The transport topology ignores road restrictions and node access.
        let data = RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: [])
        graph = data
        extent = try NetworkCoverageExtent(network: data)
        cost = nodes.count + ways.reduce(0) { $0 + $1.nodeIDs.count + $1.tags.count }
    }
}

extension LibrarySession {
    func ferryComparisonGraph(source: NetworkDataset, points: [TrackObservation], covering interval: DateInterval?) throws -> RoadNetwork? {
        let key = RetainedRoadNetworkKey(source)
        let bytes = try rawNetwork(source: source) // Verify retained bytes even for a cached negative.
        func couldCover(_ extent: NetworkCoverageExtent) -> Bool {
            if let interval {
                let earliest = interval.end.addingTimeInterval(-FerryAnchorDiscovery.maximumElapsedSeconds)
                let latest = interval.start.addingTimeInterval(FerryAnchorDiscovery.maximumElapsedSeconds)
                return points.contains { earliest <= $0.timestamp && $0.timestamp <= interval.start && extent.contains($0.coordinate) } &&
                    points.contains { interval.end <= $0.timestamp && $0.timestamp <= latest && extent.contains($0.coordinate) }
            }
            return points.lazy.filter { extent.contains($0.coordinate) }.prefix(2).count == 2
        }
        if let full = source.coverageExtentV1 ?? networkExtentCache[key], full.isUsable, !couldCover(full) { return nil }
        let subset: FerrySourceSubset
        if let cached = ferrySubsetCache[key] { subset = cached }
        else {
            // An imported road extract usually has no water geometry. Avoid
            // building hundreds of thousands of road nodes just to learn that.
            guard RetainedFerryTagHint.mayContainFerryValue(bytes) else { return nil }
            let full = try networkCache.flatMap { $0.key == key ? $0.graph : nil } ??
                OSMNetworkParser.parse(bytes, includeTransportWays: key.includesTransportWays)
            subset = try FerrySourceSubset(full)
            try Task.checkCancellation()
            // Bound the retained projection independently of large road extracts.
            if subset.cost <= 100_000 {
                if ferrySubsetCache.count >= 64 || ferrySubsetCache.values.reduce(subset.cost, { $0 + $1.cost }) > 100_000 {
                    ferrySubsetCache.removeAll(keepingCapacity: true)
                }
                ferrySubsetCache[key] = subset
            }
        }
        guard let extent = subset.extent, couldCover(extent) else { return nil }
        return subset.graph
    }
}
