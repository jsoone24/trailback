import Foundation
import Testing
@testable import JourneyCore

struct NativeOCRIntegrityTests {
    private var resources: AIHostResourceSnapshot { AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: 512 * 1024 * 1024, physicalBytes: 8 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime) }
    private func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, NativeOCRInput) {
        let (library, scene) = try await NativeOCRPersistenceTests().setup(fixture)
        _ = try await library.setAIFeaturePolicy(feature: .ocr, policy: .local, providerID: "apple-vision", model: "VNRecognizeTextRequest", maximumOperationMicros: 0, reason: "Authored integrity fixture")
        let configuration = try NativeOCRConfiguration(revision: 3, languages: ["en-US"])
        return (library, try await library.prepareNativeOCR(resultID: scene.id, configuration: configuration))
    }
    @Test func changedImageAndConfigurationCannotBeClaimed() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input) = try await setup(fixture)
        let tampered = NativeOCRInput(scope: input.scope, request: input.request, imageJPEG: Data("different bytes".utf8))
        await #expect(throws: NativeOCRError.invalidInput) { try await library.enqueueNativeOCR(tampered) }
        let job = try await library.enqueueNativeOCR(input)
        let changed = try NativeOCRConfiguration(revision: 3, languages: ["ko-KR", "en-US"])
        await #expect(throws: NativeOCRError.invalidInput) { try await library.claimNativeOCR(jobID: job.id, configuration: changed, resources: resources) }
        #expect(try await library.nativeOCRSnapshot().ledger.claims.count == 1)
    }
    @Test func failedResultWriteRollsBackAndClaimedCancellationCannotReplay() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input) = try await setup(fixture)
        let job = try await library.enqueueNativeOCR(input)
        _ = try await library.claimNativeOCR(jobID: job.id, configuration: input.scope.configuration, resources: resources)
        await #expect(throws: (any Error).self) { try await library.cancelNativeOCR(jobID: job.id) }
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER reject_native_result BEFORE INSERT ON entities WHEN NEW.kind='nativeOCRResult' BEGIN SELECT RAISE(ABORT,'authored write failure'); END")
        let reading = try NativeOCRReading(imageSHA256: input.scope.imageSHA256, configuration: input.scope.configuration, observations: [], omittedCount: 0, failure: nil)
        await #expect(throws: (any Error).self) { try await library.recordNativeOCR(jobID: job.id, reading: reading) }
        let state = try await library.nativeOCRSnapshot()
        #expect(state.results.isEmpty)
        #expect(!state.ledger.settlements.contains { $0.reservationID == job.reservationID })
        #expect(state.state(for: job.id) == .uncertain)
        let reopened = try LibrarySession.open(at: fixture.library)
        await #expect(throws: AILedgerError.alreadyDispatched) { try await reopened.claimNativeOCR(jobID: job.id, configuration: input.scope.configuration, resources: resources) }
        try db.execute("DROP TRIGGER reject_native_result")
    }
    @Test func backupRetainsValidatedResultAndChangedRawIsRejected() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input) = try await setup(fixture)
        let job = try await library.enqueueNativeOCR(input)
        _ = try await library.claimNativeOCR(jobID: job.id, configuration: input.scope.configuration, resources: resources)
        let reading = try NativeOCRReading(imageSHA256: input.scope.imageSHA256, configuration: input.scope.configuration, observations: [], omittedCount: 0, failure: nil)
        let result = try await library.recordNativeOCR(jobID: job.id, reading: reading)
        let copy = fixture.root.appendingPathComponent("OCR-backup.journeylibrary")
        try await library.backup(to: copy)
        let backup = try LibrarySession.open(at: copy)
        #expect(try await backup.validatedNativeOCRResult(jobID: job.id).id == result.id)
        let db = try Database(url: copy.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed OCR result".utf8)), .text(result.rawID.uuidString)])
        await #expect(throws: (any Error).self) { try await backup.validatedNativeOCRResult(jobID: job.id) }
        #expect(try await library.validatedNativeOCRResult(jobID: job.id).reading == reading)
    }
}
