import Foundation

public struct LibrarySnapshot: Sendable {
    public let manifest: LibraryManifest
    public let photos: [PhotoRecord]
    public let sources: [SourceStatus]
    public let unavailablePhotoIDs: Set<UUID>
    public let changedPhotoIDs: Set<UUID>
    public let temporal: TemporalSnapshot
    public let trips: TripSnapshot
    public let relationships: PhotoRelationships
    public let subjectsByPhoto: [UUID: [PhotoSubject]]
    public let photoContentIndex: PhotoContentIndex
    /// Records that could not be read when the library was read, and were left out.
    public var unreadableRecordCount = 0
}

public struct SourceStatus: Identifiable, Equatable, Sendable {
    public let record: SourceRecord
    public let resolvedPath: String
    public let isAvailable: Bool
    public var id: UUID { record.id }
}
