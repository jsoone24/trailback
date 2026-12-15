import Foundation

extension LibrarySession {
    public func executeAISemanticTextJob(jobID: UUID, client: OllamaClient,
                                         executionMode: AIResourceExecutionMode = .automatic) async throws -> AISemanticTextResult {
        guard let job = try readAISemanticTextSnapshot().jobs.first(where: { $0.id == jobID }),
              client.endpoint.scheme == job.request.endpoint.scheme, client.endpoint.host?.lowercased() == job.request.endpoint.host?.lowercased(),
              client.endpoint.port == job.request.endpoint.port else { throw AILedgerError.requestMismatch }
        let report = try await client.inspect(model: job.request.model)
        try Task.checkCancellation()
        let call = try startAISemanticTextJob(jobID: jobID, report: report, executionMode: executionMode)
        defer { call.cancel() }
        do { return try recordAISemanticTextResponse(jobID: jobID, raw: await call.monitoredValue(executionMode: executionMode)) }
        catch { markAIDispatchUncertain(reservationID: job.reservationID); throw error }
    }

    /// Synthetic resource observations are internal to authored loopback transport tests.
    func startAISemanticTextJob(jobID: UUID, report: OllamaCapabilityReport, resources: AIHostResourceSnapshot? = nil,
                                executionMode: AIResourceExecutionMode = .automatic) throws -> OllamaPreparedCall {
        guard let job = try readAISemanticTextSnapshot().jobs.first(where: { $0.id == jobID }) else { throw LocalSemanticError.invalidScope }
        let input = try aiSemanticTextInput(jobID: jobID)
        let body = try readAIBytes(id: job.bodyRawID, digest: job.request.contextSHA256, limit: 16 * 1024)
        return try startLocalAIRequest(request: job.request, reservationID: job.reservationID, body: body, report: report,
            resources: resources, executionMode: executionMode) { try assertCurrentAISemanticInput(input) }
    }

    public func cancelQueuedAISemanticTextJob(jobID: UUID) throws {
        guard let job = try readAISemanticTextSnapshot().jobs.first(where: { $0.id == jobID }) else { throw LocalSemanticError.invalidScope }
        _ = try cancelUnsentAIRequest(reservationID: job.reservationID)
    }
}
