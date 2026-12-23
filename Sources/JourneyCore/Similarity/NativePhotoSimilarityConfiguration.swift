import Foundation
#if canImport(Vision)
import Vision
#endif

/// Native algorithm/OS identity; this is not a downloaded model-weight digest or accuracy score.
public struct NativePhotoSimilarityConfiguration: Codable, Equatable, Sendable {
    public static let version = "photo-metadata-neighbors-v1"
    public let revision: Int
    public let operatingSystem: String
    public let fingerprint: String

    public static func current() throws -> Self {
        #if canImport(Vision)
        guard VNGenerateImageFeaturePrintRequest.supportedRevisions.contains(NativePhotoFeaturePrint.revision) else {
            throw LibraryError.temporal(String(localized: "이 Mac에서 지원하는 사진 비교 버전을 확인하지 못했습니다."))
        }
        #else
        guard PhotoFeatureEngines.current != nil else {
            throw LibraryError.temporal(String(localized: "이 Mac에서 지원하는 사진 비교 버전을 확인하지 못했습니다."))
        }
        #endif
        return try Self(revision:NativePhotoFeaturePrint.revision,operatingSystem:ProcessInfo.processInfo.operatingSystemVersionString)
    }
    public init(revision: Int, operatingSystem: String) throws {
        guard revision == NativePhotoFeaturePrint.revision, !operatingSystem.isEmpty, operatingSystem.utf8.count <= 300,
              !operatingSystem.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { throw AIPrivacyError.invalidRequest }
        self.revision = revision; self.operatingSystem = operatingSystem
        struct Identity: Encodable {
            let version = NativePhotoSimilarityConfiguration.version
            let algorithm = NativePhotoFeaturePrint.algorithm
            let revision: Int
            let operatingSystem: String
            let maximumPreviewBytes = 2_097_152
            let maximumDimension = 640
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        fingerprint = AIContentDigest.sha256(try encoder.encode(Identity(revision:revision,operatingSystem:operatingSystem)))
    }
    public func request(contextSHA256: String) throws -> AIExecutionRequest {
        #if canImport(Vision)
        let provider = "apple-vision", model = "VNGenerateImageFeaturePrintRequest"
        #else
        let provider = "photo-feature-engine", model = NativePhotoFeaturePrint.algorithm
        #endif
        return try AIExecutionRequest(feature:.photoSimilarity,providerID:provider,model:model,modelDigest:fingerprint,
            endpoint:URL(string:"native://\(provider)/image-feature-print")!,location:.onDevice,contextSHA256:contextSHA256,
            templateVersion:Self.version,maximumOutputTokens:1,estimatedCostMicros:0)
    }
    private enum CodingKeys: String, CodingKey { case revision, operatingSystem, fingerprint }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        try self.init(revision:values.decode(Int.self,forKey:.revision),operatingSystem:values.decode(String.self,forKey:.operatingSystem))
        guard try values.decode(String.self,forKey:.fingerprint) == fingerprint else { throw AIPrivacyError.invalidRequest }
    }
}
