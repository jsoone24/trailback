import Foundation

extension LibrarySession {
    /// One synchronous authorization boundary shared by local features. Validation and fresh
    /// resource admission precede the persisted claim, with no actor suspension before resume.
    func startLocalAIRequest(request: AIExecutionRequest, reservationID: UUID, body: Data, report: OllamaCapabilityReport,
                             resources: AIHostResourceSnapshot?, executionMode: AIResourceExecutionMode,
                             validate: () throws -> Void) throws -> OllamaPreparedCall {
        try Task.checkCancellation()
        guard report.isOnDeviceCandidate, report.model.isLocalArtifactCandidate, report.model.name == request.model,
              report.model.digest == request.modelDigest, report.advertisedCapabilities.contains("completion") else { throw AILedgerError.requestMismatch }
        let call = try OllamaPreparedCall(request: request, body: body)
        do {
            try aiTransaction {
                try validate()
                let sample = resources ?? AIHostResources.current()
                if let reason = sample.admissionFailure(for: .languageModel(fileBytes: UInt64(report.model.size)), executionMode: executionMode) {
                    throw AIPhotoError.resourceLimited(reason)
                }
                try Task.checkCancellation()
                _ = try claimAIRequestRecord(reservationID: reservationID, request: request, now: Date())
            }
            try call.start(); return call
        } catch { call.cancel(); markAIDispatchUncertain(reservationID: reservationID); throw error }
    }
    func markAIDispatchUncertain(reservationID: UUID) {
        guard (try? readAILedgerSnapshot().claims.contains(where: { $0.reservationID == reservationID })) == true else { return }
        // A secondary storage failure leaves the pre-send claim intact and still prevents replay.
        _ = try? settleAIRequest(reservationID: reservationID, outcome: .uncertain, actualCostMicros: nil, responseSHA256: nil)
    }
}
