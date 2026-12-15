import Foundation

/// Source attribution for a human place association, never AI-generated coordinates.
public struct AIPhotoPlaceReference: Codable, Equatable, Sendable {
    public let photoID: UUID
    public let originalSHA256: String
    public let jobID: UUID
    public let resultID: UUID
    public let responseSHA256: String
    public let reviewID: UUID
    public let reviewSHA256: String
    public let model: String
    public let templateVersion: String
}
