import Foundation

public struct AISemanticTextJob: Identifiable, Codable, Sendable {
    public let id: UUID
    public let reservationID: UUID
    public let context: AISemanticTextInput.Context
    public let inputFingerprint: String
    public let request: AIExecutionRequest
    public let modelReport: OllamaCapabilityReport
    public let bodyRawID: UUID
    public let createdAt: Date
}

public struct AISemanticTextResult: Identifiable, Codable, Sendable {
    public let id: UUID
    public let jobID: UUID
    public let rawID: UUID
    public let responseSHA256: String
    public let englishText: String?
    public let matches: [AISemanticMatch]?
    public let validationIssue: String?
    public let createdAt: Date

    init(id: UUID, jobID: UUID, rawID: UUID, responseSHA256: String, englishText: String?, matches: [AISemanticMatch]? = nil, validationIssue: String?, createdAt: Date) {
        self.id = id; self.jobID = jobID; self.rawID = rawID; self.responseSHA256 = responseSHA256
        self.englishText = englishText; self.matches = matches; self.validationIssue = validationIssue; self.createdAt = createdAt
    }
}

public struct AISemanticTextSnapshot: Sendable {
    public enum State: String, Sendable { case queued, completed, failed, cancelled, uncertain }
    public let jobs: [AISemanticTextJob]
    public let results: [AISemanticTextResult]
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
