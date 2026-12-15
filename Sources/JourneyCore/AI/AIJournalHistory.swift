import Foundation

public struct AIJournalJob: Identifiable, Codable, Sendable {
    public let id: UUID
    public let reservationID: UUID
    public let context: AIJournalContext
    public let inputFingerprint: String
    public let request: AIExecutionRequest
    public let modelReport: OllamaCapabilityReport
    public let bodyRawID: UUID
    public let createdAt: Date
}
public struct AIJournalResult: Identifiable, Codable, Sendable {
    public let id: UUID
    public let jobID: UUID
    public let rawID: UUID
    public let responseSHA256: String
    public let suggestion: AIJournalSuggestion?
    public let validationIssue: String?
    public let createdAt: Date
}
public struct AIJournalReviewRevision: Identifiable, Codable, Sendable {
    public enum Decision: String, Codable, CaseIterable, Sendable { case keep, edit, dismiss }
    public let id: UUID
    public let resultID: UUID
    public let decision: Decision
    public let text: String
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
public struct AIJournalSnapshot: Sendable {
    public enum State: String, Sendable { case queued, completed, failed, cancelled, uncertain }
    public let jobs: [AIJournalJob]
    public let results: [AIJournalResult]
    public let reviews: [AIJournalReviewRevision]
    public let ledger: AILedgerSnapshot
    public func state(for jobID: UUID) -> State? {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return nil }
        if let result = results.last(where: { $0.jobID == jobID }) { return result.validationIssue == nil ? .completed : .failed }
        if let settlement = ledger.settlements.last(where: { $0.reservationID == job.reservationID }) {
            switch settlement.outcome { case .cancelled: return .cancelled; case .failed: return .failed; default: return .uncertain }
        }
        return ledger.claims.contains(where: { $0.reservationID == job.reservationID }) ? .uncertain : .queued
    }
}
