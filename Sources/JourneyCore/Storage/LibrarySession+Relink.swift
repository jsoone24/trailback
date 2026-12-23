import Foundation
#if canImport(os)
import os
#endif

extension LibrarySession {
    /// User-selected replacement; verify every present recorded file before changing access.
    /// Missing files stay missing. Any contradictory size/digest rejects the operation.
    public func relink(sourceID: UUID, to folder: URL) throws -> Int {
        guard let source = try database.sources().first(where: { $0.id == sourceID }) else {
            throw LibraryError.unavailable(String(localized: "등록된 사진 폴더를 찾을 수 없습니다"))
        }
        let root = Self.usableFolder(folder)
        let access = ScopedAccess(root)
        defer { withExtendedLifetime(access) {} }
        guard !SafePath.isSameOrInside(root, of: url.standardizedFileURL.resolvingSymlinksInPath()), !SafePath.isSameOrInside(root, of: url) else {
            throw LibraryError.unsafePath(String(localized: "보관함 폴더를 사진 원본 폴더로 선택할 수 없습니다."))
        }
        let registered = try database.photos().filter { $0.sourceID == sourceID }
        var matches = 0
        var verifiedCopies: [PhotoRecord] = []
        for (photo, before) in zip(registered, try Self.relinkChecks(registered, under: root)) {
            guard let before else { continue }
            if before != photo.fingerprint {
                verifiedCopies.append(PhotoRecord(id: photo.id, sourceID: photo.sourceID, relativePath: photo.relativePath, fingerprint: before, metadata: photo.metadata, previewIssue: photo.previewIssue, contentDigest: photo.contentDigest))
            }
            matches += 1
        }
        guard matches > 0 else { throw LibraryError.sourceRelink(String(localized: "저장한 경로와 일치하는 사진이 없습니다. 원래 사진을 담은 폴더를 선택하세요.")) }
        let volume = ScopedAccess.volumeID(root)
        let replacement = SourceRecord(id: source.id, name: root.lastPathComponent, originalPath: root.path,
            bookmark: try ScopedAccess.bookmark(root, readOnly: true),
            libraryRelativePath: volume != nil && volume == ScopedAccess.volumeID(url) ? SafePath.relativeLocation(of: root, from: url) : nil,
            volumeID: volume)
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.save(replacement)
            for copy in verifiedCopies { try database.save(copy) }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
        return matches
    }

    /// Each registered photo checked under the chosen folder, in the order of `photos`: nil where its file
    /// is not there, else the file's fingerprint as it is now. A file whose size or content contradicts
    /// the record throws, and the error is the one of the first such photo in order, as checking one at a
    /// time stops at it. Checking hashes whole originals, so the photos are checked on every core;
    /// `width` 1 checks them one at a time. The caller holds the folder's access until this returns.
    static func relinkChecks(_ photos: [PhotoRecord], under root: URL, width: Int = RoutingTuning.workers) throws -> [FileFingerprint?] {
        // One at a time, hashing a photo looks at the task's cancellation: a cancelled task throws
        // `CancellationError` at the first photo whose content is hashed, unless an earlier photo failed.
        let serial = { Result { try photos.map { try relinkCheck($0, under: root, digest: FileDigest.sha256(of:)) } } }
        guard width > 1, photos.count > 1 else { return try serial().get() }
        let outcome = Result { try parallelRelinkChecks(photos, under: root, width: width) }
        ParallelWork.checkFileLooks(outcome, "relink checks on every core differ from one at a time",
            same: { ParallelWork.sameOutcome($0, $1, ==) }, serial: serial,
            parallel: { Result { try parallelRelinkChecks(photos, under: root, width: width) } })
        return try outcome.get()
    }

    /// The checks of `relinkChecks` on every core. A helper thread cannot see the task's cancellation, so
    /// each photo is checked without it and notes whether its content was hashed; the outcomes are then
    /// taken in photo order as the one-at-a-time loop takes them: a hashed photo of a cancelled task
    /// throws `CancellationError`, else a failed photo throws its error. Once the calling thread sees the
    /// task cancelled, the hashing under way stops within a block.
    private static func parallelRelinkChecks(_ photos: [PhotoRecord], under root: URL, width: Int) throws -> [FileFingerprint?] {
        let stopped = CancelFlag()
        // The first photo in order that failed: the photos after it are not wanted and are not checked.
        let firstFailure = OSAllocatedUnfairLock(initialState: Int.max)
        let looks = try ParallelWork.orderedMap(Array(photos.indices), width: width, observesTask: false) { index -> (hashed: Bool, outcome: Result<FileFingerprint?, any Error>)? in
            guard firstFailure.withLock({ index < $0 }) else { return nil }
            var hashed = false
            let outcome = Result {
                try relinkCheck(photos[index], under: root) { file in
                    try FileDigest.sha256(of: file) {
                        hashed = true
                        if Task.isCancelled { stopped.set() }
                        return stopped.isSet
                    }
                }
            }
            if case .failure = outcome { firstFailure.withLock { $0 = min($0, index) } }
            return (hashed, outcome)
        }
        let cancelled = Task.isCancelled
        var result: [FileFingerprint?] = []
        result.reserveCapacity(photos.count)
        for look in looks {
            // Only photos after the first failure are skipped, and the loop stops at that failure.
            guard let look else { throw CancellationError() }
            if look.hashed, cancelled { throw CancellationError() }
            result.append(try look.outcome.get())
        }
        return result
    }

    private static func relinkCheck(_ photo: PhotoRecord, under root: URL, digest: (URL) throws -> String) throws -> FileFingerprint? {
        let file = try SafePath.resolve(photo.relativePath, under: root)
        guard WindowsFileGuard.fileExists(file) else { return nil }
        let before = try FileFingerprint.read(file)
        guard before.bytes == photo.fingerprint.bytes else {
            throw LibraryError.sourceRelink(String(localized: "\(String(describing: photo.filename)) 파일 크기가 다릅니다. 원래 사진이 있는 폴더를 선택하세요."))
        }
        if let expected = photo.contentDigest {
            guard try digest(file) == expected, try FileFingerprint.read(file) == before else {
                throw LibraryError.sourceRelink(String(localized: "\(String(describing: photo.filename)) 내용이 저장한 해시와 일치하지 않습니다. 사진 폴더 연결은 변경하지 않았습니다."))
            }
        } else {
            // Old catalogs have no digest; require their complete size/mtime fingerprint.
            guard before == photo.fingerprint else {
                throw LibraryError.sourceRelink(String(localized: "오래된 보관함 정보로는 \(String(describing: photo.filename)) 파일을 확인할 수 없습니다. 원래 폴더를 연결해 다시 읽기로 내용 해시를 먼저 기록하세요."))
            }
        }
        return before
    }
}
