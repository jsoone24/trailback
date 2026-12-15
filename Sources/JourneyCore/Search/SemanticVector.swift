import Foundation

/// Unit vector with an exact provider/language/revision identity. Similarity is not confidence.
public struct SemanticVector: Sendable {
    public let identity: SentenceEmbeddingIdentity
    private let unitValues: [Double]

    public init(values: [Double], identity: SentenceEmbeddingIdentity) throws {
        guard (1...4096).contains(identity.dimension), identity.revision > 0,
              !identity.languageCode.isEmpty, identity.languageCode.count <= 16,
              values.count == identity.dimension, values.allSatisfy(\.isFinite),
              let scale = values.map({ abs($0) }).max(), scale > 0 else { throw LocalSemanticError.invalidVector }
        // Scale first so finite but very large/small vectors do not overflow/underflow the norm.
        let scaled = values.map { $0 / scale }
        let norm = sqrt(scaled.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0 else { throw LocalSemanticError.invalidVector }
        self.identity = identity; self.unitValues = scaled.map { $0 / norm }
    }

    public func similarity(to other: SemanticVector) throws -> Double {
        guard identity == other.identity else { throw LocalSemanticError.incompatibleVectors }
        let dot = zip(unitValues, other.unitValues).reduce(0) { $0 + $1.0 * $1.1 }
        return min(1, max(-1, dot))
    }
}
