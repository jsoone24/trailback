import Foundation

public struct LibrarySnapshot: Sendable {
    init(manifest: LibraryManifest, photos: [PhotoRecord], sources: [SourceStatus], looks: FolderLooks, temporal: TemporalSnapshot, trips: TripSnapshot,
         relationships: Late<PhotoRelationships>, subjectsByPhoto: [UUID: [PhotoSubject]], photoContentIndex: PhotoContentIndex, unreadableRecordCount: Int = 0,
         parts: [FolderPart] = []) {
        self.parts = parts
        self.manifest = manifest; self.photos = photos; self.sources = sources; self.looks = looks; self.temporal = temporal; self.trips = trips
        self.lateRelationships = relationships; self.subjectsByPhoto = subjectsByPhoto; self.photoContentIndex = photoContentIndex
        self.unreadableRecordCount = unreadableRecordCount
    }
    init(manifest: LibraryManifest, photos: [PhotoRecord], sources: [SourceStatus], unavailablePhotoIDs: Set<UUID>, changedPhotoIDs: Set<UUID>, temporal: TemporalSnapshot,
         trips: TripSnapshot, relationships: PhotoRelationships, subjectsByPhoto: [UUID: [PhotoSubject]], photoContentIndex: PhotoContentIndex, unreadableRecordCount: Int = 0) {
        self.init(manifest: manifest, photos: photos, sources: sources, looks: FolderLooks(.init(missing: unavailablePhotoIDs, changed: changedPhotoIDs)), temporal: temporal,
                  trips: trips, relationships: Late(relationships), subjectsByPhoto: subjectsByPhoto, photoContentIndex: photoContentIndex, unreadableRecordCount: unreadableRecordCount)
    }
    public let manifest: LibraryManifest
    public let photos: [PhotoRecord]
    public let sources: [SourceStatus]
    /// Which photos' originals are missing or changed on the drives. Looking at every original is file-system calls, so a snapshot made
    /// with `deferFolderLooks` has them done beside the reads that follow, and the first ask waits for them (the answer is the same).
    public var unavailablePhotoIDs: Set<UUID> { looks.value.missing }
    public var changedPhotoIDs: Set<UUID> { looks.value.changed }
    /// The changed photos among the folders `ids` lie in (a superset of `ids` that changed): waits only for those folders' looks, not for
    /// every folder's. Whatever asks needs only the changed ones among `ids`, so the answer serves it as `changedPhotoIDs` does.
    public func changedPhotoIDs(inSourcesOf ids: Set<UUID>) -> Set<UUID> {
        guard !parts.isEmpty else { return changedPhotoIDs }
        let wanted = Set(ids.compactMap { photosByID[$0]?.sourceID })
        return parts.filter { wanted.contains($0.sourceID) }.reduce(into: Set<UUID>()) { $0.formUnion($1.answer.value.changed) }
    }
    let parts: [FolderPart]
    public let temporal: TemporalSnapshot
    public let trips: TripSnapshot
    /// The raw/rendered pairs and duplicates: worked out beside the reads after a deferred snapshot, and waited for at the first ask
    /// (only the photo lists and a photo's details ask).
    public var relationships: PhotoRelationships { lateRelationships.value }
    let lateRelationships: Late<PhotoRelationships>
    public let subjectsByPhoto: [UUID: [PhotoSubject]]
    public let photoContentIndex: PhotoContentIndex
    let looks: FolderLooks
    /// Records that could not be read when the library was read, and were left out.
    public var unreadableRecordCount = 0
    private let indexes = PhotoIndexes()
    /// The photos by id (the first of a repeated id wins), made on the first ask of this snapshot and kept with it: a screen's
    /// reads each looked a few photos up in a table built from all of them.
    public var photosByID: [UUID: PhotoRecord] { indexes.byID(photos) }
    public var metadataByID: [UUID: PhotoMetadata] { indexes.metadata(photos) }
}

/// What looking at the photo folders' originals found: made now, or by work started earlier that the first ask waits for.
final class Late<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var made: Value?
    private var work: (@Sendable () -> Value)?
    init(_ value: Value) { made = value }
    init(later work: @escaping @Sendable () -> Value) { self.work = work }
    var value: Value {
        lock.lock(); defer { lock.unlock() }
        if let made { return made }
        let value = work!()
        made = value; work = nil
        return value
    }
}
/// One photo folder's look: its own part of the answer, waited for alone by `changedPhotoIDs(inSourcesOf:)`.
struct FolderPart: Sendable {
    let sourceID: UUID
    let answer: Late<FolderAnswer>
}
struct FolderAnswer: Sendable { var missing: Set<UUID>; var changed: Set<UUID> }
typealias FolderLooks = Late<FolderAnswer>

final class PhotoIndexes: @unchecked Sendable {
    private let lock = NSLock()
    private var record: [UUID: PhotoRecord]?, meta: [UUID: PhotoMetadata]?
    func byID(_ photos: [PhotoRecord]) -> [UUID: PhotoRecord] {
        lock.lock(); defer { lock.unlock() }
        if let record { return record }
        let made = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        record = made
        return made
    }
    func metadata(_ photos: [PhotoRecord]) -> [UUID: PhotoMetadata] {
        lock.lock(); defer { lock.unlock() }
        if let meta { return meta }
        let made = Dictionary(photos.map { ($0.id, $0.metadata) }, uniquingKeysWith: { first, _ in first })
        meta = made
        return made
    }
}

public struct SourceStatus: Identifiable, Equatable, Sendable {
    public let record: SourceRecord
    public let resolvedPath: String
    public let isAvailable: Bool
    public var id: UUID { record.id }
}
