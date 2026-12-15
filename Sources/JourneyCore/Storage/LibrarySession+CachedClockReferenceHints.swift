import Foundation
import ImageIO
import UniformTypeIdentifiers

extension LibrarySession {
    /// Reads retained metadata and bounded thumbnail caches only; never resolves a source folder.
    public func cachedClockReferenceHints(photoID: UUID, referenceIDs: Set<UUID>, timeZoneID: String) async throws -> CachedClockReferenceHints {
        try Task.checkCancellation()
        guard referenceIDs.count <= 200_000, !referenceIDs.contains(photoID) else {
            throw LibraryError.temporal(String(localized: "비교할 기준 사진 목록을 다시 선택하세요. 한 번에20만장까지 확인할 수 있습니다."))
        }
        let photos: [PhotoRecord], revisions: [ClockRevision]
        try database.execute("BEGIN DEFERRED")
        do {
            photos = try database.photos(); revisions = try database.entities("clockRevision",as:ClockRevision.self)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        let availableIDs = Set(photos.map(\.id))
        guard availableIDs.contains(photoID), referenceIDs.isSubset(of:availableIDs) else {
            throw LibraryError.temporal(String(localized: "기준 사진 목록이 바뀌었습니다. 선택기를 다시 열어주세요."))
        }
        let index = try PhotoClockReferenceIndex(photos:photos.filter { referenceIDs.contains($0.id) },clockRevisions:revisions,
            excludingPhotoID:photoID,timeZoneID:timeZoneID)
        guard let target = boundedRetainedPhotoPreview(photoID), validRetainedPhotoPreview(target,decode:true) else {
            throw LibraryError.temporal(String(localized: "이 사진의 저장된 미리보기를 비교할 수 없습니다. 원본을 다시 읽지 않았습니다. 이름·날짜로 기준 사진을 찾거나 직접 시각을 확인하세요."))
        }
        let digest = FileDigest.sha256(target)
        var matches = Set<UUID>(), times = Set<Date>(), compared = 0, unavailable = 0
        for (offset,reference) in index.candidates.enumerated() {
            if offset.isMultiple(of:32) { await Task.yield() }
            try Task.checkCancellation()
            guard let data = boundedRetainedPhotoPreview(reference.id), validRetainedPhotoPreview(data,decode:false) else { unavailable += 1; continue }
            compared += 1
            if FileDigest.sha256(data) == digest, data == target {
                matches.insert(reference.id); times.insert(reference.correctedTime)
            }
        }
        try Task.checkCancellation()
        return CachedClockReferenceHints(method:CachedClockReferenceHints.algorithm,targetPhotoID:photoID,targetPreviewSHA256:digest,
            photoIDs:matches,comparedCount:compared,unavailableCount:unavailable,unknownTimeCount:referenceIDs.count-index.count,distinctTimeCount:times.count)
    }
    func boundedRetainedPhotoPreview(_ id: UUID) -> Data? {
        let root = url.appendingPathComponent("Thumbnails",isDirectory:true)
        guard let directory = try? root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              directory.isDirectory == true, directory.isSymbolicLink != true else { return nil }
        let path = thumbnailURL(id)
        guard let values = try? path.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...2_097_152).contains(size), let handle = try? FileHandle(forReadingFrom:path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount:2_097_153), data.count == size else { return nil }
        return data
    }
    func validRetainedPhotoPreview(_ data: Data, decode: Bool) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier, CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...640).contains(width), (1...640).contains(height) else { return false }
        if decode {
            guard let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
                  image.width == width, image.height == height else { return false }
        }
        return true
    }
}
