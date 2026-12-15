import Foundation
import Testing
@testable import JourneyCore

struct AIHostResourceTests {
    let gib: UInt64 = 1024 * 1024 * 1024
    @Test func acknowledgedAttemptAllowsMeasuredPressureButNotInvalidOrOversizedWork() {
        for pressure in [AIHostMemoryPressure.normal, .warning, .critical] {
            let measured = AIHostResourceSnapshot(pressure: pressure, reclaimableBytes: 1, physicalBytes: 24 * gib, sampledUptime: 100)
            #expect(measured.admissionFailure(for: .languageModel(fileBytes: 6 * gib), nowUptime: 101, executionMode: .userAcknowledgedPressure) == nil)
            #expect(measured.admissionFailure(for: .languageModel(fileBytes: 6 * gib), nowUptime: 101) != nil)
            #expect(measured.admissionFailure(for: .languageModel(fileBytes: 6 * gib), nowUptime: 106, executionMode: .userAcknowledgedPressure) != nil)
            #expect(measured.admissionFailure(for: .languageModel(fileBytes: 30 * gib), nowUptime: 101, executionMode: .userAcknowledgedPressure) != nil)
            #expect(measured.admissionFailure(for: .languageModel(fileBytes: 0), nowUptime: 101, executionMode: .userAcknowledgedPressure) != nil)
        }
        let unknown = AIHostResourceSnapshot(pressure: .unavailable, reclaimableBytes: gib, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(unknown.admissionFailure(for: .languageModel(fileBytes: 6 * gib), nowUptime: 101, executionMode: .userAcknowledgedPressure) != nil)
        let invalid = AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: 25 * gib, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(invalid.admissionFailure(for: .languageModel(fileBytes: 6 * gib), nowUptime: 101, executionMode: .userAcknowledgedPressure) != nil)
        let ocr = AIHostResourceSnapshot(pressure: .critical, reclaimableBytes: gib, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(ocr.admissionFailure(for: .nativeOCR, nowUptime: 101, executionMode: .userAcknowledgedPressure) != nil)
    }
    @Test func pressureCancellationDependsOnOnlyThisInvocation() {
        #expect(AIResourceExecutionMode.automatic.shouldCancel(for: .critical))
        #expect(!AIResourceExecutionMode.automatic.shouldCancel(for: .warning))
        #expect(!AIResourceExecutionMode.userAcknowledgedPressure.shouldCancel(for: .critical))
        #expect(AIResourceExecutionMode.userAcknowledgedPressure.shouldCancel(for: .unavailable))
    }
    @Test func modelAdmissionRequiresFreshNormalPressureAndConservativeHeadroom() {
        let good = AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: 20 * gib, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(good.admissionFailure(for: .languageModel(fileBytes: 8 * gib), nowUptime: 101) == nil)
        #expect(good.admissionFailure(for: .languageModel(fileBytes: 20 * gib), nowUptime: 101) != nil)
        #expect(good.admissionFailure(for: .languageModel(fileBytes: 0), nowUptime: 101) != nil)
        #expect(good.admissionFailure(for: .languageModel(fileBytes: UInt64.max), nowUptime: 101) != nil)
        #expect(good.admissionFailure(for: .languageModel(fileBytes: 8 * gib), nowUptime: 106) != nil)
        #expect(good.admissionFailure(for: .languageModel(fileBytes: 8 * gib), nowUptime: 99) != nil)
        let warning = AIHostResourceSnapshot(pressure: .warning, reclaimableBytes: 20 * gib, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(warning.admissionFailure(for: .languageModel(fileBytes: 8 * gib), nowUptime: 101) != nil)
    }
    @Test func boundedNativeOCRAllowsWarningButRejectsCriticalUnknownAndInsufficientHeadroom() {
        let warning = AIHostResourceSnapshot(pressure: .warning, reclaimableBytes: gib, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(warning.admissionFailure(for: .nativeOCR, nowUptime: 101) == nil)
        for pressure in [AIHostMemoryPressure.critical, .unavailable] {
            let snapshot = AIHostResourceSnapshot(pressure: pressure, reclaimableBytes: gib, physicalBytes: 24 * gib, sampledUptime: 100)
            #expect(snapshot.admissionFailure(for: .nativeOCR, nowUptime: 101) != nil)
        }
        let unknown = AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: nil, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(unknown.admissionFailure(for: .nativeOCR, nowUptime: 101) != nil)
        let low = AIHostResourceSnapshot(pressure: .normal, reclaimableBytes: 1024, physicalBytes: 24 * gib, sampledUptime: 100)
        #expect(low.admissionFailure(for: .nativeOCR, nowUptime: 101) != nil)
    }
}
