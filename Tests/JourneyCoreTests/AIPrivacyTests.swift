import Foundation
import Testing
@testable import JourneyCore

struct AIPrivacyTests {
    private let context = String(repeating: "a", count: 64)
    private func request(_ endpoint: String, location: AIExecutionLocation = .onDevice, cost: Int64 = 0, digest: String? = nil) throws -> AIExecutionRequest {
        try AIExecutionRequest(feature: .vision, providerID: "fixture", model: "fixture-model", modelDigest: context, endpoint: URL(string: endpoint)!, location: location,
            contextSHA256: digest ?? context, templateVersion: "scene-first-v1", maximumOutputTokens: 128, estimatedCostMicros: cost, maximumCostMicros: cost)
    }
    @Test func offAndLocalRejectRemoteDispatchAndInvalidEndpoints() throws {
        let local = try request("http://127.0.0.1:11434")
        #expect(throws: AIPrivacyError.disabled) { try AIPrivacyGate.authorize(policy: .off, request: local) }
        #expect(try AIPrivacyGate.authorize(policy: .local, request: local).requestFingerprint == local.fingerprint)
        for url in ["https://example.org", "http://localhost.example.org", "http://127.0.0.1.example.org", "http://192.168.1.2:11434"] {
            #expect(throws: AIPrivacyError.remoteUnderLocal) { try AIPrivacyGate.authorize(policy: .local, request: request(url)) }
        }
        let cloudThroughLocal = try request("http://127.0.0.1:11434", location: .remote)
        #expect(throws: AIPrivacyError.remoteUnderLocal) { try AIPrivacyGate.authorize(policy: .local, request: cloudThroughLocal) }
        #expect(throws: (any Error).self) { try request("file:///tmp/model") }
        #expect(throws: AIPrivacyError.invalidRequest) { try request("http://localhost@evil.example") }
        #expect(throws: (any Error).self) { try request("https://user:secret@example.org") }
        #expect(throws: (any Error).self) { try request("https://example.org?secret=bad") }
    }
    @Test func cloudRequiresExactScopeUnexpiredConsentAndBudget() throws {
        let cloud = try request("https://example.org", location: .remote, cost: 50)
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .cloud, request: cloud) }
        let now = Date(timeIntervalSince1970: 1000)
        let consent = AIRequestConsent(requestFingerprint: cloud.fingerprint, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 50)
        #expect(try AIPrivacyGate.authorize(policy: .ask, request: cloud, consent: consent, now: now, remainingMonthlyMicros: 50).consentID == consent.id)
        #expect(throws: AIPrivacyError.budgetExceeded) { try AIPrivacyGate.authorize(policy: .cloud, request: cloud, consent: consent, now: now, remainingMonthlyMicros: 49) }
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .ask, request: cloud, consent: consent, now: now.addingTimeInterval(61)) }
        #expect(try request("https://example.org", location: .remote, cost: 50).fingerprint == cloud.fingerprint)
        let changed = try request("https://example.org", location: .remote, cost: 50, digest: String(repeating: "b", count: 64))
        #expect(changed.fingerprint != cloud.fingerprint)
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .cloud, request: changed, consent: consent, now: now) }
        #expect(throws: AIPrivacyError.insecureRemoteEndpoint) { try AIPrivacyGate.authorize(policy: .ask, request: request("http://example.org", location: .remote), now: now) }
    }
    @Test func budgetUsesWorstCaseCapRatherThanEstimate() throws {
        let request = try AIExecutionRequest(feature: .vision, providerID: "fixture", model: "fixture-model", modelDigest: context,
            endpoint: URL(string: "https://example.org")!, location: .remote, contextSHA256: context, templateVersion: "v1", maximumOutputTokens: 128,
            estimatedCostMicros: 10, maximumCostMicros: 100)
        let consent = AIRequestConsent(requestFingerprint: request.fingerprint, expiresAt: .distantFuture, maximumCostMicros: 100)
        #expect(throws: AIPrivacyError.budgetExceeded) { try AIPrivacyGate.authorize(policy: .cloud, request: request, consent: consent, remainingMonthlyMicros: 99) }
        #expect(try AIPrivacyGate.authorize(policy: .cloud, request: request, consent: consent, remainingMonthlyMicros: 100).consentID == consent.id)
    }
    @Test func askAlsoRequiresConsentForLocalAndRequestValidationIsStrict() throws {
        let local = try request("http://[::1]:11434")
        #expect(throws: AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy: .ask, request: local) }
        let consent = AIRequestConsent(requestFingerprint: local.fingerprint, expiresAt: .distantFuture, maximumCostMicros: 0)
        #expect(try AIPrivacyGate.authorize(policy: .ask, request: local, consent: consent).consentID == consent.id)
        #expect(throws: (any Error).self) { try request("http://127.0.0.1", cost: -1) }
        #expect(throws: (any Error).self) { try request("http://127.0.0.1", digest: "not-a-digest") }
    }
}
