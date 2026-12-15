import Foundation
import CryptoKit

public enum AIFeature: String, Codable, Sendable { case vision, ocr, evidenceCorrelation, knowledge, journal, planning, liveAssistance, photoSearch, photoSimilarity }
public enum AIPrivacyPolicy: String, Codable, Sendable { case local, ask, cloud, off }
public enum AIExecutionLocation: String, Codable, Sendable { case onDevice, remote }
public enum AIPrivacyError: Error, Equatable, Sendable {
    case invalidRequest, disabled, remoteUnderLocal, insecureRemoteEndpoint, consentRequired, budgetExceeded
}

/// Costs are integer millionths of a US dollar; no floating-point or implicit currency conversion.
/// Immutable dispatch manifest, bound to the exact context bytes and model/template configuration.
/// The adapter must derive contextSHA256 from its actual payload and classify cloud-backed local-server models as remote.
public struct AIExecutionRequest: Codable, Sendable {
    public let feature: AIFeature
    public let providerID: String
    public let model: String
    public let modelDigest: String
    public let endpoint: URL
    public let location: AIExecutionLocation
    public let contextSHA256: String
    public let templateVersion: String
    public let maximumOutputTokens: Int
    public let estimatedCostMicros: Int64
    public let maximumCostMicros: Int64
    public let fingerprint: String
    public init(feature: AIFeature, providerID: String, model: String, modelDigest: String, endpoint: URL, location: AIExecutionLocation,
                contextSHA256: String, templateVersion: String, maximumOutputTokens: Int, estimatedCostMicros: Int64, maximumCostMicros: Int64 = 0) throws {
        let native = Self.isNativeOCRTarget(feature: feature, providerID: providerID, model: model, endpoint: endpoint, location: location)
            || Self.isNativePhotoSimilarityTarget(feature: feature, providerID: providerID, model: model, endpoint: endpoint, location: location)
        guard let host = endpoint.host, !host.isEmpty, (["http", "https"].contains(endpoint.scheme) || native), endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil, [providerID, model, templateVersion].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 300 && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
              [modelDigest, contextSHA256].allSatisfy({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }),
              (1...8192).contains(maximumOutputTokens), estimatedCostMicros >= 0, maximumCostMicros >= estimatedCostMicros, location != .onDevice || maximumCostMicros == 0 else { throw AIPrivacyError.invalidRequest }
        self.feature = feature; self.providerID = providerID; self.model = model; self.modelDigest = modelDigest
        self.endpoint = endpoint; self.location = location; self.contextSHA256 = contextSHA256; self.templateVersion = templateVersion
        self.maximumOutputTokens = maximumOutputTokens; self.estimatedCostMicros = estimatedCostMicros; self.maximumCostMicros = maximumCostMicros
        struct Identity: Encodable {
            let version = "ai-dispatch-manifest-v1"
            let feature: AIFeature; let provider: String; let model: String; let modelDigest: String; let endpoint: String
            let location: AIExecutionLocation; let context: String; let template: String; let tokens: Int; let estimate: Int64; let maximumCost: Int64
        }
        let identity = Identity(feature: feature, provider: providerID, model: model, modelDigest: modelDigest, endpoint: endpoint.absoluteString,
            location: location, context: contextSHA256, template: templateVersion, tokens: maximumOutputTokens, estimate: estimatedCostMicros, maximumCost: maximumCostMicros)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        self.fingerprint = SHA256.hash(data: try encoder.encode(identity)).map { String(format: "%02x", $0) }.joined()
    }
    var isLoopback: Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(endpoint.host?.lowercased() ?? "") }
    var isNativeOCR: Bool { Self.isNativeOCRTarget(feature: feature, providerID: providerID, model: model, endpoint: endpoint, location: location) }
    var isNativePhotoSimilarity: Bool { Self.isNativePhotoSimilarityTarget(feature: feature, providerID: providerID, model: model, endpoint: endpoint, location: location) }
    var isNativeOnDevice: Bool { isNativeOCR || isNativePhotoSimilarity }
    private static func isNativePhotoSimilarityTarget(feature: AIFeature, providerID: String, model: String, endpoint: URL, location: AIExecutionLocation) -> Bool {
        feature == .photoSimilarity && providerID == "apple-vision" && model == "VNGenerateImageFeaturePrintRequest" && location == .onDevice &&
            endpoint.scheme == "native" && endpoint.host == "apple-vision" && endpoint.port == nil && endpoint.path == "/image-feature-print"
    }
    private static func isNativeOCRTarget(feature: AIFeature, providerID: String, model: String, endpoint: URL, location: AIExecutionLocation) -> Bool {
        feature == .ocr && providerID == "apple-vision" && model == "VNRecognizeTextRequest" && location == .onDevice &&
            endpoint.scheme == "native" && endpoint.host == "apple-vision" && endpoint.port == nil && endpoint.path == "/recognize-text"
    }

    private enum CodingKeys: String, CodingKey {
        case feature, providerID, model, modelDigest, endpoint, location, contextSHA256, templateVersion, maximumOutputTokens, estimatedCostMicros, maximumCostMicros, fingerprint
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(feature: values.decode(AIFeature.self, forKey: .feature), providerID: values.decode(String.self, forKey: .providerID),
            model: values.decode(String.self, forKey: .model), modelDigest: values.decode(String.self, forKey: .modelDigest),
            endpoint: values.decode(URL.self, forKey: .endpoint), location: values.decode(AIExecutionLocation.self, forKey: .location),
            contextSHA256: values.decode(String.self, forKey: .contextSHA256), templateVersion: values.decode(String.self, forKey: .templateVersion),
            maximumOutputTokens: values.decode(Int.self, forKey: .maximumOutputTokens), estimatedCostMicros: values.decode(Int64.self, forKey: .estimatedCostMicros),
            maximumCostMicros: values.decode(Int64.self, forKey: .maximumCostMicros))
        guard try values.decode(String.self, forKey: .fingerprint) == fingerprint else { throw AIPrivacyError.invalidRequest }
    }
}

/// Created only after the human reviews a request's scope/estimate. Dispatch must atomically consume this ID in its persistent ledger.
public struct AIRequestConsent: Codable, Sendable {
    public let id: UUID
    public let requestFingerprint: String
    public let expiresAt: Date
    public let maximumCostMicros: Int64
    public init(requestFingerprint: String, expiresAt: Date, maximumCostMicros: Int64) {
        self.id = UUID(); self.requestFingerprint = requestFingerprint; self.expiresAt = expiresAt; self.maximumCostMicros = maximumCostMicros
    }
}
public struct AIExecutionPermit: Sendable {
    public let requestFingerprint: String
    public let consentID: UUID?
    fileprivate init(requestFingerprint: String, consentID: UUID?) { self.requestFingerprint = requestFingerprint; self.consentID = consentID }
}

/// Pure admission contract. It does not send requests, consume consent, reserve budget or read private media.
/// Runtime dispatch must combine it with atomic persistent consent/budget reservation and revalidate at actual send time.
public enum AIPrivacyGate {
    public static func authorize(policy: AIPrivacyPolicy, request: AIExecutionRequest, consent: AIRequestConsent? = nil,
                                 now: Date = Date(), remainingMonthlyMicros: Int64 = 0) throws -> AIExecutionPermit {
        guard policy != .off else { throw AIPrivacyError.disabled }
        if policy == .local {
            guard request.location == .onDevice, request.isLoopback || request.isNativeOnDevice else { throw AIPrivacyError.remoteUnderLocal }
            return AIExecutionPermit(requestFingerprint: request.fingerprint, consentID: nil)
        }
        if request.location == .remote || (!request.isLoopback && !request.isNativeOnDevice) {
            guard request.endpoint.scheme == "https" else { throw AIPrivacyError.insecureRemoteEndpoint }
        }
        guard let consent, now.timeIntervalSince1970.isFinite, consent.expiresAt.timeIntervalSince1970.isFinite,
              consent.expiresAt > now, consent.requestFingerprint == request.fingerprint else { throw AIPrivacyError.consentRequired }
        guard consent.maximumCostMicros >= request.maximumCostMicros, remainingMonthlyMicros >= request.maximumCostMicros else { throw AIPrivacyError.budgetExceeded }
        return AIExecutionPermit(requestFingerprint: request.fingerprint, consentID: consent.id)
    }
}
