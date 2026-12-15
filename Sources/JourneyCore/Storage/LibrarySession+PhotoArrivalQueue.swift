import Foundation

extension LibrarySession {
    /// Reads retained work even while the source is offline; does not resolve, watch or import it.
    public func photoArrivalQueue(sourceID: UUID) throws -> PhotoArrivalQueue? {
        try arrivalQueueTransaction(write: false) {
            let source = try arrivalQueueSource(sourceID)
            let saved = try readArrivalQueue(sourceID)
            try validateArrivalBinding(saved, source: source)
            return saved
        }
    }

    /// Every repeated event replaces that path's generation. Overflow retains an explicit full-scan request.
    @discardableResult public func enqueuePhotoArrivals(sourceID: UUID, relativePaths: [String], requiresRescan: Bool = false,
        rootChanged: Bool = false, now: Date = Date()) throws -> PhotoArrivalQueue {
        try Task.checkCancellation()
        try validateArrivalTime(now)
        guard relativePaths.count <= 512, relativePaths.reduce(0, { $0 + $1.utf8.count }) <= 1_048_576 else {
            throw LibraryError.unsafePath(String(localized: "새 사진 대기 목록은 한 번에 최대512개, 전체1MiB까지 저장할 수 있습니다."))
        }
        for path in relativePaths { try validateArrivalPath(path) }
        return try arrivalQueueTransaction(write: true) {
            let source = try arrivalQueueSource(sourceID), saved = try readArrivalQueue(sourceID)
            try validateArrivalBinding(saved, source: source)
            var queue = saved ?? PhotoArrivalQueue(source: source)
            var overflow = false
            for path in Set(relativePaths).sorted() {
                let pending = PhotoArrivalPending(relativePath: path, request: PhotoArrivalRequest(now: now))
                if let index = queue.pending.firstIndex(where: { $0.relativePath == path }) { queue.pending[index] = pending }
                else if queue.pending.count < 512 { queue.pending.append(pending) }
                else { overflow = true }
            }
            queue.pending.sort { $0.relativePath < $1.relativePath }
            if requiresRescan || rootChanged || overflow || (queue.catchUp != nil && !relativePaths.isEmpty) {
                queue.catchUp = PhotoArrivalRequest(now: now)
            }
            queue.rootChanged = queue.rootChanged || rootChanged
            try saveArrivalQueue(queue, existing: saved != nil)
            return queue
        }
    }

    /// Call only after this Mac revalidates consent/root on start/reconnect. No stored queue enables watching.
    /// Always requests catch-up, rotates in-flight tokens and restarts quiet time conservatively.
    @discardableResult public func preparePhotoArrivalRecovery(sourceID: UUID, now: Date = Date()) throws -> PhotoArrivalQueue {
        try Task.checkCancellation()
        try validateArrivalTime(now)
        return try arrivalQueueTransaction(write: true) {
            let source = try arrivalQueueSource(sourceID), saved = try readArrivalQueue(sourceID)
            var queue: PhotoArrivalQueue
            if let saved, saved.binding == PhotoArrivalSourceBinding(source) { queue = saved }
            else { queue = PhotoArrivalQueue(source: source, id: saved?.id ?? UUID()) }
            queue.pending = queue.pending.map { PhotoArrivalPending(relativePath: $0.relativePath, request: PhotoArrivalRequest(now: now)) }
            queue.catchUp = PhotoArrivalRequest(now: now)
            queue.rootChanged = false
            try saveArrivalQueue(queue, existing: saved != nil)
            return queue
        }
    }

    /// `nil` path settles catch-up. Stale generations are harmless, including a new event during import.
    /// Complete only after work succeeded/was explicitly reviewed; defer/error/cancel must retain/retry it.
    @discardableResult public func settlePhotoArrival(sourceID: UUID, relativePath: String?, generation: UUID,
        retry: Bool, now: Date = Date()) throws -> Bool {
        try Task.checkCancellation()
        try validateArrivalTime(now)
        if let relativePath { try validateArrivalPath(relativePath) }
        return try arrivalQueueTransaction(write: true) {
            let source = try arrivalQueueSource(sourceID)
            guard var queue = try readArrivalQueue(sourceID) else { return false }
            try validateArrivalBinding(queue, source: source)
            guard retry || !queue.rootChanged else { return false }
            if let relativePath {
                guard let index = queue.pending.firstIndex(where: { $0.relativePath == relativePath && $0.request.generation == generation }) else { return false }
                if retry { queue.pending[index].request.deferRetry(now: now) }
                else { queue.pending.remove(at: index) }
            } else {
                guard queue.catchUp?.generation == generation else { return false }
                if retry { queue.catchUp?.deferRetry(now: now) }
                else { queue.catchUp = nil }
            }
            try saveArrivalQueue(queue, existing: true)
            return true
        }
    }

    func arrivalQueueSource(_ id: UUID) throws -> SourceRecord {
        guard let source = try database.source(id: id) else { throw LibraryError.unavailable(String(localized: "등록된 사진 폴더")) }
        return source
    }
    func readArrivalQueue(_ sourceID: UUID) throws -> PhotoArrivalQueue? {
        let matches = try database.entities("photoArrivalQueue", as: PhotoArrivalQueue.self).filter { $0.sourceID == sourceID }
        guard matches.count <= 1 else { throw LibraryError.invalidLibrary(String(localized: "사진 대기 목록이 중복되어 자동 처리를 멈췄습니다.")) }
        guard let queue = matches.first else { return nil }
        guard queue.pending.count <= 512, Set(queue.pending.map(\.relativePath)).count == queue.pending.count,
              queue.pending.allSatisfy({ $0.request.isValid }), queue.catchUp?.isValid != false else {
            throw LibraryError.invalidLibrary(String(localized: "사진 대기 목록을 읽지 못했습니다. 자동 처리를 멈췄습니다."))
        }
        for pending in queue.pending { try validateArrivalPath(pending.relativePath) }
        return queue
    }
    func saveArrivalQueue(_ queue: PhotoArrivalQueue, existing: Bool) throws {
        if existing {
            try database.execute("UPDATE entities SET payload=? WHERE id=? AND kind=?", [
                .data(try JSONEncoder().encode(queue)), .text(queue.id.uuidString), .text("photoArrivalQueue")])
        } else { try database.insert(queue, id: queue.id, kind: "photoArrivalQueue") }
    }
    func validateArrivalBinding(_ queue: PhotoArrivalQueue?, source: SourceRecord) throws {
        guard queue == nil || queue?.binding == PhotoArrivalSourceBinding(source) else {
            throw LibraryError.sourceRelink(String(localized: "사진 폴더 연결이 달라져 이전 대기 목록의 자동 처리를 멈췄습니다. 현재 폴더를 확인한 뒤 자동 추가를 다시 켜세요."))
        }
    }
    func validateArrivalPath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, path.utf8.count <= 4096, !path.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LibraryError.unsafePath(String(localized: "유효한 사진 폴더 내부의 상대 경로가 필요합니다."))
        }
    }
    private func validateArrivalTime(_ now: Date) throws {
        guard now.timeIntervalSince1970.isFinite, now.addingTimeInterval(3600).timeIntervalSince1970.isFinite else {
            throw LibraryError.unsafePath(String(localized: "사진 대기 시각이 올바르지 않습니다."))
        }
    }
    func arrivalQueueTransaction<T>(write: Bool, _ operation: () throws -> T) throws -> T {
        try database.execute(write ? "BEGIN IMMEDIATE" : "BEGIN DEFERRED")
        do { let value = try operation(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}
