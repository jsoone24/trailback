import Foundation

extension LibrarySession {
    /// Reads only an explicit bounded batch in an already registered source. Does not enable a watcher or AI.
    public func importNewFiles(sourceID: UUID, relativePaths: [String], minimumAge: TimeInterval = 15,
        progress: (@Sendable (PhotoImportProgress) async -> Void)? = nil) async throws -> ImportReport {
        try await importArrivalPaths(sourceID: sourceID, relativePaths: relativePaths, minimumAge: minimumAge, progress: progress, approvedRoot: nil)
    }

    func importArrivalPaths(sourceID: UUID, relativePaths: [String], minimumAge: TimeInterval,
        progress: (@Sendable (PhotoImportProgress) async -> Void)?, approvedRoot: URL?, work: PhotoArrivalWork? = nil, accessValidation: PhotoArrivalAccessValidation? = nil) async throws -> ImportReport {
        try Task.checkCancellation()
        guard relativePaths.count <= 512, minimumAge.isFinite, minimumAge >= 0 else {
            throw LibraryError.unsafePath(String(localized: "새 사진 경로는 한 번에 최대 512개, 대기 시간은 0 이상의 유효한 초 단위 값으로 전달하세요."))
        }
        guard let source = try database.source(id: sourceID), let access = try resolve(source) else {
            throw LibraryError.unavailable(String(localized: "등록된 사진 폴더"))
        }
        defer { withExtendedLifetime(access) {} }
        if let approvedRoot { try validatePhotoArrivalRoot(sourceID: sourceID, root: access.url, approvedRoot: approvedRoot, accessValidation: accessValidation) }
        await progress?(.discovering(files: 0, photos: 0))
        try Task.checkCancellation()
        var report = ImportReport(), candidates: [URL] = []
        let paths = Set(relativePaths).sorted()
        // A batch of 64 or more paths is looked up a run of 64 at a time on every core; the loop below
        // still counts, reports and records each path in order, as one at a time.
        let width = paths.count >= 64 ? RoutingTuning.workers : 1, library = url
        var looked: [Result<URL?, any Error>] = []
        for (index, relative) in paths.enumerated() {
            if index.isMultiple(of: 64) { await progress?(.discovering(files: index, photos: candidates.count)) }
            if index.isMultiple(of: 8) { await Task.yield() }
            try Task.checkCancellation()
            try accessValidation?.validate()
            if width > 1, index.isMultiple(of: 64) {
                looked = try Self.arrivalCandidates(Array(paths[index..<min(index + 64, paths.count)]), root: access.url,
                    library: library, width: width, accessValidation: accessValidation)
            }
            do {
                guard let file = try width > 1 ? looked[index % 64].get() : Self.arrivalCandidate(relative, root: access.url, library: library) else { continue }
                if PhotoDecoder.supportedExtensions.contains(file.pathExtension.lowercased()) { candidates.append(file) }
                else { report.unsupported += 1 }
            } catch {
                report.failed += 1
                report.requiresRescan = true // Discovery failed before a safely scoped file was available.
                report.issue("\(relative): \(error.localizedDescription)")
            }
        }
        await progress?(.discovering(files: paths.count, photos: candidates.count))
        try Task.checkCancellation()
        return try await ingestPhotos(source: source, root: access.url, candidates: candidates, minimumAge: minimumAge,
            initialReport: report, progress: progress, approvedRoot: approvedRoot, work: work, accessValidation: accessValidation)
    }

    /// `arrivalCandidate` of each path, `width` at a time side by side, in the order of `paths`; the
    /// access is checked before every path, and its failure is thrown as the loop would throw it.
    static func arrivalCandidates(_ paths: [String], root: URL, library: URL, width: Int,
                                  accessValidation: PhotoArrivalAccessValidation?) throws -> [Result<URL?, any Error>] {
        try ParallelWork.orderedMap(paths, width: width) { relative in
            try accessValidation?.validate()
            return Result { try arrivalCandidate(relative, root: root, library: library) }
        }
    }

    static func arrivalCandidate(_ relative: String, root: URL, library url: URL) throws -> URL? {
        let file = try SafePath.resolve(relative, under: root)
        // A watched parent must never feed library thumbnails back into the catalog.
        guard !SafePath.isSameOrInside(file, of: url) else { return nil }
        let parts = relative.split(separator: "/").map(String.init)
        guard !parts.contains(where: { $0.hasPrefix(".") || AppIdentity.isLibraryName($0) }) else { return nil }
        var parent = root
        for part in parts.dropLast() {
            parent.appendPathComponent(part)
            let values = try parent.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey, .isPackageKey])
            guard values.isDirectory == true, values.isHidden != true, !FolderPackages.isPackage(parent, isDirectory: true, reported: values.isPackage) else { return nil }
        }
        guard WindowsFileGuard.fileExists(file) else { return nil }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
        guard values.isRegularFile == true, values.isHidden != true else { return nil }
        return file
    }
}
