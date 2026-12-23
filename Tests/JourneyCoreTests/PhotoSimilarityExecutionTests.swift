import Foundation
import Testing
@testable import JourneyCore

struct PhotoSimilarityExecutionTests {
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func nativeCachedPreviewComparisonRecordsReceiptAndCannotReplayOrUseChangedReference() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoSimilarityPreparationTests()
        let (library, target, reference) = try await helper.setup(fixture)
        try await helper.enable(library)
        let original = try Data(contentsOf: fixture.source.appendingPathComponent(reference.filename))
        let input = try await library.preparePhotoSimilarity(photoID: target.id, referenceIDs: [reference.id], timeZoneID: "UTC")
        let job = try await library.enqueuePhotoSimilarity(input)
        let result = try await library.executePhotoSimilarity(jobID: job.id)
        #expect(result.outcome == .completed && result.comparedCount == 1 && result.matches.first?.id == reference.id)
        #expect(result.matches.first.map { $0.distance.isFinite && $0.distance >= 0 } == true)
        #expect(try await library.validatePhotoSimilarityResult(resultID: result.id).id == result.id)
        let state = try await library.photoSimilaritySnapshot()
        #expect(state.ledger.claims.count == 1 && state.ledger.settlements.count == 1)
        await #expect(throws: (any Error).self) { try await library.executePhotoSimilarity(jobID: job.id) }
        let cached = try await library.enqueuePhotoSimilarity(input)
        #expect(cached.id == job.id)
        _ = try await library.correctClock(photoIDs: [reference.id], parameters: .init(timeZoneID: "UTC", reportedCaptureTime: Date(timeIntervalSince1970: 1_800_000_000)), reason: "기준 시각 변경")
        await #expect(throws: AIPhotoError.staleInput) { try await library.validatePhotoSimilarityResult(resultID: result.id) }
        #expect(try Data(contentsOf: fixture.source.appendingPathComponent(reference.filename)) == original)
    }
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func queuedNativeJobCannotRunAfterPolicyChangeAndConsentIsRequiredBeforeReservation() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoSimilarityPreparationTests()
        let (library, target, reference) = try await helper.setup(fixture)
        try await helper.enable(library, policy: .ask)
        let input = try await library.preparePhotoSimilarity(photoID: target.id, referenceIDs: [reference.id], timeZoneID: "UTC")
        await #expect(throws: AILedgerError.consentUnavailable) { try await library.enqueuePhotoSimilarity(input) }
        #expect(try await library.photoSimilaritySnapshot().ledger.reservations.isEmpty)
        let grant = try await library.grantAIConsent(for: input.request, expiresAt: Date(timeIntervalSinceNow: 60), maximumCostMicros: 0)
        let job = try await library.enqueuePhotoSimilarity(input, consentID: grant.id)
        try await helper.enable(library, policy: .off)
        await #expect(throws: AIPrivacyError.disabled) { try await library.executePhotoSimilarity(jobID: job.id) }
        #expect(try await library.photoSimilaritySnapshot().ledger.claims.isEmpty)
    }
}
