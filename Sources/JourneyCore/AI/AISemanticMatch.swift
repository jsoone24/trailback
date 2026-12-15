import Foundation

/// A model's suggested relation to saved human words, never a confirmed visit or visual observation.
public struct AISemanticMatch: Codable, Equatable, Sendable {
    public let photoID: UUID
    public let reviewID: UUID
    public let reason: String
}
