import Foundation
import Testing
@testable import JourneyCore

struct AIPhotoPersistenceTests {
    @Test func legacySceneRequestsRemainReadableAfterUniqueTextTemplateUpgrade() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, current, report) = try await setup(fixture)
        let legacy = try OllamaPhotoAnalysis.prepareScene(input: input, report: report,
            endpoint: URL(string: "http://127.0.0.1:11434")!, templateVersion: "photo-scene-v1")
        #expect(legacy.request.templateVersion == "photo-scene-v1")
        #expect(legacy.body != current.body && legacy.request.fingerprint != current.request.fingerprint)
        let body = try #require(JSONSerialization.jsonObject(with: legacy.body) as? [String: Any])
        let schema = try #require(body["format"] as? [String: Any])
        let fields = try #require(schema["properties"] as? [String: Any])
        #expect((fields["visibleText"] as? [String: Any])?["uniqueItems"] == nil)
        let old = try await library.enqueueAIPhoto(input: input, prepared: legacy, report: report)
        let new = try await library.enqueueAIPhoto(input: input, prepared: current, report: report)
        #expect(old.id != new.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.aiPhotoBody(job: old) == legacy.body)
        #expect(try await reopened.aiPhotoBody(job: new) == current.body)
        #expect(throws: AIPhotoError.invalidContext) {
            try OllamaPhotoAnalysis.prepareScene(input: input, report: report,
                endpoint: URL(string: "http://127.0.0.1:11434")!, templateVersion: "photo-scene-v99")
        }
    }
    @Test func repetitiveOCRRetainsRawFailureAndCannotBeReviewedOrIndexed() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "Train and construction equipment", "visibleText": Array(repeating: "100", count: 20), "clues": [], "uncertainties": []])
        let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: raw)
        #expect(result.validationIssue != nil && result.scene == nil)
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .failed)
        #expect(try await library.aiPhotoRawResponse(resultID: result.id) == raw)
        await #expect(throws: AIPhotoError.invalidResponse) { try await library.reviewAIPhoto(resultID: result.id, decision: .keep, text: "Unverified text", reason: "Must not enter the description index") }
        #expect(try await library.snapshot().photoContentIndex.count == 0)
        #expect(try await library.aiLedgerSnapshot().claims.count == 1)
    }
    @Test func requestManifestDecodingRevalidatesFieldsAndIdentity() throws {
        let request = try AIPrivacyTestsRequest()
        let encoded = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(AIExecutionRequest.self, from: encoded).fingerprint == request.fingerprint)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["contextSHA256"] = String(repeating: "d", count: 64)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(AIExecutionRequest.self, from: JSONSerialization.data(withJSONObject: object)) }
        object["maximumOutputTokens"] = 0
        #expect(throws: (any Error).self) { try JSONDecoder().decode(AIExecutionRequest.self, from: JSONSerialization.data(withJSONObject: object)) }
    }
    private func AIPrivacyTestsRequest() throws -> AIExecutionRequest {
        try AIExecutionRequest(feature: .vision, providerID: "ollama", model: "gemma4:fixture", modelDigest: String(repeating: "a", count: 64),
            endpoint: URL(string: "http://127.0.0.1:11434/api/chat")!, location: .onDevice, contextSHA256: String(repeating: "b", count: 64),
            templateVersion: "fixture-v1", maximumOutputTokens: 128, estimatedCostMicros: 0)
    }
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, AIPhotoInput, AIPreparedPhotoRequest, OllamaCapabilityReport) {
        _ = try fixture.photo("Camera.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "AI history")
        _ = try await library.reference(folder: fixture.source)
        let input = try await library.prepareAIPhotoInput(photoID: try #require(try await library.snapshot().photos.first?.id))
        let report = OllamaPhotoAnalysisTests().report()
        let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Authored local fixture")
        return (library, input, prepared, report)
    }
    @Test func jobsRawResponsesAndHumanRevisionsPersistWithoutReplaying() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        #expect(try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report).id == job.id)
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .queued)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.aiPhotoInput(jobID: job.id).fingerprint == input.fingerprint)
        _ = try await reopened.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .uncertain)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "합성 파란 사각형", "visibleText": ["GATE B12"], "clues": [], "uncertainties": ["Authored response fixture; no inference"]])
        let result = try await reopened.recordAIPhotoResponse(jobID: job.id, raw: raw)
        #expect(result.scene?.visibleText == ["GATE B12"])
        #expect(try await library.aiPhotoRawResponse(resultID: result.id) == raw)
        let review = try await library.reviewAIPhoto(resultID: result.id, decision: .keep, text: "직접 검토한 문장", reason: "Synthetic review")
        let dismissed = try await library.reviewAIPhoto(resultID: result.id, decision: .dismiss, text: "", reason: "Synthetic dismissal")
        #expect(dismissed.supersedesID == review.id)
        let restored = try await library.reviewAIPhoto(resultID: result.id, decision: review.decision, text: review.text, reason: "Restore authored review")
        #expect(restored.supersedesID == dismissed.id)
        #expect(try await reopened.aiPhotoSnapshot().reviews.count == 3)
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .completed)
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request) }
        await #expect(throws: (any Error).self) { try await library.recordAIPhotoResponse(jobID: job.id, raw: raw) }
    }
    @Test func disabledPolicyAndFailedWritesLeaveNoPartialQueueAndTamperingRejects() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Off fixture")
        await #expect(throws: (any Error).self) { try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report) }
        #expect(try await library.aiPhotoSnapshot().jobs.isEmpty)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Re-enable fixture")
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER ai_job_fail BEFORE INSERT ON entities WHEN NEW.kind='aiPhotoJob' BEGIN SELECT RAISE(ABORT, 'authored failure'); END")
        await #expect(throws: (any Error).self) { try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report) }
        #expect(try await library.aiLedgerSnapshot().reservations.isEmpty)
        #expect(try db.rows("SELECT source_id FROM evidence_raw").isEmpty)
        try db.execute("DROP TRIGGER ai_job_fail")
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(job.imageRawID.uuidString)])
        await #expect(throws: (any Error).self) { try await library.aiPhotoInput(jobID: job.id) }
    }
    @Test func invalidResponseIsRetainedAndStaleResultsCannotBecomeHumanInterpretations() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        let invalid = Data("{\"bad\":true}".utf8)
        let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: invalid)
        #expect(result.scene == nil && result.validationIssue != nil)
        #expect(try await library.aiPhotoRawResponse(resultID: result.id) == invalid)
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .failed)
        await #expect(throws: (any Error).self) { try await library.reviewAIPhoto(resultID: result.id, decision: .keep, text: "Claim", reason: "No valid model output") }
        let retry = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report, forceNew: true)
        _ = try await library.claimAIRequest(reservationID: retry.reservationID, request: prepared.request)
        let valid = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "Authored scene", "visibleText": [], "clues": [], "uncertainties": []])
        let successful = try await library.recordAIPhotoResponse(jobID: retry.id, raw: valid)
        try await library.validateCurrentAIPhotoInput(jobID: retry.id)
        _ = try await library.correctClock(photoIDs: [input.context.photoID], parameters: ClockParameters(timeZoneID: nil, offsetSeconds: 60), reason: "Changed fixture clock")
        await #expect(throws: (any Error).self) { try await library.validateCurrentAIPhotoInput(jobID: retry.id) }
        await #expect(throws: (any Error).self) { try await library.reviewAIPhoto(resultID: successful.id, decision: .keep, text: "Old result", reason: "Stale fixture") }
        #expect(try await library.aiPhotoRawResponse(resultID: successful.id) == valid)
    }

    @Test func queuedPolicyChangeRequiresNewOneUseConsent() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let old = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .ask, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Ask after queuing")
        await #expect(throws: (any Error).self) { try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report) }
        let grant = try await library.grantAIConsent(for: prepared.request, expiresAt: Date(timeIntervalSinceNow: 60), maximumCostMicros: 0)
        let next = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report, consentID: grant.id)
        #expect(next.id != old.id)
        let freshGrant = try await library.grantAIConsent(for: prepared.request, expiresAt: Date(timeIntervalSinceNow: 60), maximumCostMicros: 0)
        let fresh = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report, consentID: freshGrant.id)
        #expect(fresh.id != next.id)
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: old.reservationID, request: prepared.request) }
        _ = try await library.claimAIRequest(reservationID: next.reservationID, request: prepared.request)
        await #expect(throws: (any Error).self) { try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report, consentID: grant.id, forceNew: true) }
    }

    @Test func correlationRetainsItsSceneAndEvidenceWithoutWritingGeotags() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let sceneJob = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: sceneJob.reservationID, request: prepared.request)
        let sceneBytes = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "Authored sign", "visibleText": ["GATE B12"], "clues": [], "uncertainties": []])
        let scene = try await library.recordAIPhotoResponse(jobID: sceneJob.id, raw: sceneBytes)
        _ = try await library.setAIFeaturePolicy(feature: .evidenceCorrelation, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Separate correlation policy")
        let job = try await library.enqueueAIPhotoCorrelation(sceneResultID: scene.id, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
        #expect(job.stage == .correlation && job.sourceResultID == scene.id && job.inputFingerprint == input.fingerprint)
        #expect(job.request.feature == .evidenceCorrelation)
        let body = try await library.aiPhotoBody(job: job)
        #expect(String(decoding: body, as: UTF8.self).contains("target"))
        #expect(!String(decoding: body, as: UTF8.self).contains(input.context.photoID.uuidString))
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["hypotheses": [["title": "Possible gate", "reason": "Sign text only", "evidenceIDs": [input.context.photoID.uuidString], "uncertainty": "tentative"]], "contradictions": [], "questions": ["Was this an airport?"]])
        let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: raw)
        #expect(job.request.templateVersion == OllamaPhotoAnalysis.correlationTemplateVersion)
        #expect(result.validationIssue != nil && result.correlation == nil)
        #expect(try await library.aiPhotoRawResponse(resultID: result.id) == raw)
        let abstention = try OllamaPhotoAnalysisTests().envelope(content: ["hypotheses": [], "contradictions": [], "questions": ["촬영 장소를 확인할 자료가 있나요?"]])
        let decoded = try OllamaPhotoAnalysis.decodeCorrelation(abstention, expectedModel: report.model.name, context: input.context, templateVersion: job.request.templateVersion)
        #expect(decoded.hypotheses.isEmpty && decoded.questions.count == 1)
        #expect(try await library.snapshot().temporal.locationRevisions.isEmpty)
        #expect(try await library.aiPhotoRawResponse(resultID: scene.id) == sceneBytes)
    }
}
