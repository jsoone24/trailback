import Foundation

extension LibrarySession {
    public func reference(folder: URL, minimumAge: TimeInterval = 15, progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport {
        try await reference(folder: folder, minimumAge: minimumAge, progress: progress, now: { Date() })
    }

    /// `reference`, with the time a file's age is counted from given by the caller: the app reads the
    /// clock at each file, a test gives one fixed moment so a slow machine cannot change which files count as young.
    func reference(folder: URL, minimumAge: TimeInterval, progress: (@Sendable (PhotoImportProgress) async -> Void)?, now: @escaping @Sendable () -> Date) async throws -> ImportReport {
        let canonical = folder.standardizedFileURL.resolvingSymlinksInPath()
        let access = ScopedAccess(canonical)
        defer { withExtendedLifetime(access) {} }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: canonical.path) else { throw LibraryError.unavailable(canonical.path) }
        guard !canonical.path.hasPrefix(url.path + "/"), canonical != url else { throw LibraryError.unsafePath(String(localized: "보관함 폴더나 그 안의 폴더는 사진 폴더로 등록할 수 없습니다.")) }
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

    public func rescan(sourceID: UUID, minimumAge: TimeInterval = 15, progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport {
        guard let source = try database.sources().first(where: { $0.id == sourceID }),
              let access = try resolve(source) else { throw LibraryError.unavailable(String(localized: "등록된 사진 폴더")) }
        defer { withExtendedLifetime(access) {} }
        return try await scan(source: source, root: access.url, minimumAge: minimumAge, progress: progress)
    }

    func scan(source: SourceRecord, root: URL, minimumAge: TimeInterval, progress: (@Sendable (PhotoImportProgress) async -> Void)?, approvedRoot: URL? = nil, work: PhotoArrivalWork? = nil, accessValidation: PhotoArrivalAccessValidation? = nil, width: Int = RoutingTuning.workers, now: @escaping @Sendable () -> Date = { Date() }) async throws -> ImportReport {
        var report = ImportReport()
        var enumerationErrors: [String] = []
        await progress?(.discovering(files: 0, photos: 0))
        try Task.checkCancellation()
        try accessValidation?.validate()
        if RoutingTuning.workers > 1, Self.splitFolderCount(root) >= 2,
           let split = try await scanInFolders(root: root, width: RoutingTuning.workers, progress: progress, accessValidation: accessValidation) {
            report.unsupported = split.unsupported
            enumerationErrors = split.errors
            await progress?(.discovering(files: split.files, photos: split.candidates.count))
            try Task.checkCancellation()
            report.failed += enumerationErrors.count
            report.requiresRescan = !enumerationErrors.isEmpty
            enumerationErrors.forEach { report.issue($0) }
            return try await ingestPhotos(source: source, root: root, candidates: split.candidates, minimumAge: minimumAge, initialReport: report, progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation, now: now)
        }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
            enumerationErrors.append("\(url.lastPathComponent): \(OwnerErrorText(error).message)")
            return true
        }) else { throw LibraryError.unavailable(root.path) }
        var candidates: [URL] = []
        var discoveredFiles = 0
        while let candidate = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            try accessValidation?.validate()
            if candidate.standardizedFileURL == url.standardizedFileURL || AppIdentity.isLibraryName(candidate.lastPathComponent) {
                enumerator.skipDescendants(); continue
            }
            let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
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
        await progress?(.discovering(files: discoveredFiles, photos: candidates.count))
        try Task.checkCancellation()
        report.failed += enumerationErrors.count
        report.requiresRescan = !enumerationErrors.isEmpty
        enumerationErrors.forEach { report.issue($0) }
        return try await ingestPhotos(source: source, root: root, candidates: candidates, minimumAge: minimumAge, initialReport: report, progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation, width: width, now: now)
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
            let values = try? entry.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true, values?.isSymbolicLink != true, values?.isPackage != true { count += 1 }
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
            events.append(.error("\(url.lastPathComponent): \(OwnerErrorText(error).message)"))
            return true
        }) else { return nil }
        let library = library.standardizedFileURL
        while let candidate = enumerator.nextObject() as? URL {
            if Task.isCancelled || cancel?.isSet == true { throw CancellationError() }
            try accessValidation?.validate()
            if candidate.standardizedFileURL == library || AppIdentity.isLibraryName(candidate.lastPathComponent) {
                enumerator.skipDescendants(); continue
            }
            if splitting, enumerator.level == 1,
               let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
               values.isDirectory == true, values.isSymbolicLink != true, values.isPackage != true {
                enumerator.skipDescendants()
                events.append(.folder(folders.count)); folders.append(candidate)
                continue
            }
            let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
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
    func ingestPhotos(source: SourceRecord, root: URL, candidates: [URL], minimumAge: TimeInterval, initialReport: ImportReport,
        progress: (@Sendable (PhotoImportProgress) async -> Void)?, approvedRoot: URL? = nil, work: PhotoArrivalWork? = nil, accessValidation: PhotoArrivalAccessValidation? = nil,
        width: Int = RoutingTuning.workers, now: @escaping @Sendable () -> Date = { Date() }) async throws -> ImportReport {
        var report = initialReport
        let base = root.standardizedFileURL.path + "/"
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
        defer { if saving, (try? database.execute("COMMIT")) == nil { try? database.execute("ROLLBACK") } }
        func commitSaves() throws {
            guard saving else { return }
            saving = false
            // A failure SQLite answers by rolling the whole group back leaves no transaction to commit:
            // the photos counted as added were not kept, so the import must not say it went well.
            guard database.isInTransaction else { throw LibraryError.database(String(localized: "사진 정보를 저장하지 못했습니다. 다시 가져오세요.")) }
            do { try database.execute("COMMIT") } catch { try? database.execute("ROLLBACK"); throw error }
        }
        func files(at start: Int) -> [URL] { Array(ordered[start..<min(start + slice, ordered.count)]) }
        func readAhead(startingAt start: Int) -> [IngestAhead?] {
            let files = files(at: start)
            guard let wants = readAheadWants(files, sourceID: source.id, base: base, width: width) else { return [] }
            return Self.readAhead(files, wants: wants, base: base, root: root, minimumAge: minimumAge, now: now, cancel: nil)
        }
        func startReadAhead(startingAt start: Int) -> IngestReadAhead? {
            let files = files(at: start)
            guard let wants = readAheadWants(files, sourceID: source.id, base: base, width: width) else { return nil }
            return IngestReadAhead(files, wants: wants, base: base, root: root, minimumAge: minimumAge, now: now)
        }
        for (index, file) in ordered.enumerated() {
            // Report before processing so every continue path advances, including unchanged/deferred files.
            if index.isMultiple(of: 8) {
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
            if index.isMultiple(of: 8), !database.isInTransaction {
                saving = (try? database.execute("BEGIN IMMEDIATE")) != nil
            }
            if index.isMultiple(of: slice) {
                // Waited for here, not awaited: nothing else may enter between the checks above and the saves.
                // After the first slice, the boundary before already decided this one: no helper means no hints.
                ahead = index == 0 ? readAhead(startingAt: 0) : (pending?.wait() ?? [])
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
                guard normalizedFile.path.hasPrefix(base) else { throw LibraryError.unsafePath(file.path) }
                let relative = String(normalizedFile.path.dropFirst(base.count))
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
                let previous = try database.photo(sourceID: source.id, relativePath: relative)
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
                guard try FileFingerprint.read(safe) == before else { report.deferred += 1; report.retry(relative, reason: .deferred); continue }
                IngestAhead.verify(safe, at: before, digest: earlyDigest, decoded: earlyDecoded)
                try accessValidation?.validate()
                let id = previous?.id ?? UUID()
                var previewIssue: String?
                if let data = decoded.thumbnail {
                    let folder = url.appendingPathComponent("Thumbnails")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: thumbnailURL(id), options: .atomic)
                } else {
                    previewIssue = PhotoRecord.previewUnavailable
                    report.issue(String(localized: "\(String(describing: relative)): 미리보기를 만들지 못했습니다. 사진 정보는 가져왔습니다."))
                }
                let photo = PhotoRecord(id: id, sourceID: source.id, relativePath: relative, fingerprint: before, metadata: decoded.metadata, previewIssue: previewIssue, contentDigest: digest)
                try accessValidation?.validate()
                try database.save(photo)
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
            guard let saved, FileManager.default.fileExists(atPath: saved.thumbnail) else { return .decode }
            return saved.hashed ? nil : .digest
        }
        guard width > 1, wants.contains(where: { $0 != nil }) else { return nil }
        return wants
    }

    /// Decodes and hashes a slice of files side by side, for the files the loop will most likely decode or
    /// hash. Anything unusual (an error, a young or changing file) is left for the loop to meet itself.
    /// Static and given only plain values, so it cannot reach the library or its database.
    fileprivate static func readAhead(_ files: [URL], wants: [IngestAhead.Want?], base: String, root: URL, minimumAge: TimeInterval, now: @escaping @Sendable () -> Date, cancel: CancelFlag?) -> [IngestAhead?] {
        let read = try? ParallelWork.orderedMap(Array(zip(files, wants)), width: files.count, cancel: cancel, observesTask: false) { file, want -> IngestAhead? in
            guard let want else { return nil }
            return try? autoreleasepool { () throws -> IngestAhead? in
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(base) else { return nil }
                let safe = try SafePath.resolve(String(path.dropFirst(base.count)), under: root)
                let before = try FileFingerprint.read(safe)
                guard before.bytes > 0, now().timeIntervalSince(before.modified) >= minimumAge else { return nil }
                let decoded = want == .decode ? try PhotoDecoder.decode(safe) : nil
                let digest = try FileDigest.sha256(of: safe)
                guard try FileFingerprint.read(safe) == before else { return nil }
                return IngestAhead(safe: safe, fingerprint: before, decoded: decoded, digest: digest)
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

    init(_ files: [URL], wants: [IngestAhead.Want?], base: String, root: URL, minimumAge: TimeInterval, now: @escaping @Sendable () -> Date) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
            let read = LibrarySession.readAhead(files, wants: wants, base: base, root: root, minimumAge: minimumAge, now: now, cancel: cancel)
            lock.lock(); result = read; lock.unlock()
        }
    }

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
    enum Want: Sendable { case decode, digest }
    let safe: URL
    let fingerprint: FileFingerprint
    let decoded: PhotoDecoder.Result?
    let digest: String

    /// The values stand only for the same file in the same state the loop has just read.
    func decoded(of url: URL, at state: FileFingerprint) -> PhotoDecoder.Result? {
        url == safe && state == fingerprint ? decoded : nil
    }
    func digest(of url: URL, at state: FileFingerprint) -> String? {
        url == safe && state == fingerprint ? digest : nil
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
