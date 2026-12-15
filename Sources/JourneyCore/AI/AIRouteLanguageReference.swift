import Foundation

public struct AIRouteLanguageReference: Codable, Equatable, Sendable {
    public let jobID: UUID
    public let resultID: UUID
    public let humanReviewID: UUID
    public let inputFingerprint: String
    public let responseSHA256: String
    public let model: String
    public let modelDigest: String
    public let templateVersion: String
}
