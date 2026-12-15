import Foundation

/// Read-only membership proposal bound to the trip revision the traveler reviewed.
public struct TripPhotoAdditionPreview: Identifiable, Sendable {
    public var id: UUID { revision.id }
    public let revision: TripRevision
    public let candidates: [TripPhotoAdditionCandidate]
}
