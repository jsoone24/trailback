import Foundation

extension LibrarySession {
    /// A historical reference remains readable even after the journal has been edited again.
    /// It verifies the retained request, response and exact human revision, without claiming freshness.
    public func aiJournalReferencedReview(_ reference: JournalAIReference) throws -> AIJournalReviewRevision {
        let state = try readAIJournalSnapshot()
        guard let human = state.reviews.first(where: { $0.id == reference.humanReviewID }), human.decision != .dismiss,
              let result = state.results.first(where: { $0.id == human.resultID && $0.id == reference.resultID }), result.validationIssue == nil,
              let job = state.jobs.first(where: { $0.id == result.jobID && $0.id == reference.jobID }) else { throw AIJournalError.invalidResponse }
        _ = try aiJournalInput(jobID: job.id)
        guard reference == journalAIReference(job: job, result: result, human: human),
              try OllamaJournalAssistance.decode(aiJournalRawResponse(resultID: result.id), expectedModel: job.request.model, context: job.context) == result.suggestion else { throw AIJournalError.invalidResponse }
        return human
    }
    public func prepareAIJournalAppend(journalID: UUID, reviewID: UUID) throws -> AIJournalAppendPreview {
        try database.execute("BEGIN DEFERRED")
        do { let value = try readAIJournalAppend(journalID: journalID, reviewID: reviewID); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAIJournalAppend(journalID: UUID, reviewID: UUID) throws -> AIJournalAppendPreview {
        let state = try readAIJournalSnapshot()
        guard let human = state.reviews.first(where: { $0.id == reviewID }), human.decision != .dismiss,
              !human.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              state.reviews.last(where: { $0.resultID == human.resultID })?.id == reviewID,
              let result = state.results.first(where: { $0.id == human.resultID }), result.validationIssue == nil,
              let job = state.jobs.first(where: { $0.id == result.jobID }), job.context.journalID == journalID else {
            throw AIJournalError.invalidScope(String(localized: "이 하루 기록의 최신 검토 초안만 추가할 수 있습니다. 제외했거나 바뀐 검토를 확인하세요."))
        }
        let input = try aiJournalInput(jobID: job.id)
        try assertCurrentAIJournalInput(input)
        guard try OllamaJournalAssistance.decode(aiJournalRawResponse(resultID: result.id), expectedModel: job.request.model, context: job.context) == result.suggestion else {
            throw AIJournalError.invalidResponse
        }
        let reference = journalAIReference(job: job, result: result, human: human)
        return AIJournalAppendPreview(journalID: journalID, expectedJournalRevisionID: job.context.journalRevisionID, text: human.text, reference: reference)
    }
    private func journalAIReference(job: AIJournalJob, result: AIJournalResult, human: AIJournalReviewRevision) -> JournalAIReference {
        JournalAIReference(jobID: job.id, resultID: result.id, humanReviewID: human.id, inputFingerprint: job.inputFingerprint,
            responseSHA256: result.responseSHA256, reviewedTextSHA256: AIContentDigest.sha256(Data(human.text.utf8)),
            model: job.request.model, modelDigest: job.request.modelDigest, templateVersion: job.request.templateVersion)
    }
}
