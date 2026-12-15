import Foundation

extension LibrarySession {
    public func aiPhotoSnapshot() throws -> AIPhotoSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let value = try readAIPhotoSnapshot(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAIPhotoSnapshot() throws -> AIPhotoSnapshot {
        try AIPhotoSnapshot(jobs: database.entities("aiPhotoJob", as: AIPhotoJob.self), results: database.entities("aiPhotoResult", as: AIPhotoResult.self),
            reviews: database.entities("aiPhotoReview", as: AIPhotoReviewRevision.self), ledger: readAILedgerSnapshot())
    }
    /// Queuing retains the exact approved bytes and atomically reserves consent/budget, but never transmits.
    @discardableResult public func enqueueAIPhoto(input: AIPhotoInput, prepared: AIPreparedPhotoRequest, report: OllamaCapabilityReport,
        sourceResultID: UUID? = nil, consentID: UUID? = nil, forceNew: Bool = false) throws -> AIPhotoJob {
        return try aiTransaction {
            try assertCurrentAIPhotoInput(input)
            let scene = try sourceResultID.map { try retainedAIScene(resultID:$0,input:input,templateVersion:prepared.request.templateVersion) }
            let expected = try rebuiltAIPhotoRequest(input: input, stage: prepared.stage, report: report, endpoint: prepared.request.endpoint, scene: scene, templateVersion: prepared.request.templateVersion)
            guard expected.body == prepared.body, expected.request.fingerprint == prepared.request.fingerprint,
                  prepared.photoInputFingerprint == input.fingerprint else { throw AILedgerError.requestMismatch }
            let state = try readAIPhotoSnapshot()
            // Off also prevents queuing/cache reuse, but existing records remain readable through aiPhotoSnapshot.
            guard let policy = state.ledger.policy(for: prepared.request.feature), policy.policy != .off else { throw AIPrivacyError.disabled }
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
            let imageID = try retainAIBytes(input.imageJPEG, limit: 2 * 1024 * 1024)
            let bodyID = try retainAIBytes(prepared.body, limit: 3 * 1024 * 1024)
            let job = AIPhotoJob(id: id, reservationID: reservationID, stage: prepared.stage, context: input.context, inputFingerprint: input.fingerprint, request: prepared.request,
                modelReport: report, imageRawID: imageID, bodyRawID: bodyID, sourceResultID: sourceResultID, createdAt: Date())
            guard try JSONEncoder().encode(job).count <= 128 * 1024 else { throw AIPhotoError.invalidContext }
            try database.insert(job, id: id, kind: "aiPhotoJob"); return job
        }
    }
    @discardableResult public func enqueueAIPhotoCorrelation(sceneResultID: UUID, report: OllamaCapabilityReport, endpoint: URL,
        consentID: UUID? = nil, forceNew: Bool = false) throws -> AIPhotoJob {
        let state = try readAIPhotoSnapshot()
        guard let result = state.results.first(where: { $0.id == sceneResultID }), let parent = state.jobs.first(where: { $0.id == result.jobID }),
              parent.stage == .scene else { throw AIPhotoError.invalidContext }
        let input = try aiPhotoInput(jobID: parent.id)
        let scene = try retainedAIScene(resultID: sceneResultID, inputFingerprint: input.fingerprint)
        let prepared = try OllamaPhotoAnalysis.prepareCorrelation(input: input, scene: scene, report: report, endpoint: endpoint)
        return try enqueueAIPhoto(input: input, prepared: prepared, report: report, sourceResultID: sceneResultID, consentID: consentID, forceNew: forceNew)
    }
    /// New template only: the saved scene is an unconditioned reading of the same exact image.
    public func prepareAIPhotoMapPlaceCorrelation(input:AIPhotoInput,sceneResultID:UUID,report:OllamaCapabilityReport,endpoint:URL) throws -> AIPreparedPhotoRequest {
        try assertCurrentAIPhotoInput(input)
        let scene = try retainedAIScene(resultID:sceneResultID,input:input,templateVersion:OllamaPhotoAnalysis.mapPlaceCorrelationTemplateVersion)
        return try OllamaPhotoAnalysis.prepareMapPlaceCorrelation(input:input,scene:scene,report:report,endpoint:endpoint)
    }
    public func aiPhotoInput(jobID: UUID) throws -> AIPhotoInput {
        try aiPhotoInput(jobID:jobID,state:readAIPhotoSnapshot())
    }
    func aiPhotoInput(jobID: UUID, state: AIPhotoSnapshot) throws -> AIPhotoInput {
        guard let job = state.jobs.first(where: { $0.id == jobID }) else { throw AIPhotoError.invalidContext }
        let image = try readAIBytes(id: job.imageRawID, digest: job.context.imageSHA256, limit: 2 * 1024 * 1024)
        let input = try AIPhotoInput(imageJPEG: image, context: job.context)
        guard input.fingerprint == job.inputFingerprint else { throw AIPhotoError.invalidContext }
        let scene = try job.sourceResultID.map { try retainedAIScene(resultID:$0,input:input,templateVersion:job.request.templateVersion,state:state) }
        let expected = try rebuiltAIPhotoRequest(input: input, stage: job.stage, report: job.modelReport, endpoint: job.request.endpoint, scene: scene, templateVersion: job.request.templateVersion)
        let body = try readAIBytes(id: job.bodyRawID, digest: job.request.contextSHA256, limit: 3 * 1024 * 1024)
        guard expected.body == body, expected.request.fingerprint == job.request.fingerprint else { throw AILedgerError.requestMismatch }
        return input
    }
    func aiPhotoBody(job: AIPhotoJob) throws -> Data {
        _ = try aiPhotoInput(jobID: job.id)
        return try readAIBytes(id: job.bodyRawID, digest: job.request.contextSHA256, limit: 3 * 1024 * 1024)
    }
    public func aiPhotoRawResponse(resultID: UUID) throws -> Data {
        guard let result = try database.entities("aiPhotoResult", as: AIPhotoResult.self).first(where: { $0.id == resultID }) else { throw AIPhotoError.invalidContext }
        return try aiPhotoRawResponse(result:result)
    }
    func aiPhotoRawResponse(result: AIPhotoResult) throws -> Data {
        return try readAIBytes(id: result.rawID, digest: result.responseSHA256, limit: OllamaPhotoAnalysis.maximumResponseBytes)
    }
    /// Runtime-only completion. Raw data, validated interpretation and ledger settlement commit together.
    /// Test fixtures may call this after an explicitly authored claim; that is not model-execution evidence.
    @discardableResult func recordAIPhotoResponse(jobID: UUID, raw: Data) throws -> AIPhotoResult {
        guard raw.count <= OllamaPhotoAnalysis.maximumResponseBytes else { throw AIPhotoError.invalidResponse }
        return try aiTransaction {
            let state = try readAIPhotoSnapshot()
            guard let job = state.jobs.first(where: { $0.id == jobID }), !state.results.contains(where: { $0.jobID == jobID }) else { throw AIPhotoError.invalidContext }
            _ = try aiPhotoInput(jobID: jobID)
            var scene: AIVisualScene?, correlation: AIPhotoCorrelation?, issue: String?
            do {
                if job.stage == .scene { scene = try OllamaPhotoAnalysis.decodeScene(raw, expectedModel: job.request.model, templateVersion: job.request.templateVersion) }
                else { correlation = try OllamaPhotoAnalysis.decodeCorrelation(raw, expectedModel: job.request.model, context: job.context,templateVersion:job.request.templateVersion) }
            } catch { issue = AIPhotoError.invalidResponse.localizedDescription }
            let digest = AIContentDigest.sha256(raw), rawID = try retainAIBytes(raw, limit: OllamaPhotoAnalysis.maximumResponseBytes)
            let result = AIPhotoResult(id: UUID(), jobID: jobID, rawID: rawID, responseSHA256: digest, scene: scene, correlation: correlation, validationIssue: issue, createdAt: Date())
            _ = try settleAIRequestRecord(reservationID: job.reservationID, outcome: issue == nil ? .succeeded : .failed, actualCostMicros: 0, responseSHA256: digest, now: Date())
            try database.insert(result, id: result.id, kind: "aiPhotoResult"); return result
        }
    }
    @discardableResult public func reviewAIPhoto(resultID: UUID, decision: AIPhotoReviewRevision.Decision, text: String, reason: String) throws -> AIPhotoReviewRevision {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000, text.count <= 8000,
              decision == .dismiss || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIPhotoError.invalidContext }
        return try aiTransaction {
            let state = try readAIPhotoSnapshot()
            guard let result = state.results.first(where: { $0.id == resultID }), result.validationIssue == nil,
                  let job = state.jobs.first(where: { $0.id == result.jobID }) else { throw AIPhotoError.invalidResponse }
            let input = try aiPhotoInput(jobID: job.id)
            try assertCurrentAIPhotoInput(input)
            // Verify retained response bytes before exposing the interpretation as reviewed text.
            let raw = try aiPhotoRawResponse(resultID: resultID)
            if job.stage == .scene { guard try OllamaPhotoAnalysis.decodeScene(raw, expectedModel: job.request.model, templateVersion: job.request.templateVersion) == result.scene else { throw AIPhotoError.invalidResponse } }
            else { guard try OllamaPhotoAnalysis.decodeCorrelation(raw, expectedModel: job.request.model, context: job.context,templateVersion:job.request.templateVersion) == result.correlation else { throw AIPhotoError.invalidResponse } }
            let revision = AIPhotoReviewRevision(id: UUID(), resultID: resultID, decision: decision, text: text, reason: reason, createdAt: Date(),
                supersedesID: state.reviews.last(where: { $0.resultID == resultID })?.id)
            try database.insert(revision, id: revision.id, kind: "aiPhotoReview"); return revision
        }
    }
    func assertCurrentAIPhotoInput(_ input: AIPhotoInput) throws {
        let current = try prepareAIPhotoInput(photoID: input.context.photoID, tripID: input.context.trip?.id,mapPlaceCandidates:input.context.mapPlaceCandidates, imageSource:input.context.imageSource)
        guard current.fingerprint == input.fingerprint else { throw AIPhotoError.staleInput }
    }
    public func validateCurrentAIPhotoInput(jobID: UUID) throws {
        try assertCurrentAIPhotoInput(aiPhotoInput(jobID: jobID))
    }
    private func retainedAIScene(resultID: UUID, inputFingerprint: String, state savedState: AIPhotoSnapshot? = nil) throws -> AIVisualScene {
        let state = try savedState ?? readAIPhotoSnapshot()
        guard let result = state.results.first(where: { $0.id == resultID }), result.validationIssue == nil,
              let parent = state.jobs.first(where: { $0.id == result.jobID }), parent.stage == .scene, parent.inputFingerprint == inputFingerprint else { throw AIPhotoError.invalidContext }
        let decoded = try OllamaPhotoAnalysis.decodeScene(aiPhotoRawResponse(result: result), expectedModel: parent.request.model, templateVersion: parent.request.templateVersion)
        guard decoded == result.scene else { throw AIPhotoError.invalidResponse }
        return decoded
    }
    private func retainedAIScene(resultID:UUID,input:AIPhotoInput,templateVersion:String,state savedState:AIPhotoSnapshot? = nil) throws -> AIVisualScene {
        guard OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(templateVersion) else {
            return try retainedAIScene(resultID:resultID,inputFingerprint:input.fingerprint,state:savedState)
        }
        let state = try savedState ?? readAIPhotoSnapshot()
        guard let result = state.results.first(where:{ $0.id == resultID }),
              let parent = state.jobs.first(where:{ $0.id == result.jobID }), parent.stage == .scene, parent.sourceResultID == nil,
              parent.context.photoID == input.context.photoID, parent.context.originalSHA256 == input.context.originalSHA256,
              parent.context.storedPreviewSHA256 == input.context.storedPreviewSHA256,
              parent.context.imageSHA256 == input.context.imageSHA256 else { throw AIPhotoError.invalidContext }
        _ = try aiPhotoInput(jobID:parent.id,state:state)
        return try retainedAIScene(resultID:resultID,inputFingerprint:parent.inputFingerprint,state:state)
    }
    private func rebuiltAIPhotoRequest(input: AIPhotoInput, stage: AIPhotoAnalysisStage, report: OllamaCapabilityReport, endpoint: URL, scene: AIVisualScene?, templateVersion: String) throws -> AIPreparedPhotoRequest {
        guard endpoint.path == "/api/chat", var root = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw AIPhotoError.invalidContext }
        root.path = ""
        guard let url = root.url else { throw AIPhotoError.invalidContext }
        if stage == .scene {
            guard scene == nil else { throw AIPhotoError.invalidContext }
            return try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: url, templateVersion: templateVersion)
        }
        guard let scene else { throw AIPhotoError.invalidContext }
        if OllamaPhotoAnalysis.isOrdinaryCorrelationTemplate(templateVersion) {
            return try OllamaPhotoAnalysis.prepareCorrelation(input: input, scene: scene, report: report, endpoint: url, templateVersion: templateVersion)
        }
        guard OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(templateVersion) else { throw AIPhotoError.invalidContext }
        return try OllamaPhotoAnalysis.prepareMapPlaceCorrelation(input:input,scene:scene,report:report,endpoint:url,templateVersion:templateVersion)
    }
}
