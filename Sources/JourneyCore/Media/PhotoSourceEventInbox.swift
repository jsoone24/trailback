#if os(macOS)
import Foundation

/// One consumer per source. Native callbacks merge data here and yield only a bounded wake signal.
/// `take` transfers volatile work to the consumer, which must persist/retry it before considering it retained.
public final class PhotoSourceEventInbox: @unchecked Sendable {
    public let sourceID: UUID
    public let notifications: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private let lock = NSLock()
    private var pending: PhotoSourceEventBatch?
    private var closed = false

    public init(sourceID: UUID) {
        self.sourceID = sourceID
        let channel = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        notifications = channel.stream; continuation = channel.continuation
    }

    @discardableResult public func offer(_ batch: PhotoSourceEventBatch) -> Bool {
        guard batch.sourceID == sourceID else { return false }
        let accepted = lock.withLock {
            guard !closed else { return false }
            let existing = pending
            let paths = Set((existing?.relativePaths ?? []) + batch.relativePaths.prefix(512))
            let overflow = paths.count > 512 || batch.relativePaths.count > 512
            let through: UInt64?
            if overflow { through = nil }
            else if let existing {
                if let oldID = existing.throughEventID, let newID = batch.throughEventID { through = max(oldID, newID) }
                else { through = nil }
            } else { through = batch.throughEventID }
            pending = PhotoSourceEventBatch(sourceID: sourceID, relativePaths: Array(paths.sorted().prefix(512)), throughEventID: through,
                requiresRescan: overflow || batch.requiresRescan || existing?.requiresRescan == true,
                rootChanged: batch.rootChanged || existing?.rootChanged == true,
                historyDone: batch.historyDone || existing?.historyDone == true)
            return true
        }
        if accepted { continuation.yield(()) }
        return accepted
    }

    public func take() -> PhotoSourceEventBatch? {
        lock.withLock { let value = pending; pending = nil; return value }
    }

    /// Explicit stop discards volatile input; every future start must request durable full catch-up.
    public func finish() {
        lock.withLock { closed = true; pending = nil }
        continuation.finish()
    }
    deinit { continuation.finish() }
}
#endif
