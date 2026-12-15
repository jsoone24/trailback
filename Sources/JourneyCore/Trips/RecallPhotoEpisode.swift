import Foundation

/// Browsing organization only. A nearby-photo episode does not establish a visit.
public struct RecallPhotoEpisode: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case humanPlace, nearbyPhotos, unlocated, context }
    public var id: UUID { photos[0].id }
    public let photos: [TripPhotoMoment]
    public let kind: Kind
    public let context: RecallPhotoEpisodeContext?
    public var placeName: String? { kind == .humanPlace ? photos.first?.manualAnchor?.placeName.nonEmptyName : nil }
}
