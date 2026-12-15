import Foundation

/// A model-authored proposal. Source citations are provenance, not verification of its prose.
public struct AIJournalSuggestion: Codable, Equatable, Sendable {
    public struct Citation: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable { case memory, photo, research, visit, route, sceneNote }
        public let kind: Kind
        public let id: UUID
    }
    public struct Paragraph: Codable, Equatable, Sendable {
        public let text: String
        public let citations: [Citation]
    }
    public let paragraphs: [Paragraph]
    public let questions: [String]
    public let limitations: [String]
    public var draftText: String { paragraphs.map(\.text).joined(separator: "\n\n") }
}

public struct AIPreparedJournalRequest: Sendable {
    public let inputFingerprint: String
    public let body: Data
    public let request: AIExecutionRequest
}
