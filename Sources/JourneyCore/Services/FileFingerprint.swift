import Foundation

public struct FileFingerprint: Codable, Equatable, Sendable {
    public let bytes: Int
    public let modified: Date

    /// Reads the file's current size and time. Foundation keeps resource values on the URL and clears
    /// them only when a run loop turns, which the import loop and its workers never do, so a second
    /// read on the same URL would return the first one and miss a change made in between.
    static func read(_ url: URL) throws -> Self {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, let modified = values.contentModificationDate else {
            throw LibraryError.unavailable(url.path)
        }
        return Self(bytes: bytes, modified: modified)
    }
}
