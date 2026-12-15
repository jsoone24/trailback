import Foundation

public struct AIPhotoJob: Identifiable, Codable, Sendable {
    public let id: UUID
    public let reservationID: UUID
    public let stage: AIPhotoAnalysisStage
    public let context: AIPhotoContext
    public let inputFingerprint: String
    public let request: AIExecutionRequest
    public let modelReport: OllamaCapabilityReport
    public let imageRawID: UUID
    public let bodyRawID: UUID
    public let sourceResultID: UUID?
    public let createdAt: Date
}
public struct AIPhotoResult: Identifiable, Codable, Sendable {
    public let id: UUID
    public let jobID: UUID
    public let rawID: UUID
    public let responseSHA256: String
    public let scene: AIVisualScene?
    public let correlation: AIPhotoCorrelation?
    public let validationIssue: String?
    public let createdAt: Date
}
public struct AIPhotoReviewRevision: Identifiable, Codable, Sendable {
    public enum Decision: String, Codable, CaseIterable, Sendable { case keep, edit, dismiss }
    public let id: UUID
    public let resultID: UUID
    public let decision: Decision
    public let text: String
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
public struct AIPhotoSnapshot: Sendable {
    public enum State: String, Sendable { case queued, completed, failed, cancelled, uncertain }
    public let jobs: [AIPhotoJob]
    public let results: [AIPhotoResult]
    public let reviews: [AIPhotoReviewRevision]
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

public extension AIPhotoSnapshot {
    /// One latest active reviewed scene per photo. Correlations, failed results
    /// and superseded/dismissed interpretations are not default chapter inputs.
    func chapterSceneReviews(photoIDs: Set<UUID>) -> [UUID: AIPhotoReviewRevision] {
        let jobsByID = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        let resultsByID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        var chosen: [UUID: AIPhotoReviewRevision] = [:]
        // Append order matches the photo browser: withdrawing the current
        // scene also removes an older interpretation from default chapter input.
        for review in reviews {
            guard let result = resultsByID[review.resultID], let job = jobsByID[result.jobID],
                  job.stage == .scene, photoIDs.contains(job.context.photoID) else { continue }
            if review.decision == .dismiss || review.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || result.validationIssue != nil || result.scene == nil {
                chosen.removeValue(forKey: job.context.photoID)
            } else { chosen[job.context.photoID] = review }
        }
        return chosen
    }
}
