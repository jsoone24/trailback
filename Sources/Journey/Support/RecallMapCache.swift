import Foundation

/// Values a trip map derives from its data, by key, up to `capacity` of them. A full cache lets go of
/// the value read longest ago, not of everything: a day switch adds that day's values and keeps the
/// whole trip's, and switching back finds the day's own still there.
struct RecallMapCache<Value> {
    let capacity: Int
    private var entries: [String: (value: Value, used: UInt64)] = [:]
    private var clock: UInt64 = 0

    init(capacity: Int) { self.capacity = max(1, capacity) }

    var count: Int { entries.count }
    func contains(_ key: String) -> Bool { entries[key] != nil }

    /// The value kept for `key`, now the one read last.
    mutating func value(_ key: String) -> Value? {
        guard let entry = entries[key] else { return nil }
        clock &+= 1
        entries[key] = (entry.value, clock)
        return entry.value
    }

    mutating func insert(_ value: Value, for key: String) {
        clock &+= 1
        entries[key] = (value, clock)
        guard entries.count > capacity, let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key else { return }
        entries[oldest] = nil
    }

    mutating func removeAll() { entries.removeAll(keepingCapacity: true) }
}
