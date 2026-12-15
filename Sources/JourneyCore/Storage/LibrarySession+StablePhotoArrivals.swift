import Foundation

public enum PhotoArrivalReadScope: Sendable {
    case paths([String])
    case catchUp
}

extension LibrarySession {
    /// For an opted-in scheduler: two fingerprints separated by at least2s plus15s modification age.
    /// The caller separately waits for event quiet time and preserves returned retry/catch-up work.
    /// This is not proof that an arbitrary exporter will never write again.
    public func readPhotoArrivals(sourceID: UUID, approvedRoot: URL, scope: PhotoArrivalReadScope,
        progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport {
        try await readScopedPhotoArrivals(sourceID: sourceID, approvedRoot: approvedRoot, scope: scope, progress: progress, work: nil)
    }

    func readScopedPhotoArrivals(sourceID: UUID, approvedRoot: URL, scope: PhotoArrivalReadScope,
        progress: (@Sendable (PhotoImportProgress) async -> Void)?, work: PhotoArrivalWork?, accessValidation: PhotoArrivalAccessValidation? = nil) async throws -> ImportReport {
        switch scope {
        case .paths(let paths):
            return try await importArrivalPaths(sourceID: sourceID, relativePaths: paths, minimumAge: 15,
                progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation)
        case .catchUp:
            guard let source = try database.source(id: sourceID), let access = try resolve(source) else {
                throw LibraryError.unavailable(String(localized: "등록된 사진 폴더"))
            }
            defer { withExtendedLifetime(access) {} }
            try validatePhotoArrivalRoot(sourceID: sourceID, root: access.url, approvedRoot: approvedRoot, accessValidation: accessValidation)
            return try await scan(source: source, root: access.url, minimumAge: 15, progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation)
        }
    }

    func observePhotoArrivalFiles(sourceID: UUID, root: URL, candidates: [URL], approvedRoot: URL,
        progress: (@Sendable (PhotoImportProgress) async -> Void)?, accessValidation: PhotoArrivalAccessValidation? = nil) async throws -> [String: FileFingerprint] {
        try validatePhotoArrivalRoot(sourceID: sourceID, root: root, approvedRoot: approvedRoot, accessValidation: accessValidation)
        guard !candidates.isEmpty else { return [:] }
        let prefix = root.standardizedFileURL.path + "/"
        var observed: [String: FileFingerprint] = [:]
        let width = RoutingTuning.workers
        if width > 1, candidates.count >= 128 {
            observed = try await Self.observeArrivalFilesInParts(candidates, prefix: prefix, root: root, width: width, accessValidation: accessValidation)
        } else {
            for (index, file) in candidates.enumerated() {
                try Task.checkCancellation()
                try accessValidation?.validate()
                if let (path, fingerprint) = Self.arrivalFingerprint(file, prefix: prefix, root: root) { observed[path] = fingerprint }
                if index.isMultiple(of: 64) { await Task.yield() }
            }
        }
        await progress?(.reading(completed: 0, total: candidates.count))
        try await Task.sleep(for: .seconds(2))
        return observed
    }

    /// The candidates' fingerprints the way the one-at-a-time loop reads them, a run of 64 files at a
    /// time on each of `width` cores: the access is checked before every file, the task's cancellation
    /// between runs, and the session yields after every `width` runs instead of after every run. Later
    /// files of the same path win, as in the loop. The self-check reads them one at a time again.
    static func observeArrivalFilesInParts(_ candidates: [URL], prefix: String, root: URL, width: Int,
                                           accessValidation: PhotoArrivalAccessValidation?) async throws -> [String: FileFingerprint] {
        let runs = stride(from: 0, to: candidates.count, by: 64).map { $0..<min($0 + 64, candidates.count) }
        var observed: [String: FileFingerprint] = [:]
        for start in stride(from: 0, to: runs.count, by: width) {
            try Task.checkCancellation()
            let found = try ParallelWork.orderedMap(Array(runs[start..<min(start + width, runs.count)]), width: width) { run in
                try run.map { index -> (String, FileFingerprint)? in
                    try accessValidation?.validate()
                    return arrivalFingerprint(candidates[index], prefix: prefix, root: root)
                }
            }
            for case let (path, fingerprint)? in found.joined() { observed[path] = fingerprint }
            await Task.yield()
        }
        ParallelWork.checkFileLooks(observed, "arrival files read in parts differ from one at a time", same: ==,
            serial: {
                var plain: [String: FileFingerprint] = [:]
                for file in candidates { if let (path, fingerprint) = arrivalFingerprint(file, prefix: prefix, root: root) { plain[path] = fingerprint } }
                return plain
            },
            parallel: {
                (try? ParallelWork.orderedMap(runs, width: width, observesTask: false) { run in
                    run.compactMap { arrivalFingerprint(candidates[$0], prefix: prefix, root: root) }
                }).map { Dictionary($0.joined().map { $0 }, uniquingKeysWith: { _, later in later }) }
            })
        return observed
    }

    /// The fingerprint of one candidate file inside `root` (whose path starts with `prefix`), by its safe path.
    static func arrivalFingerprint(_ file: URL, prefix: String, root: URL) -> (String, FileFingerprint)? {
        let normalized = file.standardizedFileURL
        guard normalized.path.hasPrefix(prefix),
              let safe = try? SafePath.resolve(String(normalized.path.dropFirst(prefix.count)), under: root),
              let fingerprint = try? FileFingerprint.read(safe) else { return nil }
        return (safe.path, fingerprint)
    }

    /// Re-resolve after suspension: a bookmark can follow a root rename even without a database relink.
    func validatePhotoArrivalRoot(sourceID: UUID, root: URL, approvedRoot: URL, accessValidation: PhotoArrivalAccessValidation? = nil) throws {
        try accessValidation?.validate()
        guard let source = try database.source(id: sourceID), let access = try resolve(source) else {
            throw LibraryError.unavailable(String(localized: "자동 추가할 사진 폴더"))
        }
        defer { withExtendedLifetime(access) {} }
        let current = access.url.standardizedFileURL.resolvingSymlinksInPath()
        let archive = url.standardizedFileURL.resolvingSymlinksInPath()
        guard current == root.standardizedFileURL.resolvingSymlinksInPath(),
              current == approvedRoot.standardizedFileURL.resolvingSymlinksInPath(),
              current != archive, !current.path.hasPrefix(archive.path + "/") else {
            throw LibraryError.sourceRelink(String(localized: "이 Mac에서 자동 추가를 허용한 폴더와 현재 연결이 다릅니다. 사진 폴더를 다시 확인하세요."))
        }
    }
}
