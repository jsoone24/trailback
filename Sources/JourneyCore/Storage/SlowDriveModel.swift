#if !canImport(Darwin)
import CSQLite
import Dispatch
import Foundation

/// For tests only: TRAILBACK_SLOW_READ=<ms per read>,<MB/s> makes the library's database and road cache read as from a slow drive.
/// A read that brings pages not read before in this process waits that long, one read at a time, as a drive answers them; pages read
/// before come at once, as from the system's memory. Without the variable nothing here runs.
final class SlowDriveModel: @unchecked Sendable {
    /// Seconds for each read, and for each byte.
    private static let cost: (read: Double, byte: Double)? = {
        guard let text = ProcessInfo.processInfo.environment["TRAILBACK_SLOW_READ"] else { return nil }
        let parts = text.split(separator: ",").compactMap { Double($0) }
        guard let first = parts.first, first >= 0, first <= 1_000 else { return nil }
        return (first / 1_000, parts.count > 1 && parts[1] > 0 ? 1 / (parts[1] * 1_048_576) : 0)
    }()
    static var isOn: Bool { cost != nil }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: SlowDriveModel] = [:]
    /// The one drive every file is on: its reads wait for each other.
    private static let drive = NSLock()
    /// The model of the file at `path`, kept while the process runs; nil when the variable is not set.
    static func of(_ path: String) -> SlowDriveModel? {
        guard isOn else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let known = files[path] { return known }
        let made = SlowDriveModel()
        files[path] = made
        return made
    }

    private let pages = NSLock()
    private var held: Set<Int> = []
    /// Waits as the drive would before `amount` bytes at `offset` are read.
    func wait(amount: Int, offset: Int) {
        guard let cost = Self.cost, amount > 0 else { return }
        pages.lock()
        let new = (offset / 4_096...(offset + amount - 1) / 4_096).reduce(0) { $0 + (held.insert($1).inserted ? 1 : 0) }
        pages.unlock()
        guard new > 0 else { return }
        Self.drive.lock(); defer { Self.drive.unlock() }
        let end = DispatchTime.now().uptimeNanoseconds + UInt64((cost.read + Double(new * 4_096) * cost.byte) * 1e9)
        // Sleeping is only as fine as the system's timer (up to 16 ms on Windows): the last of it is waited out awake.
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < end else { return }
            if end - now > 40_000_000 { Thread.sleep(forTimeInterval: Double(end - now - 20_000_000) / 1e9) }
        }
    }
}
#endif
