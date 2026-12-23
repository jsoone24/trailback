import Foundation
import Testing
@testable import JourneyCore

#if !os(Windows)
struct AISemanticTextPersistenceTests {
    private func querySetup(_ fixture: ArchiveFixture, endpoint: URL) async throws -> (LibrarySession, AISemanticTextInput, AIPreparedSemanticTextRequest, OllamaCapabilityReport) {
        let library = try LibrarySession.create(at: fixture.library, title: "Authored semantic transport")
        let report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b"), input = try AISemanticTextInput(query: "바닷가 산책길")
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .local, providerID: "ollama", model: report.model.name,
            maximumOperationMicros: 0, reason: "Authored text-only transport test")
        return try (library, input, OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: endpoint), report)
    }

    func response(_ text: String = "A path beside the ocean.") throws -> Data {
        let content = String(decoding: try JSONSerialization.data(withJSONObject: ["englishText": text]), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: ["model": "gemma4:12b", "done": true, "done_reason": "stop",
            "message": ["role": "assistant", "content": content], "eval_count": 25, "prompt_eval_count": 350])
    }

    @Test func textJobAndRetainedResponsePersistWithoutReplayingOrRequiringVisionPolicy() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Authored semantic queue")
        let report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .local, providerID: "ollama", model: report.model.name,
            maximumOperationMicros: 0, reason: "Authored text-only queue test")
        let input = try AISemanticTextInput(query: "바닷가 산책길")
        let prepared = try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        let duplicate = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        #expect(duplicate.id == job.id)
        let queued = try await library.aiSemanticTextSnapshot()
        #expect(queued.jobs.count == 1 && queued.ledger.reservations.count == 1 && queued.ledger.claims.isEmpty)
        #expect(queued.state(for: job.id) == .queued)
        // Authored completion, not a network send or actual Gemma inference.
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        let raw = try response()
        let result = try await library.recordAISemanticTextResponse(jobID: job.id, raw: raw)
        #expect(result.validationIssue == nil)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.aiSemanticTextInput(jobID: job.id).fingerprint == input.fingerprint)
        #expect(try await reopened.validatedAISemanticText(jobID: job.id) == "A path beside the ocean.")
        #expect(try await reopened.aiSemanticTextRawResponse(resultID: result.id) == raw)
        #expect(try await reopened.enqueueAISemanticText(input: input, prepared: prepared, report: report).id == job.id)
        let state = try await reopened.aiSemanticTextSnapshot()
        #expect(state.jobs.count == 1 && state.ledger.claims.count == 1 && state.state(for: job.id) == .completed)
        _ = try await reopened.setAIFeaturePolicy(feature: .photoSearch, policy: .off, providerID: nil, model: nil,
            maximumOperationMicros: 0, reason: "Stored response remains readable")
        #expect(try await reopened.validatedAISemanticText(jobID: job.id) == "A path beside the ocean.")
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(result.rawID.uuidString)])
        await #expect(throws: (any Error).self) { try await reopened.validatedAISemanticText(jobID: job.id) }
        #expect(try await reopened.snapshot().photos.isEmpty)
    }

    @Test func withdrawnDescriptionBlocksPendingSendAndOldCacheButRetainsHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, imageInput, imagePrepared, imageReport) = try await AIPhotoPersistenceTests().setup(fixture)
        let imageJob = try await library.enqueueAIPhoto(input: imageInput, prepared: imagePrepared, report: imageReport)
        _ = try await library.claimAIRequest(reservationID: imageJob.reservationID, request: imagePrepared.request)
        let scene = try await library.recordAIPhotoResponse(jobID: imageJob.id, raw: OllamaPhotoAnalysisTests().envelope(content: [
            "scene": "Authored synthetic scene, no inference", "visibleText": [], "clues": [], "uncertainties": []]))
        _ = try await library.reviewAIPhoto(resultID: scene.id, decision: .edit, text: "파란 바다와 산책길", reason: "Authored reviewed words")
        let raw = try response(), server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(raw)); defer { server.stop() }
        let endpoint = try await server.start(), report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .local, providerID: "ollama", model: report.model.name,
            maximumOperationMicros: 0, reason: "Independent description translation")
        let input = try await library.prepareAISemanticDescription(photoID: imageInput.context.photoID)
        let prepared = try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let result = try await library.recordAISemanticTextResponse(jobID: job.id, raw: raw)
        let pending = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report, forceNew: true)
        let inflight = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report, forceNew: true)
        _ = try await library.claimAIRequest(reservationID: inflight.reservationID, request: inflight.request)
        _ = try await library.reviewAIPhoto(resultID: scene.id, decision: .dismiss, text: "", reason: "Withdraw before translation send")
        let late = try await library.recordAISemanticTextResponse(jobID: inflight.id, raw: raw)
        #expect(try await library.aiSemanticTextRawResponse(resultID: late.id) == raw)
        await #expect(throws: (any Error).self) { try await library.validatedAISemanticText(jobID: inflight.id) }
        await #expect(throws: (any Error).self) { try await library.startAISemanticTextJob(jobID: pending.id, report: report, resources: AIPhotoDispatchTests().resources(.normal)) }
        await #expect(throws: (any Error).self) { try await library.validatedAISemanticText(jobID: job.id) }
        await #expect(throws: (any Error).self) { try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report) }
        #expect(try await library.aiSemanticTextRawResponse(resultID: result.id) == raw)
        #expect(server.bodies.isEmpty)
        #expect(try await library.aiLedgerSnapshot().claims.count == 3)
    }

    @Test func exactHTTPDispatchHonorsPressureAcknowledgementButCannotReplayOrBypassOff() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let raw = try response(), server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(raw)); defer { server.stop() }
        let endpoint = try await server.start(), (library, input, prepared, report) = try await querySetup(fixture, endpoint: endpoint)
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        await #expect(throws: (any Error).self) { try await library.startAISemanticTextJob(jobID: job.id, report: report, resources: AIPhotoDispatchTests().resources(.critical)) }
        #expect(server.bodies.isEmpty)
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
        let call = try await library.startAISemanticTextJob(jobID: job.id, report: report, resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure)
        defer { call.cancel() }
        _ = try await library.recordAISemanticTextResponse(jobID: job.id, raw: await call.value())
        #expect(server.bodies == [prepared.body])
        await #expect(throws: (any Error).self) { try await library.startAISemanticTextJob(jobID: job.id, report: report, resources: AIPhotoDispatchTests().resources(.normal)) }
        let next = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report, forceNew: true)
        await #expect(throws: (any Error).self) { try await library.startAISemanticTextJob(jobID: next.id, report: report, resources: AIPhotoDispatchTests().resources(.unavailable), executionMode: .userAcknowledgedPressure) }
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Off is authoritative")
        await #expect(throws: (any Error).self) { try await library.startAISemanticTextJob(jobID: next.id, report: report, resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure) }
        try await library.cancelQueuedAISemanticTextJob(jobID: next.id)
        #expect(try await library.aiSemanticTextSnapshot().state(for: next.id) == .cancelled)
        #expect(server.bodies.count == 1)
        #expect(try await library.aiLedgerSnapshot().claims.count == 1)
    }

    @Test func expiredQueuedConsentCanBeReplacedOnlyAfterUnsentCancellationAndExplicitNewGrant() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(response())); defer { server.stop() }
        let endpoint = try await server.start(), (library, input, prepared, report) = try await querySetup(fixture, endpoint: endpoint)
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .ask, providerID: "ollama", model: "gemma4:12b",
            maximumOperationMicros: 0, reason: "Authored expiry/reconfirmation characterization")
        let expiration = Date(timeIntervalSinceNow: 300)
        let first = try await library.grantAIConsent(for: prepared.request, expiresAt: expiration, maximumCostMicros: 0)
        let old = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report, consentID: first.id)
        // Deterministic public ledger clock argument, not a changed system clock or native expiry claim.
        await #expect(throws: AIPrivacyError.consentRequired) {
            try await library.claimAIRequest(reservationID: old.reservationID, request: old.request, now: expiration)
        }
        #expect(server.bodies.isEmpty)
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
        try await library.cancelQueuedAISemanticTextJob(jobID: old.id)
        let second = try await library.grantAIConsent(for: prepared.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
        let replacement = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report, consentID: second.id)
        #expect(old.id != replacement.id && first.id != second.id)
        let call = try await library.startAISemanticTextJob(jobID: replacement.id, report: report,
            resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure)
        defer { call.cancel() }
        _ = try await library.recordAISemanticTextResponse(jobID: replacement.id, raw: call.value())
        let reopened = try LibrarySession.open(at: library.url), history = try await reopened.aiSemanticTextSnapshot()
        #expect(history.state(for: old.id) == .cancelled && history.state(for: replacement.id) == .completed)
        #expect(history.ledger.consents.count == 2 && history.ledger.claims.count == 1)
        #expect(server.bodies == [prepared.body])
        await #expect(throws: (any Error).self) {
            try await reopened.startAISemanticTextJob(jobID: old.id, report: report,
                resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure)
        }
    }

    @Test func cancellingAfterServerReceivesBodyRetainsClaimAndCannotReplayAsUnsent() async throws {
        // The server holds its answer on purpose; a loaded machine must not let the request limit pass first.
        OllamaPreparedCall.longestWaitForTests = 600
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(response()), holdResponses: true)
        defer { server.stop() }
        let endpoint = try await server.start(), (library, input, prepared, report) = try await querySetup(fixture, endpoint: endpoint)
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        let call = try await library.startAISemanticTextJob(jobID: job.id, report: report,
            resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure)
        defer { call.cancel() }
        for _ in 0..<200 {
            if !server.bodies.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(server.bodies == [prepared.body])
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value() }
        server.releaseResponses()
        let reopened = try LibrarySession.open(at: library.url)
        let retained = try await reopened.aiSemanticTextSnapshot()
        #expect(retained.state(for: job.id) == .uncertain)
        #expect(retained.ledger.claims.count == 1 && retained.results.isEmpty)
        await #expect(throws: (any Error).self) { try await reopened.cancelQueuedAISemanticTextJob(jobID: job.id) }
        await #expect(throws: (any Error).self) {
            try await reopened.startAISemanticTextJob(jobID: job.id, report: report,
                resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure)
        }
        #expect(server.bodies == [prepared.body])
        #expect(try await reopened.aiLedgerSnapshot().claims.count == 1)
    }

    @Test func failedQueueIsAtomicAndCorruptBodiesOrInvalidRepliesCannotBecomeTranslations() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await querySetup(fixture, endpoint: URL(string: "http://127.0.0.1:11434")!)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER semantic_queue_fail BEFORE INSERT ON entities WHEN NEW.kind='aiSemanticTextJob' BEGIN SELECT RAISE(ABORT, 'authored failure'); END")
        await #expect(throws: (any Error).self) { try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report) }
        #expect(try await library.aiLedgerSnapshot().reservations.isEmpty)
        #expect(try db.rows("SELECT source_id FROM evidence_raw").isEmpty)
        try db.execute("DROP TRIGGER semantic_queue_fail")
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(job.bodyRawID.uuidString)])
        await #expect(throws: (any Error).self) { try await library.startAISemanticTextJob(jobID: job.id, report: report, resources: AIPhotoDispatchTests().resources(.normal)) }
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(prepared.body), .text(job.bodyRawID.uuidString)])
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let invalid = Data("{\"bad\":true}".utf8)
        let result = try await library.recordAISemanticTextResponse(jobID: job.id, raw: invalid)
        #expect(result.englishText == nil && result.validationIssue != nil)
        #expect(try await library.aiSemanticTextSnapshot().state(for: job.id) == .failed)
        #expect(try await library.aiSemanticTextRawResponse(resultID: result.id) == invalid)
        await #expect(throws: (any Error).self) { try await library.validatedAISemanticText(jobID: job.id) }
    }

    @Test func publicExecutionRefreshesMetadataAndUsesActualResourceAdmission() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let baseline = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        let model = OllamaModelSummary(name: baseline.model.name, digest: baseline.model.digest, size: Int64.max, format: "gguf", remoteHost: nil, remoteModel: nil)
        let report = OllamaCapabilityReport(model: model, advertisedCapabilities: ["completion"], architecture: "fixture", isOnDeviceCandidate: true)
        let tags = try JSONSerialization.data(withJSONObject: ["models": [["name": model.name, "digest": model.digest, "size": model.size, "details": ["format": "gguf"]]]])
        let show = try JSONSerialization.data(withJSONObject: ["details": ["format": "gguf"], "capabilities": ["completion"], "model_info": ["general.architecture": "fixture"]])
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(status: "500 Unexpected"), routes: ["/api/tags": LoopbackHTTPFixture.response(tags), "/api/show": LoopbackHTTPFixture.response(show)])
        defer { server.stop() }
        let endpoint = try await server.start(), (library, input, _, _) = try await querySetup(fixture, endpoint: endpoint)
        let prepared = try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        await #expect(throws: (any Error).self) { try await library.executeAISemanticTextJob(jobID: job.id, client: OllamaClient(endpoint: endpoint, patience: 600)) }
        #expect(server.paths == ["/api/tags", "/api/show"])
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
        #expect(try await library.aiSemanticTextSnapshot().state(for: job.id) == .queued)
    }
}
#endif
