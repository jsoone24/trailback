import Foundation

/// The owner's "그대로 두기" for a time or camera problem that has no stored review candidate.
/// Append-only: undoing it records `kept: false`, and the latest record for a key wins.
struct PhotoMetadataReviewKeep: Codable, Sendable {
    let tripID: UUID
    let key: String
    let kept: Bool
    let createdAt: Date
}

extension LibrarySession {
    public func keptPhotoMetadataReviewKeys(tripID: UUID) throws -> Set<String> {
        var latest: [String: Bool] = [:]
        for record in try database.entities("photoMetadataKeep", as: PhotoMetadataReviewKeep.self) where record.tripID == tripID {
            latest[record.key] = record.kept
        }
        return Set(latest.filter(\.value).keys)
    }

    public func keepPhotoMetadataAsIs(tripID: UUID, keys: [String], kept: Bool) throws {
        guard !keys.isEmpty, keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 400 }) else { throw AIPhotoError.invalidContext }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let now = Date()
            for key in keys {
                try database.insert(PhotoMetadataReviewKeep(tripID: tripID, key: key, kept: kept, createdAt: now), id: UUID(), kind: "photoMetadataKeep")
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}
