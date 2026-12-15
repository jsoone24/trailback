import Foundation

public struct PhotoSimilarityResult: Identifiable, Codable, Sendable {
    public static let maximumMatches = 100
    public enum Outcome: String, Codable, Sendable { case completed, cancelled, failed }
    public let id: UUID
    public let jobID: UUID
    public let outcome: Outcome
    public let matches: [PhotoSimilarityMatch]
    public let comparedCount: Int
    public let cachedFeatureCount: Int
    public let failedPhotoIDs: [UUID]
    public let omittedCount: Int
    public let failure: String?
    public let createdAt: Date
}
