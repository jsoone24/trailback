import Foundation

struct RetainedRoadNetworkKey: Hashable {
    let id: UUID
    let digest: String
    let includesTransportWays: Bool

    init(_ dataset: NetworkDataset) {
        id = dataset.id
        digest = dataset.contentDigest
        includesTransportWays = dataset.includesTransportWays ?? false
    }
    init(id: UUID, digest: String, includesTransportWays: Bool) {
        self.id = id; self.digest = digest; self.includesTransportWays = includesTransportWays
    }
}

/// Derived from parsed road tags; never represents observed travel.
struct RoadAccessSummary {
    let access: [RoadMode: Set<Int64>]
    let walkingRings: Set<Int64>
    init(_ graph: RoadNetwork) {
        // The ways are checked in runs side by side; the way IDs each run found are joined into the sets.
        let ways = graph.ways, modes = Array(RoadMode.allCases)
        let run = max(256, ways.count / (RoutingTuning.workers * 4) + 1)
        let parts = ParallelWork.mapInOrder(Array(stride(from: 0, to: ways.count, by: run))) { start -> (access: [[Int64]], rings: [Int64]) in
            var access = Array(repeating: [Int64](), count: modes.count), rings: [Int64] = []
            for way in ways[start..<min(start + run, ways.count)] {
                for (index, mode) in modes.enumerated() where NetworkAccess.requiresUnverifiedAccess(way.tags, mode: mode) {
                    access[index].append(way.id)
                }
                if PedestrianRoadProfile.uncertainRing(way.tags) { rings.append(way.id) }
            }
            return (access, rings)
        }
        access = Dictionary(uniqueKeysWithValues: modes.enumerated().map { index, mode in
            (mode, parts.reduce(into: Set<Int64>()) { $0.formUnion($1.access[index]) })
        })
        walkingRings = parts.reduce(into: Set<Int64>()) { $0.formUnion($1.rings) }
    }
    var count: Int { walkingRings.count + access.values.reduce(0) { $0 + $1.count } }
}

/// Source health inside one read transaction. A transport-only source can be readable without a road extent.
struct RoadSourceChecks {
    var extents: [UUID: NetworkCoverageExtent] = [:]
    var readable: Set<UUID> = []
    var invalid: Set<UUID> = []
    var warnings: [String] = []
}

extension LibrarySession {
    func checkRoadSources(_ datasets: [NetworkDataset], onParsed: ((NetworkDataset, RoadNetwork) -> Void)? = nil) throws -> RoadSourceChecks {
        var result = RoadSourceChecks()
        try checkNetworkBytesAhead(datasets)
        for dataset in datasets {
            try Task.checkCancellation()
            do {
                result.extents[dataset.id] = try roadNetworkExtent(dataset: dataset, onParsed: onParsed)
                result.readable.insert(dataset.id)
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.invalid.insert(dataset.id)
                result.warnings.append(String(localized: "도로 자료 ‘\(String(describing: dataset.title))’를 검증하지 못했습니다. \(String(describing: error.localizedDescription))"))
            }
        }
        return result
    }

    /// Verify retained bytes even on a cache hit. Bounds only reject a missing
    /// region; they do not promise eligible edges, connectivity or a legal route.
    public func networkExtent(datasetID: UUID) throws -> NetworkCoverageExtent {
        guard let dataset = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "도로 자료를 찾을 수 없습니다."))
        }
        return try networkExtent(dataset: dataset)
    }

    /// The caller already has this dataset from the current read transaction.
    func networkExtent(dataset: NetworkDataset, onParsed: ((NetworkDataset, RoadNetwork) -> Void)? = nil) throws -> NetworkCoverageExtent {
        let key = RetainedRoadNetworkKey(dataset)
        if let stored = dataset.coverageExtentV1, stored.isUsable { try checkNetworkBytes(dataset); return stored }
        let bytes = try rawNetwork(source: dataset)
        if let cached = networkExtentCache[key] { return cached }
        // Mixed-source full bounds include rail/ferry, whereas the disk memo stores roads only.
        if !key.includesTransportWays, case .bounds(let cached) = roadCoverageMemo?.find(dataset) {
            if networkExtentCache.count >= 64 { networkExtentCache.removeAll(keepingCapacity: true) }
            networkExtentCache[key] = cached
            return cached
        }
        let graph = try networkCache.flatMap { $0.key == key ? $0.graph : nil } ??
            OSMNetworkParser.parse(bytes, includeTransportWays: key.includesTransportWays)
        onParsed?(dataset, graph)
        let extent = try rememberNetworkExtent(for: key, graph: graph)
        if !key.includesTransportWays { roadCoverageMemo?.store(extent, source: dataset) }
        return extent
    }

    /// Retained rail/ferry geometry must not advertise road coverage. Nil is a
    /// valid, verified transport-only source, not an invalid retained file.
    func roadNetworkExtent(dataset: NetworkDataset, onParsed: ((NetworkDataset, RoadNetwork) -> Void)? = nil) throws -> NetworkCoverageExtent? {
        let key = RetainedRoadNetworkKey(dataset)
        guard key.includesTransportWays else { return try networkExtent(dataset: dataset, onParsed: onParsed) }
        if let stored = dataset.verifiedRoadSubsetMetadata {
            try checkNetworkBytes(dataset)
            return stored.extent
        }
        // The bytes are checked once for each library state, as for a stored extent; they are read again
        // only when they are parsed.
        if let cached = roadSubsetExtentCache[key] {
            try checkNetworkBytes(dataset)
            return cached
        }
        let extent: NetworkCoverageExtent?
        switch roadCoverageMemo?.find(dataset) {
        case .bounds(let stored): try checkNetworkBytes(dataset); extent = stored
        case .noRoads: try checkNetworkBytes(dataset); extent = nil
        case nil:
            let graph = try network(source: dataset, verifiedBytes: rawNetwork(source: dataset))
            onParsed?(dataset, graph)
            extent = try NetworkCoverageExtent.roadSubset(in: graph)
            roadCoverageMemo?.store(extent, source: dataset)
        }
        if roadSubsetExtentCache.count >= 64 { roadSubsetExtentCache.removeAll(keepingCapacity: true) }
        roadSubsetExtentCache.updateValue(extent, forKey: key)
        return extent
    }

    @discardableResult
    func rememberNetworkExtent(for key: RetainedRoadNetworkKey, graph: RoadNetwork) throws -> NetworkCoverageExtent {
        if let cached = networkExtentCache[key] { return cached }
        let extent = try NetworkCoverageExtent(network: graph)
        if networkExtentCache.count >= 64 { networkExtentCache.removeAll(keepingCapacity: true) }
        networkExtentCache[key] = extent
        return extent
    }
}

extension NetworkCoverageExtent {
    /// The extent of the roads of `graph` alone. The roads are picked out and their nodes looked up in
    /// runs side by side, by up to `width` threads, and joined in order; the extent is the one of the
    /// roads' own network (its bounds do not depend on the order of the nodes), with no copy of it made.
    static func roadSubset(in graph: RoadNetwork, width: Int = RoutingTuning.workers) throws -> Self? {
        let ways = graph.ways, nodes = graph.nodes
        let wayRun = max(256, ways.count / (max(1, width) * 4) + 1)
        let roads = ParallelWork.mapInOrder(Array(stride(from: 0, to: ways.count, by: wayRun)), width: width) { start in
            ways[start..<min(start + wayRun, ways.count)].filter { $0.tags["highway"] != nil }
        }.flatMap { $0 }
        guard !roads.isEmpty else { return nil }
        let ids = Array(Set(roads.flatMap(\.nodeIDs)))
        let idRun = max(4_096, ids.count / (max(1, width) * 4) + 1)
        let coordinates = ParallelWork.mapInOrder(Array(stride(from: 0, to: ids.count, by: idRun)), width: width) { start in
            ids[start..<min(start + idRun, ids.count)].compactMap { nodes[$0]?.coordinate }
        }.flatMap { $0 }
        // A road's segments find their nodes in the whole graph exactly as in the roads' own nodes.
        return try Self(coordinates: coordinates, ways: roads, nodes: nodes)
    }
}

/// The access summary of one retained road file, kept between launches.
///
/// Parsing a regional OSM extract takes seconds; the summary derived from it is a
/// few way IDs. The file is disposable: it is keyed by the content digest, so a
/// changed source never matches, and a missing or unreadable file only means the
/// source is parsed again.
enum RoadAccessDiskCache {
    /// Raise when `NetworkAccess` or `PedestrianRoadProfile` rules change.
    static let rulesVersion = 1
    private struct Stored: Codable {
        let access: [String: [Int64]]
        let walkingRings: [Int64]
    }

    static var directory: URL? {
        // Test runs parse every time and leave nothing in the user's cache folder.
        let process = ProcessInfo.processInfo.processName
        guard !process.contains("xctest"), !process.contains("swiftpm-testing") else { return nil }
        return AppIdentity.cachesFolder?.appendingPathComponent("RoadAccess", isDirectory: true)
    }

    private static func file(_ key: RetainedRoadNetworkKey, in directory: URL) -> URL? {
        // The digest is lowercase hex from SHA-256; refuse anything else as a file name.
        guard key.digest.count == 64, key.digest.allSatisfy({ $0.isHexDigit }) else { return nil }
        return directory.appendingPathComponent("\(key.digest)-\(key.includesTransportWays ? "t" : "r")-v\(rulesVersion).json")
    }

    static func read(_ key: RetainedRoadNetworkKey, in directory: URL? = directory) -> (access: [RoadMode: Set<Int64>], walkingRings: Set<Int64>)? {
        guard let directory, let url = file(key, in: directory), let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        var access: [RoadMode: Set<Int64>] = [:]
        for (name, ways) in stored.access {
            guard let mode = RoadMode(rawValue: name) else { return nil }
            access[mode] = Set(ways)
        }
        guard Set(access.keys) == Set(RoadMode.allCases) else { return nil }
        return (access, Set(stored.walkingRings))
    }

    static func write(_ summary: RoadAccessSummary, for key: RetainedRoadNetworkKey, in directory: URL? = directory) {
        guard let directory, let url = file(key, in: directory) else { return }
        let stored = Stored(access: Dictionary(uniqueKeysWithValues: summary.access.map { ($0.key.rawValue, $0.value.sorted()) }),
            walkingRings: summary.walkingRings.sorted())
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
