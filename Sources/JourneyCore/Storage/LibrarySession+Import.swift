import Foundation
#if os(Windows) && canImport(CVolumeID)
import CVolumeID
#endif

extension LibrarySession {
    public func reference(folder: URL, minimumAge: TimeInterval = 15, progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport {
        try await reference(folder: folder, minimumAge: minimumAge, progress: progress, now: { Date() })
    }

    /// `reference`, with the time a file's age is counted from given by the caller: the app reads the
    /// clock at each file, a test gives one fixed moment so a slow machine cannot change which files count as young.
    func reference(folder: URL, minimumAge: TimeInterval, progress: (@Sendable (PhotoImportProgress) async -> Void)?, now: @escaping @Sendable () -> Date) async throws -> ImportReport {
        let canonical = Self.usableFolder(folder)
        let access = ScopedAccess(canonical)
        defer { withExtendedLifetime(access) {} }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: canonical.path) else { throw LibraryError.unavailable(canonical.path) }
        guard !SafePath.isSameOrInside(canonical, of: url) else { throw LibraryError.unsafePath(String(localized: "보관함 폴더나 그 안의 폴더는 사진 폴더로 등록할 수 없습니다.")) }
        let volume = ScopedAccess.volumeID(canonical)
        let existingSources = try database.sources()
        // Resolved bookmarks prevent duplicate sources when a folder is renamed.
        var existing: SourceRecord?
        for source in existingSources {
            if source.originalPath == canonical.path {
                guard source.volumeID == nil || source.volumeID == volume else {
                    throw LibraryError.unavailable(String(localized: "원래 사진 폴더 경로에 다른 드라이브가 연결되어 있습니다"))
                }
                existing = source
                break
            }
            if let lease = try resolve(source), lease.url.standardizedFileURL.resolvingSymlinksInPath() == canonical {
                existing = source
                break
            }
        }
        let source = try existing ?? SourceRecord(
            id: UUID(), name: canonical.lastPathComponent, originalPath: canonical.path,
            bookmark: ScopedAccess.bookmark(canonical, readOnly: true),
            libraryRelativePath: volume != nil && volume == ScopedAccess.volumeID(url) ? SafePath.relativeLocation(of: canonical, from: url) : nil,
            volumeID: volume
        )
        try database.save(source)
        return try await scan(source: source, root: canonical, minimumAge: minimumAge, progress: progress, now: now)
    }

    /// The folder as the library keeps it: symlinks resolved. Where resolving gives a path that cannot be read again (on Windows a
    /// network share `\\host\share\…`, a drive's root), the folder as it was given stands: the first spelling that opens wins.
    static func usableFolder(_ folder: URL) -> URL {
        let spellings = [folder.standardizedFileURL.resolvingSymlinksInPath(), folder.standardizedFileURL, folder]
        for spelling in spellings {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: spelling.path, isDirectory: &isDirectory), isDirectory.boolValue,
               FileManager.default.isReadableFile(atPath: spelling.path) { return spelling }
        }
        return spellings[0]
    }

    #if os(Windows)
    static func walkShare(_ root: URL, candidates: inout [URL], files: inout Int, unsupported: inout Int) {
        var pending = [root]
        let manager = FileManager.default
        while let folder = pending.popLast() {
            let native = folder.path.replacingOccurrences(of: "/", with: "\\")
            guard let names = try? manager.contentsOfDirectory(atPath: native) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") && !AppIdentity.isLibraryName(name) {
                let child = folder.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: child.path.replacingOccurrences(of: "/", with: "\\"), isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue { pending.append(child); continue }
                files += 1
                if PhotoDecoder.supportedExtensions.contains(child.pathExtension.lowercased()) { candidates.append(child) } else { unsupported += 1 }
            }
        }
    }
    #endif

    /// Whether a scanned item is a plain file. Where the system gives no answer for it (a network share on Windows), the file's own
    /// existence and kind decide.
    /// Whether a scanned entry is a plain file or a link. On Linux one lstat answers both; Foundation's resource values
    /// make several system calls, with lookups of the owner's name, for each of a folder's thousands of files.
    struct FileKind { var isRegularFile: Bool?; var isSymbolicLink: Bool? }
    static func fileKind(_ candidate: URL) -> FileKind? {
        #if os(Linux)
        var info = stat()
        if lstat(candidate.path, &info) == 0 {
            return FileKind(isRegularFile: (info.st_mode & S_IFMT) == S_IFREG, isSymbolicLink: (info.st_mode & S_IFMT) == S_IFLNK)
        }
        #endif
        #if os(Windows) && canImport(CVolumeID)
        // One attribute read without opening the file: Foundation's resource values open every file, and each open is scanned by Defender.
        // A reparse point (link or cloud placeholder) still goes the long way.
        let attributes = cvolumeid_file_attributes(candidate.path.replacingOccurrences(of: "/", with: "\\"))
        if attributes >= 0, attributes & 0x400 == 0 {
            return FileKind(isRegularFile: attributes & 0x10 == 0, isSymbolicLink: false)
        }
        #endif
        guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return nil }
        return FileKind(isRegularFile: values.isRegularFile, isSymbolicLink: values.isSymbolicLink)
    }

    static func isRegularFile(_ candidate: URL, values: FileKind?) -> Bool {
        if let regular = values?.isRegularFile { return regular }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// `TRAILBACK_TRACE_SCAN=1` writes what a folder scan found to standard error (for a folder that shows no photos).
    static func traceScan(_ message: @autoclosure () -> String) {
        guard ProcessInfo.processInfo.environment["TRAILBACK_TRACE_SCAN"] != nil else { return }
        FileHandle.standardError.write(Data((message() + "\n").utf8))
    }

    public func rescan(sourceID: UUID, minimumAge: TimeInterval = 15, progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport {
        guard let source = try database.sources().first(where: { $0.id == sourceID }),
              let access = try resolve(source) else { throw LibraryError.unavailable(String(localized: "등록된 사진 폴더")) }
        defer { withExtendedLifetime(access) {} }
        return try await scan(source: source, root: access.url, minimumAge: minimumAge, progress: progress)
    }

    func scan(source: SourceRecord, root: URL, minimumAge: TimeInterval, progress: (@Sendable (PhotoImportProgress) async -> Void)?, approvedRoot: URL? = nil, work: PhotoArrivalWork? = nil, accessValidation: PhotoArrivalAccessValidation? = nil, width: Int = RoutingTuning.workers, now: @escaping @Sendable () -> Date = { Date() }) async throws -> ImportReport {
        var report = ImportReport()
        var enumerationErrors: [String] = []
        #if os(Linux)
        let unreadable = UnreadableNames.count(under: root)
        if unreadable > 0 {
            report.issue(String(localized: "이름이 UTF-8 글자가 아니어서 읽지 못한 파일이나 폴더가 \(unreadable)개 있습니다. 이름을 고친 뒤 다시 확인하세요."))
        }
        #endif
        let scanBegan = Date()
        await progress?(.discovering(files: 0, photos: 0))
        try Task.checkCancellation()
        try accessValidation?.validate()
        if RoutingTuning.workers > 1, Self.splitFolderCount(root) >= 2,
           let split = try await scanInFolders(root: root, width: RoutingTuning.workers, progress: progress, accessValidation: accessValidation) {
            report.unsupported = split.unsupported
            enumerationErrors = split.errors
            await progress?(.discovering(files: split.files, photos: split.candidates.count))
            try Task.checkCancellation()
            let realErrors = enumerationErrors.filter { !WindowsFileGuard.isUnopenableIssue($0) }
            report.failed += realErrors.count
            report.unsupported += enumerationErrors.count - realErrors.count
            report.requiresRescan = !realErrors.isEmpty
            enumerationErrors.forEach { report.issue($0) }
            let discovered = Date()
            Self.traceScan("walk by folders: \(split.files) files in \(String(format: "%.2f", discovered.timeIntervalSince(scanBegan))) s")
            let result = try await ingestPhotos(source: source, root: root, candidates: split.candidates, minimumAge: minimumAge, initialReport: report, progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation, now: now)
            Self.traceScan("ingest: \(String(format: "%.2f", Date().timeIntervalSince(discovered))) s")
            return result
        }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
            enumerationErrors.append(WindowsFileGuard.walkIssue(url, error))
            return true
        }) else { throw LibraryError.unavailable(root.path) }
        var candidates: [URL] = []
        var discoveredFiles = 0
        while let candidate = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            try accessValidation?.validate()
            if candidate.standardizedFileURL == url.standardizedFileURL || AppIdentity.isLibraryName(candidate.lastPathComponent) || isDotHidden(candidate) {
                enumerator.skipDescendants(); continue
            }
            if FolderPackages.skipIfPackage(candidate, in: enumerator) { continue }
            let values = Self.fileKind(candidate)
            guard values?.isSymbolicLink != true, Self.isRegularFile(candidate, values: values) else { continue }
            discoveredFiles += 1
            if PhotoDecoder.supportedExtensions.contains(candidate.pathExtension.lowercased()) {
                candidates.append(candidate)
            } else {
                report.unsupported += 1
            }
            if discoveredFiles.isMultiple(of: 128) {
                await progress?(.discovering(files: discoveredFiles, photos: candidates.count))
                await Task.yield()
            }
        }
        #if os(Windows)
        // A network share (`//server/share/…`) the enumerator finds nothing in: walk it by hand, with the path in Windows' own spelling.
        if discoveredFiles == 0, enumerationErrors.isEmpty, root.path.hasPrefix("//") {
            Self.walkShare(root, candidates: &candidates, files: &discoveredFiles, unsupported: &report.unsupported)
        }
        #endif
        Self.traceScan("scan \(root.path): \(discoveredFiles) files, \(candidates.count) photos, first \(candidates.first?.path ?? "-")")
        await progress?(.discovering(files: discoveredFiles, photos: candidates.count))
        try Task.checkCancellation()
        let realErrors = enumerationErrors.filter { !WindowsFileGuard.isUnopenableIssue($0) }
        report.failed += realErrors.count
        report.unsupported += enumerationErrors.count - realErrors.count
        report.requiresRescan = !realErrors.isEmpty
        enumerationErrors.forEach { report.issue($0) }
        let discovered = Date()
        Self.traceScan("walk: \(discoveredFiles) files in \(String(format: "%.2f", discovered.timeIntervalSince(scanBegan))) s")
        let result = try await ingestPhotos(source: source, root: root, candidates: candidates, minimumAge: minimumAge, initialReport: report, progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation, width: width, now: now)
        Self.traceScan("ingest: \(String(format: "%.2f", Date().timeIntervalSince(discovered))) s")
        return result
    }

    /// What the folder walk meets, in the walk's order: a regular file (a photo or not), an error the
    /// enumerator reported, or the place of a top-level folder that is walked on its own.
    enum ScanEvent: Equatable, Sendable {
        case file(URL, supported: Bool)
        case error(String)
        case folder(Int)
    }

    /// How many top-level folders of `root` the walk would go into (not hidden, not links, not packages),
    /// counted up to `enough` and among the first `looked` entries only, so a flat folder of many photos
    /// is not listed twice before its one walk.
    static func splitFolderCount(_ root: URL, enough: Int = 2, looked: Int = 256) -> Int {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return 0 }
        var count = 0, seen = 0
        while count < enough, seen < looked, let entry = entries.nextObject() as? URL {
            seen += 1
            if isDotHidden(entry) { continue }
            let values = try? entry.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true, values?.isSymbolicLink != true, !FolderPackages.isPackage(entry, isDirectory: true, reported: values?.isPackage) { count += 1 }
        }
        return count
    }

    /// The walk of `folder` the way the one-at-a-time scan walks it: the access is checked and the task's
    /// cancellation looked at before every entry, and the library or a library package is not gone into.
    /// With `splitting`, each top-level folder is not gone into but marked by its place, to be walked on
    /// its own; walking it from its own root gives the same entries and errors in the same order.
    /// Nil when the enumerator cannot be made (the one-at-a-time scan then runs instead).
    static func scanEvents(_ folder: URL, library: URL, splitting: Bool, cancel: CancelFlag?,
                           accessValidation: PhotoArrivalAccessValidation?) throws -> (events: [ScanEvent], folders: [URL])? {
        var events: [ScanEvent] = [], folders: [URL] = []
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
            events.append(.error(WindowsFileGuard.walkIssue(url, error)))
            return true
        }) else { return nil }
        let library = library.standardizedFileURL
        while let candidate = enumerator.nextObject() as? URL {
            if Task.isCancelled || cancel?.isSet == true { throw CancellationError() }
            try accessValidation?.validate()
            if candidate.standardizedFileURL == library || AppIdentity.isLibraryName(candidate.lastPathComponent) || isDotHidden(candidate) {
                enumerator.skipDescendants(); continue
            }
            if FolderPackages.skipIfPackage(candidate, in: enumerator) { continue }
            if splitting, enumerator.level == 1,
               let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
               values.isDirectory == true, values.isSymbolicLink != true, !FolderPackages.isPackage(candidate, isDirectory: true, reported: values.isPackage) {
                enumerator.skipDescendants()
                events.append(.folder(folders.count)); folders.append(candidate)
                continue
            }
            let values = Self.fileKind(candidate)
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            events.append(.file(candidate, supported: PhotoDecoder.supportedExtensions.contains(candidate.pathExtension.lowercased())))
        }
        return (events, folders)
    }

    /// The folder walk with each top-level folder walked on its own, `width` at a time side by side, put
    /// back in the walk's order. Nil when an enumerator could not be made.
    static func splitScanEvents(_ root: URL, library: URL, width: Int, accessValidation: PhotoArrivalAccessValidation?) throws -> [ScanEvent]? {
        guard let top = try scanEvents(root, library: library, splitting: true, cancel: nil, accessValidation: accessValidation) else { return nil }
        let cancel = CancelFlag()
        let inside = try ParallelWork.orderedMap(top.folders, width: width, cancel: cancel) { folder in
            try scanEvents(folder, library: library, splitting: false, cancel: cancel, accessValidation: accessValidation)?.events
        }
        var events: [ScanEvent] = []
        for event in top.events {
            guard case .folder(let index) = event else { events.append(event); continue }
            guard let found = inside[index] else { return nil }
            events.append(contentsOf: found)
        }
        return events
    }

    /// The scan's discovery with the top-level folders of `root` walked side by side, `width` folders at a
    /// time; this session counts what they found in the walk's order and reports progress as the
    /// one-at-a-time walk does. Nil when an enumerator could not be made: the one-at-a-time walk runs then.
    func scanInFolders(root: URL, width: Int, progress: (@Sendable (PhotoImportProgress) async -> Void)?,
                       accessValidation: PhotoArrivalAccessValidation?) async throws -> (candidates: [URL], files: Int, unsupported: Int, errors: [String])? {
        let library = url
        guard let top = try Self.scanEvents(root, library: library, splitting: true, cancel: nil, accessValidation: accessValidation) else { return nil }
        var inside: [[ScanEvent]?] = []
        var candidates: [URL] = [], files = 0, unsupported = 0, errors: [String] = []
        var walked: [ScanEvent] = []
        for event in top.events {
            var run = [event]
            if case .folder(let index) = event {
                if index >= inside.count {
                    let next = Array(top.folders[index..<min(index + width, top.folders.count)])
                    // The helpers walk whole folders: the task's cancellation reaches them through the flag
                    // at once, so they stop at their next entry as the one walk would.
                    let cancel = CancelFlag()
                    inside += try await withTaskCancellationHandler {
                        try ParallelWork.orderedMap(next, width: width, cancel: cancel) { folder in
                            try Self.scanEvents(folder, library: library, splitting: false, cancel: cancel, accessValidation: accessValidation)?.events
                        }
                    } onCancel: { cancel.set() }
                }
                guard let found = inside[index] else { return nil }
                run = found
                inside[index] = []
            }
            for event in run {
                try Task.checkCancellation()
                if RoutingTuning.verifies { walked.append(event) }
                switch event {
                case .error(let message): errors.append(message)
                case .folder: break
                case .file(let file, let supported):
                    files += 1
                    if supported { candidates.append(file) } else { unsupported += 1 }
                    if files.isMultiple(of: 128) {
                        await progress?(.discovering(files: files, photos: candidates.count))
                        await Task.yield()
                    }
                }
            }
        }
        ParallelWork.checkFileLooks(walked, "photo folder walked by top-level folders differs from one walk", same: ==,
            serial: { (try? Self.scanEvents(root, library: library, splitting: false, cancel: nil, accessValidation: nil)?.events) ?? [] },
            parallel: { try? Self.splitScanEvents(root, library: library, width: width, accessValidation: nil) })
        return (candidates, files, unsupported, errors)
    }

    /// Shared ingestion keeps full scans and bounded arrivals under identical original-file guards.
    /// `width` 1 reads, decides and saves one file at a time with no read-ahead; wider, decodes and hashes
    /// are read ahead on up to that many threads, and each stretch of eight files between two waits has its
    /// safe paths and fingerprints looked up side by side right after the wait. Each record is read at the
    /// file's own turn. `now` is read at each file to tell its age; only a test gives anything but the clock.
    /// Times a step of the import loop for `TRAILBACK_IMPORT_TRACE` off the Mac; on the Mac it just runs the step.
    @inline(__always) static func timed<T>(_ stage: Int, _ body: () throws -> T) rethrows -> T {
        #if canImport(Darwin)
        return try body()
        #else
        return try ImportStageTrace.time(stage, body)
        #endif
    }

    func ingestPhotos(source: SourceRecord, root: URL, candidates: [URL], minimumAge: TimeInterval, initialReport: ImportReport,
        progress: (@Sendable (PhotoImportProgress) async -> Void)?, approvedRoot: URL? = nil, work: PhotoArrivalWork? = nil, accessValidation: PhotoArrivalAccessValidation? = nil,
        width: Int = RoutingTuning.workers, now: @escaping @Sendable () -> Date = { Date() }) async throws -> ImportReport {
        var report = initialReport
        let base = SafePath.prefix(of: root)
        // Placeholders and names Windows cannot open are left out before anything reads them: a read would
        // start a download. They stay in the report as postponed, so a later rescan takes them once they are here.
        var candidates = candidates
        #if os(Windows)
        candidates = candidates.filter { file in
            guard let skip = WindowsFileGuard.skip(file) else { return true }
            let relative = SafePath.relative(of: file, under: root) ?? file.lastPathComponent
            switch skip {
            case .cloudPlaceholder:
                report.deferred += 1
                report.retry(relative, reason: .deferred)
                report.issue(String(localized: "\(relative): 클라우드에만 있는 파일이라 건너뛰었습니다. 기기에 내려받은 뒤 다시 확인하세요."))
            case .unopenableName:
                report.unsupported += 1
                report.issue(String(localized: "\(relative): Windows에서 열 수 없는 이름이라 건너뛰었습니다."))
            }
            return false
        }
        #endif
        let total = candidates.count
        if let work { try validatePhotoArrivalWork(work) }
        var observed: [String: FileFingerprint] = [:]
        if let approvedRoot {
            observed = try await observePhotoArrivalFiles(sourceID: source.id, root: root, candidates: candidates,
                approvedRoot: approvedRoot, progress: progress, accessValidation: accessValidation)
        }
        let ordered = candidates.sorted(by: { $0.path < $1.path })
        // Decoding and hashing are read ahead a slice at a time on every core; the loop below still
        // decides, checks and saves one file at a time in order, and only uses a read-ahead value
        // for the very file state it reads itself.
        let slice = max(8, (width * 2 + 7) / 8 * 8)
        var ahead: [IngestAhead?] = []
        // The next slice is read on helper threads while this one is decided and saved here, so the two
        // overlap; at most two slices are held at once. The helpers only read the original files, never
        // the library, and are stopped and waited for on every way out, while the folder's access lasts.
        var pending: IngestReadAhead?
        defer { pending?.stop() }
        // The eight files after a wait are looked up side by side once nothing more can come in before
        // them. A look stands for its file only while every file before it in the stretch went its quick
        // way (skipped, deferred, changed or failed) with no decode, hash or save; from the first file
        // that does slow work on, the stretch reads each file at its own turn as before.
        var looks: [IngestLook?] = []
        var looksHold = false
        // The saves between two suspension points commit together: one sync for eight photos, not one
        // each. Nothing else can write in between, and a failed save still fails only its own row.
        var saving = false
        // Off the Mac the reading threads also write each new photo's thumbnail (see `IngestAhead.thumbnailID`). The loop keeps
        // the ones whose photo it saves and removes the rest when it ends, so a deferred or changed file leaves nothing behind.
        var earlyThumbnails: URL?
        var writtenEarly: Set<UUID> = [], keptEarly: Set<UUID> = []
        #if !canImport(Darwin)
        let thumbnailsFolder = url.appendingPathComponent("Thumbnails")
        if (try? FileManager.default.createDirectory(at: thumbnailsFolder, withIntermediateDirectories: true)) != nil { earlyThumbnails = thumbnailsFolder }
        // A run that was killed between two commits leaves the previews it wrote ahead for photos that were never saved; they are
        // taken away here, before this run writes its own (the Mac writes a preview only with its photo, so it has none).
        if earlyThumbnails != nil, let sources = try? database.sources() {
            var known = Set<UUID>(); var complete = true
            for source in sources { if let ids = try? database.photoIDs(sourceID: source.id) { known.formUnion(ids) } else { complete = false } }
            if complete, let names = try? FileManager.default.contentsOfDirectory(atPath: thumbnailsFolder.path) {
                for name in names where name.hasSuffix(".jpg") {
                    if let id = UUID(uuidString: String(name.dropLast(4))), !known.contains(id) { try? FileManager.default.removeItem(at: thumbnailsFolder.appendingPathComponent(name)) }
                }
            }
        }
        defer { for id in writtenEarly.subtracting(keptEarly) { try? FileManager.default.removeItem(at: thumbnailURL(id)) } }
        #endif
        // Off the Mac a commit waits for the disk about as long as it takes to read and decode a dozen photos (a Windows or a
        // network disk more), so many photos commit together there (512 photos: each commit rewrites the pages its photos touch, a 20,000-photo import wrote 15 times the final library at 32 and a sixth of that at 512; a call that has waited 0.1 s still gets in at the next eighth photo (see ImportYield)); the Mac keeps its eight. The progress report, the check of
        // the folder's link and the pause for other work come at the same boundary.
        #if canImport(Darwin)
        let group = 8
        #else
        // TRAILBACK_IMPORT_GROUP sets it for measuring (the Mac's own group of eight can be tried on another system).
        let group = Int(ProcessInfo.processInfo.environment["TRAILBACK_IMPORT_GROUP"] ?? "").flatMap { $0 > 0 ? $0 : nil } ?? 512
        // Pages of a group's saves stay in memory until its commit (the connection's 64 MB, see `Database.init`): past the default
        // 2 MB of cache SQLite would write them out early and take the lock that stops other readers (the screen's own reads) for
        // the rest of the group.
        // A commit in the default journal mode writes the journal, flushes it, writes the library, flushes it and deletes the
        // journal; where a flush reaches the disk (Windows) and every file made is looked at (Defender) that is most of the wait
        // of a call that has to come in at a commit. For the import only, the log mode commits with one write and one flush.
        // A library switched back at the end leaves no log file behind; one left by a killed import is read back by the next open.
        // If another connection holds the library the switch is refused and the mode stays as it was.
        let logMode = ProcessInfo.processInfo.environment["TRAILBACK_IMPORT_WAL"] != "0"
            && ImportLogMode.allowed(forLibrary: url)
            && (try? database.scalar("PRAGMA journal_mode=WAL")) == "wal"
        if logMode { try? database.execute("PRAGMA synchronous=NORMAL") }
        defer {
            if logMode {
                try? database.execute("PRAGMA synchronous=FULL")
                // Fold the log into the library first; if another connection keeps the switch from going through, the
                // library stays in log mode and the next import's switch (or its checkpoint) tries again.
                _ = try? database.scalar("PRAGMA wal_checkpoint(TRUNCATE)")
                _ = try? database.scalar("PRAGMA journal_mode=DELETE")
            }
        }
        #endif
        defer { if saving, (try? database.execute("COMMIT")) == nil { try? database.execute("ROLLBACK") } }
        var lastEarlyCommit = Date.distantPast
        // A group on slow media (12 MP files over a network or 9p drive) can take minutes; a group open that long holds the write
        // lock, and its commit then waits behind any reader past the 5 s busy timeout ("database is locked"). Never longer than this.
        var lastGroupStart = Date()
        // How often a waiting call or a long-open group is looked for: every eighth photo on the Mac; off the Mac every photo,
        // because on slow media (9p, a network share) eight photos can take twenty seconds. The cooldown keeps commits from piling up.
        #if canImport(Darwin)
        let earlyStep = 8
        #else
        let earlyStep = 1
        #endif
        // TRAILBACK_TRACE_IMPORT=1: every wait over 50 ms inside the import loop (the commit, the read-ahead wait, the longest a screen
        // call had waited when it got in) goes to standard error, to see which one makes a screen call late.
        let traceImport = ProcessInfo.processInfo.environment["TRAILBACK_TRACE_IMPORT"] != nil
        func traced<T>(_ what: String, _ body: () throws -> T) rethrows -> T {
            guard traceImport else { return try body() }
            let start = Date(); defer { let took = Date().timeIntervalSince(start); if took > 0.05 { FileHandle.standardError.write(Data("import-trace \(what) \(Int(took * 1000)) ms\n".utf8)) } }
            return try body()
        }
        func commitSaves() throws {
            guard saving else { return }
            saving = false
            // A failure SQLite answers by rolling the whole group back leaves no transaction to commit:
            // the photos counted as added were not kept, so the import must not say it went well.
            guard database.isInTransaction else { throw LibraryError.database(String(localized: "사진 정보를 저장하지 못했습니다. 다시 가져오세요.")) }
            do { try traced("commit") { try database.execute("COMMIT") } } catch { try? database.execute("ROLLBACK"); throw error }
        }
        func files(at start: Int) -> [URL] { Array(ordered[start..<min(start + slice, ordered.count)]) }
        func readAhead(startingAt start: Int) -> [IngestAhead?] {
            let files = files(at: start)
            guard let wants = readAheadWants(files, sourceID: source.id, base: base, width: width) else { return [] }
            return Self.readAhead(files, wants: wants, base: base, root: root, minimumAge: minimumAge, now: now, cancel: nil, thumbnails: earlyThumbnails)
        }
        func startReadAhead(startingAt start: Int) -> IngestReadAhead? {
            let files = files(at: start)
            guard let wants = readAheadWants(files, sourceID: source.id, base: base, width: width) else { return nil }
            return IngestReadAhead(files, wants: wants, base: base, root: root, minimumAge: minimumAge, now: now, thumbnails: earlyThumbnails)
        }
        for (index, file) in ordered.enumerated() {
            // Report before processing so every continue path advances, including unchanged/deferred files.
            // A call that has waited 0.1 s gets in at the next eighth photo, even in the middle of a large group.
            // Off the Mac a slice that is not read yet is waited for without holding the library: on slow media (9p, a share) the
            // wait is minutes, and a call from the screen would sit behind it. The group is committed first, and the checks of the
            // boundary run again after the wait, so nothing is decided on what a call in between could have changed.
            var forcedBoundary = false
            #if !canImport(Darwin)
            if index > 0, index.isMultiple(of: slice), let waiting = pending, !waiting.isFinished(within: 0.25) {
                try commitSaves()
                forcedBoundary = true
                while !waiting.isFinished {
                    try Task.checkCancellation()
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            #endif
            let boundary = forcedBoundary || index.isMultiple(of: group) || (saving && index.isMultiple(of: earlyStep) && Date().timeIntervalSince(lastGroupStart) > 3) || (saving && index.isMultiple(of: earlyStep) && ImportYield.longestWait > ImportYield.patience && Date().timeIntervalSince(lastEarlyCommit) > ImportYield.cooldown)
            if boundary {
                if !index.isMultiple(of: group) { lastEarlyCommit = Date() }
                lastGroupStart = Date()
                if traceImport, ImportYield.longestWait > 0.05 { FileHandle.standardError.write(Data(String(format: "import-trace call waited %.0f ms at photo %d\n", ImportYield.longestWait * 1000, index).utf8)) }
                try commitSaves()
                await progress?(.reading(completed: index, total: total))
                await Task.yield()
                guard let current = try database.source(id: source.id), current.originalPath == source.originalPath,
                      current.volumeID == source.volumeID, current.libraryRelativePath == source.libraryRelativePath else {
                    throw LibraryError.sourceRelink(String(localized: "처리 중 사진 폴더의 연결이 바뀌었습니다. 현재 연결된 폴더에서 새 사진을 다시 확인하세요."))
                }
                if let approvedRoot { try validatePhotoArrivalRoot(sourceID: source.id, root: root, approvedRoot: approvedRoot, accessValidation: accessValidation) }
                if let work { try validatePhotoArrivalWork(work) }
            }
            if boundary, !database.isInTransaction {
                saving = (try? database.execute("BEGIN IMMEDIATE")) != nil
            }
            if index.isMultiple(of: slice) {
                // Waited for here, not awaited: nothing else may enter between the checks above and the saves.
                // After the first slice, the boundary before already decided this one: no helper means no hints.
                let readAheadStart = Date()
                ahead = index == 0 ? readAhead(startingAt: 0) : (pending?.wait() ?? [])
                if traceImport, Date().timeIntervalSince(readAheadStart) > 0.05 { FileHandle.standardError.write(Data("import-trace read-ahead wait \(Int(Date().timeIntervalSince(readAheadStart) * 1000)) ms\n".utf8)) }
                for case let slot? in ahead { if let id = slot.thumbnailID { writtenEarly.insert(id) } }
                pending = index + slice < ordered.count ? startReadAhead(startingAt: index + slice) : nil
            }
            let early = ahead.indices.contains(index % slice) ? ahead[index % slice] : nil
            try Task.checkCancellation()
            try accessValidation?.validate()
            if width > 1, index.isMultiple(of: 8) {
                looks = Self.look(Array(ordered[index..<min(index + 8, ordered.count)]), base: base, root: root, width: width)
                looksHold = true
            }
            let look = looksHold && looks.indices.contains(index % 8) ? looks[index % 8] : nil
            var retryPath: String?
            do {
                // Validate the received path before following links; otherwise a swapped link can adopt its target's identity.
                let normalizedFile = file.standardizedFileURL
                guard let relative = SafePath.relative(of: normalizedFile, under: root) else {
                    Self.traceScan("outside: root \(root.path) file \(file.path) standardized \(normalizedFile.path)")
                    throw LibraryError.unsafePath(file.path)
                }
                retryPath = relative
                let safe = try look?.safe.get() ?? SafePath.resolve(relative, under: root)
                let before = try look?.fingerprint?.get() ?? FileFingerprint.read(safe)
                guard before.bytes > 0, now().timeIntervalSince(before.modified) >= minimumAge else {
                    report.deferred += 1
                    report.retry(relative, reason: .deferred)
                    continue
                }
                if approvedRoot != nil, observed[safe.path] != before {
                    report.deferred += 1
                    report.retry(relative, reason: .deferred)
                    continue
                }
                // Callbacks/yields let other batches enter this actor. Read the current identity per file.
                let previous = try Self.timed(8) { try database.photo(sourceID: source.id, relativePath: relative) }
                if let previous, previous.fingerprint != before {
                    report.changed += 1
                    report.issue(String(localized: "\(String(describing: relative)): 가져온 뒤 원본 파일이 바뀌었습니다. 보관한 사진 정보는 그대로 두었습니다. 다시 분석하기 전에 원본을 확인하세요."))
                    continue
                }
                if let previous, FileManager.default.fileExists(atPath: thumbnailURL(previous.id).path) {
                    if previous.contentDigest == nil {
                        looksHold = false
                        let earlyDigest = early?.digest(of: safe, at: before)
                        let digest = try earlyDigest ?? FileDigest.sha256(of: safe)
                        guard try FileFingerprint.read(safe) == before else { report.deferred += 1; report.retry(relative, reason: .deferred); continue }
                        IngestAhead.verify(safe, at: before, digest: earlyDigest, decoded: nil)
                        try accessValidation?.validate()
                        try database.save(PhotoRecord(id: previous.id, sourceID: previous.sourceID, relativePath: previous.relativePath, fingerprint: previous.fingerprint, metadata: previous.metadata, previewIssue: previous.previewIssue, contentDigest: digest))
                    }
                    report.unchanged += 1
                    continue
                }
                looksHold = false
                let earlyDecoded = early?.decoded(of: safe, at: before), earlyDigest = early?.digest(of: safe, at: before)
                let decoded = try earlyDecoded ?? autoreleasepool { try PhotoDecoder.decode(safe) }
                let digest = try earlyDigest ?? FileDigest.sha256(of: safe)
                guard try Self.timed(7, { try FileFingerprint.read(safe) }) == before else { report.deferred += 1; report.retry(relative, reason: .deferred); continue }
                IngestAhead.verify(safe, at: before, digest: earlyDigest, decoded: earlyDecoded)
                try accessValidation?.validate()
                let earlyID = early?.thumbnailID(of: safe, at: before)
                let id = previous?.id ?? earlyID ?? UUID()
                var previewIssue: String?
                if let data = decoded.thumbnail {
                    if earlyID != nil, earlyID == id {
                        keptEarly.insert(id)
                    } else {
                        let folder = url.appendingPathComponent("Thumbnails")
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Self.timed(5) { try ReplaceableFile.write(data, to: thumbnailURL(id), flushing: false) }
                    }
                } else {
                    previewIssue = PhotoRecord.previewUnavailable
                    report.issue(String(localized: "\(String(describing: relative)): 미리보기를 만들지 못했습니다. 사진 정보는 가져왔습니다."))
                }
                let photo = PhotoRecord(id: id, sourceID: source.id, relativePath: relative, fingerprint: before, metadata: decoded.metadata, previewIssue: previewIssue, contentDigest: digest)
                try accessValidation?.validate()
                try Self.timed(6) { try database.save(photo) }
                if previous == nil { report.added(photo) } else { report.unchanged += 1 }
            } catch is CancellationError {
                throw CancellationError()
            } catch JPEGCompleteness.ReadError.incomplete {
                report.deferred += 1
                report.retry(retryPath, reason: .deferred)
                report.issue(String(localized: "\(String(describing: file.lastPathComponent)): JPEG 파일이 아직 완성되지 않아 추가를 보류했습니다. 내보내기가 끝난 뒤 다시 확인하세요. 계속 보류되면 원본 파일을 점검하세요."))
            } catch let error as ImageContainerCompleteness.ReadError {
                if error.shouldDefer { report.deferred += 1; report.retry(retryPath, reason: .deferred) }
                else { report.failed += 1; report.retry(retryPath, reason: .failed) }
                report.issue("\(file.lastPathComponent): \(error.localizedDescription)")
            } catch {
                Self.traceScan("failed \(file.path): \(error)")
                #if os(Windows)
                // The system drops a trailing dot or space from a name before it looks the file up, so a listed file
                // such as `trail.jpg.` is then "not found": it is a name Windows cannot open, not a lost file.
                let nsError = error as NSError
                let notFound = (nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError))
                    || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
                if notFound, WindowsFileGuard.info(WindowsFileGuard.mended(file.path)) == nil {
                    report.unsupported += 1
                    report.issue(String(localized: "\(file.lastPathComponent): Windows에서 열 수 없는 이름이라 건너뛰었습니다."))
                    continue
                }
                #endif
                report.failed += 1
                report.retry(retryPath, reason: .failed)
                report.issue("\(file.lastPathComponent): \(OwnerErrorText(error).message)")
            }
        }
        try commitSaves()
        await progress?(.reading(completed: total, total: total))
        try Task.checkCancellation()
        if let approvedRoot { try validatePhotoArrivalRoot(sourceID: source.id, root: root, approvedRoot: approvedRoot, accessValidation: accessValidation) }
        if let work { try validatePhotoArrivalWork(work) }
        return report
    }

    /// The safe path and fingerprint of each file of a stretch, looked up side by side; nil for a file
    /// outside the folder, which the loop refuses itself. Each look keeps its error for the file's turn.
    fileprivate static func look(_ files: [URL], base: String, root: URL, width: Int) -> [IngestLook?] {
        let looks = try? ParallelWork.orderedMap(files, width: width, observesTask: false) { file -> IngestLook? in
            autoreleasepool {
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(base) else { return nil }
                let safe = Result { try SafePath.resolve(String(path.dropFirst(base.count)), under: root) }
                return IngestLook(safe: safe, fingerprint: (try? safe.get()).map { url in Result { try FileFingerprint.read(url) } })
            }
        }
        return looks ?? []
    }

    /// What the loop will most likely need for each file of a slice: a decode, a hash only, or nothing.
    /// Read from the library here, on the session; nil when there is nothing to read ahead.
    private func readAheadWants(_ files: [URL], sourceID: UUID, base: String, width: Int) -> [IngestAhead.Want?]? {
        // The library is read here, on the session; whether each saved photo's thumbnail is on disk is
        // looked up on `width` cores.
        let saved = files.map { file -> (thumbnail: String, hashed: Bool)? in
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(base), let previous = try? database.photo(sourceID: sourceID, relativePath: String(path.dropFirst(base.count))) else { return nil }
            return (thumbnailURL(previous.id).path, previous.contentDigest != nil)
        }
        let wants = ParallelWork.mapInOrder(saved, width: width) { saved -> IngestAhead.Want? in
            guard let saved else {
                #if canImport(Darwin)
                return .decode
                #else
                return .decodeNew
                #endif
            }
            guard FileManager.default.fileExists(atPath: saved.thumbnail) else { return .decode }
            return saved.hashed ? nil : .digest
        }
        guard width > 1, wants.contains(where: { $0 != nil }) else { return nil }
        return wants
    }

    /// Decodes and hashes a slice of files side by side, for the files the loop will most likely decode or
    /// hash. Anything unusual (an error, a young or changing file) is left for the loop to meet itself.
    /// Static and given only plain values, so it cannot reach the library or its database.
    fileprivate static func readAhead(_ files: [URL], wants: [IngestAhead.Want?], base: String, root: URL, minimumAge: TimeInterval, now: @escaping @Sendable () -> Date, cancel: CancelFlag?, thumbnails: URL? = nil) -> [IngestAhead?] {
        let read = try? ParallelWork.orderedMap(Array(zip(files, wants)), width: files.count, cancel: cancel, observesTask: false) { file, want -> IngestAhead? in
            guard let want else { return nil }
            return try? autoreleasepool { () throws -> IngestAhead? in
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(base) else { return nil }
                #if !canImport(Darwin)
                let fileStarted = DispatchTime.now().uptimeNanoseconds
                #endif
                let safe = try SafePath.resolve(String(path.dropFirst(base.count)), under: root)
                let before = try FileFingerprint.read(safe)
                guard before.bytes > 0, now().timeIntervalSince(before.modified) >= minimumAge else { return nil }
                var decoded: PhotoDecoder.Result?, digest: String?
                #if !canImport(Darwin)
                // A JPEG, PNG, HEIC or TIFF is read once, not once to decode and once more to hash.
                if want == .decode || want == .decodeNew, let once = try PhotoDecoder.decodeReadingOnce(safe) { decoded = once.result; digest = once.digest }
                #endif
                if digest == nil {
                    decoded = want == .decode || want == .decodeNew ? try PhotoDecoder.decode(safe) : nil
                    digest = try FileDigest.sha256(of: safe)
                }
                #if !canImport(Darwin)
                // TRAILBACK_TRACE_FILES=1: one line per file read (kind, bytes, wanted work, milliseconds; no names), to find which files are slow.
                if ImportFileTrace.enabled { ImportFileTrace.note(kind: safe.pathExtension.lowercased(), bytes: before.bytes, want: want, started: fileStarted) }
                #endif
                guard let digest, try FileFingerprint.read(safe) == before else { return nil }
                var written: UUID?
                #if !canImport(Darwin)
                // A new photo's thumbnail is written here, beside the other photos' reading, not one at a time in the loop.
                // The loop keeps it if it saves the photo, and removes it if it does not.
                if want == .decodeNew, let thumbnails, let data = decoded?.thumbnail {
                    let id = UUID()
                    let file = thumbnails.appendingPathComponent("\(id.uuidString).jpg", isDirectory: false)
                    if (try? ReplaceableFile.write(data, to: file, flushing: false)) != nil { written = id }
                }
                #endif
                return IngestAhead(safe: safe, fingerprint: before, decoded: decoded, digest: digest, thumbnailID: written)
            }
        }
        return read ?? []
    }
}

/// One slice read ahead on a helper thread while the import loop works through the slice before it.
final class IngestReadAhead: @unchecked Sendable {
    private let group = DispatchGroup()
    private let cancel = CancelFlag()
    private let lock = NSLock()
    private var result: [IngestAhead?] = []

    init(_ files: [URL], wants: [IngestAhead.Want?], base: String, root: URL, minimumAge: TimeInterval, now: @escaping @Sendable () -> Date, thumbnails: URL? = nil) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
            let read = LibrarySession.readAhead(files, wants: wants, base: base, root: root, minimumAge: minimumAge, now: now, cancel: cancel, thumbnails: thumbnails)
            lock.lock(); result = read; lock.unlock()
        }
    }

    /// Whether the slice is read, so that `wait()` returns at once.
    var isFinished: Bool { group.wait(timeout: .now()) == .success }
    /// Whether it is read within `seconds`: a short wait is cheaper than closing the group to let a call in.
    func isFinished(within seconds: Double) -> Bool { group.wait(timeout: .now() + seconds) == .success }

    /// The slice once every helper finished.
    func wait() -> [IngestAhead?] {
        group.wait()
        lock.lock(); defer { lock.unlock() }
        return result
    }

    /// Stops the helpers between files and waits for them, so none reads on past the folder's access.
    func stop() {
        cancel.set()
        group.wait()
    }
}

/// One file's safe path and, once that is found, its fingerprint, as the loop would read them itself.
struct IngestLook {
    let safe: Result<URL, any Error>
    let fingerprint: Result<FileFingerprint, any Error>?
}

/// One file's decode and hash, read while the file kept one fingerprint from before to after.
struct IngestAhead: Sendable {
    enum Want: Sendable { case decode, digest, decodeNew }
    let safe: URL
    let fingerprint: FileFingerprint
    let decoded: PhotoDecoder.Result?
    let digest: String
    /// Off the Mac, a new photo's thumbnail is written by the reading thread under this id, which the loop then keeps.
    var thumbnailID: UUID? = nil

    /// The values stand only for the same file in the same state the loop has just read.
    func decoded(of url: URL, at state: FileFingerprint) -> PhotoDecoder.Result? {
        url == safe && state == fingerprint ? decoded : nil
    }
    func digest(of url: URL, at state: FileFingerprint) -> String? {
        url == safe && state == fingerprint ? digest : nil
    }
    func thumbnailID(of url: URL, at state: FileFingerprint) -> UUID? {
        url == safe && state == fingerprint ? thumbnailID : nil
    }

    /// Under `RoutingTuning.verifies`, the values the loop took from a read ahead are read again here and
    /// must be the ones the loop would have read itself. A file that changes or fails meanwhile is not
    /// compared: the loop meets such a file on its own, and the check must not change what it does.
    static func verify(_ url: URL, at state: FileFingerprint, digest: String?, decoded: PhotoDecoder.Result?) {
        guard RoutingTuning.verifies, digest != nil || decoded != nil else { return }
        let freshDigest = digest == nil ? nil : try? FileDigest.sha256(of: url)
        let freshDecoded = decoded == nil ? nil : try? autoreleasepool { try PhotoDecoder.decode(url) }
        guard (try? FileFingerprint.read(url)) == state, (digest == nil) == (freshDigest == nil), (decoded == nil) == (freshDecoded == nil) else { return }
        precondition(freshDigest == digest, "read-ahead digest differs from the file's own")
        precondition(freshDecoded?.metadata == decoded?.metadata && freshDecoded?.thumbnail == decoded?.thumbnail, "read-ahead decode differs from the file's own")
    }
}
