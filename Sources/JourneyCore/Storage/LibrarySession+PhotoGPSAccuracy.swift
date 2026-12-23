import Foundation

extension LibrarySession {
    /// Explicit, single-original operation. Existing analyses retain their recorded inputs.
    public func recoverPhotoGPSAccuracy(photoID: UUID) throws -> Double? {
        guard let photo = try database.photo(id: photoID), photo.metadata.latitude != nil,
              photo.metadata.longitude != nil else { throw LibraryError.temporal(String(localized: "보관된 사진 촬영 좌표가 없습니다.")) }
        if let value = photo.metadata.horizontalPositioningErrorMeters { return value }
        guard let digest = photo.contentDigest else { throw LibraryError.temporal(String(localized: "가져올 당시의 원본 해시가 없어 같은 파일인지 확인할 수 없습니다.")) }
        guard let source = try database.source(id: photo.sourceID), let access = try resolve(source) else {
            throw LibraryError.unavailable(String(localized: "원본 사진 폴더를 다시 연결하세요."))
        }
        defer { withExtendedLifetime(access) {} }
        let original = try SafePath.resolve(photo.relativePath, under: access.url)
        let mismatch = LibraryError.temporal(String(localized: "가져올 당시의 원본과 일치하지 않아 위치 정확도를 추가하지 않았습니다."))
        guard try FileFingerprint.read(original) == photo.fingerprint else { throw mismatch }
        guard (1...256 * 1024 * 1024).contains(photo.fingerprint.bytes) else {
            throw LibraryError.temporal(String(localized: "위치 정확도 확인은 256 MiB 이하 사진을 지원합니다."))
        }
        let file = try WindowsFileGuard.readingHandle(original)
        defer { try? file.close() }
        try Task.checkCancellation()
        guard let bytes = try file.read(upToCount: photo.fingerprint.bytes + 1),
              bytes.count == photo.fingerprint.bytes, FileDigest.sha256(bytes) == digest,
              try FileFingerprint.read(original) == photo.fingerprint else { throw mismatch }
        guard let value = try PhotoDecoder.horizontalError(in: bytes, matching: photo.metadata) else { return nil }
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard try database.photo(id: photoID) == photo, try database.source(id: photo.sourceID) == source else { throw mismatch }
            var metadata = photo.metadata
            metadata.horizontalPositioningErrorMeters = value
            try database.save(PhotoRecord(id: photo.id, sourceID: photo.sourceID, relativePath: photo.relativePath,
                fingerprint: photo.fingerprint, metadata: metadata, previewIssue: photo.previewIssue, contentDigest: digest))
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return value
    }

    /// Fills in the positioning error and GPS time for a trip's located photos that were imported
    /// before they were kept. Only the file header is read, and only from a file whose size and date still match the
    /// import and whose coordinate matches the stored one. Photos whose folder is not connected
    /// are skipped. Returns how many photos gained a value.
    @discardableResult public func recoverPhotoGPSAccuracy(tripID: UUID) throws -> Int {
        guard let trip = try database.latestTripRevision(tripID: tripID)?.trip else { return 0 }
        let members = Set(trip.photoIDs)
        // Read once: a photo whose GPS time was already read (even as absent) is not read again.
        let pending = try database.photos().filter {
            members.contains($0.id) && $0.metadata.latitude != nil && $0.metadata.longitude != nil
                && $0.metadata.gpsTimestamp == nil
        }
        var found: [(PhotoRecord, (error: Double?, timestamp: String))] = []
        for (sourceID, photos) in Dictionary(grouping: pending, by: \.sourceID) {
            guard let source = try database.source(id: sourceID), let access = try? resolve(source) else { continue }
            defer { withExtendedLifetime(access) {} }
            for (photo, value) in zip(photos, try Self.photoGPSFacts(of: photos, under: access.url)) {
                guard let value else { continue }
                found.append((photo, value))
            }
        }
        guard !found.isEmpty else { return 0 }
        snapshotBeforeAutomaticRewrite("photo GPS accuracy")
        try database.execute("BEGIN IMMEDIATE")
        do {
            var saved = 0
            for (photo, value) in found {
                guard try database.photo(id: photo.id) == photo else { continue }
                var metadata = photo.metadata
                metadata.horizontalPositioningErrorMeters = metadata.horizontalPositioningErrorMeters ?? value.error
                metadata.gpsTimestamp = value.timestamp
                try database.save(PhotoRecord(id: photo.id, sourceID: photo.sourceID, relativePath: photo.relativePath,
                    fingerprint: photo.fingerprint, metadata: metadata, previewIssue: photo.previewIssue, contentDigest: photo.contentDigest))
                saved += 1
            }
            try database.execute("COMMIT")
            return saved
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// The GPS facts of each photo's original under `root`, in the order of `photos`: nil where the file
    /// is gone, changed since the import or holds no matching coordinate. Each is a header read, so a
    /// large folder is read in parts on every core; the answers are what reading one at a time gives.
    /// `width` 1 is the one-at-a-time loop. The caller holds the folder's lease until this returns.
    static func photoGPSFacts(of photos: [PhotoRecord], under root: URL,
                              width: Int = RoutingTuning.workers) throws -> [(error: Double?, timestamp: String)?] {
        func facts(_ photo: PhotoRecord) -> (error: Double?, timestamp: String)? {
            guard let original = try? SafePath.resolve(photo.relativePath, under: root),
                  (try? FileFingerprint.read(original)) == photo.fingerprint else { return nil }
            return PhotoDecoder.gpsFacts(at: original, matching: photo.metadata)
        }
        let parts = Database.decodingParts(photos.count, perPart: 16)
        guard width > 1, parts.count > 1 else {
            return try photos.map { photo in try Task.checkCancellation(); return facts(photo) }
        }
        // Between parts the task's cancellation stops the reading, as it did between photos.
        let inParts = { try ParallelWork.orderedMap(parts, width: width) { range in photos[range].map(facts) }.flatMap { $0 } }
        let found = try inParts()
        ParallelWork.checkFileLooks(found, "photo GPS facts read in parts differ from one at a time", same: Self.sameGPSFacts,
                                    serial: { photos.map(facts) }, parallel: { try? inParts() })
        return found
    }

    static func sameGPSFacts(_ a: [(error: Double?, timestamp: String)?], _ b: [(error: Double?, timestamp: String)?]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            switch (x, y) {
            case (nil, nil): return true
            case let (x?, y?): return x.error == y.error && x.timestamp == y.timestamp
            default: return false
            }
        }
    }
}
