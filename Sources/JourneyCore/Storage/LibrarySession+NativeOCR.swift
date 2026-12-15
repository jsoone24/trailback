import Foundation

extension LibrarySession {
    public func nativeOCRSnapshot() throws -> NativeOCRSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let value = try readNativeOCRSnapshot(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readNativeOCRSnapshot() throws -> NativeOCRSnapshot {
        try NativeOCRSnapshot(jobs: database.entities("nativeOCRJob", as: NativeOCRJob.self), results: database.entities("nativeOCRResult", as: NativeOCRResult.self), ledger: readAILedgerSnapshot())
    }
    public func prepareNativeOCR(resultID: UUID) throws -> NativeOCRInput {
        try prepareNativeOCR(resultID: resultID, configuration: NativeOCRRecognizer.currentConfiguration())
    }
    public func prepareNativeOCR(photoID: UUID, imageSource: AIPhotoImageSource = .original) throws -> NativeOCRInput {
        try prepareNativeOCR(photoID: photoID, configuration: NativeOCRRecognizer.currentConfiguration(), imageSource: imageSource)
    }
    func prepareNativeOCR(photoID: UUID, configuration: NativeOCRConfiguration, imageSource: AIPhotoImageSource = .original) throws -> NativeOCRInput {
        let digest: String, preview: String?, image: (data: Data, width: Int, height: Int)
        switch imageSource {
        case .original:
            (_, digest, image) = try verifiedAIPhotoImage(photoID: photoID)
            preview = nil
        case .storedPreview:
            let saved = try retainedPreviewImage(photoID)
            (digest, image, preview) = (saved.originalDigest, saved.image, saved.previewDigest)
        }
        let scope = NativeOCRScope(sourceResultID: nil, sourceJobID: nil, photoID: photoID,
            imageSHA256: AIContentDigest.sha256(image.data), imageWidth: image.width,
            imageHeight: image.height, configuration: configuration, originalSHA256: digest, storedPreviewSHA256: preview)
        return NativeOCRInput(scope: scope, request: try nativeOCRRequest(scope), imageJPEG: image.data)
    }
    /// Explicit authored configuration seam for persistence/ledger tests; real execution rediscovers the framework configuration.
    func prepareNativeOCR(resultID: UUID, configuration: NativeOCRConfiguration) throws -> NativeOCRInput {
        let state = try readAIPhotoSnapshot()
        guard let result = state.results.first(where: { $0.id == resultID }), result.validationIssue == nil,
              let job = state.jobs.first(where: { $0.id == result.jobID }), job.stage == .scene else { throw NativeOCRError.invalidInput }
        let raw = try aiPhotoRawResponse(resultID: resultID)
        guard try OllamaPhotoAnalysis.decodeScene(raw, expectedModel: job.request.model, templateVersion: job.request.templateVersion) == result.scene else { throw NativeOCRError.invalidInput }
        guard result.scene?.textTranscriptionRequested != false else { throw NativeOCRError.invalidInput }
        let input = try aiPhotoInput(jobID: job.id)
        let scope = NativeOCRScope(sourceResultID: resultID, sourceJobID: job.id, photoID: job.context.photoID, imageSHA256: job.context.imageSHA256,
            imageWidth: job.context.imageWidth, imageHeight: job.context.imageHeight, configuration: configuration)
        let request = try nativeOCRRequest(scope)
        return NativeOCRInput(scope: scope, request: request, imageJPEG: input.imageJPEG)
    }
    private func nativeOCRRequest(_ scope: NativeOCRScope) throws -> AIExecutionRequest {
        // Native recognition has separate line/byte bounds. The legacy token field is a non-billed manifest sentinel, not OCR usage.
        try AIExecutionRequest(feature: .ocr, providerID: "apple-vision", model: "VNRecognizeTextRequest", modelDigest: scope.configuration.fingerprint,
            endpoint: URL(string: "native://apple-vision/recognize-text")!, location: .onDevice, contextSHA256: AIContentDigest.sha256(scope.canonicalData()),
            templateVersion: NativeOCRConfiguration.version, maximumOutputTokens: 1, estimatedCostMicros: 0)
    }
    public func enqueueNativeOCR(_ input: NativeOCRInput, consentID: UUID? = nil, forceNew: Bool = false) throws -> NativeOCRJob {
        try aiTransaction {
            let expected: NativeOCRInput
            if let resultID = input.scope.sourceResultID {
                expected = try prepareNativeOCR(resultID: resultID, configuration: input.scope.configuration)
            } else {
                expected = try prepareNativeOCR(photoID: input.scope.photoID, configuration: input.scope.configuration, imageSource: input.scope.storedPreviewSHA256 == nil ? .original : .storedPreview)
            }
            guard expected.scope == input.scope, expected.request.fingerprint == input.request.fingerprint, expected.imageJPEG == input.imageJPEG else { throw NativeOCRError.invalidInput }
            let state = try readNativeOCRSnapshot()
            guard let policy = state.ledger.policy(for: .ocr), policy.policy != .off else { throw AIPrivacyError.disabled }
            guard policy.policy == .local || policy.policy == .ask, policy.providerID == "apple-vision", policy.model == "VNRecognizeTextRequest" else { throw AILedgerError.requestMismatch }
            if !forceNew, let existing = state.jobs.last(where: { job in
                guard job.request.fingerprint == input.request.fingerprint else { return false }
                if state.state(for: job.id) == .completed { return true }
                guard policy.policy == .local, state.state(for: job.id) == .queued,
                      let reservation = state.ledger.reservations.first(where: { $0.id == job.reservationID }) else { return false }
                return reservation.policyRevisionID == policy.id && reservation.monthUTC == (try? aiMonth(Date()))
            }) {
                if state.state(for: existing.id) == .completed { _ = try validatedNativeOCRResult(jobID: existing.id) }
                return existing
            }
            let id = UUID(), reservationID = UUID()
            _ = try reserveAIRequestRecord(input.request, consentID: consentID, idempotencyKey: reservationID, now: Date())
            let rawID = try retainAIBytes(input.imageJPEG, limit: 2 * 1024 * 1024)
            let job = NativeOCRJob(id: id, reservationID: reservationID, scope: input.scope, request: input.request, imageRawID: rawID, createdAt: Date())
            try database.insert(job, id: id, kind: "nativeOCRJob"); return job
        }
    }
    func readNativeOCRInput(_ job: NativeOCRJob) throws -> NativeOCRInput {
        let image = try readAIBytes(id: job.imageRawID, digest: job.scope.imageSHA256, limit: 2 * 1024 * 1024)
        let expected: NativeOCRInput
        if let resultID = job.scope.sourceResultID {
            expected = try prepareNativeOCR(resultID: resultID, configuration: job.scope.configuration)
        } else {
            let scope = job.scope
            guard scope.sourceJobID == nil, let original = scope.originalSHA256, original.utf8.count == 64,
                  original.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  (1...1536).contains(scope.imageWidth), (1...1536).contains(scope.imageHeight) else { throw NativeOCRError.invalidInput }
            if let preview = scope.storedPreviewSHA256 {
                guard preview.utf8.count == 64, preview.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                      max(scope.imageWidth, scope.imageHeight) <= 640 else { throw NativeOCRError.invalidInput }
            }
            expected = NativeOCRInput(scope: scope, request: try nativeOCRRequest(scope), imageJPEG: image)
        }
        guard expected.scope == job.scope, expected.request.fingerprint == job.request.fingerprint, expected.imageJPEG == image else { throw NativeOCRError.invalidInput }
        return expected
    }
    /// Internal authored-resource seam. The public executor always observes host resources itself.
    func claimNativeOCR(jobID: UUID, configuration: NativeOCRConfiguration, resources: AIHostResourceSnapshot) throws -> NativeOCRInput {
        try aiTransaction {
            guard let job = try readNativeOCRSnapshot().jobs.first(where: { $0.id == jobID }), job.scope.configuration == configuration else { throw NativeOCRError.invalidInput }
            let input = try readNativeOCRInput(job)
            if let reason = resources.admissionFailure(for: .nativeOCR) { throw NativeOCRError.resourceLimited(reason) }
            _ = try claimAIRequestRecord(reservationID: job.reservationID, request: job.request, now: Date())
            return input
        }
    }
    func recordNativeOCR(jobID: UUID, reading: NativeOCRReading) throws -> NativeOCRResult {
        try aiTransaction {
            let state = try readNativeOCRSnapshot()
            guard let job = state.jobs.first(where: { $0.id == jobID }), !state.results.contains(where: { $0.jobID == jobID }),
                  reading.imageSHA256 == job.scope.imageSHA256, reading.configuration == job.scope.configuration else { throw NativeOCRError.invalidInput }
            _ = try readNativeOCRInput(job)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let raw = try encoder.encode(reading), sha = AIContentDigest.sha256(raw)
            let rawID = try retainAIBytes(raw, limit: 256 * 1024)
            let result = NativeOCRResult(id: UUID(), jobID: job.id, rawID: rawID, responseSHA256: sha, reading: reading, createdAt: Date())
            _ = try settleAIRequestRecord(reservationID: job.reservationID, outcome: reading.failure == nil ? .succeeded : .failed, actualCostMicros: 0, responseSHA256: sha, now: Date())
            try database.insert(result, id: result.id, kind: "nativeOCRResult"); return result
        }
    }
    public func validatedNativeOCRResult(jobID: UUID) throws -> NativeOCRResult {
        let state = try readNativeOCRSnapshot()
        guard let job = state.jobs.first(where: { $0.id == jobID }), let result = state.results.last(where: { $0.jobID == jobID }) else { throw NativeOCRError.invalidInput }
        _ = try readNativeOCRInput(job)
        let raw = try readAIBytes(id: result.rawID, digest: result.responseSHA256, limit: 256 * 1024)
        let decoded = try JSONDecoder().decode(NativeOCRReading.self, from: raw)
        guard decoded == result.reading, decoded.imageSHA256 == job.scope.imageSHA256, decoded.configuration == job.scope.configuration else { throw NativeOCRError.invalidInput }
        return result
    }
    public func cancelNativeOCR(jobID: UUID) throws {
        guard let job = try readNativeOCRSnapshot().jobs.first(where: { $0.id == jobID }) else { throw NativeOCRError.invalidInput }
        _ = try cancelUnsentAIRequest(reservationID: job.reservationID)
    }
}
