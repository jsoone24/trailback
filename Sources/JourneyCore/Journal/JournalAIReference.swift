import Foundation

/// Records which reviewed proposal informed a human-edited revision; it does not assert
/// the final narrative is verbatim model output or that its claims were sensor-observed.
public struct JournalAIReference: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { humanReviewID }
    public let jobID: UUID
    public let resultID: UUID
    public let humanReviewID: UUID
    public let inputFingerprint: String
    public let responseSHA256: String
    public let reviewedTextSHA256: String
    public let model: String
    public let modelDigest: String
    public let templateVersion: String
}

/// Read-only preparation. Nothing is inserted into the journal before its explicit save.
public struct AIJournalAppendPreview: Sendable {
    public let journalID: UUID
    public let expectedJournalRevisionID: UUID
    public let text: String
    public let reference: JournalAIReference
}
