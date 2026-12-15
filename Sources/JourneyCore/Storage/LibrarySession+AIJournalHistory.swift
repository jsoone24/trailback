import Foundation

extension LibrarySession {
    public func aiJournalSnapshot() throws -> AIJournalSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let value = try readAIJournalSnapshot(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAIJournalSnapshot() throws -> AIJournalSnapshot {
        try AIJournalSnapshot(jobs: database.entities("aiJournalJob", as: AIJournalJob.self), results: database.entities("aiJournalResult", as: AIJournalResult.self),
            reviews: database.entities("aiJournalReview", as: AIJournalReviewRevision.self), ledger: readAILedgerSnapshot())
    }
    @discardableResult public func enqueueAIJournal(input: AIJournalInput, prepared: AIPreparedJournalRequest, report: OllamaCapabilityReport,
                                              consentID: UUID? = nil, forceNew: Bool = false) throws -> AIJournalJob {
        try aiTransaction {
            try assertCurrentAIJournalInput(input)
            let expected = try rebuildAIJournalRequest(input: input, report: report, endpoint: prepared.request.endpoint)
            guard expected.body == prepared.body, expected.request.fingerprint == prepared.request.fingerprint,
                  prepared.inputFingerprint == input.fingerprint else { throw AILedgerError.requestMismatch }
            let state = try readAIJournalSnapshot()
            guard let policy = state.ledger.policy(for: .journal), policy.policy != .off else { throw AIPrivacyError.disabled }
            guard policy.providerID == prepared.request.providerID, policy.model == prepared.request.model else { throw AILedgerError.requestMismatch }
            let month = try aiMonth(Date())
            if !forceNew, let existing = state.jobs.last(where: { job in
                guard job.inputFingerprint == input.fingerprint, job.request.fingerprint == prepared.request.fingerprint else { return false }
                if state.state(for: job.id) == .completed { return true }
                guard policy.policy == .local, state.state(for: job.id) == .queued,
                      let reservation = state.ledger.reservations.first(where: { $0.id == job.reservationID }) else { return false }
                return reservation.policyRevisionID == policy.id && reservation.monthUTC == month
            }) { return existing }
            let id = UUID(), reservationID = UUID()
            _ = try reserveAIRequestRecord(prepared.request, consentID: consentID, idempotencyKey: reservationID, now: Date())
            let bodyID = try retainAIBytes(prepared.body, limit: 64 * 1024, kind: "aiJournalBlob")
            let job = AIJournalJob(id: id, reservationID: reservationID, context: input.context, inputFingerprint: input.fingerprint,
                request: prepared.request, modelReport: report, bodyRawID: bodyID, createdAt: Date())
            try database.insert(job, id: id, kind: "aiJournalJob"); return job
        }
    }
    public func aiJournalInput(jobID: UUID) throws -> AIJournalInput {
        guard let job = try readAIJournalSnapshot().jobs.first(where: { $0.id == jobID }) else { throw AIJournalError.invalidResponse }
        let input = try AIJournalInput(context: job.context)
        guard input.fingerprint == job.inputFingerprint else { throw AILedgerError.requestMismatch }
        let expected = try rebuildAIJournalRequest(input: input, report: job.modelReport, endpoint: job.request.endpoint)
        guard try readAIBytes(id: job.bodyRawID, digest: job.request.contextSHA256, limit: 64 * 1024) == expected.body,
              job.request.fingerprint == expected.request.fingerprint else { throw AILedgerError.requestMismatch }
        return input
    }
    public func aiJournalRawResponse(resultID: UUID) throws -> Data {
        guard let result = try database.entities("aiJournalResult", as: AIJournalResult.self).first(where: { $0.id == resultID }) else { throw AIJournalError.invalidResponse }
        return try readAIBytes(id: result.rawID, digest: result.responseSHA256, limit: OllamaPhotoAnalysis.maximumResponseBytes)
    }
    @discardableResult func recordAIJournalResponse(jobID: UUID, raw: Data) throws -> AIJournalResult {
        guard raw.count <= OllamaPhotoAnalysis.maximumResponseBytes else { throw AIJournalError.invalidResponse }
        return try aiTransaction {
            let state = try readAIJournalSnapshot()
            guard let job = state.jobs.first(where: { $0.id == jobID }), !state.results.contains(where: { $0.jobID == jobID }) else { throw AIJournalError.invalidResponse }
            _ = try aiJournalInput(jobID: jobID)
            var suggestion: AIJournalSuggestion?, issue: String?
            do { suggestion = try OllamaJournalAssistance.decode(raw, expectedModel: job.request.model, context: job.context) }
            catch { issue = AIJournalError.invalidResponse.localizedDescription }
            let digest = AIContentDigest.sha256(raw), rawID = try retainAIBytes(raw, limit: OllamaPhotoAnalysis.maximumResponseBytes, kind: "aiJournalBlob")
            let result = AIJournalResult(id: UUID(), jobID: jobID, rawID: rawID, responseSHA256: digest, suggestion: suggestion, validationIssue: issue, createdAt: Date())
            _ = try settleAIRequestRecord(reservationID: job.reservationID, outcome: issue == nil ? .succeeded : .failed, actualCostMicros: 0, responseSHA256: digest, now: Date())
            try database.insert(result, id: result.id, kind: "aiJournalResult"); return result
        }
    }
    @discardableResult public func reviewAIJournal(resultID: UUID, decision: AIJournalReviewRevision.Decision, text: String, reason: String) throws -> AIJournalReviewRevision {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000, text.count <= 8000 else { throw AIJournalError.invalidScope(String(localized: "검토 근거와 초안 길이를 확인하세요.")) }
        return try aiTransaction {
            let state = try readAIJournalSnapshot()
            guard let result = state.results.first(where: { $0.id == resultID }), result.validationIssue == nil,
                  let job = state.jobs.first(where: { $0.id == result.jobID }) else { throw AIJournalError.invalidResponse }
            guard decision == .dismiss || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || result.suggestion?.paragraphs.isEmpty == true else {
                throw AIJournalError.invalidScope(String(localized: "초안 내용을 남기거나 제외를 선택하세요."))
            }
            try assertCurrentAIJournalInput(aiJournalInput(jobID: job.id))
            guard try OllamaJournalAssistance.decode(aiJournalRawResponse(resultID: result.id), expectedModel: job.request.model, context: job.context) == result.suggestion else { throw AIJournalError.invalidResponse }
            let revision = AIJournalReviewRevision(id: UUID(), resultID: resultID, decision: decision, text: text, reason: reason, createdAt: Date(),
                supersedesID: state.reviews.last(where: { $0.resultID == result.id })?.id)
            try database.insert(revision, id: revision.id, kind: "aiJournalReview"); return revision
        }
    }
    public func validateCurrentAIJournalInput(jobID: UUID) throws { try assertCurrentAIJournalInput(aiJournalInput(jobID: jobID)) }
    func assertCurrentAIJournalInput(_ input: AIJournalInput) throws {
        let context = input.context
        let current = try readAIJournalInput(journalID: context.journalID, question: context.question,
            photoIDs: context.photos.map(\.id), knowledgeIDs: context.research.map(\.id), visitIDs: context.visits.map(\.id), routeIDs: context.routes.map(\.id),
            photoReviewIDs: context.sceneNotes.map(\.reviewID), includeNarrative: context.includesNarrative,
            allowSavedSources: context.allowSavedSources, usePhotoAssociations: context.version == AIJournalContext.photoAssociationVersion)
        guard current.fingerprint == input.fingerprint else { throw AIJournalError.staleInput }
    }
    private func rebuildAIJournalRequest(input: AIJournalInput, report: OllamaCapabilityReport, endpoint: URL) throws -> AIPreparedJournalRequest {
        guard endpoint.path == "/api/chat", var root = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw AILedgerError.requestMismatch }
        root.path = ""
        guard let url = root.url else { throw AILedgerError.requestMismatch }
        return try OllamaJournalAssistance.prepare(input: input, report: report, endpoint: url)
    }
}
