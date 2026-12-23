import Foundation
#if canImport(os)
import os
#endif

/// Road areas parsed ahead of need, on threads of their own, while the library session works through
/// the areas before them. An area's graph (and its snap index for each mode asked for) is a function of
/// its checked bytes alone, so one parsed here is the one the session would parse itself: the session
/// takes it when it reaches the area, waiting while it is still being parsed, and parses the area
/// itself when it was not parsed ahead or could not be (the error is then its own, as before).
/// Bounded by a count of nodes held; what is not taken is dropped oldest first, except that an area
/// the next journeys need (`retainAreas`) makes room only for one they need sooner.
final class RoadGraphStore: @unchecked Sendable {
    struct IndexKey: Hashable { let network: RetainedRoadNetworkKey; let mode: RoadMode }
    struct PreparedKey: Hashable { let network: RetainedRoadNetworkKey; let mode: RouteFirstMode }
    private enum State<Value> { case working, ready(Value), failed }
    private let condition = NSCondition()
    private var graphs: [RetainedRoadNetworkKey: State<RoadNetwork>] = [:]
    private var indices: [IndexKey: State<NetworkSnapper.Index>] = [:]
    private var prepared: [PreparedKey: State<RouteFirstMatcher.Prepared>] = [:]
    /// Areas parsed ahead and not yet taken, oldest first, and the nodes they hold.
    private var order: [RetainedRoadNetworkKey] = []
    private var nodes: [RetainedRoadNetworkKey: Int] = [:]
    private var heldNodes = 0
    /// How soon each area is needed, as of the last `retainAreas`: the nearest journey's first.
    private var areaNeed: [RetainedRoadNetworkKey: Int] = [:]
    private var generation = 0
    private var budget: Int
    /// Runs at most `width` parses at once; the others wait in it without holding a thread.
    private let queue: OperationQueue
    private let width: Int
    /// How many areas were parsed here, for tests and measurements.
    private var parsedCount = 0
    var parsed: Int { condition.lock(); defer { condition.unlock() }; return parsedCount }
    /// Parts that threw while still wanted (`failed`), and parts left unbuilt because what they needed
    /// was let go of meanwhile, as happens whenever room is made (`skipped`). The session then reads or
    /// builds them itself, so each should cost only time; noted so a run can show it. Taken by `takeNotes`.
    private var failedCauses: [String] = [], skippedCauses: [String] = []
    /// What was noted since the last call, and nothing more from then on.
    func takeNotes() -> (failed: [String], skipped: [String]) {
        condition.lock(); defer { failedCauses = []; skippedCauses = []; condition.unlock() }
        return (failedCauses, skippedCauses)
    }
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "routing")
    /// `value` of `build`, or nil once its error is noted as `what` failed.
    private func noting<Value>(_ what: String, _ build: () throws -> Value) -> Value? {
        do { return try build() } catch {
            let cause = "\(what): \(String(reflecting: error))"
            condition.lock(); failedCauses.append(cause); condition.unlock()
            Self.log.error("Road area not built ahead: \(cause, privacy: .public)")
            return nil
        }
    }
    private func skipped(_ what: String) {
        condition.lock(); skippedCauses.append(what); condition.unlock()
        Self.log.debug("Road area not built ahead: \(what, privacy: .public)")
    }

    init(width: Int = RoutingTuning.workers, budget: Int = RoadHolding.standard.parsedAheadNodes,
         joins: Int = RoadHolding.standard.joinsAhead, singles: Int = RoadHolding.standard.singlesAhead) {
        queue = OperationQueue()
        queue.name = "journey.routing.graphs"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(1, width)
        self.width = max(1, width)
        joinQueue = OperationQueue()
        joinQueue.name = "journey.routing.joins"
        joinQueue.qualityOfService = .userInitiated
        joinQueue.maxConcurrentOperationCount = max(1, width / 2)
        self.budget = budget
        joinedLimit = max(1, joins); singleLimit = max(1, singles)
    }

    /// Changes how much is held from now on; what is held already makes room as more is asked for.
    func hold(_ holding: RoadHolding) {
        condition.lock(); defer { condition.unlock() }
        budget = holding.parsedAheadNodes; joinedLimit = max(1, holding.joinsAhead); singleLimit = max(1, holding.singlesAhead)
    }

    /// Whether this area is parsed, or being parsed, ahead.
    func holds(_ key: RetainedRoadNetworkKey) -> Bool {
        condition.lock(); defer { condition.unlock() }
        return graphs[key] != nil
    }

    /// Parses `bytes` (already checked against the area's digest), and builds the snap index of each of
    /// `modes` and the route-first index and graph (`RouteFirstMatcher.prepare`) of each of `journeyModes`,
    /// on a thread of the store's.
    func parseAhead(_ key: RetainedRoadNetworkKey, bytes: Data, nodeCount: Int, modes: [RoadMode], journeyModes: [RouteFirstMode] = []) {
        // The bytes are handed over once: the operation that parses them is the last to hold them, and
        // lets go of them when the parse returns, before any index is built from the graph.
        let handed = Handed(bytes)
        parseAhead(key, read: { handed.take() }, checkedAt: nil, nodeCount: nodeCount, modes: modes, journeyModes: journeyModes)
    }

    /// A value given to one taker: whoever takes it holds the only reference from then on.
    private final class Handed<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value?
        init(_ value: Value) { self.value = value }
        func take() -> Value? { lock.lock(); defer { lock.unlock() }; let taken = value; value = nil; return taken }
    }

    /// Adds work to a queue without leaving the operation in the calling thread's autorelease pool: the
    /// session's thread runs one long job, and every finished operation left there kept what its block
    /// had captured (an area's bytes, the graphs of a join) until the whole step returned.
    static func add(to queue: OperationQueue, priority: Operation.QueuePriority = .normal, _ work: @escaping @Sendable () -> Void) {
        autoreleasepool {
            let operation = BlockOperation(block: work)
            operation.queuePriority = priority
            queue.addOperation(operation)
        }
    }

    /// The same, with the bytes read and checked against the area's digest by `read` on the store's
    /// thread (nil when they are missing or differ: nothing is built, and the session reads the area
    /// itself). Once they are, the area's bytes count as checked as of `stamp` (`checkedStamp`).
    func parseAhead(_ key: RetainedRoadNetworkKey, read: @escaping @Sendable () -> Data?, checkedAt stamp: Database.CacheStamp?,
                    nodeCount: Int, modes: [RoadMode], journeyModes: [RouteFirstMode] = []) {
        condition.lock()
        guard graphs[key] == nil else { condition.unlock(); return }
        // Room is made by dropping areas parsed ahead and never taken: first, oldest first, those no
        // upcoming journey needs (the session passed them by), then those needed later than this one.
        // An area still being parsed, or needed as soon or sooner, is never dropped: dropping one the
        // next journeys need only to parse it again a step later kept every core parsing the same areas.
        // What is dropped is freed elsewhere.
        let need = rank(of: key)
        var discarded: [Any] = []
        defer { Self.release(&discarded) }
        while heldNodes + nodeCount > budget, let victim = roomMaker(for: need) {
            drop(victim, into: &discarded)
        }
        guard heldNodes + nodeCount <= budget else { condition.unlock(); return }
        graphs[key] = .working
        for mode in modes { indices[IndexKey(network: key, mode: mode)] = .working }
        for mode in journeyModes { prepared[PreparedKey(network: key, mode: mode)] = .working }
        order.append(key); nodes[key] = nodeCount; heldNodes += nodeCount
        let generation = generation
        condition.unlock()
        Self.add(to: queue) { [self] in
            // Each part is built only while the area is still held, and kept only into the slot it was
            // started for: an area dropped meanwhile (passed by, made room for, or let go of by the
            // session) leaves nothing behind that no one would take or count.
            // The bytes are let go of as soon as they are parsed: the indexes built below need the graph alone.
            var bytes = isWorking(\.graphs, key, generation) ? read() : nil
            if bytes == nil, isWorking(\.graphs, key, generation) { skipped("bytes not read") }
            if bytes != nil, let stamp { condition.lock(); if generation == self.generation, case .working? = graphs[key] { checked[key] = stamp }; condition.unlock() }
            let graph = bytes.flatMap { bytes in noting("parse") { try OSMNetworkParser.parse(bytes, includeTransportWays: key.includesTransportWays) } }
            bytes = nil
            finish(\.graphs, key, generation) { graph.map { .ready($0) } ?? .failed }
            if graph != nil { condition.lock(); parsedCount += 1; condition.unlock() }
            var builds: [@Sendable () -> Void] = []
            for mode in modes {
                builds.append { [self] in
                    let slot = IndexKey(network: key, mode: mode)
                    let index = graph.flatMap { graph in isWorking(\.indices, slot, generation)
                        ? noting("index \(mode)") { try NetworkSnapper.Index(network: graph, mode: mode, selection: .componentCoverage) } : nil }
                    finish(\.indices, slot, generation) { index.map { .ready($0) } ?? .failed }
                }
            }
            for mode in journeyModes {
                builds.append { [self] in
                    let slot = PreparedKey(network: key, mode: mode)
                    let built = graph.flatMap { graph in isWorking(\.prepared, slot, generation)
                        ? noting("graph \(mode)") { try RouteFirstMatcher.prepare(network: graph, mode: mode) } : nil }
                    finish(\.prepared, slot, generation) { built.map { .ready($0) } ?? .failed }
                }
            }
            // Each mode's index is a function of the graph alone and fills its own slot: with more than
            // one, the others are built side by side on the store's own queue (so no more than its width
            // run at once), ahead of the parses still waiting there, and this thread builds the first.
            if graph != nil, width > 1, builds.count > 1 {
                for build in builds.dropFirst() { Self.add(to: queue, priority: .high, build) }
                builds[0]()
            } else {
                for build in builds { build() }
            }
        }
    }

    /// Whether a slot is still waiting for the work started for it in `generation`. The table is read
    /// under the lock: passed by value it would be copied outside it, while another thread changes it.
    private func isWorking<Key: Hashable, Value>(_ table: KeyPath<RoadGraphStore, [Key: State<Value>]>, _ key: Key, _ generation: Int) -> Bool {
        condition.lock(); defer { condition.unlock() }
        guard generation == self.generation, case .working? = self[keyPath: table][key] else { return false }
        return true
    }
    /// Puts what was built into its slot, only when that slot is still waiting for it.
    private func finish<Key: Hashable, Value>(_ table: ReferenceWritableKeyPath<RoadGraphStore, [Key: State<Value>]>, _ key: Key,
                                              _ generation: Int, _ value: () -> State<Value>) {
        condition.lock()
        if generation == self.generation, case .working? = self[keyPath: table][key] { self[keyPath: table][key] = value() }
        condition.broadcast()
        condition.unlock()
    }

    /// The library state an area's bytes were read and checked at by the store's thread, once its
    /// parse is done; nil when they were not checked here.
    private var checked: [RetainedRoadNetworkKey: Database.CacheStamp] = [:]
    func checkedStamp(_ key: RetainedRoadNetworkKey) -> Database.CacheStamp? {
        condition.lock(); defer { condition.unlock() }
        while case .working? = graphs[key] { condition.wait() }
        return checked[key]
    }

    /// The graph parsed ahead, once it is done; nil when it was not parsed ahead or could not be.
    func graph(_ key: RetainedRoadNetworkKey) -> RoadNetwork? {
        condition.lock(); defer { condition.unlock() }
        while case .working? = graphs[key] { condition.wait() }
        if case .ready(let graph)? = graphs[key] { return graph }
        return nil
    }
    /// The snap index built ahead for a mode, once it is done; nil when none was or it could not be.
    func index(_ key: RetainedRoadNetworkKey, mode: RoadMode) -> NetworkSnapper.Index? {
        condition.lock(); defer { condition.unlock() }
        let indexKey = IndexKey(network: key, mode: mode)
        while case .working? = indices[indexKey] { condition.wait() }
        if case .ready(let index)? = indices[indexKey] { return index }
        return nil
    }

    /// The route-first index and graph built ahead for a mode, once done; nil when none was or it could not be.
    func prepared(_ key: RetainedRoadNetworkKey, mode: RouteFirstMode) -> RouteFirstMatcher.Prepared? {
        condition.lock(); defer { condition.unlock() }
        let preparedKey = PreparedKey(network: key, mode: mode)
        while case .working? = prepared[preparedKey] { condition.wait() }
        if case .ready(let value)? = prepared[preparedKey] { return value }
        return nil
    }

    /// Whether this area's route-first index and graph for a mode is built, or being built, with its parse.
    func holdsPrepared(_ key: RetainedRoadNetworkKey, mode: RouteFirstMode) -> Bool {
        condition.lock(); defer { condition.unlock() }
        return prepared[PreparedKey(network: key, mode: mode)] != nil
    }

    /// The same when it is already built, without waiting for one still being built.
    func readyPrepared(_ key: RetainedRoadNetworkKey, mode: RouteFirstMode) -> RouteFirstMatcher.Prepared? {
        condition.lock(); defer { condition.unlock() }
        if case .ready(let value)? = prepared[PreparedKey(network: key, mode: mode)] { return value }
        return nil
    }

    /// Joined areas' route-first index and graph built ahead, by the session's key for the joined areas
    /// and mode. Built on a queue of their own: a join waits for its parts' parses, which must not wait
    /// behind it. Held only until taken, and no more than a few at once (each is several areas large).
    private var joined: [String: State<RouteFirstMatcher.Prepared>] = [:]
    private var joinedOrder: [String] = []
    /// How soon each join is asked for, as of the last `retainJoined`: the nearest journey's first.
    private var joinedNeed: [String: Int] = [:]
    private let joinQueue: OperationQueue
    private var joinedLimit: Int
    /// One area's index and graph for a mode built here from a graph already parsed (`prepareJoinedAhead`
    /// with one part): small beside a join, so more are held, and they never take a join's room.
    private var singles: Set<String> = []
    private var singleLimit: Int

    /// Whether these joined areas are built, or being built, ahead.
    func holdsJoined(_ key: String) -> Bool {
        condition.lock(); defer { condition.unlock() }
        return joined[key] != nil
    }

    /// Joins `parts` in the order given (`RouteFirstNetworks.join`) and builds the route-first index and
    /// graph of the result for `mode`, on a thread of the store's. A part given as nil is taken from the
    /// areas parsed ahead here, waiting while it is parsed; one that is not there leaves nothing built,
    /// and the session joins the areas itself. A single part is not joined: its graph is used as it is.
    func prepareJoinedAhead(_ key: String, parts: [(key: RetainedRoadNetworkKey, held: RoadNetwork?)], mode: RouteFirstMode) {
        var discarded: [State<RouteFirstMatcher.Prepared>] = []
        let single = parts.count == 1
        let parts = parts, partCount = parts.count
        condition.lock()
        let limit = single ? singleLimit : joinedLimit
        guard joined[key] == nil else { condition.unlock(); return }
        // Room is made only by a built join asked for later than this one (one still being built stays),
        // so joins the next journeys ask for are not thrown away for farther ones, nor kept in their way.
        // One that could not be built holds no graph and takes no room; it stays so it is not tried again.
        if heldJoins(single: single) >= limit {
            let need = joinedNeed[key] ?? .max
            let latest = joinedOrder.filter {
                guard singles.contains($0) == single, case .ready? = joined[$0] else { return false }
                return (joinedNeed[$0] ?? .max) > need
            }.max { (joinedNeed[$0] ?? .max) < (joinedNeed[$1] ?? .max) }
            if let latest, let state = joined.removeValue(forKey: latest) { discarded.append(state); forget(latest) }
        }
        guard heldJoins(single: single) < limit else { condition.unlock(); Self.release(&discarded); return }
        joined[key] = .working; joinedOrder.append(key)
        if single { singles.insert(key) }
        let generation = generation
        condition.unlock()
        Self.release(&discarded)
        // The parts' graphs are handed over once, so the finished operation keeps none of them.
        let handed = Handed(parts)
        Self.add(to: joinQueue) { [self] in
            var graphs: [RoadNetwork] = []
            for part in handed.take() ?? [] {
                guard isWorking(\.joined, key, generation), let graph = part.held ?? graph(part.key) else { break }
                graphs.append(graph)
            }
            let count = graphs.count
            if count != partCount, isWorking(\.joined, key, generation) { skipped("join part \(count + 1) of \(partCount) let go of") }
            var network: RoadNetwork? = count == partCount && isWorking(\.joined, key, generation)
                ? (single ? graphs[0] : RouteFirstNetworks.join(graphs, width: width)) : nil
            // The parts are let go of before the join's index and graph are built from the joined network.
            graphs = []
            let built = network.flatMap { network in noting("joined graph \(mode)") { try RouteFirstMatcher.prepare(network: network, mode: mode) } }
            network = nil
            finish(\.joined, key, generation) { built.map { .ready($0) } ?? .failed }
            if built != nil { condition.lock(); joinsBuiltCount += 1; condition.unlock() }
        }
    }

    /// Joins (or single areas) built or being built, those that take room. Called under the lock.
    private func heldJoins(single: Bool) -> Int {
        joined.count { entry in
            if case .failed = entry.value { return false }
            return singles.contains(entry.key) == single
        }
    }
    /// Lets go of a join's place in the order. Called under the lock, once it is out of `joined`.
    private func forget(_ key: String) { joinedOrder.removeAll { $0 == key }; singles.remove(key) }

    /// Lets go of joins built ahead whose key is not in `wanted` (what the next journeys ask for, the
    /// soonest first); one still being built stays. What is let go of is freed on another thread,
    /// outside the lock.
    func retainJoined(_ wanted: [String]) {
        var discarded: [State<RouteFirstMatcher.Prepared>] = []
        condition.lock()
        joinedNeed = [:]
        for (rank, key) in wanted.enumerated() where joinedNeed[key] == nil { joinedNeed[key] = rank }
        for key in joinedOrder where joinedNeed[key] == nil {
            guard let state = joined[key] else { continue }
            if case .working = state { continue }
            discarded.append(state); joined[key] = nil
        }
        joinedOrder.removeAll { joined[$0] == nil }
        singles = singles.filter { joined[$0] != nil }
        condition.unlock()
        Self.release(&discarded)
    }

    /// Hands what is let go of to a helper thread, so freeing large graphs keeps no one waiting.
    private static func release<Value>(_ values: inout [Value]) { Doomed.free(&values) }

    /// Joins built ahead, and of those the ones the session took, for measurements.
    private var joinsBuiltCount = 0, joinsTakenCount = 0
    var joinCounts: (built: Int, taken: Int) { condition.lock(); defer { condition.unlock() }; return (joinsBuiltCount, joinsTakenCount) }

    /// The joined areas' index and graph built ahead, once done, and lets go of it; nil when none was or it could not be.
    func takeJoined(_ key: String) -> RouteFirstMatcher.Prepared? {
        condition.lock(); defer { condition.unlock() }
        while case .working? = joined[key] { condition.wait() }
        defer { joined[key] = nil; forget(key) }
        if case .ready(let value)? = joined[key] { joinsTakenCount += 1; return value }
        return nil
    }

    /// The same when it is already built, without waiting and without letting go of it.
    func readyJoined(_ key: String) -> RouteFirstMatcher.Prepared? {
        condition.lock(); defer { condition.unlock() }
        if case .ready(let value)? = joined[key] { return value }
        return nil
    }

    /// How soon an area asked for is needed. One no journey ranks (another caller's) may make room from
    /// any area not being parsed, as every area could before areas were ranked: those no journey needs
    /// first, then the one needed last.
    private func rank(of key: RetainedRoadNetworkKey) -> Int { areaNeed[key] ?? .min }

    /// The area to drop to make room for one needed at `need`, if any may be dropped.
    private func roomMaker(for need: Int) -> RetainedRoadNetworkKey? {
        let idle = order.filter { if case .working? = graphs[$0] { return false }; return true }
        if let unneeded = idle.first(where: { areaNeed[$0] == nil }) { return unneeded }
        return idle.filter { areaNeed[$0, default: .max] > need }.max { areaNeed[$0, default: .max] < areaNeed[$1, default: .max] }
    }

    /// Whether `parseAhead` would start this area now: it is not held and room can be made for it.
    /// Asked before its bytes are read, so none are read only to be turned away.
    func hasRoom(_ key: RetainedRoadNetworkKey, nodeCount: Int) -> Bool {
        condition.lock(); defer { condition.unlock() }
        guard graphs[key] == nil else { return false }
        let need = rank(of: key)
        var free = budget - heldNodes
        for held in order where free < nodeCount {
            if case .working? = graphs[held] { continue }
            if areaNeed[held, default: .max] > need || areaNeed[held] == nil { free += nodes[held] ?? 0 }
        }
        return nodeCount <= free
    }

    /// The areas the next journeys need, nearest first: they are kept ahead of farther ones and of
    /// areas no journey needs any more. Without it every area is dropped oldest first.
    func retainAreas(_ wanted: [RetainedRoadNetworkKey]) {
        condition.lock(); defer { condition.unlock() }
        areaNeed = [:]
        for (rank, key) in wanted.enumerated() where areaNeed[key] == nil { areaNeed[key] = rank }
    }

    /// Lets go of an area the session has taken (it keeps the one it works on itself).
    func release(_ key: RetainedRoadNetworkKey) {
        var discarded: [Any] = []
        condition.lock()
        if case .working? = graphs[key] { condition.unlock(); return }
        drop(key, into: &discarded)
        condition.unlock()
        Self.release(&discarded)
    }
    /// Lets go of every area parsed ahead with its indexes, taken or not, except those still being
    /// parsed: for when the work they were parsed for is over and other work begins.
    func releaseAreas() {
        var discarded: [Any] = []
        condition.lock()
        for key in order {
            if case .working? = graphs[key] { continue }
            drop(key, into: &discarded)
        }
        condition.unlock()
        Self.release(&discarded)
    }
    /// Takes an area and its indexes out of the store, called under the lock; what was held is handed
    /// to `discarded`, to be freed (`release`) once the lock is let go of.
    private func drop(_ key: RetainedRoadNetworkKey, into discarded: inout [Any]) {
        if let graph = graphs.removeValue(forKey: key) { discarded.append(graph) }
        checked[key] = nil
        discarded.append(indices); discarded.append(prepared)
        indices = indices.filter { $0.key.network != key }
        prepared = prepared.filter { $0.key.network != key }
        if let count = nodes.removeValue(forKey: key) { heldNodes -= count }
        order.removeAll { $0 == key }
    }

    /// How many graphs, snap indexes and route-first indexes are held or being built.
    var slotCount: Int { condition.lock(); defer { condition.unlock() }; return graphs.count + indices.count + prepared.count }
    /// Returns once every parse started so far is done.
    func waitUntilIdle() { queue.waitUntilAllOperationsAreFinished(); joinQueue.waitUntilAllOperationsAreFinished() }

    /// Lets go of everything; areas being parsed are dropped when they are done.
    func clear() {
        condition.lock(); defer { condition.unlock() }
        generation += 1
        graphs = [:]; indices = [:]; prepared = [:]; order = []; nodes = [:]; heldNodes = 0; checked = [:]; areaNeed = [:]
        joined = [:]; joinedOrder = []; joinedNeed = [:]; singles = []
        condition.broadcast()
    }
}

/// Values let go of, owned by nothing else, to be freed where they are handed.
final class Doomed<Value>: @unchecked Sendable {
    var items: [Value]
    init(_ items: [Value]) { self.items = items }

    /// Takes `values` (leaving them empty, so nothing else owns them) and frees them on a helper thread.
    static func free(_ values: inout [Value]) {
        guard !values.isEmpty else { return }
        let doomed = Doomed(values)
        values = []
        DispatchQueue.global(qos: .utility).async { doomed.items.removeAll() }
    }
}
