import Foundation

extension LibrarySession {
    public func prepareAISemanticDescription(photoID: UUID) throws -> AISemanticTextInput {
        guard let document = try snapshot().photoContentIndex.document(for: photoID) else { throw LocalSemanticError.staleInput }
        return try AISemanticTextInput(document: document)
    }

    public func aiSemanticTextInput(jobID: UUID) throws -> AISemanticTextInput {
        guard let job = try readAISemanticTextSnapshot().jobs.first(where: { $0.id == jobID }) else { throw LocalSemanticError.invalidScope }
        let input = try AISemanticTextInput(context: job.context)
        let expected = try rebuildAISemanticTextRequest(input: input, report: job.modelReport, endpoint: job.request.endpoint)
        guard input.fingerprint == job.inputFingerprint, expected.request.fingerprint == job.request.fingerprint,
              try readAIBytes(id: job.bodyRawID, digest: job.request.contextSHA256, limit: 16 * 1024) == expected.body else {
            throw AILedgerError.requestMismatch
        }
        return input
    }

    func assertCurrentAISemanticInput(_ input: AISemanticTextInput) throws {
        let checked = try AISemanticTextInput(context: input.context)
        guard checked.fingerprint == input.fingerprint else { throw AILedgerError.requestMismatch }
        if input.context.kind != .query {
            guard input.matchesCurrentDescription(in: try snapshot().photoContentIndex) else { throw LocalSemanticError.staleInput }
        }
    }

    func rebuildAISemanticTextRequest(input: AISemanticTextInput, report: OllamaCapabilityReport, endpoint: URL) throws -> AIPreparedSemanticTextRequest {
        guard endpoint.path == "/api/chat", var root = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw AILedgerError.requestMismatch }
        root.path = ""
        guard let url = root.url else { throw AILedgerError.requestMismatch }
        return try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: url)
    }
}
