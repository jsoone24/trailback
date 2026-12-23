import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage

/// Owns and serializes one NLEmbedding instance, which Apple documents as unsafe to share concurrently.
/// Uses an already available, pinned English revision; never requests a download or sends a model request.
public actor LocalSentenceEmbedder {
    private let embedding: NLEmbedding
    public nonisolated let identity: SentenceEmbeddingIdentity

    public static func availableEnglishRevisions() -> [Int] {
        Array(NLEmbedding.supportedSentenceEmbeddingRevisions(for: .english))
    }

    public init(revision: Int = 1) throws {
        guard revision > 0, Self.availableEnglishRevisions().contains(revision),
              let embedding = NLEmbedding.sentenceEmbedding(for: .english, revision: revision),
              embedding.revision == revision, (1...4096).contains(embedding.dimension) else { throw LocalSemanticError.unavailable }
        self.embedding = embedding
        self.identity = SentenceEmbeddingIdentity(languageCode: "en", revision: revision, dimension: embedding.dimension)
    }

    /// Format guard, not a language detector or proof of faithful translation. The bridge must supply English.
    public nonisolated static func validateEnglishInput(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 2000,
              text.unicodeScalars.allSatisfy({ (32...126).contains($0.value) || [9, 10, 13].contains($0.value) }) else {
            throw LocalSemanticError.invalidText
        }
    }

    public func vector(forEnglish text: String) throws -> SemanticVector {
        try Task.checkCancellation()
        try Self.validateEnglishInput(text)
        guard let values = embedding.vector(for: text) else { throw LocalSemanticError.invalidVector }
        try Task.checkCancellation()
        return try SemanticVector(values: values, identity: identity)
    }
}
#else

/// Off the Mac there is no built-in sentence embedding: the embedder reports itself unavailable
/// and search keeps to its other signals, as on a Mac without the English revision.
public actor LocalSentenceEmbedder {
    public nonisolated let identity: SentenceEmbeddingIdentity

    public static func availableEnglishRevisions() -> [Int] { [] }

    public init(revision: Int = 1) throws { throw LocalSemanticError.unavailable }

    public nonisolated static func validateEnglishInput(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 2000,
              text.unicodeScalars.allSatisfy({ (32...126).contains($0.value) || [9, 10, 13].contains($0.value) }) else {
            throw LocalSemanticError.invalidText
        }
    }

    public func vector(forEnglish text: String) throws -> SemanticVector { throw LocalSemanticError.unavailable }
}
#endif
