import Foundation
import Testing
@testable import JourneyCore

struct OllamaSemanticTextTests {
    private let endpoint = URL(string: "http://127.0.0.1:11434")!

    @Test func bridgeUsesExact12BAndSeparateScopedPolicyWithoutImages() throws {
        let input = try AISemanticTextInput(query: "파도가 보이는 산책길")
        let report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        let prepared = try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: endpoint)
        #expect(prepared.request.feature == .photoSearch && prepared.request.model == "gemma4:12b")
        #expect(prepared.inputFingerprint == input.fingerprint)
        #expect(prepared.request.contextSHA256 == AIContentDigest.sha256(prepared.body))
        let object = try #require(JSONSerialization.jsonObject(with: prepared.body) as? [String: Any])
        let messages = try #require(object["messages"] as? [[String: Any]])
        #expect(messages.count == 2 && messages.allSatisfy { $0["images"] == nil && $0["tools"] == nil })
        _ = try AIPrivacyGate.authorize(policy: .local, request: prepared.request)
        #expect(throws: (any Error).self) { try AIPrivacyGate.authorize(policy: .off, request: prepared.request) }
        #expect(throws: (any Error).self) { try AIPrivacyGate.authorize(policy: .ask, request: prepared.request) }
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.prepare(input: input, report: OllamaPhotoAnalysisTests().report(), endpoint: endpoint) }
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: URL(string: "https://example.org")!) }
        #expect(throws: (any Error).self) { try AISemanticTextInput(query: String(repeating: "한", count: 1000)) }
    }

    @Test func descriptionFingerprintRejectsOldTextAndRevisedSourceIdentity() throws {
        let old = PhotoContentDocument(photoID: UUID(), jobID: UUID(), resultID: UUID(), reviewID: UUID(),
            originalSHA256: String(repeating: "a", count: 64), text: "파란 바다와 산책길", model: "authored-fixture", reviewedAt: Date(timeIntervalSince1970: 0))
        let input = try AISemanticTextInput(document: old)
        let current = PhotoContentIndex(documents: [old], excludedDescriptionCount: 0)
        #expect(input.matchesCurrentDescription(in: current))
        #expect(!input.matchesCurrentDescription(in: .empty))
        let changed = PhotoContentDocument(photoID: old.photoID, jobID: old.jobID, resultID: old.resultID, reviewID: UUID(),
            originalSHA256: old.originalSHA256, text: old.text, model: old.model, reviewedAt: old.reviewedAt)
        #expect(!input.matchesCurrentDescription(in: PhotoContentIndex(documents: [changed], excludedDescriptionCount: 0)))
        #expect(try AISemanticTextInput(document: changed).fingerprint != input.fingerprint)
        #expect(try AISemanticTextInput(query: old.text).fingerprint != input.fingerprint)
    }

    private func envelope(_ object: [String: Any], reason: String = "stop", model: String = "gemma4:12b") throws -> Data {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: ["model": model, "done": true, "done_reason": reason,
            "message": ["role": "assistant", "content": text], "eval_count": 40, "prompt_eval_count": 400])
    }

    @Test func translationMustBeBoundedEnglishWithNoExtraClaimsOrTruncation() throws {
        #expect(try OllamaSemanticTextBridge.decode(envelope(["englishText": "A walking path beside the sea."]), expectedModel: "gemma4:12b") == "A walking path beside the sea.")
        for object: [String: Any] in [["englishText": "해변"], ["englishText": ""], ["englishText": "Beach", "visited": true], ["englishText": String(repeating: "x", count: 2001)]] {
            #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decode(envelope(object), expectedModel: "gemma4:12b") }
        }
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decode(envelope(["englishText": "Partial"], reason: "length"), expectedModel: "gemma4:12b") }
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decode(envelope(["englishText": "Beach"], model: "other"), expectedModel: "gemma4:12b") }
    }

    @Test func searchPolicyCannotBorrowVisionPermissionAndQueuedConsentIsRevocable() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Authored search policy fixture")
        let report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        let prepared = try OllamaSemanticTextBridge.prepare(input: AISemanticTextInput(query: "파도가 보이는 산책길"), report: report, endpoint: endpoint)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "ollama", model: report.model.name,
            maximumOperationMicros: 0, reason: "Only vision was allowed")
        await #expect(throws: (any Error).self) { try await library.reserveAIRequest(prepared.request, consentID: nil, idempotencyKey: UUID()) }
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .ask, providerID: "ollama", model: report.model.name,
            maximumOperationMicros: 0, reason: "Ask for this independent text-search scope")
        await #expect(throws: (any Error).self) { try await library.reserveAIRequest(prepared.request, consentID: nil, idempotencyKey: UUID()) }
        let grant = try await library.grantAIConsent(for: prepared.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
        let reservation = try await library.reserveAIRequest(prepared.request, consentID: grant.id, idempotencyKey: UUID())
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .off, providerID: nil, model: nil,
            maximumOperationMicros: 0, reason: "Revoke before any send")
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: reservation.id, request: prepared.request) }
        let reopened = try LibrarySession.open(at: fixture.library)
        let ledger = try await reopened.aiLedgerSnapshot()
        #expect(ledger.policy(for: .photoSearch)?.policy == .off)
        #expect(ledger.reservations.count == 1 && ledger.claims.isEmpty)
    }

    @Test func malformedScopeAndToolOrOversizedResponsesAreRejected() throws {
        let mixed = AISemanticTextInput.Context(version: "semantic-text-v1", kind: .query, text: "해변",
            photoID: UUID(), reviewID: UUID(), reviewSignature: String(repeating: "a", count: 64))
        #expect(throws: (any Error).self) { try AISemanticTextInput(context: mixed) }
        let unknown = AISemanticTextInput.Context(version: "unknown", kind: .query, text: "해변", photoID: nil, reviewID: nil, reviewSignature: nil)
        #expect(throws: (any Error).self) { try AISemanticTextInput(context: unknown) }
        var object = try #require(JSONSerialization.jsonObject(with: envelope(["englishText": "Beach"])) as? [String: Any])
        object["message"] = ["role": "assistant", "content": "{\"englishText\":\"Beach\"}", "tool_calls": [["function": ["name": "browse"]]]]
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decode(JSONSerialization.data(withJSONObject: object), expectedModel: "gemma4:12b") }
        object["message"] = ["role": "assistant", "content": "{\"englishText\":\"Beach\"}"]
        object["eval_count"] = 513
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decode(JSONSerialization.data(withJSONObject: object), expectedModel: "gemma4:12b") }
    }
}
