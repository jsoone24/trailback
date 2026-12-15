import Foundation

public struct PhotoArrivalWork: Sendable {
    public let sourceID: UUID
    public let paths: [PhotoArrivalPending]
    public let catchUp: PhotoArrivalRequest?
    public var scope: PhotoArrivalReadScope {
        catchUp == nil ? .paths(paths.map(\.relativePath)) : .catchUp
    }
}

/// One gate per active source. A persisted wall deadline alone must never skip local quiet/backoff time.
/// Recreate on start/reconnect/wake; local clock instants are deliberately never persisted.
public struct PhotoArrivalQuietGate: Sendable {
    private struct Observation: Sendable {
        let request: PhotoArrivalRequest
        let seen: ContinuousClock.Instant
    }
    private var observed: [UUID: Observation] = [:]
    public init() {}

    /// Selects at most8 paths or one full catch-up. Selection is not an import or acknowledgement.
    public mutating func ready(in queue: PhotoArrivalQueue, now: Date = Date(), instant: ContinuousClock.Instant = .now) -> PhotoArrivalWork? {
        guard now.timeIntervalSince1970.isFinite, !queue.rootChanged, queue.pending.count <= 512,
              queue.pending.allSatisfy({ $0.request.isValid }), queue.catchUp?.isValid != false else { return nil }
        let requests = queue.pending.map(\.request) + [queue.catchUp].compactMap { $0 }
        let generations = Set(requests.map(\.generation))
        observed = observed.filter { generations.contains($0.key) }
        for request in requests where observed[request.generation]?.request != request {
            observed[request.generation] = Observation(request: request, seen: instant)
        }
        func isReady(_ request: PhotoArrivalRequest) -> Bool {
            guard request.retryAfter <= now, let local = observed[request.generation] else { return false }
            return local.seen.duration(to: instant) >= .seconds(request.minimumLocalWait)
        }
        if let catchUp = queue.catchUp, isReady(catchUp) {
            return PhotoArrivalWork(sourceID: queue.sourceID, paths: [], catchUp: catchUp)
        }
        let paths = Array(queue.pending.filter { isReady($0.request) }.prefix(8))
        return paths.isEmpty ? nil : PhotoArrivalWork(sourceID: queue.sourceID, paths: paths, catchUp: nil)
    }
}
