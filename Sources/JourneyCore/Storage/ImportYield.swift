import Foundation

/// The calls from the screen that are waiting on the core right now. A long import checks the oldest one between photos: once a
/// call has waited a moment it commits what it has and lets the call in, instead of finishing the whole group first (off the Mac
/// a group is large, to write less). Calls that are answered quickly never make it yield, so a screen that keeps asking does not
/// turn a large group into many small commits.
public enum ImportYield {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var started: [UInt64: Date] = [:]
        private var next: UInt64 = 0
        func begin() -> UInt64 { lock.lock(); defer { lock.unlock() }; next += 1; started[next] = Date(); return next }
        func end(_ id: UInt64) { lock.lock(); started[id] = nil; lock.unlock() }
        func oldest() -> TimeInterval {
            lock.lock(); defer { lock.unlock() }
            guard let first = started.values.min() else { return 0 }
            return Date().timeIntervalSince(first)
        }
    }
    private static let calls = Calls()
    public static func callBegan() -> UInt64 { calls.begin() }
    public static func callEnded(_ id: UInt64) { calls.end(id) }
    /// How long the longest waiting call has waited, in seconds.
    public static var longestWait: TimeInterval { calls.oldest() }
    /// TRAILBACK_IMPORT_PATIENCE (milliseconds) sets it for measuring.
    /// How soon after one early commit the next may come: where a commit is slow (Windows, a network disk) a screen that keeps
    /// asking would otherwise make most of the import's time into commits. TRAILBACK_IMPORT_COOLDOWN (milliseconds) sets it for measuring.
    public static let cooldown: TimeInterval = ProcessInfo.processInfo.environment["TRAILBACK_IMPORT_COOLDOWN"].flatMap(Double.init).map { $0 / 1000 } ?? 0.1
    public static let patience: TimeInterval = ProcessInfo.processInfo.environment["TRAILBACK_IMPORT_PATIENCE"].flatMap(Double.init).map { $0 / 1000 } ?? 0.1
}
