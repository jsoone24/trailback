import Foundation

extension LibrarySession {
    public func aiRouteLanguageSnapshot() throws -> AIRouteLanguageSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let value = try readAIRouteLanguageSnapshot(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAIRouteLanguageSnapshot() throws -> AIRouteLanguageSnapshot {
        try AIRouteLanguageSnapshot(jobs: database.entities("aiRouteLanguageJob", as: AIRouteLanguageJob.self), results: database.entities("aiRouteLanguageResult", as: AIRouteLanguageResult.self),
            reviews: database.entities("aiRouteLanguageReview", as: AIRouteLanguageReviewRevision.self), ledger: readAILedgerSnapshot())
    }
    @discardableResult public func enqueueAIRouteLanguage(input: AIRouteLanguageInput, prepared: AIPreparedJournalRequest, report: OllamaCapabilityReport,
                                              consentID: UUID? = nil, forceNew: Bool = false) throws -> AIRouteLanguageJob {
        try aiTransaction {
            try assertCurrentAIRouteLanguageInput(input)
            let expected = try rebuildAIRouteLanguageRequest(input: input, report: report, endpoint: prepared.request.endpoint)
            guard expected.body == prepared.body, expected.request.fingerprint == prepared.request.fingerprint,
                  prepared.inputFingerprint == input.fingerprint else { throw AILedgerError.requestMismatch }
            let state = try readAIRouteLanguageSnapshot()
            guard let policy = state.ledger.policy(for: .evidenceCorrelation), policy.policy != .off else { throw AIPrivacyError.disabled }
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
            let bodyID = try retainAIBytes(prepared.body, limit: 64 * 1024, kind: "aiRouteLanguageBlob")
            let job = AIRouteLanguageJob(id: id, reservationID: reservationID, context: input.context, inputFingerprint: input.fingerprint,
                request: prepared.request, modelReport: report, bodyRawID: bodyID, createdAt: Date())
            try database.insert(job, id: id, kind: "aiRouteLanguageJob"); return job
        }
    }
    public func aiRouteLanguageInput(jobID: UUID) throws -> AIRouteLanguageInput {
        guard let job = try readAIRouteLanguageSnapshot().jobs.first(where: { $0.id == jobID }) else { throw AIJournalError.invalidResponse }
        let input = try AIRouteLanguageInput(context: job.context)
        guard input.fingerprint == job.inputFingerprint else { throw AILedgerError.requestMismatch }
        let expected = try rebuildAIRouteLanguageRequest(input: input, report: job.modelReport, endpoint: job.request.endpoint, version: job.request.templateVersion)
        guard try readAIBytes(id: job.bodyRawID, digest: job.request.contextSHA256, limit: 64 * 1024) == expected.body,
              job.request.fingerprint == expected.request.fingerprint else { throw AILedgerError.requestMismatch }
        return input
    }
    public func aiRouteLanguageRawResponse(resultID: UUID) throws -> Data {
        guard let result = try database.entities("aiRouteLanguageResult", as: AIRouteLanguageResult.self).first(where: { $0.id == resultID }) else { throw AIJournalError.invalidResponse }
        return try readAIBytes(id: result.rawID, digest: result.responseSHA256, limit: OllamaPhotoAnalysis.maximumResponseBytes)
    }
    @discardableResult func recordAIRouteLanguageResponse(jobID: UUID, raw: Data) throws -> AIRouteLanguageResult {
        guard raw.count <= OllamaPhotoAnalysis.maximumResponseBytes else { throw AIJournalError.invalidResponse }
        return try aiTransaction {
            let state = try readAIRouteLanguageSnapshot()
            guard let job = state.jobs.first(where: { $0.id == jobID }), !state.results.contains(where: { $0.jobID == jobID }) else { throw AIJournalError.invalidResponse }
            _ = try aiRouteLanguageInput(jobID: jobID)
            var suggestion: AIRouteLanguageSuggestion?, issue: String?
            do { suggestion = try OllamaRouteLanguage.decode(raw, expectedModel: job.request.model, context: job.context, version: job.request.templateVersion) }
            catch { issue = AIJournalError.invalidResponse.localizedDescription }
            let digest = AIContentDigest.sha256(raw), rawID = try retainAIBytes(raw, limit: OllamaPhotoAnalysis.maximumResponseBytes, kind: "aiRouteLanguageBlob")
            let result = AIRouteLanguageResult(id: UUID(), jobID: jobID, rawID: rawID, responseSHA256: digest, suggestion: suggestion, validationIssue: issue, createdAt: Date())
            _ = try settleAIRequestRecord(reservationID: job.reservationID, outcome: issue == nil ? .succeeded : .failed, actualCostMicros: 0, responseSHA256: digest, now: Date())
            try database.insert(result, id: result.id, kind: "aiRouteLanguageResult"); return result
        }
    }
    @discardableResult public func reviewAIRouteLanguage(resultID: UUID, decision: AIRouteLanguageReviewRevision.Decision, reason: String) throws -> AIRouteLanguageReviewRevision {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000 else { throw AIJournalError.invalidScope(String(localized: "경로 설명 검토 근거를 입력하세요.")) }
        return try aiTransaction {
            let state = try readAIRouteLanguageSnapshot()
            guard let result = state.results.first(where: { $0.id == resultID }), result.validationIssue == nil,
                  let job = state.jobs.first(where: { $0.id == result.jobID }) else { throw AIJournalError.invalidResponse }
            try assertCurrentAIRouteLanguageInput(aiRouteLanguageInput(jobID: job.id))
            guard try OllamaRouteLanguage.decode(aiRouteLanguageRawResponse(resultID: result.id), expectedModel: job.request.model, context: job.context, version: job.request.templateVersion) == result.suggestion else { throw AIJournalError.invalidResponse }
            let revision = AIRouteLanguageReviewRevision(id: UUID(), resultID: resultID, decision: decision, reason: reason, createdAt: Date(),
                supersedesID: state.reviews.last(where: { $0.resultID == result.id })?.id)
            try database.insert(revision, id: revision.id, kind: "aiRouteLanguageReview"); return revision
        }
    }
    public func validateCurrentAIRouteLanguageInput(jobID: UUID) throws { try assertCurrentAIRouteLanguageInput(aiRouteLanguageInput(jobID: jobID)) }
    private func rebuildAIRouteLanguageRequest(input: AIRouteLanguageInput, report: OllamaCapabilityReport, endpoint: URL,
        version: String = OllamaRouteLanguage.templateVersion) throws -> AIPreparedJournalRequest {
        guard endpoint.path == "/api/chat", var root = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw AILedgerError.requestMismatch }
        root.path = ""
        guard let url = root.url else { throw AILedgerError.requestMismatch }
        return try OllamaRouteLanguage.prepare(input: input, report: report, endpoint: url, version: version)
    }
}
