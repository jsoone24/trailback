import Foundation

/// Own one balanced security-scope lease for the lifetime of this object. Immutable, so a decode off the
/// library actor may hold it.
final class ScopedAccess: @unchecked Sendable {
    let url: URL
    private let started: Bool
    init(_ url: URL) {
        self.url = url
        #if canImport(Darwin)
        started = url.startAccessingSecurityScopedResource()
        #else
        started = false // no security scopes off macOS: files are read with the user's own rights
        #endif
    }
    deinit {
        #if canImport(Darwin)
        if started { url.stopAccessingSecurityScopedResource() }
        #endif
    }

    #if !canImport(Darwin)
    /// Off macOS a folder is remembered as a `SourceLocator`: its path, its volume, its id on that volume and its
    /// path from the volume's root, so a changed drive letter or a folder moved inside its volume is followed as a
    /// Mac bookmark follows it. A payload that is only a path (older libraries) still reads.
    static func bookmark(_ url: URL, readOnly: Bool) throws -> Data { SourceLocator.capture(url).encoded() }
    static func resolve(_ bookmark: Data) throws -> (url: URL, stale: Bool) {
        if let locator = SourceLocator.decode(bookmark) {
            guard !locator.path.isEmpty, !locator.path.utf8.contains(0) else { throw CocoaError(.fileReadCorruptFile) }
            let found = locator.resolve()
            return (URL(fileURLWithPath: found.path), found.stale)
        }
        guard let path = String(data: bookmark, encoding: .utf8), !path.isEmpty, !path.utf8.contains(0) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (URL(fileURLWithPath: path), false)
    }
    #else
    static func bookmark(_ url: URL, readOnly: Bool) throws -> Data {
        var options: URL.BookmarkCreationOptions = [.withSecurityScope]
        if readOnly { options.insert(.securityScopeAllowOnlyReadAccess) }
        return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// A security-scoped bookmark opens only in the app that made it, and the app was made under its earlier
    /// identifier (`AppIdentity.earlierBundleID`): such a bookmark fails here as "not in the correct format".
    /// The app is not sandboxed, so the folder is still read by its plain bookmark, which comes back stale
    /// for the caller to renew under the current identifier.
    static func resolve(_ bookmark: Data) throws -> (url: URL, stale: Bool) {
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            return (url, stale)
        } catch {
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) else { throw error }
            return (url, true)
        }
    }
    #endif

    static func volumeID(_ url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
}

/// Blocking file work on one drive, kept off the library actor and the cooperative pool: it runs on that
/// drive's own serial queue, so a drive that stops answering holds one thread, never a second one. The
/// caller waits at most `timeout`, or until its task is cancelled, and then goes on without the result.
enum DriveProbe {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var queues: [String: DispatchQueue] = [:]
    /// Its own queue, so a busy global pool never holds back a caller's deadline.
    private static let timers = DispatchQueue(label: "journey.drive.timers", qos: .userInitiated)

    private static func queue(for volume: String) -> DispatchQueue {
        lock.withLock {
            if let queue = queues[volume] { return queue }
            let queue = DispatchQueue(label: "journey.drive.\(volume)", qos: .userInitiated)
            queues[volume] = queue
            return queue
        }
    }

    /// `work` is told when its caller stopped waiting, so a job queued behind a stuck one ends at once.
    static func run<T: Sendable>(volume: String, timeout: Duration,
        _ work: @escaping @Sendable (_ abandoned: @Sendable () -> Bool) -> T?) async -> T? {
        let once = ResumeOnce<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.install(continuation)
                let (seconds, attoseconds) = timeout.components
                timers.asyncAfter(
                    deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18) { once.finish(nil) }
                queue(for: volume).async {
                    guard !once.isFinished else { return }
                    once.finish(work { once.isFinished })
                }
            }
        } onCancel: { once.finish(nil) }
    }
}

/// Resumes its continuation exactly once: with the work's result, or with nothing on a timeout or cancel.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var done = false
    private var value: T?

    var isFinished: Bool { lock.withLock { done } }

    func install(_ continuation: CheckedContinuation<T?, Never>) {
        lock.lock()
        if done { let value = value; lock.unlock(); continuation.resume(returning: value); return }
        self.continuation = continuation
        lock.unlock()
    }

    func finish(_ result: T?) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true; value = result
        let continuation = continuation; self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }
}
