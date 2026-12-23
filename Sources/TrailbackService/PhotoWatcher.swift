import Foundation
import JourneyCore

/// 새 사진 자동 추가 for trailbackd (the Mac's `PhotoWatchCoordinator`, without FSEvents): while the app runs, each
/// approved photo folder is looked at again every few seconds; the files that are new or changed go into the library's
/// durable arrival queue, and the queue is read the Mac's way (a quiet wait, then at most 8 files or one catch-up).
/// Nothing is imported before the owner turned the folder on, and a foreground job always goes first.
actor PhotoWatcher {
    private struct Stamp: Equatable, Sendable { let size: Int64; let modified: Double }
    private struct Entry {
        let root: URL
        var stamps: [String: Stamp]?
        var quiet = PhotoArrivalQuietGate()
        var status = PhotoWatchStatus()
        var nextScan = ContinuousClock.Instant.now
        var recovered = false
        var report: ImportReport?
        var signal: FolderEventSignal?
        var lastFullScan = ContinuousClock.Instant.now
        /// The arrival queue is read when something may be in it (a new look found files, work ran, a catch-up was asked), not every tick.
        var queueDirty = true
    }

    private let session: LibrarySession
    private let isBusy: @Sendable () async -> Bool
    private let arrived: @Sendable (UUID, ImportReport) async -> Void
    private let changed: @Sendable (UUID, PhotoWatchStatus) -> Void
    private let scanInterval: Duration
    private var entries: [UUID: Entry] = [:]
    private var ticker: Task<Void, Never>?
    private var pass: Task<Void, Never>?

    init(session: LibrarySession, scanInterval: Duration = .seconds(10), isBusy: @escaping @Sendable () async -> Bool,
         arrived: @escaping @Sendable (UUID, ImportReport) async -> Void, changed: @escaping @Sendable (UUID, PhotoWatchStatus) -> Void) {
        self.session = session; self.scanInterval = scanInterval; self.isBusy = isBusy; self.arrived = arrived; self.changed = changed
    }

    func status(_ id: UUID) -> PhotoWatchStatus { entries[id]?.status ?? PhotoWatchStatus() }
    var watching: Set<UUID> { Set(entries.keys) }

    /// Turns a folder on: its own root, never one inside the library.
    func enable(_ sourceID: UUID, root: URL) throws {
        let folder = root.standardizedFileURL.resolvingSymlinksInPath(), archive = session.url.standardizedFileURL.resolvingSymlinksInPath()
        guard !SafePath.isSameOrInside(folder, of: archive) else {
            throw ServiceError.invalidParams(String(localized: "보관함 내부는 자동 추가할 사진 폴더로 선택할 수 없습니다."))
        }
        entries[sourceID] = Entry(root: folder)
        publish(sourceID, .starting, String(localized: "자동 추가할 폴더를 확인하는 중입니다."))
        if ticker == nil {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.tick()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
    }

    func disable(_ sourceID: UUID) {
        entries[sourceID] = nil
        changed(sourceID, PhotoWatchStatus())
        if entries.isEmpty { stop() }
    }

    func stop() { ticker?.cancel(); ticker = nil; pass?.cancel(); pass = nil; entries = [:] }

    /// A foreground job began: the pass in flight gives way (its queue is kept and read again later).
    func foregroundStarted() { pass?.cancel() }

    func report(_ id: UUID) -> ImportReport? { entries[id]?.report }

    private func publish(_ id: UUID, _ phase: PhotoWatchStatus.Phase, _ message: String) {
        guard var entry = entries[id] else { return }
        entry.status.phase = phase; entry.status.message = message
        update(id, entry)
    }
    private func update(_ id: UUID, _ entry: Entry) {
        let before = entries[id]?.status
        entries[id] = entry
        if before != entry.status { changed(id, entry.status) }
    }

    private func tick() async {
        if await isBusy() { pass?.cancel(); return }
        guard pass == nil else { return }
        for id in Array(entries.keys) {
            guard let entry = entries[id], entry.nextScan <= .now || !entry.recovered || entry.status.pending > 0 else { continue }
            do {
                if !entry.recovered {
                    // As the Mac does on start and on wake: a full catch-up is asked for.
                    _ = try await session.preparePhotoArrivalRecovery(sourceID: id)
                    guard var next = entries[id] else { continue }
                    next.recovered = true
                    update(id, next)
                    publish(id, .waiting, String(localized: "파일 쓰기가 안정되면 폴더를 확인합니다."))
                }
                try await look(id)
                guard var current = entries[id], current.queueDirty || current.status.pending > 0 else { continue }
                guard let queue = try await session.photoArrivalQueue(sourceID: id) else { continue }
                current.queueDirty = queue.catchUp != nil || !queue.pending.isEmpty
                let work = current.quiet.ready(in: queue)
                current.status.pending = queue.pending.count
                current.status.phase = .waiting
                current.status.message = queue.catchUp != nil ? String(localized: "사진 폴더를 다시 확인할 준비를 하고 있습니다.")
                    : queue.pending.isEmpty ? String(localized: "새 파일을 기다리고 있습니다.")
                    : String(localized: "파일 \(String(describing: queue.pending.count))개의 쓰기가 안정되길 기다립니다.")
                update(id, current)
                guard let work else { continue }
                run(work, sourceID: id, root: current.root)
                return
            } catch is CancellationError { return }
            catch {
                guard var current = entries[id] else { continue }
                current.nextScan = .now.advanced(by: .seconds(30)); current.recovered = false; current.stamps = nil; current.signal = nil
                current.status.phase = .needsFolder
                current.status.message = String(localized: "보관함과 사진 폴더의 연결을 확인하세요. \(String(describing: OwnerErrorText(error).message))")
                update(id, current)
            }
        }
    }

    /// The folder looked at again: files new or changed since the last look are queued (the first look only remembers).
    private func look(_ id: UUID) async throws {
        guard var entry = entries[id], entry.nextScan <= .now else { return }
        let root = entry.root
        // Where the system tells of changes (inotify), the folder is walked when it did, and once in a while anyway
        // (as the Mac's recovery pass does) so a missed event never leaves a photo out for long.
        if entry.stamps == nil { entry.signal = FolderEventSignal.make(root: root); entry.lastFullScan = .now }
        if let signal = entry.signal, entry.stamps != nil {
            if !signal.takeChanged(), entry.lastFullScan.duration(to: .now) < .seconds(300) {
                entry.nextScan = .now.advanced(by: .seconds(1))
                update(id, entry)
                return
            }
            entry.lastFullScan = .now
        }
        let found = try await Task.detached(priority: .utility) { try Self.scan(root) }.value
        entry.nextScan = .now.advanced(by: scanInterval)
        let known = entry.stamps
        entry.stamps = found
        update(id, entry)
        guard let known else { return }
        let changedPaths = found.filter { known[$0.key] != $0.value }.map(\.key).sorted()
        guard !changedPaths.isEmpty else { return }
        _ = try await session.enqueuePhotoArrivals(sourceID: id, relativePaths: Array(changedPaths.prefix(512)), requiresRescan: changedPaths.count > 512)
        if var marked = entries[id] { marked.queueDirty = true; entries[id] = marked }
    }

    private func run(_ work: PhotoArrivalWork, sourceID id: UUID, root: URL) {
        publish(id, .reading, String(localized: "새 사진을 확인하고 있습니다."))
        let session = self.session
        pass = Task { [weak self] in
            do {
                let report = try await session.processPhotoArrivalWork(work, approvedRoot: root) { [weak self] progress in
                    await self?.reading(id, progress)
                }
                await self?.finished(id, report)
            } catch is CancellationError { await self?.finished(id, nil) }
            catch { await self?.failed(id, error) }
        }
    }

    private func reading(_ id: UUID, _ progress: PhotoImportProgress) {
        publish(id, .reading, PhotoImportText.progress(progress).activity)
    }

    private func finished(_ id: UUID, _ report: ImportReport?) async {
        pass = nil
        guard var entry = entries[id] else { return }
        entry.status.phase = .waiting
        entry.queueDirty = true
        if let report {
            entry.report = report
            entry.status.added += report.imported; entry.status.hasReport = true
            entry.status.result = PhotoImportText.summary(report)
        }
        update(id, entry)
        if let report, report.imported > 0 { await arrived(id, report) }
    }

    private func failed(_ id: UUID, _ error: Error) {
        pass = nil
        guard var entry = entries[id] else { return }
        entry.nextScan = .now.advanced(by: .seconds(30)); entry.recovered = false; entry.stamps = nil; entry.signal = nil
        entry.status.phase = .needsFolder
        entry.status.message = String(localized: "사진 추가를 마치지 못했습니다. 대기 기록을 유지합니다. 보관함과 사진 폴더 연결을 확인하세요. \(String(describing: OwnerErrorText(error).message))")
        update(id, entry)
    }

    /// Every ordinary file under the folder with its size and time, names the library or the system hides left out.
    private static func scan(_ root: URL) throws -> [String: Stamp] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard FileManager.default.isReadableFile(atPath: root.path),
              let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            throw LibraryError.unavailable(String(localized: "자동 추가할 사진 폴더"))
        }
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var stamps: [String: Stamp] = [:]
        for case let url as URL in walker {
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: Set(keys))
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            if parts.contains(where: { AppIdentity.isLibraryName($0) }) { walker.skipDescendants(); continue }
            // A network share can answer no resource values at all; the file's own attributes decide then.
            var size = values?.fileSize.map(Int64.init)
            var modified = values?.contentModificationDate
            var regular = values?.isRegularFile
            if regular == nil || size == nil || modified == nil, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
                if regular == nil { regular = (attributes[.type] as? FileAttributeType) == .typeRegular }
                if size == nil { size = (attributes[.size] as? NSNumber)?.int64Value }
                if modified == nil { modified = attributes[.modificationDate] as? Date }
            }
            guard regular == true, values?.isSymbolicLink != true,
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
            stamps[relative] = Stamp(size: size ?? 0, modified: modified?.timeIntervalSince1970 ?? 0)
            if stamps.count >= 200_000 { break }
        }
        return stamps
    }
}
