import Foundation
import Testing
@testable import JourneyCore

struct OllamaDiscoveryTests {
    @Test func installedSafetensorsNeedsMatchingLocalMetadataAndCannotBecomeRemote() throws {
        let model = OllamaModelSummary(name: "gemma4:12b", digest: String(repeating: "a", count: 64), size: 7714091504, format: "safetensors", remoteHost: nil, remoteModel: nil)
        #expect(model.isLocalArtifactCandidate)
        func show(format: String, remote: Bool = false) throws -> Data {
            var value: [String: Any] = ["details": ["format": format], "capabilities": ["completion", "vision"], "model_info": ["general.architecture": "gemma4_unified"]]
            if remote { value["remote_host"] = "https://example.org" }
            return try JSONSerialization.data(withJSONObject: value)
        }
        #expect(try OllamaClient.decodeCapabilities(show(format: "safetensors"), model: model).isOnDeviceCandidate)
        #expect(try !OllamaClient.decodeCapabilities(show(format: "gguf"), model: model).isOnDeviceCandidate)
        #expect(try !OllamaClient.decodeCapabilities(show(format: "safetensors", remote: true), model: model).isOnDeviceCandidate)
        let cloud = OllamaModelSummary(name: "gemma4:12b-cloud", digest: model.digest, size: model.size, format: model.format, remoteHost: nil, remoteModel: nil)
        #expect(!cloud.isLocalArtifactCandidate)
    }
    @Test func onlyExplicitLoopbackEndpointsAndUnambiguousModelsAreAccepted() throws {
        _ = try OllamaClient(endpoint: URL(string: "http://127.0.0.1:11434")!)
        _ = try OllamaClient(endpoint: URL(string: "http://[::1]:11434")!)
        for url in ["https://example.org", "http://localhost.evil.example", "http://127.0.0.1:11434/proxy", "http://user@localhost:11434", "http://localhost:11434?cloud=true"] {
            #expect(throws: (any Error).self) { try OllamaClient(endpoint: URL(string: url)!) }
        }
        let models = try OllamaClient.decodeModels(Data("{\"models\":[{\"name\":\"fixture\",\"digest\":\"\(String(repeating: "a", count: 64))\",\"size\":100,\"details\":{\"format\":\"gguf\"}}]}".utf8))
        #expect(models.count == 1 && models.first?.isLocalArtifactCandidate == true)
        let duplicate = Data("{\"models\":[{\"name\":\"same\",\"digest\":\"\(String(repeating: "a", count: 64))\",\"size\":1},{\"name\":\"same\",\"digest\":\"\(String(repeating: "b", count: 64))\",\"size\":1}]}".utf8)
        #expect(throws: (any Error).self) { try OllamaClient.decodeModels(duplicate) }
    }
    @Test func cloudMetadataAndUnknownFormatsNeverBecomeLocalExecutionCandidates() throws {
        let digest = String(repeating: "a", count: 64)
        let cloud = try OllamaClient.decodeModels(Data("{\"models\":[{\"name\":\"model:cloud\",\"digest\":\"\(digest)\",\"size\":100,\"remote_host\":\"https://example.org\",\"details\":{\"format\":\"gguf\"}}]}".utf8))
        #expect(cloud.first?.isLocalArtifactCandidate == false)
        let unknown = try OllamaClient.decodeModels(Data("{\"models\":[{\"name\":\"unknown\",\"digest\":\"\(digest)\",\"size\":100,\"details\":{\"format\":\"unverified\"}}]}".utf8))
        #expect(unknown.first?.isLocalArtifactCandidate == false)
        let local = try #require(OllamaClient.decodeModels(Data("{\"models\":[{\"name\":\"local\",\"digest\":\"\(digest)\",\"size\":100,\"details\":{\"format\":\"gguf\"}}]}".utf8)).first)
        let report = try OllamaClient.decodeCapabilities(Data("{\"details\":{\"format\":\"gguf\"},\"capabilities\":[\"completion\",\"vision\"],\"model_info\":{\"general.architecture\":\"fixture\"}}".utf8), model: local)
        #expect(report.isOnDeviceCandidate && report.advertisedCapabilities.contains("vision"))
        let proxied = try OllamaClient.decodeCapabilities(Data("{\"remote_model\":\"cloud\",\"details\":{\"format\":\"gguf\"},\"capabilities\":[\"vision\"]}".utf8), model: local)
        #expect(!proxied.isOnDeviceCandidate)
    }
}
