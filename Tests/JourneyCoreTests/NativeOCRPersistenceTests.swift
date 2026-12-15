import Foundation
import Testing
@testable import JourneyCore

struct NativeOCRPersistenceTests {
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, AIPhotoResult) {
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "Authored sign fixture", "visibleText": ["STOP", "100"], "clues": [], "uncertainties": ["No inference; authored fixture"]])
        return (library, try await library.recordAIPhotoResponse(jobID: job.id, raw: raw))
    }

    @Test func offlinePreviewConsentAndStoredResultRemainBoundToChosenPixels() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Gate.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Preview test")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let config = try NativeOCRConfiguration(revision: 3, languages: ["en-US"])
        let fromOriginal = try await library.prepareNativeOCR(photoID: photo.id, configuration: config)
        let path = await library.thumbnailURL(photo.id), bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: original)
        let preview = try await library.prepareNativeOCR(photoID: photo.id, configuration: config, imageSource: .storedPreview)
        #expect(preview.scope.storedPreviewSHA256 == AIContentDigest.sha256(bytes))
        #expect(preview.scope.originalSHA256 == fromOriginal.scope.originalSHA256 && preview.request.fingerprint != fromOriginal.request.fingerprint)
        _ = try await library.setAIFeaturePolicy(feature: .ocr, policy: .ask, providerID: "apple-vision", model: "VNRecognizeTextRequest",
            maximumOperationMicros: 0, reason: "Synthetic offline scope")
        let wrong = try await library.grantAIConsent(for: fromOriginal.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
        await #expect(throws: (any Error).self) { try await library.enqueueNativeOCR(preview, consentID: wrong.id) }
        let consent = try await library.grantAIConsent(for: preview.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
        try Data("replacement".utf8).write(to: path)
        await #expect(throws: AIPhotoError.previewUnavailable) { try await library.enqueueNativeOCR(preview, consentID: consent.id) }
        try bytes.write(to: path)
        let job = try await library.enqueueNativeOCR(preview, consentID: consent.id)
        try FileManager.default.removeItem(at: path)
        let reopened = try LibrarySession.open(at: fixture.library)
        let input = try await reopened.claimNativeOCR(jobID: job.id, configuration: config, resources:
            .init(pressure: .normal, reclaimableBytes: 512 * 1024 * 1024, physicalBytes: 8 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime))
        #expect(input.scope == preview.scope && input.imageJPEG == preview.imageJPEG)
    }

    @Test func independentOCRPolicyConsentPersistenceAndNoReplay() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, scene) = try await setup(fixture)
        let config = try NativeOCRConfiguration(revision: 3, languages: ["en-US"])
        let input = try await library.prepareNativeOCR(resultID: scene.id, configuration: config)
        await #expect(throws: AIPrivacyError.disabled) { try await library.enqueueNativeOCR(input) }
        _ = try await library.setAIFeaturePolicy(feature: .ocr, policy: .ask, providerID: "apple-vision", model: "VNRecognizeTextRequest", maximumOperationMicros: 0, reason: "Authored OCR consent fixture")
        await #expect(throws: AILedgerError.consentUnavailable) { try await library.enqueueNativeOCR(input) }
        let consent = try await library.grantAIConsent(for: input.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
        let job = try await library.enqueueNativeOCR(input, consentID: consent.id)
        let resources = AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: 512 * 1024 * 1024, physicalBytes: 8 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime)
        _ = try await library.claimNativeOCR(jobID: job.id, configuration: config, resources: resources)
        let output = try NativeOCRReading(imageSHA256: input.scope.imageSHA256, configuration: config,
            observations: [NativeOCRObservation(order: 0, text: "STOP", confidence: 0.5, x: 0.1, y: 0.1, width: 0.3, height: 0.1)], omittedCount: 0, failure: nil)
        let result = try await library.recordNativeOCR(jobID: job.id, reading: output)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.validatedNativeOCRResult(jobID: job.id).id == result.id)
        #expect(try await reopened.enqueueNativeOCR(input).id == job.id)
        await #expect(throws: AILedgerError.alreadyDispatched) { try await reopened.claimNativeOCR(jobID: job.id, configuration: config, resources: resources) }
        #expect(try await reopened.aiLedgerSnapshot().claims.count == 2) // one authored scene + one authored native execution
        _ = try await reopened.setAIFeaturePolicy(feature: .ocr, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Disable new OCR")
        await #expect(throws: AIPrivacyError.disabled) { try await reopened.enqueueNativeOCR(input) }
        #expect(try await reopened.validatedNativeOCRResult(jobID: job.id).reading == output)
        let originalRaw = try await library.aiPhotoRawResponse(resultID: scene.id)
        #expect(try await reopened.aiPhotoRawResponse(resultID: scene.id) == originalRaw)
    }

    @Test func nativeOCRResourceFailureDoesNotClaimAndQueuedCancelDoesNotReplay() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, scene) = try await setup(fixture)
        let config = try NativeOCRConfiguration(revision: 3, languages: ["en-US"])
        _ = try await library.setAIFeaturePolicy(feature: .ocr, policy: .local, providerID: "apple-vision", model: "VNRecognizeTextRequest", maximumOperationMicros: 0, reason: "Authored local OCR fixture")
        let input = try await library.prepareNativeOCR(resultID: scene.id, configuration: config)
        let job = try await library.enqueueNativeOCR(input)
        let resources = AIHostResourceSnapshot(pressure: .critical, reclaimableBytes: 512 * 1024 * 1024, physicalBytes: 8 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime)
        await #expect(throws: (any Error).self) { try await library.claimNativeOCR(jobID: job.id, configuration: config, resources: resources) }
        #expect(try await library.aiLedgerSnapshot().claims.count == 1)
        try await library.cancelNativeOCR(jobID: job.id)
        await #expect(throws: (any Error).self) { try await library.claimNativeOCR(jobID: job.id, configuration: config, resources: resources) }
    }
}
