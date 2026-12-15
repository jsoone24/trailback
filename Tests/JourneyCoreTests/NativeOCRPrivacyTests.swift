import Foundation
import Testing
@testable import JourneyCore

struct NativeOCRPrivacyTests {
    private func request(feature: AIFeature = .ocr, provider: String = "apple-vision", model: String = "VNRecognizeTextRequest",
        endpoint: String = "native://apple-vision/recognize-text", location: AIExecutionLocation = .onDevice,
        context: String = String(repeating: "b", count: 64)) throws -> AIExecutionRequest {
        try AIExecutionRequest(feature: feature, providerID: provider, model: model, modelDigest: String(repeating: "a", count: 64),
            endpoint: URL(string: endpoint)!, location: location, contextSHA256: context, templateVersion: "native-ocr-v1",
            maximumOutputTokens: 1, estimatedCostMicros: 0)
    }

    @Test func nativeOnlyTargetObeysIndependentLocalAskAndOffPolicy() throws {
        let native = try request()
        #expect(try AIPrivacyGate.authorize(policy: .local, request: native).requestFingerprint == native.fingerprint)
        #expect(throws: AIPrivacyError.disabled) { try AIPrivacyGate.authorize(policy: .off, request: native) }
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .ask, request: native) }
        let now = Date(timeIntervalSince1970: 1000)
        let consent = AIRequestConsent(requestFingerprint: native.fingerprint, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 0)
        #expect(try AIPrivacyGate.authorize(policy: .ask, request: native, consent: consent, now: now).consentID == consent.id)
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .ask, request: native, consent: consent, now: now.addingTimeInterval(61)) }
        let changed = try request(context: String(repeating: "c", count: 64))
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .ask, request: changed, consent: consent, now: now) }
        #expect(try JSONDecoder().decode(AIExecutionRequest.self, from: JSONEncoder().encode(native)).fingerprint == native.fingerprint)
    }

    @Test func nativeSchemeCannotAuthorizeArbitraryProvidersFeaturesOrNetworkTargets() throws {
        #expect(throws: AIPrivacyError.invalidRequest) { try request(feature: .vision) }
        #expect(throws: AIPrivacyError.invalidRequest) { try request(provider: "ollama") }
        #expect(throws: AIPrivacyError.invalidRequest) { try request(model: "gemma4:12b") }
        #expect(throws: AIPrivacyError.invalidRequest) { try request(location: .remote) }
        for target in ["native://evil.example/recognize-text", "native://apple-vision:80/recognize-text", "native://apple-vision/other", "native://user@apple-vision/recognize-text", "native://apple-vision/recognize-text?image=other"] {
            #expect(throws: AIPrivacyError.invalidRequest) { try request(endpoint: target) }
        }
        let remote = try request(endpoint: "https://example.org/recognize-text")
        #expect(throws: AIPrivacyError.remoteUnderLocal) { try AIPrivacyGate.authorize(policy: .local, request: remote) }
    }

    @Test func existingHTTPManifestIdentityRemainsByteCompatible() throws {
        let request = try AIExecutionRequest(feature: .vision, providerID: "ollama", model: "gemma4:12b", modelDigest: String(repeating: "a", count: 64),
            endpoint: URL(string: "http://127.0.0.1:11434/api/chat")!, location: .onDevice, contextSHA256: String(repeating: "b", count: 64),
            templateVersion: "fixture-v1", maximumOutputTokens: 128, estimatedCostMicros: 0)
        #expect(request.fingerprint == "cc417b707cecad94b41e596766c4543dee3994d6e3fd0ffc0e9f1cf9eeb2b8b1")
        #expect(try AIPrivacyGate.authorize(policy: .local, request: request).requestFingerprint == request.fingerprint)
    }
}
