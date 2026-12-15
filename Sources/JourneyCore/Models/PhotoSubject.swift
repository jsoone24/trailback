import Foundation

/// A person's identification of what is visible in a photo. The optional map
/// reference identifies the subject, never the camera, a visit, or a waypoint.
public struct PhotoSubject: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let photoID: UUID
    public let originalSHA256: String?
    public let fingerprint: FileFingerprint
    public let name: String
    public let mapPlace: PhotoMapPlaceReference?
    public let aiReview: AIPhotoPlaceReference?
    public let recordedAt: Date
    public let removesID: UUID?

    static func active(_ history: [Self], photos: [PhotoRecord]) -> [UUID: [Self]] {
        guard !history.isEmpty else { return [:] }
        let removed = Set(history.compactMap(\.removesID))
        let records = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        return Dictionary(grouping: history.filter { subject in
            guard subject.removesID == nil, !removed.contains(subject.id),
                  let photo = records[subject.photoID] else { return false }
            return subject.originalSHA256 == photo.contentDigest &&
                (subject.originalSHA256 != nil || subject.fingerprint == photo.fingerprint)
        }, by: \.photoID)
    }
}
