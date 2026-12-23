import Foundation
#if canImport(os)
import os
#endif

/// How the routing steps share out their work. Everything they compute in parallel is a function of
/// inputs the one-at-a-time order would have given, is put back in that order, and is written by the
/// library session in that order: the number of workers changes how fast the steps run, never what
/// they find or save.
public enum RoutingTuning {
    /// `JOURNEY_ROUTING_WORKERS` (1 runs every step one item at a time, as before), else one fewer
    /// than the cores the system lets the app use.
    public static let workers: Int = {
        if let value = ProcessInfo.processInfo.environment["JOURNEY_ROUTING_WORKERS"].flatMap(Int.init), value >= 1 { return min(value, 64) }
        return max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
    }()
    /// `JOURNEY_ROUTING_MEMO=0` reads the library afresh for every question, as before.
    static let keepsReads: Bool = ProcessInfo.processInfo.environment["JOURNEY_ROUTING_MEMO"] != "0"
    /// `JOURNEY_ROUTING_VERIFY=1`, and every debug build under test: each kept read is read again
    /// and must be equal to what was kept, and each parallel step is checked against its plain order.
    static let verifies: Bool = {
        if ProcessInfo.processInfo.environment["JOURNEY_ROUTING_VERIFY"] == "1" { return true }
        #if DEBUG
        return isTesting
        #else
        return false
        #endif
    }()
    /// The self-check of a parallel step that reads files, the library or a drive afresh, so that a
    /// change from outside (a file replaced, a drive gone, another process committing) between two runs
    /// is never taken for a fault. `found` is what the parallel run gave. When the plain order gives
    /// the same, nothing more is done; otherwise they are run again in turn, parallel, in turn, and only a parallel run that differs
    /// from the plain runs on both sides of it, while those two agree, is a fault. A run
    /// that throws or returns nil (it met the drive unreadable, say) cannot be compared, and nothing is
    /// compared once the task is cancelled.
    static func expectAgreement<T>(_ found: T, parallel: () throws -> T?, plain: () throws -> T?,
                                   same: (T, T) -> Bool, _ message: @autoclosure () -> String) {
        func run(_ body: () throws -> T?) -> T? { Task.isCancelled ? nil : ((try? body()) ?? nil) }
        guard let first = run(plain), !same(found, first) else { return }
        // In turn, parallel, in turn: the parallel rerun sits between the two plain runs, so a change
        // from outside during it shows as the two plain runs differing and is not taken for a fault.
        guard let second = run(plain), let again = run(parallel), !same(again, second),
              let third = run(plain), !Task.isCancelled else { return }
        precondition(!same(second, third), message())
    }

    static func expectAgreement<T: Equatable>(_ found: T, parallel: () throws -> T?, plain: () throws -> T?,
                                              _ message: @autoclosure () -> String) {
        expectAgreement(found, parallel: parallel, plain: plain, same: ==, message())
    }

    static let isTesting: Bool = {
        let name = ProcessInfo.processInfo.processName.lowercased()
        return name.contains("xctest") || name.contains("swiftpm-testing-helper") || name.hasSuffix("packagetests")
            || NSClassFromString("XCTestCase") != nil
    }()
}

/// How much of the stored road areas the routing steps keep in memory at once. A parsed area, its snap
/// index and its routing graph together take several hundred bytes a road node, so what is held is
/// bounded by nodes and by a few areas, not by the number of cores: with one worker a core, a
/// twelve-core Mac kept graphs for several times the journeys it could match at once, and a long
/// trip's matching held many gigabytes. Every limit only decides what is parsed or built again when
/// it is needed again; what is matched over an area is the same however long the area was kept.
struct RoadHolding: Sendable, Equatable {
    /// Road nodes of the areas parsed ahead and not yet taken (`RoadGraphStore`).
    var parsedAheadNodes = 1_000_000
    /// Joined areas, and single areas, whose index and graph are built ahead of the journeys.
    var joinsAhead = 1, singlesAhead = 2
    /// Areas parsed ahead of the hop-by-hop matching, at most (never more than there are workers).
    var hopAreasAhead = 2
    /// The next journeys whose areas are parsed ahead, and the areas started for them in one step.
    var journeysAhead = 16, journeyAreasAhead = 4
    /// What a matching of journeys keeps itself: road nodes of single areas, networks over joined
    /// areas, and road nodes under the indexes and graphs shared by its journeys.
    var journeyAreaNodes = 750_000, journeyJoinedNetworks = 1, journeyPreparedNodes = 1_000_000

    static let standard = RoadHolding()
    /// As much as was held before there were limits by nodes: tests compare what is matched under both.
    static let wide = RoadHolding(parsedAheadNodes: 3_000_000, joinsAhead: 4, singlesAhead: 8, hopAreasAhead: .max,
        journeysAhead: .max, journeyAreasAhead: .max, journeyAreaNodes: 1_500_000, journeyJoinedNetworks: 6, journeyPreparedNodes: 3_000_000)
}

/// Set once to stop the work it is given to; read by every worker between items.
public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    public func set() { lock.lock(); value = true; lock.unlock() }
}

/// Fork-join work for the synchronous steps of the library session: it returns only once every item is
/// done, so no other work of the session runs in between (and none inside an open transaction).
public enum ParallelWork {
    /// Lets go of `value` on a helper thread: what only it holds (a finished run's roads and matches)
    /// is freed there, and the caller does not wait for it. The caller hands over its own reference.
    static func releaseAway<Value>(_ value: consuming Value) {
        var values = [value]
        Doomed.free(&values)
    }

    /// `transform` of every item, in the order of `items`, worked on by up to `width` threads (the
    /// calling thread among them). An item's error is thrown once every worker stopped: the error of
    /// the first item in order that failed, or `CancellationError` when the task or `cancel` was
    /// cancelled, whichever order the workers met them in. `width` 1 is the plain loop.
    /// `observesTask` false: the calling task's cancellation is not looked at (work that never stopped
    /// for it before, such as decoding rows).
    public static func orderedMap<Item, Result>(_ items: [Item], width: Int = RoutingTuning.workers, cancel: CancelFlag? = nil,
                                         observesTask: Bool = true, _ transform: (Item) throws -> Result) throws -> [Result] {
        try withoutActuallyEscaping(transform) { transform in try run(items, width: width, cancel: cancel, observesTask: observesTask, transform) }
    }

    /// `orderedMap` of work that cannot fail and runs to its end whatever the calling task does: pure
    /// computation, so nothing can be thrown.
    public static func mapInOrder<Item, Result>(_ items: [Item], width: Int = RoutingTuning.workers, _ transform: (Item) -> Result) -> [Result] {
        // Without `observesTask` or a flag nothing cancels, and the transform throws nothing.
        try! orderedMap(items, width: width, observesTask: false, transform)
    }

    private static func run<Item, Result>(_ items: [Item], width: Int, cancel: CancelFlag?, observesTask: Bool,
                                          _ transform: @escaping (Item) throws -> Result) throws -> [Result] {
        let width = max(1, min(width, items.count))
        if width == 1 {
            var results: [Result] = []
            results.reserveCapacity(items.count)
            for item in items {
                if (observesTask && Task.isCancelled) || cancel?.isSet == true { throw CancellationError() }
                results.append(try transform(item))
            }
            return results
        }
        let flag = cancel ?? CancelFlag()
        let work = Work(items: items, transform: transform)
        // The caller's task is cancelled from outside; only its own thread can tell, so it passes it on.
        nonisolated(unsafe) let caller = Thread.current
        DispatchQueue.concurrentPerform(iterations: width) { _ in
            while true {
                if observesTask, Thread.current == caller, Task.isCancelled { flag.set() }
                if flag.isSet { work.noteCancelled(); return }
                guard let index = work.take() else { return }
                do { work.put(.success(try work.transform(work.items[index])), at: index) }
                catch {
                    if error is CancellationError { flag.set(); work.noteCancelled() }
                    work.put(.failure(error), at: index)
                }
            }
        }
        if work.wasCancelled || (observesTask && Task.isCancelled) { throw CancellationError() }
        return try work.results()
    }

    /// The items, their results and which item is next, shared by the workers of one `orderedMap`.
    /// Only reached through its lock; the transform is called outside it.
    private final class Work<Item, Value>: @unchecked Sendable {
        let items: [Item]
        let transform: (Item) throws -> Value
        private var values: [Swift.Result<Value, Error>?]
        private var next = 0
        /// Once an item failed, the items after it are not started: their results would not be used.
        private var firstFailure = Int.max
        private var cancelled = false
        private let lock = NSLock()
        init(items: [Item], transform: @escaping (Item) throws -> Value) {
            self.items = items; self.transform = transform
            values = Array(repeating: nil, count: items.count)
        }
        func take() -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard next < items.count, next < firstFailure else { return nil }
            defer { next += 1 }
            return next
        }
        func put(_ value: Swift.Result<Value, Error>, at index: Int) {
            lock.lock(); defer { lock.unlock() }
            values[index] = value
            if case .failure = value { firstFailure = min(firstFailure, index) }
        }
        func noteCancelled() { lock.lock(); cancelled = true; lock.unlock() }
        var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        /// The values in order, or the error of the first item in order that failed.
        func results() throws -> [Value] {
            lock.lock(); defer { lock.unlock() }
            var result: [Value] = []
            result.reserveCapacity(values.count)
            for value in values {
                guard let value else { throw CancellationError() }
                result.append(try value.get())
            }
            return result
        }
    }
}

extension ParallelWork {
    /// Like `orderedMap`, for items that are made one at a time on the calling thread: helper threads
    /// transform each item as soon as `produce` hands it over, so the making and the transforming
    /// overlap, and the calling thread joins them once nothing more is made. Returns the results in the
    /// order the items were handed over. `width` 1 makes everything first and transforms it afterwards,
    /// one item at a time. An error of `produce` is thrown once the helpers stopped.
    static func pipelined<Item, Result>(width: Int = RoutingTuning.workers, cancel: CancelFlag? = nil,
                                        _ transform: @escaping (Item) throws -> Result,
                                        feeding produce: (_ submit: (Item) -> Void) throws -> Void) throws -> [Result] {
        let flag = cancel ?? CancelFlag()
        let feed = Feed<Item, Result>(transform: transform)
        let group = DispatchGroup()
        for _ in 0..<(width > 1 ? width : 0) {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { feed.work(flag: flag, observesTask: false, waiting: true) }
        }
        do { try produce { feed.submit($0) } }
        catch { flag.set(); feed.close(); group.wait(); throw error }
        feed.close()
        feed.work(flag: flag, observesTask: true, waiting: false)
        group.wait()
        if feed.wasCancelled || Task.isCancelled { throw CancellationError() }
        return try feed.results()
    }

    private final class Feed<Item, Value>: @unchecked Sendable {
        let transform: (Item) throws -> Value
        private let condition = NSCondition()
        /// Each item is let go once taken, so what was handed over is not all held until the end.
        private var items: [Item?] = []
        private var values: [Swift.Result<Value, Error>?] = []
        private var next = 0
        private var firstFailure = Int.max
        private var closed = false
        private var cancelled = false
        init(transform: @escaping (Item) throws -> Value) { self.transform = transform }

        func submit(_ item: Item) {
            condition.lock(); items.append(item); values.append(nil); condition.signal(); condition.unlock()
        }
        func close() { condition.lock(); closed = true; condition.broadcast(); condition.unlock() }
        var wasCancelled: Bool { condition.lock(); defer { condition.unlock() }; return cancelled }

        private func take(waiting: Bool) -> (Int, Item)? {
            condition.lock(); defer { condition.unlock() }
            while true {
                if next >= firstFailure { return nil }
                if next < items.count, let item = items[next].take() { defer { next += 1 }; return (next, item) }
                if closed || !waiting { return nil }
                condition.wait()
            }
        }
        private func put(_ value: Swift.Result<Value, Error>, at index: Int, cancelled isCancelled: Bool = false) {
            condition.lock(); defer { condition.unlock() }
            values[index] = value
            if case .failure = value { firstFailure = min(firstFailure, index) }
            if isCancelled { cancelled = true }
        }
        func work(flag: CancelFlag, observesTask: Bool, waiting: Bool) {
            while let (index, item) = take(waiting: waiting) {
                if observesTask, Task.isCancelled { flag.set() }
                if flag.isSet { condition.lock(); cancelled = true; condition.unlock(); return }
                do { put(.success(try transform(item)), at: index) }
                catch {
                    if error is CancellationError { flag.set() }
                    put(.failure(error), at: index, cancelled: error is CancellationError)
                }
            }
        }
        func results() throws -> [Value] {
            condition.lock(); defer { condition.unlock() }
            var result: [Value] = []
            result.reserveCapacity(values.count)
            for value in values {
                guard let value else { throw CancellationError() }
                result.append(try value.get())
            }
            return result
        }
    }
}

extension ParallelWork {
    /// `work` begun now on a helper thread, for the calling thread to `join` once it needs the value; the
    /// caller goes on with its own work (the library session's reads) meanwhile. `work` may use only the
    /// values it captured, never the session or its database connection. `width` 1 does the work here,
    /// before returning, as the plain order does.
    static func started<Value>(width: Int = RoutingTuning.workers, _ work: @escaping @Sendable () -> Value) -> Started<Value> {
        let started = Started<Value>()
        if width <= 1 { started.value = work(); return started }
        started.group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            started.value = work()
            started.group.leave()
        }
        return started
    }

    /// The value of one `started` piece of work. `value` is written once, before the group is left, and
    /// read only after waiting for it.
    final class Started<Value>: @unchecked Sendable {
        fileprivate let group = DispatchGroup()
        fileprivate var value: Value?
        fileprivate init() {}
        /// Waits for the work and gives its value; may be called more than once.
        func join() -> Value {
            group.wait()
            return value!
        }
    }
}

extension ParallelWork {
    /// The self-check of parallel work that looks at files on a drive (`RoutingTuning.verifies`): `value`
    /// must be what `serial` gives. The files may change or the drive go away between the looks, so a
    /// difference is only a fault while two serial looks agree and `parallel`, run again, still differs.
    /// A cancelled task is not compared: the serial looks see its cancellation, helper threads do not.
    static func checkFileLooks<Value>(_ value: Value, _ label: String, same: (Value, Value) -> Bool,
                                      serial: () -> Value, parallel: () -> Value?) {
        guard RoutingTuning.verifies, !Task.isCancelled, !same(value, serial()), !Task.isCancelled else { return }
        let plain = serial()
        guard let again = parallel() else { return }
        let plainAgain = serial()
        guard !Task.isCancelled, same(plain, plainAgain) else { return }
        precondition(same(again, plain), label)
    }

    /// Whether two outcomes are the same: equal values, or errors that describe themselves alike.
    static func sameOutcome<Value>(_ a: Result<Value, any Error>, _ b: Result<Value, any Error>, _ same: (Value, Value) -> Bool) -> Bool {
        switch (a, b) {
        case let (.success(x), .success(y)): return same(x, y)
        case let (.failure(x), .failure(y)): return String(reflecting: x) == String(reflecting: y)
        default: return false
        }
    }
}
