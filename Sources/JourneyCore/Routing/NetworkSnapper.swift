import Foundation

public struct NetworkSnap: Codable, Equatable, Sendable {
    public let wayID: Int64
    public let edgeIndex: Int
    public let fraction: Double
    public let coordinate: GeoCoordinate
    public let distanceMeters: Double
    public let nodeID: Int64
}

public struct NetworkAttachment: Sendable {
    public let network: RoadNetwork
    public let snaps: [[NetworkSnap]]
    var provenDisconnected = false
    /// What `network` was made from, when an index made it: lets a router share the area's graph.
    var base: RoadRouter.AttachmentBase? = nil
    public var nodeChoices: [[Int64]] { snaps.map { Array(Set($0.map(\.nodeID))).sorted() } }
}

/// What an attachment adds to its network, without the copy of the network: the virtual nodes, and the
/// ways they split with their new node lists, in the network's own order. `RoadRouter.Navigator.spliced`
/// lays it over a graph built once, so many journeys share one graph of a large area.
struct NetworkSplice: Sendable {
    let nodes: [Int64: NetworkNode]
    let ways: [NetworkWay]
    let snaps: [[NetworkSnap]]
}

public enum NetworkSnapper {
    public enum CandidateSelection: Sendable { case nearestSegments, componentCoverage }

    /// Includes mapped but excluded road edges for explanation only. The
    /// router never receives this unfiltered index.
    struct DiagnosticIndex {
        private let tree: SnapTree?
        private let indoorTree: SnapTree?
        private let ways: [Int64: NetworkWay]
        private let components: [RoadMode: [Int64: Int64]]

        init(network: RoadNetwork, modes: Set<RoadMode>) throws {
            var graphs = Dictionary(uniqueKeysWithValues: modes.map { ($0, NetworkSnapConnectivity()) })
            let highways = network.ways.filter { $0.tags["highway"] != nil }
            let references = modes.contains(.walking) ? (network.indoorReferenceWays ?? []) : []
            let inspected = highways + references
            ways = Dictionary(inspected.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let tooLarge = LibraryError.temporal(String(localized: "도로 범위가 너무 커서 점검하지 못했습니다."))
            // Runs of ways are cut into segments side by side and joined in way order; the joins of each
            // mode's graph they found are made afterwards, in that same order.
            let run = max(256, inspected.count / (RoutingTuning.workers * 4) + 1)
            let parts = try ParallelWork.orderedMap(Array(stride(from: 0, to: inspected.count, by: run))) {
                start -> (segments: [SnapSegment], indoorSegments: [SnapSegment], joins: [(mode: RoadMode, a: Int64, b: Int64)]) in
                var segments: [SnapSegment] = [], indoorSegments: [SnapSegment] = []
                var joins: [(mode: RoadMode, a: Int64, b: Int64)] = []
                for way in inspected[start..<min(start + run, inspected.count)] {
                    try Task.checkCancellation()
                    let road = way.tags["highway"] != nil
                    let allowed = modes.filter { road && !NetworkAccess.directions(tags: way.tags, mode: $0).isEmpty }
                    let isIndoorLine = modes.contains(.walking) && way.tags["area"] != "yes" &&
                        (way.tags["highway"] == "corridor" || way.tags["aeroway"] == "jet_bridge" || way.tags["indoor"] == "corridor")
                    for (index, ids) in zip(way.nodeIDs, way.nodeIDs.dropFirst()).enumerated() {
                        if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                        guard let a = network.nodes[ids.0], let b = network.nodes[ids.1] else { continue }
                        let segment = SnapSegment(wayID: way.id, index: index, a: a, b: b)
                        if road { segments.append(segment) }
                        if isIndoorLine { indoorSegments.append(segment) }
                        guard segments.count <= 1_000_000, indoorSegments.count <= 1_000_000 else { throw tooLarge }
                        for mode in allowed where NetworkAccess.nodeAllows(a, mode: mode) && NetworkAccess.nodeAllows(b, mode: mode) {
                            joins.append((mode, a.id, b.id))
                        }
                    }
                }
                return (segments: segments, indoorSegments: indoorSegments, joins: joins)
            }
            guard parts.reduce(0, { $0 + $1.segments.count }) <= 1_000_000,
                  parts.reduce(0, { $0 + $1.indoorSegments.count }) <= 1_000_000 else { throw tooLarge }
            let segments = parts.flatMap { $0.segments }, indoorSegments = parts.flatMap { $0.indoorSegments }
            for part in parts {
                for join in part.joins { graphs[join.mode]?.join(join.a, join.b) }
            }
            var roots: [RoadMode: [Int64: Int64]] = [:]
            for (mode, value) in graphs {
                var graph = value
                roots[mode] = try graph.roots()
            }
            components = roots
            indoorTree = try SnapTree.build(indoorSegments)
            tree = try SnapTree.build(segments)
        }

        func inspect(_ points: [TrackObservation], mode: RoadMode, radius: Double, extent: NetworkCoverageExtent, describeNearby: Bool = true) throws
            -> ([RecallRoadAttachmentDiagnostic.Point], RecallRoadAttachmentDiagnostic.Connectivity) {
            // The roads near each point are looked at in runs side by side and joined in point order; the
            // shared component and which points are described (the first 12) are worked out afterwards in that order.
            let run = max(64, points.count / (RoutingTuning.workers * 4) + 1)
            let scans = try ParallelWork.orderedMap(Array(stride(from: 0, to: points.count, by: run))) { start in
                try points[start..<min(start + run, points.count)].map { point in
                    try scan(point, mode: mode, radius: radius, extent: extent, describeNearby: describeNearby)
                }
            }.flatMap { $0 }
            var shared: Set<Int64>?
            var allEligible = true
            var described = 0
            var describing: [Int] = []
            for (index, scan) in scans.enumerated() {
                if scan.attachment == .eligible {
                    shared = shared.map { $0.intersection(scan.roots) } ?? scan.roots
                } else { allEligible = false }
                if describeNearby, scan.attachment != .eligible {
                    if described < 12, scan.attachment != .outsideExtract { describing.append(index) }
                    described += 1
                }
            }
            // The described points (at most 12) are looked at farther out side by side, joined in point order.
            let details = try ParallelWork.orderedMap(describing) { index in
                try detail(points[index], scans[index], mode: mode, radius: radius, describe: true)
            }
            var result: [RecallRoadAttachmentDiagnostic.Point] = []
            result.reserveCapacity(points.count)
            var next = 0
            for (index, point) in points.enumerated() {
                if next < describing.count, describing[next] == index { result.append(details[next]); next += 1 }
                else { result.append(try detail(point, scans[index], mode: mode, radius: radius, describe: false)) }
            }
            let connectivity: RecallRoadAttachmentDiagnostic.Connectivity =
                allEligible && points.count >= 2 ? (shared?.isEmpty == true ? .disconnected : .commonComponent) : .notEvaluated
            return (result, connectivity)
        }

        /// What `inspect` finds of one point within `radius`, before any farther look.
        private struct Scan {
            let attachment: RecallRoadAttachmentDiagnostic.Attachment
            let roots: Set<Int64>
            let nearestEligible: SnapProjection?
        }

        private func scan(_ point: TrackObservation, mode: RoadMode, radius: Double, extent: NetworkCoverageExtent,
                          describeNearby: Bool) throws -> Scan {
            try Task.checkCancellation()
            var candidates: [SnapSegment] = []
            tree?.query(center: SphericalVector(point.coordinate), radius: radius, result: &candidates)
            var nearestEligible: SnapProjection?
            var anyMapped = false
            var roots = Set<Int64>()
            for (index, edge) in candidates.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                guard let projection = edge.project(point.coordinate), projection.distance <= radius else { continue }
                anyMapped = true
                guard let way = ways[edge.wayID], !NetworkAccess.directions(tags: way.tags, mode: mode).isEmpty,
                      NetworkAccess.nodeAllows(edge.a, mode: mode), NetworkAccess.nodeAllows(edge.b, mode: mode),
                      let root = components[mode]?[edge.a.id] else { continue }
                if describeNearby {
                    if let best = nearestEligible {
                        if (projection.distance, projection.wayID, projection.index) < (best.distance, best.wayID, best.index) { nearestEligible = projection }
                    } else { nearestEligible = projection }
                }
                roots.insert(root)
            }
            let attachment: RecallRoadAttachmentDiagnostic.Attachment
            if !roots.isEmpty { attachment = .eligible }
            else if anyMapped { attachment = .excludedByProfile }
            else { attachment = extent.contains(point.coordinate, marginMeters: radius) ? .noMappedRoad : .outsideExtract }
            return Scan(attachment: attachment, roots: roots, nearestEligible: nearestEligible)
        }

        /// The point as `inspect` reports it; `describe` looks for the nearest road farther out and, on
        /// foot, the indoor references around it.
        private func detail(_ point: TrackObservation, _ scan: Scan, mode: RoadMode, radius: Double, describe: Bool) throws
            -> RecallRoadAttachmentDiagnostic.Point {
            let attachment = scan.attachment
            var nearby: RecallRoadAttachmentDiagnostic.NearbyRoad?
            if describe {
                let distance = attachment == .excludedByProfile ? radius : max(radius, 500)
                // The same query `scan` made when the distance is its radius, so the same edges in the same order.
                var candidates: [SnapSegment] = []
                tree?.query(center: SphericalVector(point.coordinate), radius: distance, result: &candidates)
                var best: SnapProjection?
                for (i, edge) in candidates.enumerated() {
                    if i.isMultiple(of: 256) { try Task.checkCancellation() }
                    guard let p = edge.project(point.coordinate), p.distance <= distance else { continue }
                    if let b = best, (b.distance, b.wayID, b.index) <= (p.distance, p.wayID, p.index) { continue }
                    best = p
                }
                if let p = best, let way = ways[p.wayID] {
                    nearby = .nearest(name: way.tags["name:ko"] ?? way.tags["name"],
                                      highway: way.tags["highway"], distanceMeters: p.distance)
                } else { nearby = .noneWithin(meters: distance) }
            }
            let roadPosition = scan.nearestEligible.map { snap in
                let tags = ways[snap.wayID]?.tags
                return RecallRoadAttachmentDiagnostic.RoadPosition(coordinate: snap.coordinate, distanceMeters: snap.distance,
                    name: tags?["name:ko"] ?? tags?["name"])
            }
            var detail = RecallRoadAttachmentDiagnostic.Point(observation: point, attachment: attachment, nearbyRoad: nearby, roadPosition: roadPosition)
            if mode == .walking, nearby != nil, let indoorTree {
                var edges: [SnapSegment] = []
                indoorTree.query(center: SphericalVector(point.coordinate), radius: 500, result: &edges)
                // A bent or divided polyline can contribute many segments, but only one
                // projection per source way belongs in the comparison.
                var projections: [Int64: SnapProjection] = [:]
                for (i, edge) in edges.enumerated() {
                    if i.isMultiple(of: 256) { try Task.checkCancellation() }
                    guard let p = edge.project(point.coordinate), p.distance <= 500 else { continue }
                    if let old = projections[p.wayID], (old.distance, old.index) <= (p.distance, p.index) { continue }
                    projections[p.wayID] = p
                }
                if let minimum = projections.values.map(\.distance).min() {
                    let close = projections.values.filter { $0.distance <= minimum + 50 }
                        .sorted { ($0.distance, $0.wayID) < ($1.distance, $1.wayID) }
                    detail.indoorReferenceCount = close.count
                    detail.indoorReferences = close.prefix(6).map { p in
                        let tags = ways[p.wayID]?.tags ?? [:]
                        return .init(id: p.wayID, mapLabel: tags["ref"] ?? tags["name:ko"] ?? tags["name"],
                            kind: tags["aeroway"] == "jet_bridge" ? .boardingBridge : .corridor,
                            position: p.coordinate, distanceMeters: p.distance)
                    }
                }
            }
            return detail
        }
    }
    /// Inserts virtual nodes only into an in-memory graph. Raw OSM and observations stay intact.
    public static func attach(_ coordinates: [GeoCoordinate], to network: RoadNetwork, mode: RoadMode, maximumDistance: Double = 100,
        candidatesPerPoint: Int = 3, selection: CandidateSelection = .nearestSegments, excluding areas: [RouteExclusionArea] = []) throws -> NetworkAttachment {
        guard coordinates.count <= 2000, maximumDistance.isFinite, (0...1000).contains(maximumDistance), (1...3).contains(candidatesPerPoint) else {
            throw LibraryError.temporal("Match at most 2,000 samples within a 0–1,000 m snap radius and 1–3 nearby edge candidates.")
        }
        return try Index(network: network, mode: mode, selection: selection, excluding: areas).attach(coordinates, maximumDistance: maximumDistance, candidatesPerPoint: candidatesPerPoint)
    }

    /// Reusable immutable spatial index for a single verified network/mode.
    public struct Index: Sendable {
        private let network: RoadNetwork
        private let tree: SnapTree?
        private let components: [Int64: Int64]
        private let selection: CandidateSelection
        /// Where each way stands in `network.ways`, and the ids found there more than once.
        private let wayPositions: [Int64: Int]
        private let repeatedWays: Set<Int64>
        /// The mode the index was built for, and its network's routing graph for that mode, shared by the
        /// hops attached here; none for an index with exclusion areas, whose hops build their own.
        private let mode: RoadMode
        private let routing: RoadRouter.SharedGraph?
        /// The network the index was built over: what a navigator shared by its journeys is built from.
        var indexedNetwork: RoadNetwork { network }
        /// A navigator over the routing graph this index shares, for its own mode.
        func sharedNavigator() throws -> RoadRouter.Navigator {
            try RoadRouter.Navigator(sharing: routing, network: network, mode: mode)
        }
        let uncertainWalkingRings: Set<Int64>
        var walkwayComparisonNetwork: RoadNetwork {
            RoadNetwork(nodes: network.nodes, ways: network.ways.filter { !uncertainWalkingRings.contains($0.id) },
                        restrictions: network.restrictions, warnings: network.warnings, namedPlaceAreas: network.namedPlaceAreas)
        }
        public init(network: RoadNetwork, mode: RoadMode, selection: CandidateSelection = .nearestSegments, excluding areas: [RouteExclusionArea] = []) throws {
            guard areas.count <= 16 else { throw LibraryError.temporal(String(localized: "제외 구역은16개 이하로 지정하세요.")) }
            try areas.forEach { try $0.validate() }
            self.network = network
            self.selection = selection
            self.mode = mode
            routing = areas.isEmpty ? RoadRouter.SharedGraph() : nil
            // Constrained indexes must never be reattached without their exclusions.
            uncertainWalkingRings = mode == .walking && areas.isEmpty
                ? Set(network.ways.lazy.filter { PedestrianRoadProfile.uncertainRing($0.tags) }.map(\.id)) : []
            let tooLarge = LibraryError.temporal(String(localized: "도로 자료가 너무 커서 한 번에 맞추지 못했습니다. 더 작은 범위로 나누어 주세요."))
            /// The segments of the ways in `range`, in way order: those the mode may use between two nodes it may pass.
            func cut(_ range: Range<Int>, limit: Int) throws -> [SnapSegment] {
                var segments: [SnapSegment] = []
                for way in network.ways[range] where !NetworkAccess.directions(tags: way.tags, mode: mode).isEmpty {
                    try Task.checkCancellation()
                    // Each inner node ends one segment and begins the next: it is looked up and checked once.
                    var carried: (id: Int64, node: NetworkNode?, allowed: Bool)?
                    for index in 0..<max(0, way.nodeIDs.count - 1) {
                        if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                        let firstID = way.nodeIDs[index], secondID = way.nodeIDs[index + 1]
                        let first: NetworkNode?, firstAllowed: Bool
                        if let carried, carried.id == firstID { (first, firstAllowed) = (carried.node, carried.allowed) }
                        else { first = network.nodes[firstID]; firstAllowed = first.map { NetworkAccess.nodeAllows($0, mode: mode) } ?? false }
                        let second = network.nodes[secondID], secondAllowed = second.map { NetworkAccess.nodeAllows($0, mode: mode) } ?? false
                        carried = (secondID, second, secondAllowed)
                        guard let a = first, let b = second, firstAllowed, secondAllowed else { continue }
                        guard !areas.contains(where: { $0.intersectsSegment(from: a.coordinate, to: b.coordinate) }) else { continue }
                        segments.append(SnapSegment(wayID: way.id, index: index, a: a, b: b))
                        guard segments.count <= limit else { throw tooLarge }
                    }
                }
                return segments
            }
            let width = RoutingTuning.workers
            let ways = network.ways.count
            let segments: [SnapSegment]
            if width > 1, ways >= 8192 {
                // Runs of ways side by side, put back in way order: the segments the one loop makes.
                let runs = min(width * 4, ways / 2048)
                let parts = try ParallelWork.orderedMap(Array(0..<runs), width: width) { run in
                    try cut((ways * run / runs)..<(ways * (run + 1) / runs), limit: 1_000_000)
                }
                let total = parts.reduce(0, { $0 + $1.count })
                guard total <= 1_000_000 else { throw tooLarge }
                // Each run is copied into its own place side by side, and the runs are freed on a helper thread.
                var offsets: [Int] = [], offset = 0
                for part in parts { offsets.append(offset); offset += part.count }
                segments = Array(unsafeUninitializedCapacity: total) { buffer, count in
                    if let base = buffer.baseAddress {
                        _ = try? ParallelWork.orderedMap(Array(parts.indices), width: width, observesTask: false) { run in
                            parts[run].withUnsafeBufferPointer { source in
                                if let first = source.baseAddress { (base + offsets[run]).initialize(from: first, count: source.count) }
                            }
                        }
                    }
                    count = total
                }
                ParallelWork.releaseAway(consume parts)
            } else {
                segments = try cut(0..<ways, limit: 1_000_000)
            }
            // The tree, the components and the ways' places are made from the segments side by side.
            var tree: SnapTree?, components: [Int64: Int64] = [:], positions: [Int64: Int] = [:], repeated = Set<Int64>()
            let selection = selection
            _ = try ParallelWork.orderedMap([0, 1, 2], width: width > 1 && segments.count >= 16_384 ? 3 : 1, observesTask: false) { part in
                switch part {
                case 0: tree = try SnapTree.build(segments, width: width)
                case 1:
                    guard selection == .componentCoverage else { return }
                    var connectivity = NetworkSnapConnectivity()
                    for segment in segments { connectivity.join(segment.a.id, segment.b.id) }
                    components = try connectivity.roots()
                default:
                    positions.reserveCapacity(network.ways.count)
                    for (position, way) in network.ways.enumerated() {
                        if positions[way.id] == nil { positions[way.id] = position } else { repeated.insert(way.id) }
                    }
                }
            }
            self.tree = tree
            self.components = components
            wayPositions = positions; repeatedWays = repeated
        }
        /// `limits`: each observation's own snap radius, by index, none above `maximumDistance` (an end of a
        /// move whose photo states a wider error than the other's); nil gives every one `maximumDistance`.
        public func attach(_ coordinates: [GeoCoordinate], maximumDistance: Double = 100, candidatesPerPoint: Int = 3,
                           limits: [Double]? = nil) throws -> NetworkAttachment {
            guard (1...3).contains(candidatesPerPoint) else {
                throw LibraryError.temporal("Choose 1–3 nearby edge candidates for each observation.")
            }
            return try attachEdges(coordinates, maximumDistance: maximumDistance, count: candidatesPerPoint, limits: limits)
        }

        /// Whether a way this index's mode may use comes within `meters` of `coordinate`.
        func reachesWay(_ coordinate: GeoCoordinate, within meters: Double) -> Bool {
            var nearby: [SnapSegment] = []
            tree?.query(center: SphericalVector(coordinate), radius: meters, result: &nearby)
            return nearby.contains { ($0.project(coordinate)?.distance ?? .infinity) <= meters }
        }

        /// Fallback after a two-endpoint driving search exhausts its initial connections.
        /// Keep the same radius and observations; no new road or direction is invented.
        func additionalEndpointChoices(_ coordinates: [GeoCoordinate], radius: Double,
                                       primary: NetworkAttachment, limits: [Double]? = nil) throws -> NetworkAttachment? {
            guard coordinates.count == 2, primary.snaps.count == 2, !primary.provenDisconnected,
                  primary.snaps.contains(where: { $0.count == 3 }) else { return nil }
            let wider = try attachEdges(coordinates, maximumDistance: radius, count: 6, limits: limits)
            let changed = zip(primary.snaps, wider.snaps).contains { original, additional in
                additional.contains { extra in
                    !original.contains { $0.wayID == extra.wayID && $0.edgeIndex == extra.edgeIndex }
                }
            }
            return changed ? wider : nil
        }

        /// `attach`, with more roads to choose from for some observations (by index): next to the usual
        /// nearest edges, the nearest point of every other way within that observation's own radius,
        /// nearest way first, at most `limit` of them. A divided road's other carriageway is one. The
        /// other observations keep exactly the choices `attach` gives them.
        func attach(_ coordinates: [GeoCoordinate], maximumDistance: Double, wideningWays radii: [Int: Double],
                    limit: Int = 6, limits: [Double]? = nil) throws -> NetworkAttachment {
            let (selected, apart) = try widened(coordinates, maximumDistance: maximumDistance, wideningWays: radii, limit: limit, limits: limits)
            return try insert(selected, noCommonComponent: apart)
        }

        /// The same choices and the same virtual nodes as `attach(_:maximumDistance:wideningWays:limit:)`,
        /// without the copy of the network: only the ways the choices split are visited. It stops with
        /// `CancellationError` where `isCancelled` says so (the task's cancellation unless told otherwise:
        /// work on a helper thread passes the calling task's on).
        /// `commonComponents`: each widened observation also gets the nearest way, within its radius, of each
        /// connected piece of the network that comes that near every observation (at most `limit` of them,
        /// least far in all first): the nearest ways may all be paths cut off from the rest, as around a
        /// terminal building. Only choices are added; the search still has to find a permitted path.
        func splice(_ coordinates: [GeoCoordinate], maximumDistance: Double, wideningWays radii: [Int: Double],
                    limit: Int = 6, commonComponents: Bool = false, isCancelled: () -> Bool = { Task.isCancelled }) throws -> NetworkSplice {
            let (selected, _) = try widened(coordinates, maximumDistance: maximumDistance, wideningWays: radii, limit: limit,
                commonComponents: commonComponents, isCancelled: isCancelled)
            let edited = Set(selected.flatMap { $0 }.map(\.wayID))
            let ways: [NetworkWay]
            if edited.isDisjoint(with: repeatedWays) {
                ways = edited.compactMap { wayPositions[$0] }.sorted().map { network.ways[$0] }
            } else {
                // An id found twice is split at each place it stands, as the whole copy does.
                ways = network.ways.filter { edited.contains($0.id) }
            }
            let placed = try place(selected, on: ways, isCancelled: isCancelled)
            return NetworkSplice(nodes: placed.nodes, ways: placed.ways, snaps: snaps(selected, mapping: placed.mapping) { placed.nodes[$0] ?? network.nodes[$0] })
        }

        private func widened(_ coordinates: [GeoCoordinate], maximumDistance: Double, wideningWays radii: [Int: Double],
                             limit: Int, limits: [Double]? = nil, commonComponents: Bool = false,
                             isCancelled: () -> Bool = { Task.isCancelled }) throws -> (selected: [[SnapProjection]], noCommonComponent: Bool) {
            var (selected, apart) = try select(coordinates, maximumDistance: maximumDistance, count: 3, limits: limits, isCancelled: isCancelled)
            // The nearest way of each connected piece within each observation's reach: the widened ones' own
            // radius, the others' choices.
            var pieces: [[Int64: SnapProjection]] = !commonComponents ? [] : selected.map { group in
                var nearest: [Int64: SnapProjection] = [:]
                for projection in group {
                    guard let component = components[projection.fromNodeID] else { continue }
                    if nearest[component].map({ projection.distance < $0.distance }) ?? true { nearest[component] = projection }
                }
                return nearest
            }
            for (index, wanted) in radii.sorted(by: { $0.key < $1.key }) where coordinates.indices.contains(index) {
                if isCancelled() { throw CancellationError() }
                let radius = min(wanted, limits.map { $0.indices.contains(index) ? $0[index] : wanted } ?? wanted)
                guard radius.isFinite, radius > 0 else { continue }
                var nearby: [SnapSegment] = []
                tree?.query(center: SphericalVector(coordinates[index]), radius: radius, result: &nearby)
                let projections = nearby.compactMap { $0.project(coordinates[index]) }.filter { $0.distance <= radius }.sorted {
                    ($0.distance, $0.wayID, $0.index) < ($1.distance, $1.wayID, $1.index)
                }
                var ways = Set(selected[index].map(\.wayID)), added = 0
                for projection in projections where added < limit && ways.insert(projection.wayID).inserted {
                    selected[index].append(projection); added += 1
                }
                if commonComponents, pieces.indices.contains(index) {
                    for projection in projections {
                        guard let component = components[projection.fromNodeID] else { continue }
                        if pieces[index][component].map({ projection.distance < $0.distance }) ?? true { pieces[index][component] = projection }
                    }
                }
            }
            if commonComponents, selection == .componentCoverage, !pieces.isEmpty {
                var shared = Set(pieces[0].keys)
                for group in pieces.dropFirst() { shared.formIntersection(group.keys) }
                let ranked = shared.sorted { a, b in
                    let da = pieces.reduce(0) { $0 + ($1[a]?.distance ?? 0) }, db = pieces.reduce(0) { $0 + ($1[b]?.distance ?? 0) }
                    return da == db ? a < b : da < db
                }.prefix(limit)
                for index in radii.keys where coordinates.indices.contains(index) {
                    for component in ranked {
                        guard let projection = pieces[index][component], !selected[index].contains(projection) else { continue }
                        selected[index].append(projection)
                    }
                }
            }
            return (selected, apart)
        }

        private func attachEdges(_ coordinates: [GeoCoordinate], maximumDistance: Double, count candidatesPerPoint: Int,
                                 limits: [Double]? = nil) throws -> NetworkAttachment {
            let (selected, apart) = try select(coordinates, maximumDistance: maximumDistance, count: candidatesPerPoint, limits: limits)
            return try insert(selected, noCommonComponent: apart)
        }

        /// The edge choices of each observation, and whether no one component is near them all.
        private func select(_ coordinates: [GeoCoordinate], maximumDistance: Double, count candidatesPerPoint: Int,
                            limits: [Double]? = nil, isCancelled: () -> Bool = { Task.isCancelled }) throws
            -> (selected: [[SnapProjection]], noCommonComponent: Bool) {
            guard coordinates.count <= 2000, maximumDistance.isFinite, (0...1000).contains(maximumDistance),
                  limits.map({ $0.count == coordinates.count && $0.allSatisfy { $0.isFinite && $0 >= 0 } }) ?? true else {
                throw LibraryError.temporal("Match at most 2,000 samples within a 0–1,000 m snap radius.")
            }
            // The nearby edges of the observations are looked up in runs side by side and joined in
            // observation order. Each run asks `isCancelled` before each observation; the default (the task's
            // cancellation) is seen only on the calling thread, and the pass after this asks it again.
            let run = max(16, coordinates.count / (RoutingTuning.workers * 4) + 1)
            // A cancelled call throws CancellationError, as the one-at-a-time loop did, whatever a helper met first.
            if isCancelled() { throw CancellationError() }
            let nearbyProjections: [[SnapProjection]]
            do {
                nearbyProjections = try ParallelWork.orderedMap(Array(stride(from: 0, to: coordinates.count, by: run)),
                                                                    observesTask: false) { start -> [[SnapProjection]] in
                    var part: [[SnapProjection]] = []
                    for offset in start..<min(start + run, coordinates.count) {
                        if isCancelled() { throw CancellationError() }
                        let coordinate = coordinates[offset], reach = min(maximumDistance, limits?[offset] ?? maximumDistance)
                        var nearby: [SnapSegment] = []
                        tree?.query(center: SphericalVector(coordinate), radius: reach, result: &nearby)
                        let projections = nearby.compactMap { $0.project(coordinate) }.filter { $0.distance <= reach }.sorted {
                            if $0.distance != $1.distance { return $0.distance < $1.distance }
                            return ($0.wayID, $0.index) < ($1.wayID, $1.index)
                        }
                        guard selection == .componentCoverage, candidatesPerPoint > 1 else {
                            part.append(Array(projections.prefix(candidatesPerPoint)))
                            continue
                        }
                        var representatives: [SnapProjection] = []
                        var seenComponents = Set<Int64>()
                        for (index, projection) in projections.enumerated() {
                            if index.isMultiple(of: 1024) { if isCancelled() { throw CancellationError() } }
                            guard let component = components[projection.fromNodeID], seenComponents.insert(component).inserted else { continue }
                            guard representatives.count < 128 else {
                                throw LibraryError.temporal(String(localized: "한 지점 주변에 분리된 길이 너무 많습니다. 위치나 도로망 범위를 좁혀 다시 계산하세요."))
                            }
                            representatives.append(projection)
                        }
                        // Only the requested nearest edges and one representative per component are needed later.
                        let nearest = Array(projections.prefix(candidatesPerPoint))
                        part.append(nearest + representatives.filter { !nearest.contains($0) })
                    }
                    return part
                }.flatMap { $0 }
            } catch {
                if isCancelled() { throw CancellationError() }
                throw error
            }
            // Closest segments can all belong to one small disconnected island. Reserve a slot
            // for the closest component that reaches more of this request's observations.
            // Weak connectivity only selects alternatives; the actual directed/turn-aware search
            // still has to prove a permitted path. Never add edges or enlarge the snap radius.
            var coverage: [Int64: Int] = [:]
            var totalOffsets: [Int64: Double] = [:]
            for group in nearbyProjections {
                var seen = Set<Int64>()
                for projection in group {
                    guard let component = components[projection.fromNodeID], seen.insert(component).inserted else { continue }
                    coverage[component, default: 0] += 1
                    totalOffsets[component, default: 0] += projection.distance
                }
            }
            // Rank common components once for the whole request. At busy
            // terminals, separate directional shapes can be nearly coincident.
            // Taking only the closest component at each endpoint can discard
            // the correct direction before the directed graph is searched.
            let common = coverage.keys.filter { coverage[$0] == coordinates.count }.sorted {
                let lhs = totalOffsets[$0, default: 0], rhs = totalOffsets[$1, default: 0]
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }.prefix(candidatesPerPoint)
            var selected: [[SnapProjection]] = []
            for group in nearbyProjections {
                if isCancelled() { throw CancellationError() }
                if selection == .componentCoverage, candidatesPerPoint > 1, common.count > 1 {
                    var choices = common.compactMap { component in group.first { components[$0.fromNodeID] == component } }
                    for projection in group where choices.count < candidatesPerPoint {
                        guard !choices.contains(projection) else { continue }
                        choices.append(projection)
                    }
                    selected.append(choices)
                    continue
                }
                var choices = Array(group.prefix(candidatesPerPoint))
                if candidatesPerPoint > 1, !choices.isEmpty {
                    func support(_ projection: SnapProjection) -> Int {
                        components[projection.fromNodeID].flatMap { coverage[$0] } ?? 0
                    }
                    let existingSupport = choices.map(support).max() ?? 0
                    let bestSupport = group.map(support).max() ?? 0
                    if bestSupport > existingSupport, let alternative = group.first(where: { support($0) == bestSupport }) {
                        choices[choices.count - 1] = alternative
                    }
                }
                selected.append(choices)
            }
            return (selected, selection == .componentCoverage && candidatesPerPoint > 1 && coordinates.count >= 2 && common.isEmpty)
        }

        /// Puts a virtual node at every chosen projection, in a copy of the graph.
        private func insert(_ selected: [[SnapProjection]], noCommonComponent: Bool) throws -> NetworkAttachment {
            let editedWays = Set(selected.flatMap { $0 }.map(\.wayID))
            let placed = try place(selected, on: network.ways.lazy.filter { editedWays.contains($0.id) })
            var nodes = network.nodes, ways: [NetworkWay] = []
            for (id, node) in placed.nodes { nodes[id] = node }
            var next = 0
            for way in network.ways {
                try Task.checkCancellation()
                guard editedWays.contains(way.id) else { ways.append(way); continue }
                ways.append(placed.ways[next]); next += 1
            }
            let snaps = snaps(selected, mapping: placed.mapping) { nodes[$0] }
            let disconnected = noCommonComponent && snaps.allSatisfy { !$0.isEmpty }
            // The base's graph is the graph of the attached network only when both have the same restrictions
            // and no way of the network was cut by exclusion areas (the index then has no shared graph).
            let base = routing.map { RoadRouter.AttachmentBase(shared: $0, network: network, mode: mode, nodes: placed.nodes, ways: placed.ways) }
            return NetworkAttachment(network: RoadNetwork(nodes: nodes, ways: ways, restrictions: network.restrictions, warnings: network.warnings),
                snaps: snaps, provenDisconnected: disconnected, base: base)
        }

        /// The virtual nodes of the chosen projections on the ways they split, which are visited in the
        /// order given (the network's own): ids are handed out in that order, so a whole copy and a
        /// splice of the same choices name every node alike.
        private func place(_ selected: [[SnapProjection]], on edited: some Sequence<NetworkWay>,
                           isCancelled: () -> Bool = { Task.isCancelled }) throws
            -> (nodes: [Int64: NetworkNode], ways: [NetworkWay], mapping: [SnapProjection: Int64]) {
            let grouped = Dictionary(grouping: selected.flatMap { $0 }) { EdgeKey(way: $0.wayID, index: $0.index) }
            var added: [Int64: NetworkNode] = [:], ways: [NetworkWay] = []
            var mapping: [SnapProjection: Int64] = [:]
            var virtual = Int64.min
            for way in edited {
                if isCancelled() { throw CancellationError() }
                var refs: [Int64] = []
                if let first = way.nodeIDs.first { refs.append(first) }
                for index in 0..<max(0, way.nodeIDs.count - 1) {
                    let a = way.nodeIDs[index], b = way.nodeIDs[index + 1]
                    let projections = (grouped[EdgeKey(way: way.id, index: index)] ?? []).sorted { $0.fraction < $1.fraction }
                    var previous: (fraction: Double, id: Int64)?
                    for projection in projections {
                        let id: Int64
                        if projection.fraction < 1e-9 { id = a }
                        else if projection.fraction > 1 - 1e-9 { id = b }
                        else if let last = previous, abs(last.fraction - projection.fraction) < 1e-9 { id = last.id }
                        else {
                            while network.nodes[virtual] != nil || added[virtual] != nil { virtual += 1 }
                            id = virtual; virtual += 1
                            added[id] = NetworkNode(id: id, coordinate: projection.coordinate, tags: [:])
                            refs.append(id)
                            previous = (projection.fraction, id)
                        }
                        mapping[projection] = id
                    }
                    refs.append(b)
                }
                ways.append(NetworkWay(id: way.id, nodeIDs: refs, tags: way.tags))
            }
            return (added, ways, mapping)
        }

        private func snaps(_ selected: [[SnapProjection]], mapping: [SnapProjection: Int64], node: (Int64) -> NetworkNode?) -> [[NetworkSnap]] {
            selected.map { group in group.compactMap { projection -> NetworkSnap? in
                guard let id = mapping[projection], let coordinate = node(id)?.coordinate else { return nil }
                return NetworkSnap(wayID: projection.wayID, edgeIndex: projection.index, fraction: projection.fraction, coordinate: coordinate, distanceMeters: projection.distance, nodeID: id)
            } }
        }
    }

}

private struct EdgeKey: Hashable, Sendable { let way: Int64; let index: Int }
private struct SnapProjection: Hashable, Sendable {
    let wayID: Int64
    let index: Int
    let fraction: Double
    let coordinate: GeoCoordinate
    let distance: Double
    let fromNodeID: Int64
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.wayID == rhs.wayID && lhs.index == rhs.index && lhs.fraction == rhs.fraction && lhs.distance == rhs.distance }
    func hash(into hasher: inout Hasher) { hasher.combine(wayID); hasher.combine(index); hasher.combine(fraction); hasher.combine(distance) }
}

/// The box of `NetworkSphericalBounds` kept in place, six numbers and no array: every segment of every
/// index has one and every query reads them, and as two arrays each they were two more allocations a
/// segment. The same sums in the same order, so the same boxes and the same answers.
private struct SnapBox: Sendable {
    var lowX: Double, lowY: Double, lowZ: Double, highX: Double, highY: Double, highZ: Double
    func low(_ axis: Int) -> Double { axis == 0 ? lowX : (axis == 1 ? lowY : lowZ) }
    func high(_ axis: Int) -> Double { axis == 0 ? highX : (axis == 1 ? highY : highZ) }

    static func segment(from a: GeoCoordinate, to b: GeoCoordinate) -> Self {
        let av = SphericalVector(a), bv = SphericalVector(b)
        let angle = acos(min(1, max(-1, av.dot(bv))))
        let margin = SphericalVector.radius * (1 - cos(angle / 2)) + 0.01
        return Self(lowX: min(av.x, bv.x) * SphericalVector.radius - margin, lowY: min(av.y, bv.y) * SphericalVector.radius - margin,
                    lowZ: min(av.z, bv.z) * SphericalVector.radius - margin,
                    highX: max(av.x, bv.x) * SphericalVector.radius + margin, highY: max(av.y, bv.y) * SphericalVector.radius + margin,
                    highZ: max(av.z, bv.z) * SphericalVector.radius + margin)
    }
    func intersects(_ center: SphericalVector, radius: Double) -> Bool {
        center.x * SphericalVector.radius + radius >= lowX && center.x * SphericalVector.radius - radius <= highX &&
        center.y * SphericalVector.radius + radius >= lowY && center.y * SphericalVector.radius - radius <= highY &&
        center.z * SphericalVector.radius + radius >= lowZ && center.z * SphericalVector.radius - radius <= highZ
    }
    func union(_ other: Self) -> Self {
        Self(lowX: min(lowX, other.lowX), lowY: min(lowY, other.lowY), lowZ: min(lowZ, other.lowZ),
             highX: max(highX, other.highX), highY: max(highY, other.highY), highZ: max(highZ, other.highZ))
    }
    static func union<S: Sequence>(_ boxes: S) -> Self where S.Element == Self {
        var iterator = boxes.makeIterator()
        guard var all = iterator.next() else { return Self(lowX: 0, lowY: 0, lowZ: 0, highX: 0, highY: 0, highZ: 0) }
        while let box = iterator.next() { all = all.union(box) }
        return all
    }
    /// The same box as the shared type has it, for tests.
    var shared: NetworkSphericalBounds { NetworkSphericalBounds(low: [lowX, lowY, lowZ], high: [highX, highY, highZ]) }
}

extension NetworkSnapper {
    /// For tests: the box an index keeps for a segment (and for two segments together), as the shared
    /// type has it, and whether a query around `center` would look inside it.
    static func keptBox(from a: GeoCoordinate, to b: GeoCoordinate, with other: (GeoCoordinate, GeoCoordinate)? = nil,
                        center: GeoCoordinate, radius: Double) -> (box: NetworkSphericalBounds, reached: Bool) {
        var box = SnapBox.segment(from: a, to: b)
        if let other { box = SnapBox.union([box, SnapBox.segment(from: other.0, to: other.1)]) }
        return (box.shared, box.intersects(SphericalVector(center), radius: radius))
    }
}

private struct SnapSegment: Sendable {
    let wayID: Int64; let index: Int; let a: NetworkNode; let b: NetworkNode
    let bounds: SnapBox
    init(wayID: Int64, index: Int, a: NetworkNode, b: NetworkNode) {
        self.wayID = wayID; self.index = index; self.a = a; self.b = b
        bounds = SnapBox.segment(from: a.coordinate, to: b.coordinate)
    }
    func project(_ coordinate: GeoCoordinate) -> SnapProjection? {
        guard let result = GeoMath.project(coordinate, onto: a.coordinate, to: b.coordinate) else { return nil }
        return SnapProjection(wayID: wayID, index: index, fraction: result.fraction, coordinate: result.coordinate,
            distance: result.distanceMeters, fromNodeID: a.id)
    }
}

private indirect enum SnapTree: Sendable {
    case leaf(SnapBox, [SnapSegment])
    case branch(SnapBox, SnapTree, SnapTree)
    /// Bulk-load immutable edges. The ordering only selects neighbors for each leaf;
    /// queries use the original conservative spherical boxes, including at the date line.
    /// `width` threads share the larger steps; the tree is the one a single thread builds.
    static func build(_ segments: [SnapSegment], width: Int = 1) throws -> Self? {
        guard !segments.isEmpty else { return nil }
        let parallel = width > 1 && segments.count >= 16_384
        let runs = parallel ? min(width * 4, segments.count / 4096) : 1
        func run(_ index: Int) -> Range<Int> { (segments.count * index / runs)..<(segments.count * (index + 1) / runs) }
        // Smallest and largest of each axis: the same whichever way the runs are taken.
        let bounds = parallel
            ? SnapBox.union(try ParallelWork.orderedMap(Array(0..<runs), width: width, observesTask: false) { SnapBox.union(segments[run($0)].lazy.map(\.bounds)) })
            : SnapBox.union(segments.lazy.map(\.bounds))
        if segments.count <= 16 { return .leaf(bounds, segments) }
        let scale = (0..<3).map { axis in
            let width = bounds.high(axis) - bounds.low(axis)
            return width > 0 ? 32767.5 / width : 0
        }
        // Interleave the three 16-bit center coordinates (Morton order).
        func spread(_ v: UInt64) -> UInt64 {
            var x = (v | v << 32) & 0x1f00000000ffff
            x = (x | x << 16) & 0x1f0000ff0000ff
            x = (x | x << 8) & 0x100f00f00f00f00f
            x = (x | x << 4) & 0x10c30c30c30c30c3
            return (x | x << 2) & 0x1249249249249249
        }
        func key(_ i: Int) -> (code: UInt64, index: Int) {
            let edge = segments[i]
            func component(_ a: Int) -> UInt64 {
                let offset = (edge.bounds.low(a) - bounds.low(a)) + (edge.bounds.high(a) - bounds.low(a))
                return spread(UInt64(min(65535, max(0, offset * scale[a]))))
            }
            return (component(0) | (component(1) << 1) | (component(2) << 2), i)
        }
        var keys: [(code: UInt64, index: Int)] = []
        if parallel {
            // Every key is distinct (its index is in it), so sorted runs merged give the one sorted order.
            var sorted = try ParallelWork.orderedMap(Array(0..<runs), width: width, observesTask: false) { part -> [(code: UInt64, index: Int)] in
                try Task.checkCancellation()
                return run(part).map(key).sorted { $0 < $1 }
            }
            while sorted.count > 1 {
                let pairs = stride(from: 0, to: sorted.count, by: 2).map { $0 }
                sorted = try ParallelWork.orderedMap(pairs, width: width, observesTask: false) { first in
                    guard first + 1 < sorted.count else { return sorted[first] }
                    let a = sorted[first], b = sorted[first + 1]
                    var merged: [(code: UInt64, index: Int)] = []
                    merged.reserveCapacity(a.count + b.count)
                    var i = 0, j = 0
                    while i < a.count, j < b.count { if b[j] < a[i] { merged.append(b[j]); j += 1 } else { merged.append(a[i]); i += 1 } }
                    merged.append(contentsOf: a[i...]); merged.append(contentsOf: b[j...])
                    return merged
                }
            }
            keys = sorted.first ?? []
        } else {
            keys.reserveCapacity(segments.count)
            for i in segments.indices {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                keys.append(key(i))
            }
            keys.sort { $0 < $1 }
        }
        func packed(_ range: Range<Int>) throws -> (tree: Self, box: SnapBox) {
            if range.count <= 16 {
                try Task.checkCancellation()
                let leaf = keys[range].map { segments[$0.index] }
                let box = SnapBox.union(leaf.lazy.map(\.bounds))
                return (.leaf(box, leaf), box)
            }
            let mid = range.lowerBound + range.count / 2
            let left = try packed(range.lowerBound..<mid), right = try packed(mid..<range.upperBound)
            let box = left.box.union(right.box)
            return (.branch(box, left.tree, right.tree), box)
        }
        guard parallel else { return try packed(keys.indices).tree }
        // The top levels are split as `packed` splits them; the subtrees below are built side by side.
        func split(_ range: Range<Int>, depth: Int) -> [Range<Int>] {
            guard depth > 0, range.count > 16 else { return [range] }
            let mid = range.lowerBound + range.count / 2
            return split(range.lowerBound..<mid, depth: depth - 1) + split(mid..<range.upperBound, depth: depth - 1)
        }
        var depth = 0
        while (1 << depth) < width * 2 { depth += 1 }
        let subtrees = try ParallelWork.orderedMap(split(keys.indices, depth: depth), width: width) { range in (range, try packed(range)) }
        var built = Dictionary(uniqueKeysWithValues: subtrees.map { ($0.0, $0.1) })
        func joined(_ range: Range<Int>, depth: Int) -> (tree: Self, box: SnapBox) {
            if let made = built.removeValue(forKey: range) { return made }
            let mid = range.lowerBound + range.count / 2
            let left = joined(range.lowerBound..<mid, depth: depth - 1), right = joined(mid..<range.upperBound, depth: depth - 1)
            let box = left.box.union(right.box)
            return (.branch(box, left.tree, right.tree), box)
        }
        return joined(keys.indices, depth: depth).tree
    }
    func query(center: SphericalVector, radius: Double, result: inout [SnapSegment]) {
        switch self {
        case .leaf(let bounds, let segments):
            if bounds.intersects(center, radius: radius) { result.append(contentsOf: segments.filter { $0.bounds.intersects(center, radius: radius) }) }
        case .branch(let bounds, let left, let right):
            if bounds.intersects(center, radius: radius) { left.query(center: center, radius: radius, result: &result); right.query(center: center, radius: radius, result: &result) }
        }
    }
}
