import Foundation

public struct SentenceEmbeddingIdentity: Hashable, Sendable {
    public let implementation = "apple-sentence-vector-v1"
    public let languageCode: String
    public let revision: Int
    public let dimension: Int

    public init(languageCode: String, revision: Int, dimension: Int) {
        self.languageCode = languageCode; self.revision = revision; self.dimension = dimension
    }
}
