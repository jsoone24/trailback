import Foundation

/// Identical retained preview bytes, not proof of identical originals or a shared capture instant.
public struct CachedClockReferenceHints: Sendable {
    public static let algorithm = "cached-preview-byte-equality-v1"
    public let method: String
    public let targetPhotoID: UUID
    public let targetPreviewSHA256: String
    public let photoIDs: Set<UUID>
    public let comparedCount: Int
    public let unavailableCount: Int
    public let unknownTimeCount: Int
    public let distinctTimeCount: Int
}
