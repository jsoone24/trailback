import Foundation

public struct PhotoSimilarityProgress: Sendable {
    public let processedCount: Int
    public let totalCount: Int
    public let comparedCount: Int
    public let cachedFeatureCount: Int
}
