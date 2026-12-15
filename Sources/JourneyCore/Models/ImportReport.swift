import Foundation

/// Discovery has no known total; reading counts attempted candidates, including skipped files.
public enum PhotoImportProgress: Sendable, Equatable {
    case discovering(files: Int, photos: Int)
    case reading(completed: Int, total: Int)
}

public struct PhotoImportRetry: Sendable, Equatable {
    public enum Reason: Sendable { case deferred, failed }
    public let relativePath: String
    public let reason: Reason
}

public struct ImportReport: Sendable {
    public var imported = 0
    // Only identifiers survive the import, not decoded images or a second photo catalog.
    public private(set) var addedPhotoIDs: [UUID] = []
    public var addedPhotoExamples: [UUID] { Array(addedPhotoIDs.prefix(5)) }
    public private(set) var withCaptureTime = 0
    public private(set) var withCoordinates = 0
    public private(set) var withPreview = 0

    mutating func added(_ photo: PhotoRecord) {
        imported += 1
        addedPhotoIDs.append(photo.id)
        if photo.metadata.dayKey != nil { withCaptureTime += 1 }
        if let lat = photo.metadata.latitude, let lon = photo.metadata.longitude,
           (try? GeoCoordinate(latitude: lat, longitude: lon)) != nil { withCoordinates += 1 }
        if photo.previewIssue == nil { withPreview += 1 }
    }
    public var unchanged = 0
    public var changed = 0
    public var deferred = 0
    public var unsupported = 0
    public var failed = 0
    public var issues: [String] = []
    public internal(set) var retryPaths: [PhotoImportRetry] = []
    public internal(set) var requiresRescan = false
    public var summary: String {
        "\(imported) added · \(unchanged) unchanged · \(deferred) deferred · \(changed) changed · \(failed) failed · \(unsupported) unsupported"
    }
    mutating func issue(_ message: String) {
        if issues.count < 100 { issues.append(message) }
    }
    mutating func retry(_ path: String?, reason: PhotoImportRetry.Reason) {
        guard let path else { requiresRescan = true; return }
        guard !retryPaths.contains(where: { $0.relativePath == path }) else { return }
        if retryPaths.count < 512 { retryPaths.append(PhotoImportRetry(relativePath: path, reason: reason)) }
        else { requiresRescan = true }
    }
}
