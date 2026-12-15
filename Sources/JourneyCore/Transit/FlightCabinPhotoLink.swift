import Foundation

/// A human classification of the photo's scene, scoped to one exact ticket.
/// This never asserts that the aircraft was in the air or assigns a location.
public struct FlightCabinPhotoLink: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let ticketNoteID: UUID
    public let photoID: UUID
    public let photoFingerprint: FileFingerprint
    public let photoDigest: String?
    public let linked: Bool
    public let createdAt: Date
    public let supersedesID: UUID?

    public func refersTo(_ photo: PhotoRecord) -> Bool {
        photo.id == photoID && photo.fingerprint == photoFingerprint && photo.contentDigest == photoDigest
    }
}
