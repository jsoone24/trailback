import Foundation

/// The requests being answered and the job running, kept in a small file beside the core's other state, so that after the core
/// stops without a word (a Swift trap, an access violation) the last thing it was doing is known. Method names and times only:
/// never parameters, paths or names. Off the Mac only, and only where TRAILBACKD_STATE_DIR names a folder; polling reads are left out.
final class Breadcrumb: @unchecked Sendable {
    static let shared = Breadcrumb()
    private let lock = NSLock()
    private var flying: [(id: UInt64, method: String, since: Date)] = []
    private var next: UInt64 = 0
    private var activity: String?
    private let file: URL? = {
        #if canImport(Darwin)
        return nil
        #else
        guard let dir = ProcessInfo.processInfo.environment["TRAILBACKD_STATE_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("last-request.txt")
        #endif
    }()
    private static let quiet: Set<String> = ["hello", "library.summary", "trips.list", "job.cancel", "sources.watchStatus", "scenes.status"]

    func begin(_ method: String) -> UInt64? {
        guard file != nil, !Self.quiet.contains(method) else { return nil }
        lock.lock(); defer { lock.unlock() }
        next += 1
        flying.append((next, method, Date()))
        write()
        return next
    }

    func end(_ id: UInt64?) {
        guard file != nil, let id else { return }
        lock.lock(); defer { lock.unlock() }
        flying.removeAll { $0.id == id }
        write()
    }

    func job(_ activity: String?) {
        guard file != nil else { return }
        lock.lock(); defer { lock.unlock() }
        self.activity = activity
        write()
    }

    private var lastStep: String?
    private var lastStepWrite = Date.distantPast
    /// The step a long job is in (and how far), for a job whose words carry names: a step change is written at once, progress
    /// inside a step at most once a second.
    func step(_ name: String, progress: String) {
        guard file != nil else { return }
        lock.lock(); defer { lock.unlock() }
        let changed = name != lastStep
        guard changed || Date().timeIntervalSince(lastStepWrite) > 1 else { return }
        lastStep = name; lastStepWrite = Date()
        activity = "\(name) \(progress)"
        write()
    }

    private func write() {
        guard let file else { return }
        var text = "at \(ISO8601DateFormatter().string(from: Date()))\n"
        for call in flying { text += "in flight: \(call.method) since \(ISO8601DateFormatter().string(from: call.since))\n" }
        if let activity { text += "job: \(activity)\n" }
        try? Data(text.utf8).write(to: file)
    }
}
