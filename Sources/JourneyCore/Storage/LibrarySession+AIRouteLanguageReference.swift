import Foundation

extension LibrarySession {
    public func reviewedAIRouteLanguage(reviewID: UUID) throws -> AIRouteLanguageSuggestion {
        try readAIRouteLanguageReference(reviewID: reviewID).suggestion
    }
    func readAIRouteLanguageReference(reviewID: UUID) throws -> (reference: AIRouteLanguageReference, context: AIRouteLanguageContext, suggestion: AIRouteLanguageSuggestion) {
        let state = try readAIRouteLanguageSnapshot()
        guard let human = state.reviews.first(where: { $0.id == reviewID && $0.decision == .keep }),
              state.reviews.last(where: { $0.resultID == human.resultID })?.id == human.id,
              let result = state.results.first(where: { $0.id == human.resultID && $0.validationIssue == nil }),
              let job = state.jobs.first(where: { $0.id == result.jobID }), let suggestion = result.suggestion else { throw AIJournalError.invalidResponse }
        let input = try aiRouteLanguageInput(jobID: job.id)
        try assertCurrentAIRouteLanguageInput(input)
        guard try OllamaRouteLanguage.decode(aiRouteLanguageRawResponse(resultID: result.id), expectedModel: job.request.model, context: job.context, version: job.request.templateVersion) == suggestion else {
            throw AIJournalError.invalidResponse
        }
        return (.init(jobID: job.id, resultID: result.id, humanReviewID: human.id, inputFingerprint: job.inputFingerprint,
            responseSHA256: result.responseSHA256, model: job.request.model, modelDigest: job.request.modelDigest,
            templateVersion: job.request.templateVersion), job.context, suggestion)
    }
}
