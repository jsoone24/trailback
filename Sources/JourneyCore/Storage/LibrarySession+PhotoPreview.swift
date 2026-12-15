import CoreGraphics
import Foundation
import ImageIO

extension LibrarySession {
    /// The largest long side the viewer asks of an original.
    public static let displayPreviewLimit = 6144
    /// How long the viewer waits for the originals' drive to answer before it keeps the stored preview.
    static let drivePatience: Duration = .milliseconds(1500)
    /// How long a decode may take once the drive has answered; a drive that stops mid-read is let go.
    static let decodePatience: Duration = .seconds(10)

    /// Read-only, bounded display image. A missing/changed source, or a drive that does not answer in time,
    /// retains the archived preview. Only the records are read on this actor: finding the folder and
    /// decoding the original run on the drive's own queue, so a stalled drive never holds the library.
    public func photoDisplayPreview(photoID: UUID, maxPixelSize: Int = 2048) async throws -> PhotoDisplayPreview? {
        try Task.checkCancellation()
        guard let photo = try database.photo(id: photoID) else { throw LibraryError.unavailable(String(localized: "photo.single", defaultValue: "사진")) }
        if let folder = try database.source(id: photo.sourceID) {
            let read = await Self.readOriginal(photo, in: folder, libraryURL: url,
                maxPixelSize: min(max(maxPixelSize, 256), Self.displayPreviewLimit))
            try Task.checkCancellation()
            if let renewed = read.renewedBookmark, var updated = try database.source(id: folder.id), updated.bookmark == folder.bookmark {
                updated.bookmark = renewed
                try? database.save(updated)
            }
            if let preview = read.preview { return preview }
        }
        // A received photo's viewing copy, else the stored preview.
        if let data = receivedPhotoData(for: photoID), let image = Self.decodeStored(data, maxPixelSize: maxPixelSize) {
            return PhotoDisplayPreview(image: image, isStoredPreview: true)
        }
        return thumbnailData(for: photoID).flatMap { Self.decodeStored($0) }.map { PhotoDisplayPreview(image: $0, isStoredPreview: true) }
    }

    private struct LocatedOriginal: Sendable {
        let access: ScopedAccess
        let url: URL
        let renewedBookmark: Data?
    }

    nonisolated private static func readOriginal(_ photo: PhotoRecord, in folder: SourceRecord, libraryURL: URL,
        maxPixelSize: Int) async -> (preview: PhotoDisplayPreview?, renewedBookmark: Data?) {
        let volume = folder.volumeID ?? folder.id.uuidString, fingerprint = photo.fingerprint
        guard fingerprint.bytes <= 512 * 1024 * 1024, let located = await DriveProbe.run(volume: volume, timeout: drivePatience, { abandoned -> LocatedOriginal? in
            guard !abandoned(), let found = locate(folder, libraryURL: libraryURL),
                  let original = try? SafePath.resolve(photo.relativePath, under: found.access.url),
                  !abandoned(), (try? FileFingerprint.read(original)) == fingerprint else { return nil }
            return LocatedOriginal(access: found.access, url: original, renewedBookmark: found.renewedBookmark)
        }) else { return (nil, nil) }
        let preview = await DriveProbe.run(volume: volume, timeout: decodePatience) { abandoned -> PhotoDisplayPreview? in
            withExtendedLifetime(located.access) { () -> PhotoDisplayPreview? in
                guard !abandoned(),
                      let source = CGImageSourceCreateWithURL(located.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                        kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                      !abandoned() else { return nil }
                // The file must still be the one the library knows, or the archived preview stands.
                return (try? FileFingerprint.read(located.url)) == fingerprint ? PhotoDisplayPreview(image: image, isStoredPreview: false) : nil
            }
        }
        return (preview, located.renewedBookmark)
    }

    nonisolated private static func decodeStored(_ data: Data, maxPixelSize: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        if let maxPixelSize { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
