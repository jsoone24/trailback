import Foundation

public struct PhotoSimilarityMatch: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { reference.id }
    public let reference: PhotoSimilarityReference
    /// Smaller values rank first. This is not a probability or a metadata confidence score.
    public let distance: Float
}
