import Foundation

/// A capture-time match for human review, not evidence of a visited place.
public struct TripPhotoAdditionCandidate: Identifiable, Equatable, Sendable {
    public var id: UUID { photoID }
    public let photoID: UUID
    public let time: Date
    public let timeBasis: String
}
