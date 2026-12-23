import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OllamaClientError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpoint, invalidMetadata, modelNotFound, httpStatus(Int), responseTooLarge
    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Choose a loopback Ollama endpoint without a path, credentials, query or fragment."
        case .invalidMetadata: "Local runtime metadata is invalid or ambiguous. Refresh it before choosing a model."
        case .modelNotFound: "The selected model is no longer advertised by this local runtime."
        case .httpStatus(let status): "Local runtime returned HTTP \(status). Redirects and authentication challenges are not followed."
        case .responseTooLarge: "Local runtime response exceeds the 2 MiB metadata limit."
        }
    }
}
public struct OllamaModelSummary: Identifiable, Codable, Sendable {
    public var id: String { name }
    public let name: String
    public let digest: String
    public let size: Int64
    public let format: String?
    public let remoteHost: String?
    public let remoteModel: String?
    public var isLocalArtifactCandidate: Bool {
        ["gguf", "safetensors"].contains(format ?? "") && size > 0 && remoteHost == nil && remoteModel == nil &&
        !name.lowercased().contains(":cloud") && !name.lowercased().hasSuffix("-cloud")
    }
}
public struct OllamaCapabilityReport: Codable, Sendable {
    public let model: OllamaModelSummary
    public let advertisedCapabilities: [String]
    public let architecture: String?
    public let isOnDeviceCandidate: Bool
}

/// Read-only model discovery, not inference verification. Explicit loopback, no cookies/proxy/redirects.
public actor OllamaClient {
    public nonisolated let endpoint: URL
    private let session: URLSession
    private static let maximumResponseBytes = 2 * 1024 * 1024
    public init(endpoint: URL? = nil) throws { try self.init(endpoint: endpoint, patience: 8) }
    /// `patience`: the seconds a request may be silent before it is given up; the whole answer may take two
    /// more. The app waits 8; a test on a busy machine gives more, so that load is not read as no answer.
    init(endpoint: URL?, patience: TimeInterval) throws {
        guard let endpoint = endpoint ?? URL(string: "http://127.0.0.1:11434") else { throw OllamaClientError.invalidEndpoint }
        guard ["http", "https"].contains(endpoint.scheme), ["127.0.0.1", "localhost", "::1", "[::1]"].contains(endpoint.host?.lowercased() ?? ""),
              endpoint.path.isEmpty || endpoint.path == "/", endpoint.query == nil, endpoint.fragment == nil, endpoint.user == nil, endpoint.password == nil else { throw OllamaClientError.invalidEndpoint }
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = patience; configuration.timeoutIntervalForResource = patience + 2
        self.session = URLSession(configuration: configuration, delegate: OllamaSessionDelegate(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public func models() async throws -> [OllamaModelSummary] { try Self.decodeModels(await read(path: "api/tags")) }
    public func inspect(model name: String) async throws -> OllamaCapabilityReport {
        guard let model = try await models().first(where: { $0.name == name }) else { throw OllamaClientError.modelNotFound }
        let body = try JSONEncoder().encode(["model": name])
        return try Self.decodeCapabilities(await read(path: "api/show", body: body), model: model)
    }
    private func read(path: String, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: endpoint.appendingPathComponent(path))
        request.httpMethod = body == nil ? "GET" : "POST"; request.httpBody = body; request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        #if canImport(FoundationNetworking)
        // FoundationNetworking has no `bytes(for:)`; the body arrives whole and gets the same checks.
        let (body, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw OllamaClientError.invalidMetadata }
        guard response.statusCode == 200 else { throw OllamaClientError.httpStatus(response.statusCode) }
        guard response.expectedContentLength <= Self.maximumResponseBytes, body.count <= Self.maximumResponseBytes else { throw OllamaClientError.responseTooLarge }
        try Task.checkCancellation()
        return body
        #else
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw OllamaClientError.invalidMetadata }
        guard response.statusCode == 200 else { throw OllamaClientError.httpStatus(response.statusCode) }
        guard response.expectedContentLength <= Self.maximumResponseBytes else { throw OllamaClientError.responseTooLarge }
        var data = Data(); data.reserveCapacity(max(0, min(Self.maximumResponseBytes, Int(response.expectedContentLength))))
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < Self.maximumResponseBytes else { throw OllamaClientError.responseTooLarge }
            data.append(byte)
        }
        return data
        #endif
    }
    nonisolated static func decodeModels(_ data: Data) throws -> [OllamaModelSummary] {
        struct Details: Decodable { let format: String? }
        struct Model: Decodable {
            let name: String; let digest: String; let size: Int64; let details: Details?; let remote_host: String?; let remote_model: String?
        }
        struct Response: Decodable { let models: [Model] }
        guard data.count <= maximumResponseBytes else { throw OllamaClientError.responseTooLarge }
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.models.count <= 200, Set(response.models.map(\.name)).count == response.models.count else { throw OllamaClientError.invalidMetadata }
        return try response.models.map { value in
            guard !value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.name.count <= 300,
                  !value.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), value.size >= 0,
                  value.digest.utf8.count == 64, value.digest.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { throw OllamaClientError.invalidMetadata }
            return OllamaModelSummary(name: value.name, digest: value.digest, size: value.size, format: value.details?.format, remoteHost: value.remote_host, remoteModel: value.remote_model)
        }
    }
    nonisolated static func decodeCapabilities(_ data: Data, model: OllamaModelSummary) throws -> OllamaCapabilityReport {
        struct Details: Decodable { let format: String? }
        struct Info: Decodable {
            let architecture: String?
            enum CodingKeys: String, CodingKey { case architecture = "general.architecture" }
        }
        struct Response: Decodable { let details: Details?; let capabilities: [String]?; let model_info: Info?; let remote_host: String?; let remote_model: String? }
        guard data.count <= maximumResponseBytes else { throw OllamaClientError.responseTooLarge }
        let value = try JSONDecoder().decode(Response.self, from: data), capabilities = value.capabilities ?? []
        guard capabilities.count <= 32, capabilities.allSatisfy({ !$0.isEmpty && $0.count <= 100 }), (value.model_info?.architecture?.count ?? 0) <= 300 else { throw OllamaClientError.invalidMetadata }
        let onDevice = model.isLocalArtifactCandidate && value.details?.format == model.format && value.remote_host == nil && value.remote_model == nil && value.model_info?.architecture?.isEmpty == false
        return OllamaCapabilityReport(model: model, advertisedCapabilities: capabilities, architecture: value.model_info?.architecture, isOnDeviceCandidate: onDevice)
    }
}

private final class OllamaSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { completionHandler(.cancelAuthenticationChallenge, nil) }
}
