import Foundation

public enum RoadRouter {
    static let maximumDrivingMetersPerSecond = DrivingTimingProfile.ceilingMetersPerSecond
    static let maximumWalkingMetersPerSecond = 3.0
    static let maximumCyclingMetersPerSecond = 15.0

    static func exceedsStraightDistanceTimeBound(_ points: [TrackObservation], mode: RoadMode,
        maximumSnapDistance: Double) -> Bool {
        straightDistanceConflict(points, mode: mode, maximumSnapDistance: maximumSnapDistance) != nil
    }

    static func straightDistanceConflict(_ points: [TrackObservation], mode: RoadMode,
        maximumSnapDistance: Double) -> RecallRouteCoverage.TimingConflict? {
        let speed: Double = switch mode {
        case .walking: maximumWalkingMetersPerSecond
        case .cycling: maximumCyclingMetersPerSecond
        case .driving: maximumDrivingMetersPerSecond
        }
        var count = 0
        var strongest: (TrackObservation, TrackObservation, Double, Double, Double)?
        for (a, b) in zip(points, points.dropFirst()) {
            let seconds = b.timestamp.timeIntervalSince(a.timestamp)
            guard seconds.isFinite, seconds >= 0 else { continue }
            let separation = GeoMath.distance(a.coordinate, b.coordinate)
            let lowerBound = separation - 2 * maximumSnapDistance
                - max(0, a.accuracyMeters ?? 0) - max(0, b.accuracyMeters ?? 0) - 1
            guard lowerBound > speed * seconds else { continue }
            count += 1
            let minimum = lowerBound / speed, excess = minimum - seconds
            if strongest.map({ excess > $0.4 }) ?? true { strongest = (a, b, minimum, separation, excess) }
        }
        guard let (a, b, minimum, separation, _) = strongest else { return nil }
        return .init(earlier: .init(a), later: .init(b), minimumSeconds: minimum,
                     conflictingPairCount: count, observedSeparationMeters: separation)
    }
    struct SearchLimitExceeded: LocalizedError, Sendable {
        /// Kept as written in a saved proposal (`unknownReason`); shown in the app's language.
        static let reason = "도로망 탐색 한도에 도달해 이 구간은 미확인으로 남깁니다. 더 짧은 구간이나 작은 도로망으로 다시 검토하세요."
        var errorDescription: String? { String(localized: String.LocalizationValue(Self.reason)) }
    }
    static func captureSearch(_ search: () throws -> [NetworkPath]) throws -> (paths: [NetworkPath], unknownReason: String?) {
        do { return (try search(), nil) }
        catch is SearchLimitExceeded { return ([], SearchLimitExceeded.reason) }
    }
    /// Counterfactual turn-free search is diagnostic only. It shares access,
    /// one-way edges and closed unsupported restrictions and never returns a path.
    static func checkAttachment(_ attachment: NetworkAttachment, mode: RoadMode,
        legDurations: [TimeInterval], budget: Int = 24_000) throws -> RecallRoadAttachmentDiagnostic.PathCheck {
        let choices = attachment.snaps.map { Dictionary($0.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
        guard choices.count >= 2, choices.allSatisfy({ !$0.isEmpty }),
              legDurations.count == choices.count - 1, legDurations.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return .attachmentChoicesInsufficient
        }
        if attachment.provenDisconnected { return .directedConnectionMissing }
        let graph = try RouteGraph(network: attachment.network, mode: mode)
        do {
            guard let baseline = try graph.shortest(through: choices, excluding: [], maximumVisitedStates: budget) else {
                guard !graph.rules.isEmpty,
                      try graph.shortest(through: choices, excluding: [], maximumVisitedStates: budget, enforceTurns: false) != nil
                else { return .directedConnectionMissing }
                return .turnRestriction
            }
            guard baseline.edges.contains(where: { $0.distance > 0 }) else { return .sameLocation }
            if zip(baseline.legDurations, legDurations).allSatisfy({ $0 <= $1 }) { return .fitsRecordedTime }
            if let alternative = try graph.withinTimeBudget(through: choices, elapsed: nil, legs: legDurations, maximumLabels: budget) {
                return alternative.edges.contains(where: { $0.distance > 0 }) ? .fitsRecordedTime : .sameLocation
            }
            return .timeConflict
        } catch is SearchLimitExceeded {
            return .searchLimit
        }
    }
    /// Ordered waypoints share one search state, preserving incoming-turn rules at every sample.
    public static func candidates(in network: RoadNetwork, waypoints: [Int64], mode: RoadMode, elapsedSeconds: TimeInterval? = nil, legDurations: [TimeInterval]? = nil, limit: Int = 3) throws -> [NetworkPath] {
        try matchedCandidates(in: network, waypointChoices: waypoints.map { [$0: 0] }, mode: mode, elapsedSeconds: elapsedSeconds, legDurations: legDurations, limit: limit)
    }

    /// Each observation has nearby edge choices and their measured snap distances in metres.
    /// `ownerChosen`, for a move the owner gave this mode only: the first search may visit up to
    /// `ownerFirstSearchStates` (a long drive between two cities), and the shortest path found is kept,
    /// fitting the recorded time or not, when the search for alternatives reaches its work limit. Every
    /// other caller keeps the 250,000-state ceiling and gets the search-limit unknown then.
    public static func matchedCandidates(in network: RoadNetwork, waypointChoices: [[Int64: Double]], mode: RoadMode, elapsedSeconds: TimeInterval? = nil, legDurations: [TimeInterval]? = nil, limit: Int = 3,
        excluding areas: [RouteExclusionArea] = [], preferLessRepeatedRoad: Bool = false, ownerChosen: Bool = false) throws -> [NetworkPath] {
        try boundedMatchedCandidates(in: network, waypointChoices: waypointChoices, mode: mode,
            elapsedSeconds: elapsedSeconds, legDurations: legDurations, limit: limit, maximumVisitedStates: 250_000,
            firstSearchStates: ownerChosen ? ownerFirstSearchStates : nil,
            excluding: areas, preferLessRepeatedRoad: preferLessRepeatedRoad, keepingUnfinishedShortest: ownerChosen)
    }
    /// `matchedCandidates` for an attachment an index made: the same paths, found on the area's shared
    /// graph with the attachment's nodes laid over it (`AttachmentBase`) instead of a graph built for this call.
    static func matchedCandidates(in network: RoadNetwork, waypointChoices: [[Int64: Double]], mode: RoadMode, legDurations: [TimeInterval]? = nil,
        limit: Int = 3, preferLessRepeatedRoad: Bool = false, ownerChosen: Bool = false, base: AttachmentBase?, width: Int = 1,
        threads: SearchThreads? = nil) throws -> [NetworkPath] {
        try boundedMatchedCandidates(in: network, waypointChoices: waypointChoices, mode: mode,
            legDurations: legDurations, limit: limit, maximumVisitedStates: 250_000,
            firstSearchStates: ownerChosen ? ownerFirstSearchStates : nil,
            preferLessRepeatedRoad: preferLessRepeatedRoad, keepingUnfinishedShortest: ownerChosen, base: base, width: width, threads: threads)
    }
    /// One area's routing graph for a mode, built when the first hop asks for it and shared by every hop
    /// matched over the area from then on. Each hop used to build the whole area's graph again for
    /// itself, only to add the few nodes its positions put on the roads.
    final class SharedGraph: @unchecked Sendable {
        private let lock = NSLock()
        private var graph: RouteGraph?
        /// The graph of `network` for `mode`; a thread that asks while it is built waits for it.
        fileprivate func graph(of network: RoadNetwork, mode: RoadMode) throws -> RouteGraph {
            lock.lock(); defer { lock.unlock() }
            if let graph { return graph }
            let built = try RouteGraph(network: network, mode: mode)
            graph = built
            return built
        }
    }
    /// What an attachment's network is made from: the network it was attached to (whose graph is
    /// shared), the virtual nodes added, and the ways they split with their new node lists.
    struct AttachmentBase: Sendable {
        let shared: SharedGraph
        let network: RoadNetwork
        let mode: RoadMode
        let nodes: [Int64: NetworkNode]
        let ways: [NetworkWay]
    }

    /// How many states the first search for the road of a move the owner gave a mode may visit: about
    /// two seconds of work; its alternatives keep the usual ceiling.
    static let ownerFirstSearchStates = 2_000_000

    /// `search` of every item on up to `width` threads, each result in its item's place. A search that
    /// reaches its work limit ends the loop that reads them, so the items after it are not started.
    /// Only cancellation is thrown; every other error is the item's result.
    fileprivate static func searchedSideBySide<Item>(_ items: [Item], width: Int,
        _ search: (Item) throws -> RouteSolution?) throws -> [Result<RouteSolution?, Error>] {
        let stop = LimitedFrom()
        let found = try ParallelWork.orderedMap(Array(items.indices), width: width) { position -> Result<RouteSolution?, Error> in
            guard !stop.passed(position) else { return .success(nil) }
            do { return .success(try search(items[position])) }
            catch is CancellationError { throw CancellationError() }
            catch {
                if error is SearchLimitExceeded { stop.note(position) }
                return .failure(error)
            }
        }
        if RoutingTuning.verifies {
            // One after another, up to the first search that reached its limit, the same edges are found.
            let reached = found.firstIndex { if case .failure(let error) = $0 { error is SearchLimitExceeded } else { false } } ?? items.count - 1
            for position in 0...reached {
                let alone = Result { try search(items[position]) }
                switch (found[position], alone) {
                case let (.success(a), .success(b)): precondition(a?.edges.map(\.id) == b?.edges.map(\.id), "an alternative searched side by side differs")
                case let (.failure(a), .failure(b)): precondition(String(reflecting: a) == String(reflecting: b), "an alternative searched side by side differs")
                default: preconditionFailure("an alternative searched side by side differs")
                }
            }
        }
        return found
    }

    /// The threads one matching step's searches share. Each hop matched holds one (`holding`) while it is
    /// matched; a hop's alternatives borrow only those no hop holds or another hop borrowed, never waiting
    /// for one, and at most `mostBorrowed`. Each search holds its own state of up to the work limit, and
    /// a lone hop over a large joined area that took every free thread raised the step's peak memory, so
    /// a hop runs no more than three searches at once. How many are borrowed changes how fast the
    /// alternatives are searched, never what is found.
    final class SearchThreads: @unchecked Sendable {
        private let lock = NSLock()
        private let total: Int
        private var used = 0
        static let mostBorrowed = 2
        init(total: Int) { self.total = max(1, total) }
        /// `body` run as one of the step's searches: it holds a thread until it returns.
        func holding<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock(); used += 1; lock.unlock()
            defer { lock.lock(); used -= 1; lock.unlock() }
            return try body()
        }
        /// `body` given how many threads it borrowed, up to `wanted` of those free now (maybe none).
        func borrowing<T>(upTo wanted: Int, _ body: (Int) throws -> T) rethrows -> T {
            lock.lock(); let taken = max(0, min(wanted, Self.mostBorrowed, total - used)); used += taken; lock.unlock()
            defer { lock.lock(); used -= taken; lock.unlock() }
            return try body(taken)
        }
    }

    /// The first item whose search reached its limit, shared by the threads of `searchedSideBySide`.
    private final class LimitedFrom: @unchecked Sendable {
        private let lock = NSLock()
        private var first = Int.max
        func note(_ position: Int) { lock.lock(); first = min(first, position); lock.unlock() }
        func passed(_ position: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return position > first }
    }

    // A smaller budget is useful for bounded callers and deterministic exhaustion tests.
    // The public routing contract retains its existing 250,000-state ceiling; only the first search of a
    // move the owner gave a mode (`firstSearchStates`, `matchedCandidates(…ownerChosen:)`) may go past it,
    // up to `ownerFirstSearchStates`.
    static func boundedMatchedCandidates(in network: RoadNetwork, waypointChoices: [[Int64: Double]], mode: RoadMode,
        elapsedSeconds: TimeInterval? = nil, legDurations: [TimeInterval]? = nil, limit: Int = 3,
        maximumVisitedStates: Int, firstSearchStates: Int? = nil, excluding areas: [RouteExclusionArea] = [], preferLessRepeatedRoad: Bool = false,
        keepingUnfinishedShortest: Bool = false, base: AttachmentBase? = nil, width: Int = 1, threads: SearchThreads? = nil) throws -> [NetworkPath] {
        guard areas.count <= 16 else { throw LibraryError.temporal(String(localized: "제외 구역은16개 이하로 지정하세요.")) }
        try areas.forEach { try $0.validate() }
        guard (1...250_000).contains(maximumVisitedStates), firstSearchStates.map({ (1...ownerFirstSearchStates).contains($0) }) ?? true,
              waypointChoices.count >= 2, waypointChoices.count <= 2000,
              waypointChoices.allSatisfy({ group in group.allSatisfy { network.nodes[$0.key] != nil && $0.value.isFinite && $0.value >= 0 } }),
              elapsedSeconds.map({ $0.isFinite && $0 >= 0 }) ?? true,
              legDurations.map({ $0.count == waypointChoices.count - 1 && $0.allSatisfy { $0.isFinite && $0 >= 0 } }) ?? true else {
            throw LibraryError.temporal("Choose at least two existing network nodes and nonnegative total/per-leg elapsed times.")
        }
        guard waypointChoices.allSatisfy({ !$0.isEmpty }) else { return [] }
        // `network` is `base.network` with the hop's nodes put on its ways: the area's graph, built once,
        // with those ways laid over it is the graph of `network` (compared with it under the self-check).
        let graph: RouteGraph
        if let base, base.mode == mode, areas.isEmpty {
            graph = try base.shared.graph(of: base.network, mode: mode).laying(nodes: base.nodes, ways: base.ways)
            if RoutingTuning.verifies {
                let whole = try RouteGraph(network: network, mode: mode)
                precondition(graph.isSame(as: whole), "a hop's graph laid over its area's differs from one built whole")
            }
        } else {
            graph = try RouteGraph(network: network, mode: mode, excluding: areas)
        }
        guard let best = try graph.shortest(through: waypointChoices, excluding: [], maximumVisitedStates: firstSearchStates ?? maximumVisitedStates) else { return [] }
        var paths = [best]
        var signatures: Set<[String]> = [best.edges.map(\.id)]
        func duration(_ solution: RouteSolution) -> TimeInterval {
            solution.edges.reduce(0) { $0 + $1.distance / $1.maximumSpeed }
        }
        func fits(_ solution: RouteSolution) -> Bool {
            (elapsedSeconds.map { duration(solution) <= $0 } ?? true) &&
                (legDurations.map { zip(solution.legDurations, $0).allSatisfy { $0.0 <= $0.1 } } ?? true)
        }
        var alternativesTruncated = false
        let mayTryTimeBudget = preferLessRepeatedRoad && (elapsedSeconds != nil || legDurations != nil)
        var unfinishedAlternative: SearchLimitExceeded?
        // Bounded alternatives, not an exhaustive list of every possible historical route.
        if limit > 1 {
            // Edges are told apart by (way, from, to), the same as by `id`, without making the strings.
            typealias EdgeKey = RoadRouter.Navigator.EdgeKey
            var repeatEdges: [EdgeKey] = [], alternateWaypoints: [Int] = []
            if preferLessRepeatedRoad {
                var firstByEdge: [EdgeKey: Int] = [:], repeated = Set<EdgeKey>(), repeatOrder: [EdgeKey] = []
                var lower = best.edges.count, upper = -1
                for (index, edge) in best.edges.enumerated() {
                    if let first = firstByEdge[edge.key] {
                        lower = min(lower, first); upper = index
                        if repeated.insert(edge.key).inserted { repeatOrder.append(edge.key) }
                    } else { firstByEdge[edge.key] = index }
                }
                let count = min(6, repeatOrder.count)
                repeatEdges = (0..<count).map { repeatOrder[$0 * repeatOrder.count / count] }
                if lower <= upper {
                    let loopNodes = Set(best.edges[lower...upper].flatMap { [$0.from, $0.to] })
                    alternateWaypoints = Array(best.chosen.indices.dropFirst().dropLast().filter {
                        waypointChoices[$0].count > 1 && loopNodes.contains(best.chosen[$0])
                    }.prefix(3))
                }
            }
            enum Variation { case edge(EdgeKey), snap(Int) }
            var seen = Set(repeatEdges)
            let variations: [Variation] = repeatEdges.map(Variation.edge) + alternateWaypoints.map(Variation.snap) +
                best.edges.prefix(12).filter { seen.insert($0.key).inserted }.map { .edge($0.key) }
            let tried = Array(variations.prefix(12))
            func alternative(_ variation: Variation) throws -> RouteSolution? {
                var choices = waypointChoices
                let excluded: Set<EdgeKey>
                switch variation {
                case .edge(let id): excluded = [id]
                case .snap(let index):
                    choices[index].removeValue(forKey: best.chosen[index])
                    excluded = []
                }
                return try graph.shortest(through: choices, excluding: excluded, maximumVisitedStates: maximumVisitedStates)
            }
            // Each alternative's search reads only the graph and its own choices, so with threads to spare
            // they are searched side by side; the loop below takes their results in order and stops where
            // one after another stops, so the paths kept are the same.
            // With `threads`, only the threads no other search of the step holds are taken, so the step never
            // runs more searches at once than it has threads.
            func sideBySide(_ width: Int) throws -> [Result<RouteSolution?, Error>]? {
                width > 1 ? try Self.searchedSideBySide(tried, width: width, alternative) : nil
            }
            let searched = width > 1 && tried.count > 1
                ? try threads.map { try $0.borrowing(upTo: min(width, tried.count) - 1) { try sideBySide(1 + $0) } } ?? sideBySide(width)
                : nil
            for (position, variation) in tried.enumerated() {
                do {
                    if let alternate = try searched.map({ try $0[position].get() }) ?? alternative(variation),
                       signatures.insert(alternate.edges.map(\.id)).inserted { paths.append(alternate) }
                } catch let error as SearchLimitExceeded {
                    // For the owner's mode the shortest path already found is kept, fitting the times or
                    // not: an alternative cut short says nothing against it (its fit is still judged and shown).
                    if !keepingUnfinishedShortest, !paths.contains(where: { !$0.edges.isEmpty && fits($0) }) {
                        guard mayTryTimeBudget else { throw error }
                        unfinishedAlternative = error
                    }
                    alternativesTruncated = true
                    break
                }
            }
        }
        if mayTryTimeBudget && !best.edges.isEmpty && !paths.contains(where: { !$0.edges.isEmpty && fits($0) }) {
            do {
                if let recovered = try graph.withinTimeBudget(through: waypointChoices,
                    elapsed: elapsedSeconds, legs: legDurations, maximumLabels: min(maximumVisitedStates, 24_000)),
                   fits(recovered), signatures.insert(recovered.edges.map(\.id)).inserted {
                    paths.append(recovered)
                    unfinishedAlternative = nil
                }
            } catch is SearchLimitExceeded {
                alternativesTruncated = true
            }
        }
        if let unfinishedAlternative { throw unfinishedAlternative }
        func rank(_ solution: RouteSolution) -> Double {
            guard preferLessRepeatedRoad else { return solution.score }
            var seen = Set<String>()
            return solution.score + solution.edges.reduce(0) { $0 + (seen.insert($1.id).inserted ? 0 : $1.distance) }
        }
        return paths.map { (solution: $0, score: rank($0), fits: fits($0)) }.sorted { lhs, rhs in
            if lhs.fits != rhs.fits { return lhs.fits }
            return lhs.score == rhs.score
                ? lhs.solution.edges.map(\.id).joined() < rhs.solution.edges.map(\.id).joined()
                : lhs.score < rhs.score
        }.prefix(min(3, max(1, limit))).map { item in
            let solution = item.solution
            let edges = solution.edges, ordered = solution.chosen
            let nodes = [ordered[0]] + edges.map(\.to)
            let legMinimums = solution.legDurations
            let estimated = mode == .driving ? edges.filter(\.speedWasEstimated).reduce(0) { $0 + $1.distance } : 0
            let timing = mode == .driving
                ? "최소 소요 시간은 도로에 기록된 숫자 제한속도의 1.25배까지로 계산합니다. 속도 정보가 없는 약 \(Int(estimated.rounded()))m에는 도로 종류별 추정 속도를 사용했습니다. 실제 속도나 교통 상황은 미확인입니다."
                : "Minimum duration assumes speeds no greater than walking 3 m/s, cycling 15 m/s, driving 200 km/h or a lower numeric maxspeed tag. Feasibility is conditional on this profile."
            var path = NetworkPath(id: UUID(), mode: mode, waypointNodeIDs: ordered, nodeIDs: nodes, wayIDs: edges.map(\.wayID),
                geometry: nodes.compactMap { network.nodes[$0]?.coordinate }, distanceMeters: edges.reduce(0) { $0 + $1.distance }, matchingCost: item.score,
                minimumDurationUnderProfile: duration(solution), minimumLegDurations: legMinimums,
                feasibleUnderProfile: elapsedSeconds == nil && legDurations == nil ? nil : item.fits,
                method: preferLessRepeatedRoad ? "offline-road-match-v5-waypoint-guided; inferred candidate, not observed route" :
                    "offline-network-match-v4-waypoint-guided; inferred candidate, not observed route",
                assumptions: network.warnings + graph.warnings + [
                    "Geometry follows the imported OSM way nodes; data completeness and historical road state are not guaranteed.",
                    "Matching minimizes route length plus 4 times measured snap distance across ordered observations. This is a declared heuristic, not a calibrated probability.",
                    "Conservative profile excludes conditional access, unsupported restrictions and uncertain barriers. Country-specific implicit rules are not modeled.",
                    timing,
                    "Alternatives exclude one edge of the shortest candidate at a time (up to 12); they are not exhaustive. No straight-line fallback is generated."
                ] + (preferLessRepeatedRoad ? [
                    "Alternatives prioritize repeated edges and can use a bounded search under recorded time limits. Repeated distance is added to ranking; ordered observations and access rules still apply."
                ] : []) + (alternativesTruncated ? [
                    keepingUnfinishedShortest
                        ? "An optional alternative search reached its work limit. The paths already found are retained, each judged against the recorded time; a path that fits may have been missed."
                        : "An optional alternative search reached its work limit. Already found time-feasible paths are retained."
                ] : []))
            path.matchedWaypointVertices = solution.indices
            return path
        }
    }
    /// Times already computed paths against their exact attached network, one edge at a time.
    /// It does not establish actual travel, live traffic, or a newly validated historical route.
    public static func timingSegments(in network: RoadNetwork, paths: [NetworkPath],
        minimumMetersPerSecond: Double, maximumMetersPerSecond: Double) throws -> [UUID: [NetworkPathTimingSegment]] {
        guard minimumMetersPerSecond.isFinite, minimumMetersPerSecond > 0, maximumMetersPerSecond.isFinite,
              maximumMetersPerSecond >= minimumMetersPerSecond, paths.count <= 3, Set(paths.map(\.id)).count == paths.count else {
            throw LibraryError.temporal(String(localized: "가정한 속도와 계산할 경로 범위를 확인하세요."))
        }
        guard let mode = paths.first?.mode else { return [:] }
        let graph = try RouteGraph(network: network, mode: mode)
        var result: [UUID: [NetworkPathTimingSegment]] = [:]
        for path in paths {
            try Task.checkCancellation()
            guard path.mode == mode, path.nodeIDs.count >= 2, path.nodeIDs.count <= 100_000,
                  path.geometry.count == path.nodeIDs.count, path.wayIDs.count == path.nodeIDs.count - 1,
                  path.distanceMeters.isFinite, path.minimumDurationUnderProfile.isFinite else {
                throw LibraryError.temporal(String(localized: "같은 이동 방식의 유효한 도로망 경로만 비교할 수 있습니다."))
            }
            var segments: [NetworkPathTimingSegment] = [], distance = 0.0, minimumUnderProfile = 0.0
            for (index, from) in path.nodeIDs.dropLast().enumerated() {
                try Task.checkCancellation()
                let to = path.nodeIDs[index + 1]
                guard network.nodes[from]?.coordinate == path.geometry[index], network.nodes[to]?.coordinate == path.geometry[index + 1],
                      let edge = graph.edges[from]?.first(where: { $0.to == to && $0.wayID == path.wayIDs[index] }) else {
                    throw LibraryError.temporal(String(localized: "경로와 도로망의 구간 근거가 맞지 않습니다. 다시 계산하세요."))
                }
                let minimum = edge.distance / min(maximumMetersPerSecond, edge.maximumSpeed)
                let maximum = edge.distance / min(minimumMetersPerSecond, edge.maximumSpeed)
                guard minimum.isFinite, maximum.isFinite else { throw LibraryError.temporal(String(localized: "계산할 수 있는 구간 이동시간을 벗어났습니다.")) }
                segments.append(NetworkPathTimingSegment(fromNodeID: from, toNodeID: to, wayID: edge.wayID, distanceMeters: edge.distance,
                    maximumSpeedUnderProfile: edge.maximumSpeed, minimumSeconds: minimum, maximumSeconds: maximum))
                distance += edge.distance; minimumUnderProfile += edge.distance / edge.maximumSpeed
            }
            guard abs(distance - path.distanceMeters) < 0.001, abs(minimumUnderProfile - path.minimumDurationUnderProfile) < 0.001 else {
                throw LibraryError.temporal(String(localized: "경로 거리와 시간의 근거가 달라졌습니다. 다시 계산하세요."))
            }
            result[path.id] = segments
        }
        return result
    }
}

private struct RouteEdge: Sendable, Equatable {
    let wayID: Int64
    let from: Int64
    let to: Int64
    let distance: Double
    let maximumSpeed: Double
    let speedWasEstimated: Bool
    /// "way:from:to": what alternatives and their tie-breaks are told apart by. Made only where read,
    /// so an edge holds no string and a graph's millions of edges allocate none.
    var id: String { "\(wayID):\(from):\(to)" }
    var key: RoadRouter.Navigator.EdgeKey { .init(wayID: wayID, from: from, to: to) }

    init(wayID: Int64, from: Int64, to: Int64, distance: Double, maximumSpeed: Double, speedWasEstimated: Bool) {
        self.wayID = wayID; self.from = from; self.to = to
        self.distance = distance; self.maximumSpeed = maximumSpeed; self.speedWasEstimated = speedWasEstimated
    }

    /// The order of `id`'s bytes, without making the strings: neighbours are kept in it.
    static func precedes(_ a: RouteEdge, _ b: RouteEdge) -> Bool {
        RoadRouter.edgeIDPrecedes((a.wayID, a.from, a.to), (b.wayID, b.from, b.to))
    }
}

extension RoadRouter {
    /// Whether "a.0:a.1:a.2" comes before "b.0:b.1:b.2" byte by byte, as the strings would compare.
    /// Not numeric order: ':' sorts after every digit, so "123:…" comes before "12:…".
    static func edgeIDPrecedes(_ a: (Int64, Int64, Int64), _ b: (Int64, Int64, Int64)) -> Bool {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buffer in
            let left = UnsafeMutableBufferPointer(rebasing: buffer[0..<64])
            let right = UnsafeMutableBufferPointer(rebasing: buffer[64..<128])
            let n = writeEdgeID(a, into: left), m = writeEdgeID(b, into: right)
            return left[..<n].lexicographicallyPrecedes(right[..<m])
        }
    }

    /// The bytes of "x:y:z", at most 62 (three Int64 and two colons).
    private static func writeEdgeID(_ id: (Int64, Int64, Int64), into out: UnsafeMutableBufferPointer<UInt8>) -> Int {
        var count = 0
        func write(_ value: Int64) {
            if value < 0 { out[count] = 45; count += 1 }    // "-"
            var magnitude = value.magnitude
            let start = count
            repeat { out[count] = 48 + UInt8(magnitude % 10); magnitude /= 10; count += 1 } while magnitude > 0
            var low = start, high = count - 1
            while low < high { out.swapAt(low, high); low += 1; high -= 1 }
        }
        write(id.0); out[count] = 58; count += 1          // ":"
        write(id.1); out[count] = 58; count += 1
        write(id.2)
        return count
    }
}

private struct TurnRule {
    let from: Int64
    let via: Int64
    let to: Int64
    let only: Bool
    let uTurn: Bool
}

private struct RouteState: Hashable {
    let node: Int64
    let previous: Int64?
    let way: Int64?
    let progress: Int

    /// One combine instead of one per field and optional tag: states are hashed on every edge a search
    /// relaxes. Equality stays the synthesized one, so only the speed of the lookups changes.
    func hash(into hasher: inout Hasher) {
        hasher.combine(UInt64(bitPattern: node) &* 0x9E37_79B9_7F4A_7C15
            ^ UInt64(bitPattern: previous ?? -1) &* 0xC2B2_AE3D_27D4_EB4F
            ^ UInt64(bitPattern: way ?? -1) &* 0x1656_67B1_9E37_79F9
            ^ UInt64(bitPattern: Int64(progress)))
    }
}

private struct RouteSolution {
    let edges: [RouteEdge]
    let chosen: [Int64]
    let indices: [Int]
    let score: Double
    let legDurations: [Double]
}

private struct TimedRouteLabel {
    let state: RouteState
    let score: Double
    let leg: Double
    let total: Double
    let predecessor: Int?
    let edge: RouteEdge?
    var active = true

    func dominates(_ other: Self) -> Bool {
        score <= other.score && leg <= other.leg && total <= other.total
    }
}

private struct RouteGraph {
    let nodes: [Int64: NetworkNode]
    let edges: [Int64: [RouteEdge]]
    let rules: [Int64: [TurnRule]]
    let mode: RoadMode
    let warnings: [String]
    /// Ways left out because a restriction on them cannot be evaluated: an overlay leaves them out too.
    let closedWays: Set<Int64>
    /// What one hop lays over the graph: its virtual nodes, and the edge lists of every node on a way
    /// they split. Looked up before `nodes` and `edges`, which are built once for an area and shared.
    private var laidNodes: [Int64: NetworkNode] = [:]
    private var laidEdges: [Int64: [RouteEdge]] = [:]
    func node(_ id: Int64) -> NetworkNode? { laidNodes.isEmpty ? nodes[id] : laidNodes[id] ?? nodes[id] }
    func edges(from id: Int64) -> [RouteEdge] { laidEdges.isEmpty ? edges[id] ?? [] : laidEdges[id] ?? edges[id] ?? [] }

    /// This graph with virtual nodes inserted in some of its ways (`ways` with their new node lists):
    /// the graph `init` builds from the network with those ways replaced, without building it again.
    /// Only the nodes of the replaced ways get new edge lists, made and ordered as `init` makes them.
    func laying(nodes added: [Int64: NetworkNode], ways: [NetworkWay]) throws -> RouteGraph {
        var copy = self
        let edited = Set(ways.map(\.id))
        var adjacency: [Int64: [RouteEdge]] = [:]
        for way in ways {
            for id in way.nodeIDs where adjacency[id] == nil {
                adjacency[id] = (edges[id] ?? []).filter { !edited.contains($0.wayID) }
            }
        }
        for way in ways where !closedWays.contains(way.id) {
            try Self.addEdges(of: way, mode: mode, node: { added[$0] ?? nodes[$0] }, to: &adjacency)
        }
        copy.laidNodes = added
        copy.laidEdges = adjacency.mapValues { $0.count > 1 ? $0.sorted(by: RouteEdge.precedes) : $0 }
        return copy
    }

    /// Whether this graph, with what is laid over it, is the graph `other` (built whole) is.
    func isSame(as other: RouteGraph) -> Bool {
        guard mode == other.mode, closedWays == other.closedWays, warnings == other.warnings,
              nodes.count + laidNodes.keys.filter({ nodes[$0] == nil }).count == other.nodes.count else { return false }
        for id in Set(edges.keys).union(laidEdges.keys).union(other.edges.keys) where edges(from: id) != other.edges(from: id) { return false }
        return laidNodes.allSatisfy { other.nodes[$0.key] == $0.value }
    }

    init(network: RoadNetwork, mode: RoadMode, excluding areas: [RouteExclusionArea] = []) throws {
        try Task.checkCancellation()
        var closed = Set<Int64>()
        var turns: [Int64: [TurnRule]] = [:]
        var notes: [String] = []
        for relation in network.restrictions {
            try Task.checkCancellation()
            let except = Set((relation.tags["except"] ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) })
            let exemptions: Set<String>
            let value: String?
            let conditionalKeys: [String]
            switch mode {
            case .walking:
                exemptions = ["foot"]; value = relation.tags["restriction:foot"]
                conditionalKeys = ["restriction:foot:conditional"]
            case .cycling:
                exemptions = ["bicycle", "vehicle"]; value = relation.tags["restriction:bicycle"] ?? relation.tags["restriction:vehicle"] ?? relation.tags["restriction"]
                conditionalKeys = ["restriction:conditional", "restriction:bicycle:conditional", "restriction:vehicle:conditional"]
            case .driving:
                exemptions = ["motorcar", "motor_vehicle", "vehicle"]; value = relation.tags["restriction:motorcar"] ?? relation.tags["restriction:motor_vehicle"] ?? relation.tags["restriction:vehicle"] ?? relation.tags["restriction"]
                conditionalKeys = ["restriction:conditional", "restriction:motorcar:conditional", "restriction:motor_vehicle:conditional", "restriction:vehicle:conditional"]
            }
            if !except.isDisjoint(with: exemptions) { continue }
            let conditional = conditionalKeys.contains { relation.tags[$0] != nil }
            if value == nil, !conditional { continue }
            let from = relation.members.filter { $0.role == "from" && $0.type == "way" }
            let to = relation.members.filter { $0.role == "to" && $0.type == "way" }
            let via = relation.members.filter { $0.role == "via" }
            guard let value, !conditional, from.count == 1, to.count == 1, via.count == 1, via[0].type == "node",
                  value.hasPrefix("no_") || value.hasPrefix("only_") else {
                closed.formUnion(relation.members.filter { $0.type == "way" }.map(\.ref))
                if notes.count < 100 { notes.append("Restriction \(relation.id) cannot be fully evaluated; involved ways excluded for \(mode.rawValue).") }
                continue
            }
            let rule = TurnRule(from: from[0].ref, via: via[0].ref, to: to[0].ref, only: value.hasPrefix("only_"), uTurn: value.contains("u_turn"))
            turns[rule.via, default: []].append(rule)
        }
        let width = RoutingTuning.workers
        if width > 1, network.ways.count >= 8192 {
            edges = try Self.adjacency(of: network, closed: closed, mode: mode, excluding: areas, width: width)
        } else {
            var adjacency: [Int64: [RouteEdge]] = [:]
            for way in network.ways where !closed.contains(way.id) {
                try Task.checkCancellation()
                try Self.addEdges(of: way, mode: mode, node: { network.nodes[$0] }, excluding: areas, to: &adjacency)
            }
            var sorted = 0
            for index in adjacency.values.indices where adjacency.values[index].count > 1 {
                sorted += 1
                if sorted.isMultiple(of: 4096) { try Task.checkCancellation() }
                adjacency.values[index].sort(by: RouteEdge.precedes)
            }
            edges = adjacency
        }
        try Task.checkCancellation()
        self.mode = mode
        nodes = network.nodes
        rules = turns
        warnings = notes
        closedWays = closed
    }

    /// The edges of every open way by the node they leave, each node's in the order `RouteEdge.precedes`:
    /// the same lists the one-way-at-a-time loop makes. The ways are worked on in runs side by side, each
    /// run sharing out its edges by the node they leave; each share then gathers its edges run by run,
    /// so a node's edges come in the order the plain loop appends them, and are sorted as it sorts them.
    private static func adjacency(of network: RoadNetwork, closed: Set<Int64>, mode: RoadMode, excluding areas: [RouteExclusionArea],
                                  width: Int) throws -> [Int64: [RouteEdge]] {
        let ways = network.ways
        let runs = min(width * 4, max(1, ways.count / 2048))
        let shares = width * 2
        func share(_ node: Int64) -> Int { Int(UInt64(bitPattern: node) % UInt64(shares)) }
        let made: [[[RouteEdge]]] = try ParallelWork.orderedMap(Array(0..<runs), width: width) { run in
            var out = Array(repeating: [RouteEdge](), count: shares)
            for position in (ways.count * run / runs)..<(ways.count * (run + 1) / runs) where !closed.contains(ways[position].id) {
                try addEdges(of: ways[position], mode: mode, node: { network.nodes[$0] }, excluding: areas) { out[share($0.from)].append($0) }
            }
            return out
        }
        let gathered: [[Int64: [RouteEdge]]] = try ParallelWork.orderedMap(Array(0..<shares), width: width) { part in
            var adjacency: [Int64: [RouteEdge]] = [:]
            for run in made { for edge in run[part] { adjacency[edge.from, default: []].append(edge) } }
            for index in adjacency.values.indices where adjacency.values[index].count > 1 { adjacency.values[index].sort(by: RouteEdge.precedes) }
            return adjacency
        }
        var adjacency: [Int64: [RouteEdge]] = [:]
        adjacency.reserveCapacity(gathered.reduce(0) { $0 + $1.count })
        for part in gathered { for (node, list) in part { adjacency[node] = list } }
        return adjacency
    }

    /// The directed edges of one way under a mode's access and speed rules, appended to `adjacency`.
    /// The one place edges are made: for a whole network, and for the ways an overlay replaces.
    fileprivate static func addEdges(of way: NetworkWay, mode: RoadMode, node: (Int64) -> NetworkNode?,
                                     excluding areas: [RouteExclusionArea] = [], to adjacency: inout [Int64: [RouteEdge]],
                                     isCancelled: () -> Bool = { Task.isCancelled }) throws {
        try addEdges(of: way, mode: mode, node: node, excluding: areas, isCancelled: isCancelled) { adjacency[$0.from, default: []].append($0) }
    }

    /// The directed edges of one way, each handed to `emit` in the order they are made.
    private static func addEdges(of way: NetworkWay, mode: RoadMode, node: (Int64) -> NetworkNode?,
                                 excluding areas: [RouteExclusionArea], isCancelled: () -> Bool = { Task.isCancelled },
                                 emit: (RouteEdge) -> Void) throws {
        let directions = NetworkAccess.directions(tags: way.tags, mode: mode)
        guard !directions.isEmpty else { return }
        func speed(forward: Bool) -> DrivingTimingProfile.Speed {
            switch mode {
            case .walking: return .init(metersPerSecond: RoadRouter.maximumWalkingMetersPerSecond, estimated: false)
            case .cycling: return .init(metersPerSecond: RoadRouter.maximumCyclingMetersPerSecond, estimated: false)
            case .driving: return DrivingTimingProfile.speed(for: way.tags, forward: forward)
            }
        }
        let forward = speed(forward: true), reverse = speed(forward: false)
        // Each inner node ends one segment and begins the next: it is looked up and checked once.
        var carried: (id: Int64, node: NetworkNode?, allowed: Bool)?
        for (index, pair) in zip(way.nodeIDs, way.nodeIDs.dropFirst()).enumerated() {
            if index.isMultiple(of: 256), isCancelled() { throw CancellationError() }
            let (a, b) = pair
            let first: NetworkNode?, firstAllowed: Bool
            if let carried, carried.id == a { (first, firstAllowed) = (carried.node, carried.allowed) }
            else { first = node(a); firstAllowed = first.map { NetworkAccess.nodeAllows($0, mode: mode) } ?? false }
            let second = node(b), secondAllowed = second.map { NetworkAccess.nodeAllows($0, mode: mode) } ?? false
            carried = (b, second, secondAllowed)
            guard a != b, let first, let second, firstAllowed, secondAllowed else { continue }
            guard !areas.contains(where: { $0.intersectsSegment(from: first.coordinate, to: second.coordinate) }) else { continue }
            let distance = GeoMath.distance(first.coordinate, second.coordinate)
            if directions.contains(.forward) { emit(RouteEdge(wayID: way.id, from: a, to: b, distance: distance,
                maximumSpeed: forward.metersPerSecond, speedWasEstimated: forward.estimated)) }
            if directions.contains(.reverse) { emit(RouteEdge(wayID: way.id, from: b, to: a, distance: distance,
                maximumSpeed: reverse.metersPerSecond, speedWasEstimated: reverse.estimated)) }
        }
    }

    /// The legality of the next step depends on the arrival only at a restricted junction.
    /// Predecessors still retain the actual edge; equivalent node visits do not erase path geometry.
    fileprivate func arrival(on edge: RouteEdge, progress: Int, trackTurns: Bool, merge: Bool) -> RouteState {
        if merge && (!trackTurns || rules[edge.to]?.contains(where: { $0.from == edge.wayID }) != true) {
            return RouteState(node: edge.to, previous: nil, way: nil, progress: progress)
        }
        return RouteState(node: edge.to, previous: edge.from, way: edge.wayID, progress: progress)
    }

    func shortest(through choices: [[Int64: Double]], excluding: Set<RoadRouter.Navigator.EdgeKey>, maximumVisitedStates: Int,
        enforceTurns: Bool = true) throws -> RouteSolution? {
        var queue = RouteHeap()
        var distances: [RouteState: Double] = [:]
        var predecessors: [RouteState: (RouteState, RouteEdge?)] = [:]
        // The next observation must be matched before reaching any later one.
        // Straight distance to an allowed snap plus its snap cost is a lower
        // bound on that leg. Add the independent minima of later legs so
        // matching an intermediate waypoint doesn't lose priority to detours
        // still searching for it. This only orders the queue; the network,
        // directions, turns, and ordered matches stay unchanged.
        let goals = choices.dropFirst().map { group -> [(GeoCoordinate, Double)] in
            guard group.count <= 8 else { return [] }
            return group.compactMap { node, distance in self.node(node).map { ($0.coordinate, 4 * distance) } }
        }
        func lowerBound(from coordinate: GeoCoordinate, to group: [(GeoCoordinate, Double)]) -> Double {
            group.reduce(Double.infinity) { best, goal in
                min(best, GeoMath.distance(coordinate, goal.0) * 0.999999999 + goal.1)
            }
        }
        var suffix = Array(repeating: 0.0, count: goals.count)
        for i in goals.indices.dropLast().reversed() {
            let from = goals[i], to = goals[i + 1]
            let minimum = from.isEmpty || to.isEmpty ? 0 : from.map { lowerBound(from: $0.0, to: to) }.min() ?? 0
            suffix[i] = suffix[i + 1] + minimum
        }
        func entry(_ state: RouteState, cost: Double) -> RouteEntry {
            guard state.progress < goals.count, let coordinate = self.node(state.node)?.coordinate else {
                return RouteEntry(state: state, distance: cost)
            }
            let next = goals[state.progress]
            let bound = (next.isEmpty ? 0 : lowerBound(from: coordinate, to: next)) + suffix[state.progress]
            return RouteEntry(state: state, distance: cost, remainingEstimate: bound)
        }
        for node in choices[0].keys.sorted() {
            let start = RouteState(node: node, previous: nil, way: nil, progress: 0)
            let cost = (choices[0][node] ?? 0) * 4
            distances[start] = cost; queue.push(entry(start, cost: cost))
        }
        var visited = 0
        while let current = queue.pop() {
            try Task.checkCancellation()
            guard current.distance == distances[current.state] else { continue }
            visited += 1
            guard visited <= maximumVisitedStates else { throw RoadRouter.SearchLimitExceeded() }
            let state = current.state
            if state.progress == choices.count - 1 {
                var path: [RouteEdge] = [], chosen: [Int64] = [], reverseOffsets: [Int] = [], cursor = state
                var durations = Array(repeating: 0.0, count: choices.count - 1)
                while let previous = predecessors[cursor] {
                    if let edge = previous.1 {
                        path.append(edge)
                        durations[previous.0.progress] += edge.distance / edge.maximumSpeed
                    } else { chosen.append(cursor.node); reverseOffsets.append(path.count) }
                    cursor = previous.0
                }
                chosen.append(cursor.node)
                return RouteSolution(edges: path.reversed(), chosen: chosen.reversed(), indices: [0] + reverseOffsets.reversed().map { path.count - $0 }, score: current.distance, legDurations: durations)
            }
            if let snapDistance = choices[state.progress + 1][state.node] {
                let matched = RouteState(node: state.node, previous: state.previous, way: state.way, progress: state.progress + 1)
                let cost = current.distance + snapDistance * 4
                if cost < (distances[matched] ?? .infinity) {
                    distances[matched] = cost; predecessors[matched] = (state, nil)
                    queue.push(entry(matched, cost: cost))
                }
            }
            for edge in edges(from: state.node) where (excluding.isEmpty || !excluding.contains(edge.key)) && (!enforceTurns || permits(edge, after: state)) {
                // Road speeds differ by way for cars. Keep equal-distance driving alternatives
                // distinct here; the time-budget search below compares actual durations.
                let next = arrival(on: edge, progress: state.progress, trackTurns: enforceTurns, merge: mode != .driving)
                let cost = current.distance + edge.distance
                if cost < (distances[next] ?? .infinity) {
                    distances[next] = cost; predecessors[next] = (state, edge)
                    queue.push(entry(next, cost: cost))
                }
            }
        }
        return nil
    }

    /// Keep a faster prefix if a cheaper, slower prefix cannot satisfy the
    /// remaining leg budget. The state retains the incoming edge across every
    /// waypoint, so a match does not bypass a turn restriction.
    func withinTimeBudget(through choices: [[Int64: Double]], elapsed: Double?, legs: [Double]?,
        maximumLabels: Int) throws -> RouteSolution? {
        var queue = RouteHeap(), labels: [TimedRouteLabel] = []
        var frontier: [RouteState: [Int]] = [:]
        func insert(_ label: TimedRouteLabel) throws {
            let current = frontier[label.state] ?? []
            guard !current.contains(where: { labels[$0].dominates(label) }) else { return }
            guard labels.count < maximumLabels else { throw RoadRouter.SearchLimitExceeded() }
            var retained: [Int] = []
            for index in current {
                if label.dominates(labels[index]) { labels[index].active = false }
                else { retained.append(index) }
            }
            let index = labels.count
            labels.append(label); retained.append(index)
            frontier[label.state] = retained
            queue.push(RouteEntry(state: label.state, distance: label.score, label: index))
        }
        for (node, distance) in choices[0].sorted(by: { $0.key < $1.key }) {
            try insert(.init(state: .init(node: node, previous: nil, way: nil, progress: 0),
                score: distance * 4, leg: 0, total: 0, predecessor: nil, edge: nil))
        }
        while let entry = queue.pop() {
            try Task.checkCancellation()
            let label = labels[entry.label], state = label.state
            guard label.active else { continue }
            if state.progress == choices.count - 1 {
                var path: [RouteEdge] = [], chosen: [Int64] = [], reverseOffsets: [Int] = [], cursor = label
                var durations = Array(repeating: 0.0, count: choices.count - 1)
                while let parent = cursor.predecessor {
                    if let edge = cursor.edge {
                        path.append(edge)
                        durations[cursor.state.progress] += edge.distance / edge.maximumSpeed
                    } else { chosen.append(cursor.state.node); reverseOffsets.append(path.count) }
                    cursor = labels[parent]
                }
                chosen.append(cursor.state.node)
                return .init(edges: path.reversed(), chosen: chosen.reversed(), indices: [0] + reverseOffsets.reversed().map { path.count - $0 }, score: label.score, legDurations: durations)
            }
            if let distance = choices[state.progress + 1][state.node] {
                try insert(.init(state: .init(node: state.node, previous: state.previous, way: state.way, progress: state.progress + 1),
                    score: label.score + distance * 4, leg: 0, total: label.total, predecessor: entry.label, edge: nil))
            }
            for edge in edges(from: state.node) where permits(edge, after: state) {
                let seconds = edge.distance / edge.maximumSpeed
                let leg = legs == nil ? 0 : label.leg + seconds
                let total = elapsed == nil ? 0 : label.total + seconds
                guard leg <= (legs?[state.progress] ?? .infinity), total <= (elapsed ?? .infinity) else { continue }
                try insert(.init(state: arrival(on: edge, progress: state.progress, trackTurns: true, merge: true),
                    score: label.score + edge.distance, leg: leg, total: total, predecessor: entry.label, edge: edge))
            }
        }
        return nil
    }

    fileprivate func permits(_ edge: RouteEdge, after state: RouteState) -> Bool {
        guard let incoming = state.way else { return true }
        let applicable = (rules[state.node] ?? []).filter { $0.from == incoming }
        func matches(_ rule: TurnRule) -> Bool {
            guard edge.wayID == rule.to else { return false }
            if rule.from != rule.to { return true }
            return rule.uTurn ? edge.to == state.previous : edge.to != state.previous
        }
        if applicable.contains(where: { !$0.only && matches($0) }) { return false }
        let only = applicable.filter(\.only)
        return only.isEmpty || only.contains(where: matches)
    }
}

private struct RouteEntry {
    let state: RouteState
    let distance: Double
    var remainingEstimate = 0.0
    var label = 0
}

private struct RouteHeap {
    private var items: [RouteEntry] = []
    mutating func push(_ value: RouteEntry) {
        items.append(value)
        var index = items.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            guard precedes(items[index], items[parent]) else { break }
            items.swapAt(index, parent); index = parent
        }
    }
    mutating func pop() -> RouteEntry? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        guard !items.isEmpty else { return first }
        items[0] = last
        var index = 0
        while index * 2 + 1 < items.count {
            let left = index * 2 + 1, right = left + 1
            let child = right < items.count && precedes(items[right], items[left]) ? right : left
            guard precedes(items[child], items[index]) else { break }
            items.swapAt(index, child); index = child
        }
        return first
    }
    private func precedes(_ a: RouteEntry, _ b: RouteEntry) -> Bool {
        let aEstimate = a.distance + a.remainingEstimate, bEstimate = b.distance + b.remainingEstimate
        if aEstimate != bEstimate { return aEstimate < bEstimate }
        if a.distance != b.distance { return a.distance < b.distance }
        if a.state.node != b.state.node { return a.state.node < b.state.node }
        if a.state.way != b.state.way { return (a.state.way ?? 0) < (b.state.way ?? 0) }
        return a.label < b.label
    }
}

/// `RouteHeap` for `Navigator.route`: entries carry a state's number instead of the state, and are
/// ordered exactly as `RouteHeap` orders them (bound, cost, node, way).
private struct NavigatorHeap {
    struct Entry {
        let id: Int32
        let node: Int64
        let way: Int64?
        let distance: Double
        let remainingEstimate: Double
    }
    private var items: [Entry] = []
    mutating func push(_ value: Entry) {
        items.append(value)
        var index = items.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            guard precedes(items[index], items[parent]) else { break }
            items.swapAt(index, parent); index = parent
        }
    }
    mutating func pop() -> Entry? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        guard !items.isEmpty else { return first }
        items[0] = last
        var index = 0
        while index * 2 + 1 < items.count {
            let left = index * 2 + 1, right = left + 1
            let child = right < items.count && precedes(items[right], items[left]) ? right : left
            guard precedes(items[child], items[index]) else { break }
            items.swapAt(index, child); index = child
        }
        return first
    }
    private func precedes(_ a: Entry, _ b: Entry) -> Bool {
        let aEstimate = a.distance + a.remainingEstimate, bEstimate = b.distance + b.remainingEstimate
        if aEstimate != bEstimate { return aEstimate < bEstimate }
        if a.distance != b.distance { return a.distance < b.distance }
        if a.node != b.node { return a.node < b.node }
        return (a.way ?? 0) < (b.way ?? 0)
    }
}

// MARK: - Route-first navigation

/// Anchor-to-anchor navigation for `RouteFirstMatcher`: the same graph, access, one-way and turn rules as
/// `matchedCandidates`, built once and searched several times with a chosen objective. Nothing above
/// this line uses it, so every existing match keeps its result.
extension RoadRouter {
    struct Navigator: Sendable {
        enum Objective: Sendable { case distance, time }
        struct EdgeKey: Hashable, Sendable { let wayID: Int64, from: Int64, to: Int64 }
        struct Route: Sendable {
            let nodeIDs: [Int64]
            let wayIDs: [Int64]
            let edgeMeters: [Double]
            /// Shortest time each edge can take under the mode's speed profile.
            let edgeSeconds: [Double]
            let chosen: [Int64]
            let waypointVertices: [Int]
            let cost: Double
            var meters: Double { edgeMeters.reduce(0, +) }
            var seconds: Double { edgeSeconds.reduce(0, +) }
            var edgeKeys: [EdgeKey] { wayIDs.indices.map { EdgeKey(wayID: wayIDs[$0], from: nodeIDs[$0], to: nodeIDs[$0 + 1]) } }
        }
        fileprivate let graph: RouteGraph
        /// Replaces every edge speed (rail and ferry adapters, whose ways carry no road class).
        let speedOverride: Double?
        let fastest: Double
        var mode: RoadMode { graph.mode }
        /// The virtual nodes one journey puts on the graph, and the edge lists of every node on a way
        /// they split. Looked up before the graph, which is built once and shared by every journey.
        private var splicedNodes: [Int64: NetworkNode] = [:]
        private var splicedEdges: [Int64: [RouteEdge]] = [:]

        init(network: RoadNetwork, mode: RoadMode, speedOverride: Double? = nil) throws {
            try self.init(graph: RouteGraph(network: network, mode: mode), speedOverride: speedOverride)
        }

        fileprivate init(graph: RouteGraph, speedOverride: Double?) {
            self.graph = graph
            self.speedOverride = speedOverride
            fastest = speedOverride ?? graph.edges.values.reduce(1.0) { best, list in list.reduce(best) { max($0, $1.maximumSpeed) } }
        }

        /// The navigator over the graph an index shares with the hops attached to it (built once for the area).
        init(sharing shared: RoadRouter.SharedGraph?, network: RoadNetwork, mode: RoadMode) throws {
            guard let shared else { try self.init(network: network, mode: mode); return }
            self.init(graph: try shared.graph(of: network, mode: mode), speedOverride: nil)
        }

        /// This navigator with `splice` laid over its graph: the same graph `init` would build from the
        /// network with those virtual nodes inserted, without building it again. Only the nodes of the
        /// split ways get new edge lists; a way's speed and access are its own, so `fastest` stands.
        /// It stops with `CancellationError` where `isCancelled` says so, as `splice` does.
        func spliced(_ splice: NetworkSplice, isCancelled: () -> Bool = { Task.isCancelled }) throws -> Navigator {
            var copy = self
            let edited = Set(splice.ways.map(\.id))
            var adjacency: [Int64: [RouteEdge]] = [:]
            for way in splice.ways {
                for id in way.nodeIDs where adjacency[id] == nil {
                    adjacency[id] = (graph.edges[id] ?? []).filter { !edited.contains($0.wayID) }
                }
            }
            for way in splice.ways where !graph.closedWays.contains(way.id) {
                try RouteGraph.addEdges(of: way, mode: graph.mode, node: { splice.nodes[$0] ?? graph.nodes[$0] }, to: &adjacency, isCancelled: isCancelled)
            }
            copy.splicedNodes = splice.nodes
            copy.splicedEdges = adjacency.mapValues { $0.sorted(by: RouteEdge.precedes) }
            return copy
        }

        private func node(_ id: Int64) -> NetworkNode? { splicedNodes[id] ?? graph.nodes[id] }
        private func edges(from id: Int64) -> [RouteEdge] { splicedEdges[id] ?? graph.edges[id] ?? [] }

        func coordinate(_ node: Int64) -> GeoCoordinate? { self.node(node)?.coordinate }

        /// The cheapest legal route visiting one choice of every waypoint in order. Cost is metres for
        /// `.distance`; for `.time` every edge counts `fastest / its speed` times its metres, so the
        /// straight-line bound stays valid. `snapWeight` prices a metre of snap distance, `penalties`
        /// multiply the cost of edges earlier candidates used, and `reversalMeters` is charged for
        /// turning straight back on the edge just driven (driving keeps that edge in its state).
        func route(through choices: [[Int64: Double]], objective: Objective, snapWeight: Double = 4,
                   reversalMeters: Double = 0, penalties: [EdgeKey: Double] = [:], maximumVisitedStates: Int,
                   isCancelled: () -> Bool = { Task.isCancelled }) throws -> Route? {
            guard choices.count >= 2, choices.allSatisfy({ !$0.isEmpty }) else { return nil }
            // Each state seen gets a number: it is hashed once per edge relaxed, and its cost, the edge
            // it was reached by and its bound to the goals live in arrays by that number.
            var queue = NavigatorHeap()
            var numbers: [RouteState: Int32] = [:]
            var states: [RouteState] = [], costs: [Double] = [], estimates: [Double] = []
            var predecessors: [Int32] = [], arrivals: [RouteEdge?] = []
            let goals = choices.dropFirst().map { group -> [(GeoCoordinate, Double)] in
                group.count <= 12 ? group.keys.sorted().compactMap { node in self.node(node).map { ($0.coordinate, snapWeight * (group[node] ?? 0)) } } : []
            }
            func bound(_ coordinate: GeoCoordinate, _ group: [(GeoCoordinate, Double)]) -> Double {
                group.reduce(Double.infinity) { min($0, GeoMath.distance(coordinate, $1.0) * 0.999999999 + $1.1) }
            }
            var suffix = Array(repeating: 0.0, count: goals.count)
            for i in goals.indices.dropLast().reversed() {
                let from = goals[i], to = goals[i + 1]
                suffix[i] = suffix[i + 1] + (from.isEmpty || to.isEmpty ? 0 : from.map { bound($0.0, to) }.min() ?? 0)
            }
            // What is left to the goals from a state, worked out once when the state is first seen.
            func estimate(_ state: RouteState) -> Double {
                guard state.progress < goals.count, let coordinate = node(state.node)?.coordinate else { return 0 }
                let next = goals[state.progress]
                return (next.isEmpty ? 0 : bound(coordinate, next)) + suffix[state.progress]
            }
            /// The number of a state, given one when it is first seen (at no cost yet).
            func number(_ state: RouteState) -> Int32 {
                if let known = numbers[state] { return known }
                let made = Int32(states.count)
                numbers[state] = made
                states.append(state); costs.append(.infinity); estimates.append(estimate(state))
                predecessors.append(-1); arrivals.append(nil)
                return made
            }
            /// Keeps a cheaper way to a state, reached from `from` (by `edge`, or by matching a waypoint).
            func reach(_ state: RouteState, cost: Double, from: Int32, by edge: RouteEdge?) {
                let id = number(state)
                guard cost < costs[Int(id)] else { return }
                costs[Int(id)] = cost; predecessors[Int(id)] = from; arrivals[Int(id)] = edge
                queue.push(NavigatorHeap.Entry(id: id, node: state.node, way: state.way, distance: cost, remainingEstimate: estimates[Int(id)]))
            }
            for node in choices[0].keys.sorted() {
                let start = RouteState(node: node, previous: nil, way: nil, progress: 0)
                let id = number(start)
                let cost = (choices[0][node] ?? 0) * snapWeight
                costs[Int(id)] = cost
                queue.push(NavigatorHeap.Entry(id: id, node: node, way: nil, distance: cost, remainingEstimate: estimates[Int(id)]))
            }
            var visited = 0
            while let current = queue.pop() {
                guard current.distance == costs[Int(current.id)] else { continue }
                visited += 1
                if visited.isMultiple(of: 4096), isCancelled() { throw CancellationError() }
                guard visited <= maximumVisitedStates else { throw RoadRouter.SearchLimitExceeded() }
                let state = states[Int(current.id)]
                if state.progress == choices.count - 1 {
                    var edges: [RouteEdge] = [], chosen: [Int64] = [], offsets: [Int] = [], cursor = current.id
                    while predecessors[Int(cursor)] >= 0 {
                        if let edge = arrivals[Int(cursor)] { edges.append(edge) } else { chosen.append(states[Int(cursor)].node); offsets.append(edges.count) }
                        cursor = predecessors[Int(cursor)]
                    }
                    let first = states[Int(cursor)]
                    chosen.append(first.node)
                    edges.reverse()
                    let count = edges.count
                    return Route(nodeIDs: [first.node] + edges.map(\.to), wayIDs: edges.map(\.wayID), edgeMeters: edges.map(\.distance),
                        edgeSeconds: edges.map { $0.distance / (speedOverride ?? $0.maximumSpeed) }, chosen: chosen.reversed(),
                        waypointVertices: [0] + offsets.reversed().map { count - $0 }, cost: current.distance)
                }
                if let snap = choices[state.progress + 1][state.node] {
                    let matched = RouteState(node: state.node, previous: state.previous, way: state.way, progress: state.progress + 1)
                    let cost = current.distance + snap * snapWeight
                    reach(matched, cost: cost, from: current.id, by: nil)
                }
                for edge in edges(from: state.node) where graph.permits(edge, after: state) {
                    let next = graph.arrival(on: edge, progress: state.progress, trackTurns: true, merge: graph.mode != .driving)
                    var step = objective == .time ? edge.distance * fastest / (speedOverride ?? edge.maximumSpeed) : edge.distance
                    if !penalties.isEmpty, let factor = penalties[EdgeKey(wayID: edge.wayID, from: edge.from, to: edge.to)] { step *= factor }
                    if reversalMeters > 0, edge.to == state.previous { step += reversalMeters }
                    reach(next, cost: current.distance + step, from: current.id, by: edge)
                }
            }
            return nil
        }
    }
}

// MARK: - Bounded reach

extension RoadRouter.Navigator {
    /// Every node reachable from `starts` (node: metres already gone, such as a snap) within `meters` along
    /// the mode's edges, with the metres to it and the node it was reached from (nil at a start). A plain
    /// search over nodes: turn rules are not kept, which matters only for a walk's few metres. Ties are
    /// broken by node id, so the same network always gives the same answer. Used for the walk to or from
    /// the road a vehicle leg starts or ends on (`AccessLegs`).
    func reach(from starts: [Int64: Double], within meters: Double, maximumNodes: Int = 50_000) -> [Int64: (meters: Double, previous: Int64?)] {
        var settled: [Int64: (meters: Double, previous: Int64?)] = [:]
        var best: [Int64: (meters: Double, previous: Int64?)] = [:]
        var queue = NavigatorHeap()
        for (node, distance) in starts.sorted(by: { $0.key < $1.key }) where distance <= meters {
            if best[node].map({ distance < $0.meters }) ?? true {
                best[node] = (distance, nil)
                queue.push(.init(id: 0, node: node, way: nil, distance: distance, remainingEstimate: 0))
            }
        }
        while let current = queue.pop(), settled.count < maximumNodes {
            let node = current.node
            guard settled[node] == nil, let known = best[node], known.meters == current.distance else { continue }
            settled[node] = known
            for edge in edges(from: node) {
                let distance = known.meters + edge.distance
                guard distance <= meters, settled[edge.to] == nil else { continue }
                if let held = best[edge.to], held.meters <= distance { continue }
                best[edge.to] = (distance, node)
                queue.push(.init(id: 0, node: edge.to, way: nil, distance: distance, remainingEstimate: 0))
            }
        }
        return settled
    }

    /// The ways of the edges leaving a node.
    func wayIDs(leaving node: Int64) -> [Int64] { edges(from: node).map(\.wayID) }
}
