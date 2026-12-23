import Foundation
import Testing
@testable import JourneyCore

struct PhotoSimilarityPrivacyTests {
    func request(feature: AIFeature = .photoSimilarity, provider: String = "apple-vision", model: String = "VNGenerateImageFeaturePrintRequest",
        endpoint: String = "native://apple-vision/image-feature-print", location: AIExecutionLocation = .onDevice) throws -> AIExecutionRequest {
        try AIExecutionRequest(feature:feature,providerID:provider,model:model,modelDigest:String(repeating:"a",count:64),endpoint:URL(string:endpoint)!,location:location,
            contextSHA256:String(repeating:"b",count:64),templateVersion:"photo-metadata-neighbors-v1",maximumOutputTokens:1,estimatedCostMicros:0)
    }
    @Test func similarityUsesItsOwnExactNativeTargetAndOperationConsent() throws {
        let native = try request(), now = Date(timeIntervalSince1970:1000)
        #expect(try AIPrivacyGate.authorize(policy:.local,request:native).requestFingerprint == native.fingerprint)
        #expect(throws:AIPrivacyError.disabled) { try AIPrivacyGate.authorize(policy:.off,request:native) }
        #expect(throws:AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy:.ask,request:native) }
        let consent = AIRequestConsent(requestFingerprint:native.fingerprint,expiresAt:now.addingTimeInterval(60),maximumCostMicros:0)
        #expect(try AIPrivacyGate.authorize(policy:.ask,request:native,consent:consent,now:now).consentID == consent.id)
        let ocr = try request(feature:.ocr,model:"VNRecognizeTextRequest",endpoint:"native://apple-vision/recognize-text")
        #expect(throws:AIPrivacyError.consentRequired) { try AIPrivacyGate.authorize(policy:.ask,request:ocr,consent:consent,now:now) }
        #expect(try JSONDecoder().decode(AIExecutionRequest.self,from:JSONEncoder().encode(native)).fingerprint == native.fingerprint)
    }
    @Test func nativeSchemeDoesNotAdmitOtherFeaturesProvidersPathsOrRemoteLocations() throws {
        for feature in [AIFeature.vision,.ocr,.planning,.photoSearch] {
            #expect(throws:AIPrivacyError.invalidRequest) { try request(feature:feature) }
        }
        #expect(throws:AIPrivacyError.invalidRequest) { try request(provider:"ollama") }
        #expect(throws:AIPrivacyError.invalidRequest) { try request(model:"gemma4:12b") }
        #expect(throws:AIPrivacyError.invalidRequest) { try request(location:.remote) }
        for endpoint in ["native://example.invalid/image-feature-print","native://apple-vision:80/image-feature-print","native://apple-vision/other","native://user@apple-vision/image-feature-print","native://apple-vision/image-feature-print?image=other"] {
            #expect(throws:AIPrivacyError.invalidRequest) { try request(endpoint:endpoint) }
        }
        let remote = try request(endpoint:"https://example.invalid/image-feature-print")
        #expect(throws:AIPrivacyError.remoteUnderLocal) { try AIPrivacyGate.authorize(policy:.local,request:remote) }
    }
#if canImport(Vision)
    @Test func nativeConfigurationBindsRevisionOperatingSystemAndRejectsForgedIdentity() throws {
        let configuration = try NativePhotoSimilarityConfiguration.current()
        #expect(configuration.revision == 2 && !configuration.operatingSystem.isEmpty)
        #expect(try JSONDecoder().decode(NativePhotoSimilarityConfiguration.self,from:JSONEncoder().encode(configuration)) == configuration)
        let other = try NativePhotoSimilarityConfiguration(revision:2,operatingSystem:"Synthetic different OS build")
        #expect(other.fingerprint != configuration.fingerprint)
        #expect(throws:AIPrivacyError.invalidRequest) { try NativePhotoSimilarityConfiguration(revision:1,operatingSystem:"Synthetic") }
        var json = try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(configuration)) as? [String:Any])
        json["fingerprint"] = String(repeating:"0",count:64)
        #expect(throws:(any Error).self) { try JSONDecoder().decode(NativePhotoSimilarityConfiguration.self,from:JSONSerialization.data(withJSONObject:json)) }
    }
#endif
}
