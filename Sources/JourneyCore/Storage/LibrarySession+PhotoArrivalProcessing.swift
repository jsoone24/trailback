import Foundation

private enum PhotoArrivalProcessingError: Error { case superseded }

extension LibrarySession {
    /// Executes one selected batch. Nil means newer work superseded it; prior committed photos may remain.
    /// The caller owns quiet selection, foreground priority and generation-safe UI refresh.
    /// Native unattended callers retain their own read lease and supply its identity validation.
    public func processPhotoArrivalWork(_ work: PhotoArrivalWork, approvedRoot: URL, accessValidation: PhotoArrivalAccessValidation? = nil,
        progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport? {
        try Task.checkCancellation()
        do {
            try accessValidation?.validate()
            try validatePhotoArrivalWork(work)
            let report = try await readScopedPhotoArrivals(sourceID: work.sourceID, approvedRoot: approvedRoot,
                scope: work.scope, progress: progress, work: work, accessValidation: accessValidation)
            try Task.checkCancellation()
            try accessValidation?.validate()
            try retainPhotoArrivalResult(report, work: work, now: Date())
            return report
        } catch PhotoArrivalProcessingError.superseded { return nil }
    }

    func validatePhotoArrivalWork(_ work: PhotoArrivalWork) throws {
        guard let queue = try photoArrivalQueue(sourceID: work.sourceID), arrivalWorkMatches(work, queue: queue) else {
            throw PhotoArrivalProcessingError.superseded
        }
    }

    private func arrivalWorkMatches(_ work: PhotoArrivalWork, queue: PhotoArrivalQueue) -> Bool {
        guard queue.sourceID == work.sourceID, !queue.rootChanged else { return false }
        if let catchUp = work.catchUp { return work.paths.isEmpty && catchUp == queue.catchUp }
        guard !work.paths.isEmpty, work.paths.count <= 8, Set(work.paths.map(\.relativePath)).count == work.paths.count else { return false }
        return work.paths.allSatisfy { selected in queue.pending.contains(selected) }
    }

    /// One short write retains retries and acknowledges only the still-current work. No await inside it.
    private func retainPhotoArrivalResult(_ report: ImportReport, work: PhotoArrivalWork, now: Date) throws {
        try arrivalQueueTransaction(write: true) {
            let source = try arrivalQueueSource(work.sourceID)
            guard var queue = try readArrivalQueue(work.sourceID) else { throw PhotoArrivalProcessingError.superseded }
            try validateArrivalBinding(queue, source: source)
            guard arrivalWorkMatches(work, queue: queue) else { throw PhotoArrivalProcessingError.superseded }
            let retryPaths = Set(report.retryPaths.map(\.relativePath))
            if work.catchUp != nil {
                let previous = Dictionary(uniqueKeysWithValues: queue.pending.map { ($0.relativePath, $0.request) })
                if !report.requiresRescan { queue.pending = [] }
                var overflow = false
                for path in retryPaths.sorted() {
                    try validateArrivalPath(path)
                    var request = previous[path] ?? PhotoArrivalRequest(now: now)
                    request.deferRetry(now: now)
                    let pending = PhotoArrivalPending(relativePath: path, request: request)
                    if let index = queue.pending.firstIndex(where: { $0.relativePath == path }) { queue.pending[index] = pending }
                    else if queue.pending.count < 512 { queue.pending.append(pending) }
                    else { overflow = true }
                }
                if report.requiresRescan || overflow { queue.catchUp?.deferRetry(now: now) }
                else { queue.catchUp = nil }
            } else {
                for selected in work.paths {
                    guard let index = queue.pending.firstIndex(of: selected) else { throw PhotoArrivalProcessingError.superseded }
                    if report.requiresRescan || retryPaths.contains(selected.relativePath) { queue.pending[index].request.deferRetry(now: now) }
                    else { queue.pending.remove(at: index) }
                }
                if report.requiresRescan { queue.catchUp = PhotoArrivalRequest(now: now) }
            }
            queue.pending.sort { $0.relativePath < $1.relativePath }
            try saveArrivalQueue(queue, existing: true)
        }
    }
}
