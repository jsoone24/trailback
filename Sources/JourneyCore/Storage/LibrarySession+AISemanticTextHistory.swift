import Foundation

extension LibrarySession {
    public func aiSemanticTextSnapshot() throws -> AISemanticTextSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let value = try readAISemanticTextSnapshot(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }

    func readAISemanticTextSnapshot() throws -> AISemanticTextSnapshot {
        let jobs = try database.entities("aiSemanticTextJob", as: AISemanticTextJob.self)
        let results = try database.entities("aiSemanticTextResult", as: AISemanticTextResult.self)
        guard Set(jobs.map(\.id)).count == jobs.count, Set(results.map(\.id)).count == results.count else { throw LocalSemanticError.invalidScope }
        return try AISemanticTextSnapshot(jobs: jobs, results: results, ledger: readAILedgerSnapshot())
    }

    @discardableResult public func enqueueAISemanticText(input: AISemanticTextInput, prepared: AIPreparedSemanticTextRequest,
        report: OllamaCapabilityReport, consentID: UUID? = nil, forceNew: Bool = false) throws -> AISemanticTextJob {
        try aiTransaction {
            try assertCurrentAISemanticInput(input)
            let expected = try rebuildAISemanticTextRequest(input: input, report: report, endpoint: prepared.request.endpoint)
            guard expected.body == prepared.body, expected.request.fingerprint == prepared.request.fingerprint,
                  prepared.inputFingerprint == input.fingerprint else { throw AILedgerError.requestMismatch }
            let state = try readAISemanticTextSnapshot()
            guard let policy = state.ledger.policy(for: .photoSearch), policy.policy != .off else { throw AIPrivacyError.disabled }
            guard policy.providerID == prepared.request.providerID, policy.model == prepared.request.model else { throw AILedgerError.requestMismatch }
            let month = try aiMonth(Date())
            if !forceNew, let existing = state.jobs.last(where: { job in
                guard job.inputFingerprint == input.fingerprint, job.request.fingerprint == prepared.request.fingerprint else { return false }
                if state.state(for: job.id) == .completed { return true }
                guard policy.policy == .local, state.state(for: job.id) == .queued,
                      let reservation = state.ledger.reservations.first(where: { $0.id == job.reservationID }) else { return false }
                return reservation.policyRevisionID == policy.id && reservation.monthUTC == month
            }) {
                if state.state(for: existing.id) == .completed {
                    if existing.context.kind == .matching { _ = try validatedAISemanticMatches(jobID: existing.id) }
                    else { _ = try validatedAISemanticText(jobID: existing.id) }
                }
                return existing
            }
            let id = UUID(), reservationID = UUID()
            _ = try reserveAIRequestRecord(prepared.request, consentID: consentID, idempotencyKey: reservationID, now: Date())
            let bodyID = try retainAIBytes(prepared.body, limit: 16 * 1024, kind: "aiSemanticTextBlob")
            let job = AISemanticTextJob(id: id, reservationID: reservationID, context: input.context, inputFingerprint: input.fingerprint,
                request: prepared.request, modelReport: report, bodyRawID: bodyID, createdAt: Date())
            try database.insert(job, id: id, kind: "aiSemanticTextJob"); return job
        }
    }

    public func aiSemanticTextRawResponse(resultID: UUID) throws -> Data {
        guard let result = try readAISemanticTextSnapshot().results.first(where: { $0.id == resultID }) else { throw LocalSemanticError.invalidResponse }
        return try readAIBytes(id: result.rawID, digest: result.responseSHA256, limit: OllamaPhotoAnalysis.maximumResponseBytes)
    }

    public func validatedAISemanticText(jobID: UUID) throws -> String {
        let input = try aiSemanticTextInput(jobID: jobID)
        guard input.context.kind != .matching else { throw LocalSemanticError.invalidScope }
        try assertCurrentAISemanticInput(input)
        let state = try readAISemanticTextSnapshot()
        guard let job = state.jobs.first(where: { $0.id == jobID }), let result = state.results.last(where: { $0.jobID == jobID }),
              result.validationIssue == nil, let english = result.englishText,
              try OllamaSemanticTextBridge.decode(aiSemanticTextRawResponse(resultID: result.id), expectedModel: job.request.model) == english else {
            throw LocalSemanticError.invalidResponse
        }
        return english
    }

    public func validatedAISemanticMatches(jobID: UUID) throws -> [AISemanticMatch] {
        let input = try aiSemanticTextInput(jobID: jobID)
        guard input.context.kind == .matching else { throw LocalSemanticError.invalidScope }
        try assertCurrentAISemanticInput(input)
        let state = try readAISemanticTextSnapshot()
        guard let job = state.jobs.first(where: { $0.id == jobID }), let result = state.results.last(where: { $0.jobID == jobID }),
              result.validationIssue == nil, let matches = result.matches,
              try OllamaSemanticTextBridge.decodeMatches(aiSemanticTextRawResponse(resultID: result.id), expectedModel: job.request.model, input: input) == matches else {
            throw LocalSemanticError.invalidResponse
        }
        return matches
    }

    @discardableResult func recordAISemanticTextResponse(jobID: UUID, raw: Data) throws -> AISemanticTextResult {
        guard raw.count <= OllamaPhotoAnalysis.maximumResponseBytes else { throw LocalSemanticError.invalidResponse }
        return try aiTransaction {
            let state = try readAISemanticTextSnapshot()
            guard let job = state.jobs.first(where: { $0.id == jobID }), !state.results.contains(where: { $0.jobID == jobID }) else { throw LocalSemanticError.invalidScope }
            let input = try aiSemanticTextInput(jobID: jobID)
            var english: String?, matches: [AISemanticMatch]?, issue: String?
            do {
                if input.context.kind == .matching { matches = try OllamaSemanticTextBridge.decodeMatches(raw, expectedModel: job.request.model, input: input) }
                else { english = try OllamaSemanticTextBridge.decode(raw, expectedModel: job.request.model) }
            }
            catch { issue = LocalSemanticError.invalidResponse.localizedDescription }
            let digest = AIContentDigest.sha256(raw), rawID = try retainAIBytes(raw, limit: OllamaPhotoAnalysis.maximumResponseBytes, kind: "aiSemanticTextBlob")
            let result = AISemanticTextResult(id: UUID(), jobID: jobID, rawID: rawID, responseSHA256: digest,
                englishText: english, matches: matches, validationIssue: issue, createdAt: Date())
            _ = try settleAIRequestRecord(reservationID: job.reservationID, outcome: issue == nil ? .succeeded : .failed, actualCostMicros: 0, responseSHA256: digest, now: Date())
            try database.insert(result, id: result.id, kind: "aiSemanticTextResult"); return result
        }
    }
}
