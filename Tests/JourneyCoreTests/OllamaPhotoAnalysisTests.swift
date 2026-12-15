import Foundation
import Testing
@testable import JourneyCore

struct OllamaPhotoAnalysisTests {
    @Test func ownerPreferred12BDoesNotSilentlySubstituteAnotherGemmaSize() {
        let preferred = report(name: "gemma4:12b").model
        let previous = report().model
        #expect(OllamaPhotoAnalysis.preferredVisionModel == "gemma4:12b")
        #expect(OllamaPhotoAnalysis.preferredModel(in: [previous, preferred])?.name == "gemma4:12b")
        #expect(OllamaPhotoAnalysis.preferredModel(in: [previous]) == nil)
        #expect(OllamaPhotoAnalysis.preferredModel(in: [report(name: "gemma4:12b", remote: true).model]) == nil)
    }
    func report(name: String = "gemma4:e4b-it-q4_K_M", remote: Bool = false) -> OllamaCapabilityReport {
        let model = OllamaModelSummary(name: name, digest: String(repeating: "a", count: 64), size: 100, format: "gguf", remoteHost: remote ? "https://example.org" : nil, remoteModel: nil)
        return OllamaCapabilityReport(model: model, advertisedCapabilities: ["completion", "vision"], architecture: "fixture", isOnDeviceCandidate: !remote)
    }
    func input() async throws -> AIPhotoInput {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("Camera.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Payload")
        _ = try await library.reference(folder: fixture.source)
        return try await library.prepareAIPhotoInput(photoID: try #require(try await library.snapshot().photos.first?.id))
    }
    @Test func repeatedOCRCannotBecomeAValidatedScene() throws {
        for words in [Array(repeating: "100", count: 20), ["100", " 100 "], ["café", "cafe\u{301}"]] {
            let raw = try envelope(content: ["scene": "A train beside construction machinery", "visibleText": words, "clues": [], "uncertainties": []])
            #expect(throws: AIPhotoError.invalidResponse) { try OllamaPhotoAnalysis.decodeScene(raw, expectedModel: report().model.name) }
        }
        let valid = try envelope(content: ["scene": "Two different signs", "visibleText": ["STOP", "SPEED LIMIT 20"], "clues": [], "uncertainties": []])
        #expect(try OllamaPhotoAnalysis.decodeScene(valid, expectedModel: report().model.name).visibleText == ["STOP", "SPEED LIMIT 20"])
    }
    func envelope(content: [String: Any], reason: String = "stop") throws -> Data {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: ["model": report().model.name, "done": true, "done_reason": reason,
            "message": ["role": "assistant", "content": text], "eval_count": 20, "prompt_eval_count": 300])
    }
    @Test func scenePayloadHasOnlyImageAndActualBytesBindTheManifest() async throws {
        let input = try await input(), endpoint = URL(string: "http://127.0.0.1:11434")!
        let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report(), endpoint: endpoint)
        #expect(prepared.request.contextSHA256 == AIContentDigest.sha256(prepared.body))
        #expect(prepared.request.endpoint.path == "/api/chat")
        let text = String(decoding: prepared.body, as: UTF8.self)
        let body = try #require(JSONSerialization.jsonObject(with: prepared.body) as? [String: Any])
        let schema = try #require(body["format"] as? [String: Any])
        let fields = try #require(schema["properties"] as? [String: Any])
        let visibleText = try #require(fields["visibleText"] as? [String: Any])
        #expect(visibleText["uniqueItems"] as? Bool == true)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let instructions = try #require(messages.first?["content"] as? String)
        #expect(instructions.contains("Return each visibleText string only once"))
        #expect(prepared.request.templateVersion == "photo-scene-v2")
        #expect(!text.contains(input.context.originalSHA256))
        #expect(!text.contains(input.context.photoID.uuidString))
        #expect(text.contains(input.imageJPEG.base64EncodedString()))
        _ = try AIPrivacyGate.authorize(policy: .local, request: prepared.request)
        #expect(throws: (any Error).self) { try OllamaPhotoAnalysis.prepareScene(input: input, report: report(remote: true), endpoint: endpoint) }
        #expect(throws: (any Error).self) { try OllamaPhotoAnalysis.prepareScene(input: input, report: report(), endpoint: URL(string: "https://example.org")!) }
        #expect(OllamaPhotoAnalysis.preferredModel(in: [report(name: "qwen3.8:27b").model]) == nil)
        #expect(OllamaPhotoAnalysis.preferredModel(in: [report().model]) == nil)
    }
    @Test func structuredOutputsRejectTruncationUnknownKeysToolsAndInventedEvidence() async throws {
        let input = try await input()
        let valid = try envelope(content: ["scene": "A blue rectangle", "visibleText": ["GATE B12"], "clues": ["A sign"], "uncertainties": ["Synthetic fixture"]])
        let scene = try OllamaPhotoAnalysis.decodeScene(valid, expectedModel: report().model.name)
        #expect(scene.visibleText == ["GATE B12"])
        let bad = try envelope(content: ["scene": "Place", "visibleText": [], "clues": [], "uncertainties": [], "latitude": 37])
        #expect(throws: (any Error).self) { try OllamaPhotoAnalysis.decodeScene(bad, expectedModel: report().model.name) }
        #expect(throws: (any Error).self) { try OllamaPhotoAnalysis.decodeScene(try envelope(content: ["scene": "Partial", "visibleText": [], "clues": [], "uncertainties": []], reason: "length"), expectedModel: report().model.name) }
        let correlation = try envelope(content: ["hypotheses": [["title": "Possible gate", "reason": "Sign text", "evidenceIDs": [input.context.photoID.uuidString], "uncertainty": "tentative"]], "contradictions": [], "questions": ["Was this an airport?"]])
        #expect(try OllamaPhotoAnalysis.decodeCorrelation(correlation, expectedModel: report().model.name, context: input.context).hypotheses.count == 1)
        let invented = try envelope(content: ["hypotheses": [["title": "Unknown", "reason": "Invented", "evidenceIDs": [UUID().uuidString], "uncertainty": "tentative"]], "contradictions": [], "questions": []])
        #expect(throws: (any Error).self) { try OllamaPhotoAnalysis.decodeCorrelation(invented, expectedModel: report().model.name, context: input.context) }
        var tools = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        tools["message"] = ["role": "assistant", "content": "{}", "tool_calls": [["function": ["name": "run_shell"]]]]
        #expect(throws: (any Error).self) { try OllamaPhotoAnalysis.decodeScene(try JSONSerialization.data(withJSONObject: tools), expectedModel: report().model.name) }
    }
}
