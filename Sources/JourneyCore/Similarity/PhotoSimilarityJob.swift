import Foundation

public struct PhotoSimilarityJob: Identifiable, Codable, Sendable {
    public let id: UUID
    public let reservationID: UUID
    public let policyRevisionID: UUID
    public let request: AIExecutionRequest
    public let scopeRawID: UUID
    public let createdAt: Date
}
