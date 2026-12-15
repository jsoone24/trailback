import Foundation

extension LibrarySession {
    /// Uses real loopback metadata and measured host resources; callers cannot inject a resource snapshot.
    /// A direct user acknowledgement may change pressure handling for this invocation only.
    public func executeAIPhotoJob(jobID: UUID, client: OllamaClient,
                                  executionMode: AIResourceExecutionMode = .automatic) async throws -> AIPhotoResult {
        guard let job = try readAIPhotoSnapshot().jobs.first(where: { $0.id == jobID }),
              client.endpoint.scheme == job.request.endpoint.scheme, client.endpoint.host?.lowercased() == job.request.endpoint.host?.lowercased(),
              client.endpoint.port == job.request.endpoint.port else { throw AIPhotoError.invalidContext }
        let report = try await client.inspect(model: job.request.model)
        try Task.checkCancellation()
        let call = try startAIPhotoJob(jobID: jobID, report: report, executionMode: executionMode)
        defer { call.cancel() }
        do { return try recordAIPhotoResponse(jobID: jobID, raw: await call.monitoredValue(executionMode: executionMode)) }
        catch { markAIDispatchUncertain(reservationID: job.reservationID); throw error }
    }

    /// Internal test seam permits synthetic resource snapshots ONLY for authored loopback HTTP fixtures.
    /// Production entry point always takes a fresh observation after source validation.
    func startAIPhotoJob(jobID: UUID, report: OllamaCapabilityReport, resources: AIHostResourceSnapshot? = nil,
                         executionMode: AIResourceExecutionMode = .automatic) throws -> OllamaPreparedCall {
        guard let job = try readAIPhotoSnapshot().jobs.first(where: { $0.id == jobID }),
              job.stage != .scene || report.advertisedCapabilities.contains("vision") else { throw AIPhotoError.invalidContext }
        let body = try aiPhotoBody(job: job)
        return try startLocalAIRequest(request: job.request, reservationID: job.reservationID, body: body, report: report,
            resources: resources, executionMode: executionMode) {
                try assertCurrentAIPhotoInput(aiPhotoInput(jobID: jobID))
            }
    }

    public func cancelQueuedAIPhotoJob(jobID: UUID) throws {
        guard let job = try readAIPhotoSnapshot().jobs.first(where: { $0.id == jobID }) else { throw AIPhotoError.invalidContext }
        _ = try cancelUnsentAIRequest(reservationID: job.reservationID)
    }
}
