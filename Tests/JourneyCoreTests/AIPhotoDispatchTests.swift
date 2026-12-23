import Foundation
import Testing
@testable import JourneyCore

#if !os(Windows)
struct AIPhotoDispatchTests {
    @Test func acknowledgedPressureStartsOneExactFixtureRequestButCannotBypassPolicyOrReplay() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, _, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "Authored fixture, no model executed", "visibleText": [], "clues": [], "uncertainties": []])
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(raw)); defer { server.stop() }
        let endpoint = try await server.start()
        let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        let critical = AIHostResourceSnapshot(pressure: .critical, reclaimableBytes: 1, physicalBytes: 24 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime)
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: report, resources: critical) }
        #expect(server.bodies.isEmpty)
        let call = try await library.startAIPhotoJob(jobID: job.id, report: report, resources: critical, executionMode: .userAcknowledgedPressure)
        defer { call.cancel() }
        _ = try await library.recordAIPhotoResponse(jobID: job.id, raw: await call.value())
        #expect(server.bodies == [prepared.body])
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: report, resources: critical, executionMode: .userAcknowledgedPressure) }
        let second = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report, forceNew: true)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Off remains authoritative")
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: second.id, report: report, resources: critical, executionMode: .userAcknowledgedPressure) }
        #expect(server.bodies.count == 1)
        #expect(try await library.aiLedgerSnapshot().claims.count == 1)
    }
    @Test func publicExecutionRefreshesMetadataButCannotOverrideActualResourceAdmission() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, _, baseline) = try await AIPhotoPersistenceTests().setup(fixture)
        let model = OllamaModelSummary(name: baseline.model.name, digest: baseline.model.digest, size: Int64.max, format: "gguf", remoteHost: nil, remoteModel: nil)
        let report = OllamaCapabilityReport(model: model, advertisedCapabilities: ["vision", "completion"], architecture: "fixture", isOnDeviceCandidate: true)
        let tags = try JSONSerialization.data(withJSONObject: ["models": [["name": model.name, "digest": model.digest, "size": model.size, "details": ["format": "gguf"]]]])
        let show = try JSONSerialization.data(withJSONObject: ["details": ["format": "gguf"], "capabilities": ["vision", "completion"], "model_info": ["general.architecture": "fixture"]])
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(status: "500 Unexpected"), routes: ["/api/tags": LoopbackHTTPFixture.response(tags), "/api/show": LoopbackHTTPFixture.response(show)])
        defer { server.stop() }
        let endpoint = try await server.start(), client = try OllamaClient(endpoint: endpoint, patience: 600)
        let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        await #expect(throws: (any Error).self) { try await library.executeAIPhotoJob(jobID: job.id, client: client) }
        #expect(server.paths == ["/api/tags", "/api/show"])
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .queued)
    }
    func resources(_ pressure: AIHostMemoryPressure) -> AIHostResourceSnapshot {
        AIHostResourceSnapshot(pressure: pressure, reclaimableBytes: 16 * 1024 * 1024 * 1024, physicalBytes: 24 * 1024 * 1024 * 1024, sampledUptime: ProcessInfo.processInfo.systemUptime)
    }
    @Test func persistentClaimImmediatelyStartsOneExactRequestAndRetainsAuthoredResponse() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, _, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "Authored HTTP fixture", "visibleText": ["B12"], "clues": [], "uncertainties": ["No model executed"]])
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(raw)); defer { server.stop() }
        let endpoint = try await server.start()
        let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        #expect(server.bodies.isEmpty)
        // Synthetic normal-resource admission applies only to this authored HTTP server, never a real model.
        let call = try await library.startAIPhotoJob(jobID: job.id, report: report, resources: resources(.normal)); defer { call.cancel() }
        let reply = try await call.value()
        let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: reply)
        #expect(result.scene?.visibleText == ["B12"])
        #expect(server.bodies == [prepared.body])
        #expect(try await library.aiPhotoSnapshot().state(for: job.id) == .completed)
        #expect(try await library.aiLedgerSnapshot().claims.count == 1)
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: report, resources: resources(.normal)) }
        #expect(server.bodies.count == 1)
    }
    @Test func resourcePolicyModelAndInputChangesBlockBeforeAnyClaimOrTransmission() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, _, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response()); defer { server.stop() }
        let endpoint = try await server.start()
        let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        for pressure in [AIHostMemoryPressure.warning, .critical, .unavailable] {
            await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: report, resources: resources(pressure)) }
        }
        let changedModel = OllamaModelSummary(name: report.model.name, digest: String(repeating: "c", count: 64), size: report.model.size, format: "gguf", remoteHost: nil, remoteModel: nil)
        let changedReport = OllamaCapabilityReport(model: changedModel, advertisedCapabilities: report.advertisedCapabilities, architecture: "fixture", isOnDeviceCandidate: true)
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: changedReport, resources: resources(.normal)) }
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Disable before start")
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: report, resources: resources(.normal)) }
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "New policy")
        _ = try await library.correctClock(photoIDs: [input.context.photoID], parameters: ClockParameters(timeZoneID: nil, offsetSeconds: 60), reason: "Changed input")
        await #expect(throws: (any Error).self) { try await library.startAIPhotoJob(jobID: job.id, report: report, resources: resources(.normal)) }
        #expect(server.bodies.isEmpty)
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
    }
}
#endif
