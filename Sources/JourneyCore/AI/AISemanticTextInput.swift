import Foundation

/// Exact text-only scope for one query or one current human-reviewed description.
public struct AISemanticTextInput: Sendable {
    public enum Kind: String, Codable, Sendable { case query, description, matching }
    public struct Context: Codable, Sendable {
        public let version: String
        public let kind: Kind
        public let text: String
        public let photoID: UUID?
        public let reviewID: UUID?
        public let reviewSignature: String?
        public let descriptions: [Context]?

        init(version: String, kind: Kind, text: String, photoID: UUID?, reviewID: UUID?, reviewSignature: String?, descriptions: [Context]? = nil) {
            self.version = version; self.kind = kind; self.text = text; self.photoID = photoID
            self.reviewID = reviewID; self.reviewSignature = reviewSignature; self.descriptions = descriptions
        }
    }
    public let context: Context
    public let fingerprint: String

    public init(query: String) throws {
        try self.init(context: Context(version: "semantic-text-v1", kind: .query,
            text: query.trimmingCharacters(in: .whitespacesAndNewlines), photoID: nil, reviewID: nil, reviewSignature: nil))
    }

    public init(document: PhotoContentDocument) throws {
        guard Self.validDigest(document.originalSHA256), document.reviewedAt.timeIntervalSince1970.isFinite,
              !document.model.isEmpty, document.model.count <= 300 else { throw LocalSemanticError.invalidScope }
        try self.init(context: Context(version: "semantic-text-v1", kind: .description, text: document.text,
            photoID: document.photoID, reviewID: document.reviewID, reviewSignature: Self.signature(document)))
    }

    public init(query: String, documents: [PhotoContentDocument]) throws {
        guard (1...8).contains(documents.count), Set(documents.map(\.photoID)).count == documents.count else { throw LocalSemanticError.invalidScope }
        let descriptions = try documents.sorted { $0.photoID.uuidString < $1.photoID.uuidString }.map { try Self(document: $0).context }
        try self.init(context: Context(version: "semantic-text-v1", kind: .matching, text: query.trimmingCharacters(in: .whitespacesAndNewlines),
            photoID: nil, reviewID: nil, reviewSignature: nil, descriptions: descriptions))
    }

    public init(context: Context) throws {
        guard context.version == "semantic-text-v1",
              !context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              context.text.utf8.count <= (context.kind == .description ? 6000 : 2000),
              !context.text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && ![9, 10, 13].contains($0.value) }) else {
            throw LocalSemanticError.invalidText
        }
        switch context.kind {
        case .query:
            guard context.photoID == nil, context.reviewID == nil, context.reviewSignature == nil, context.descriptions == nil else { throw LocalSemanticError.invalidScope }
        case .description:
            guard context.photoID != nil, context.reviewID != nil, context.reviewSignature.map(Self.validDigest) == true, context.descriptions == nil else { throw LocalSemanticError.invalidScope }
        case .matching:
            guard context.photoID == nil, context.reviewID == nil, context.reviewSignature == nil,
                  let descriptions = context.descriptions, (1...8).contains(descriptions.count),
                  descriptions.allSatisfy({ $0.kind == .description && $0.descriptions == nil }),
                  Set(descriptions.compactMap(\.photoID)).count == descriptions.count else { throw LocalSemanticError.invalidScope }
            for description in descriptions { _ = try Self(context: description) }
        }
        self.context = context; self.fingerprint = AIContentDigest.sha256(try Self.encode(context))
    }

    public func canonicalData() throws -> Data { try Self.encode(context) }

    public func matchesCurrentDescription(in index: PhotoContentIndex) -> Bool {
        if context.kind == .matching {
            guard let descriptions = context.descriptions, !descriptions.isEmpty else { return false }
            return descriptions.allSatisfy { (try? Self(context: $0).matchesCurrentDescription(in: index)) == true }
        }
        guard context.kind == .description, !index.historyUnavailable, let id = context.photoID,
              let current = index.document(for: id), current.reviewID == context.reviewID, current.text == context.text else { return false }
        return (try? Self.signature(current)) == context.reviewSignature
    }

    private static func signature(_ document: PhotoContentDocument) throws -> String {
        struct Identity: Encodable {
            let photoID: UUID; let jobID: UUID; let resultID: UUID; let reviewID: UUID
            let originalSHA256: String; let text: String; let model: String; let reviewedAt: Date
        }
        let identity = Identity(photoID: document.photoID, jobID: document.jobID, resultID: document.resultID, reviewID: document.reviewID,
            originalSHA256: document.originalSHA256, text: document.text, model: document.model, reviewedAt: document.reviewedAt)
        return AIContentDigest.sha256(try encode(identity))
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(value)
    }

    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }
}
