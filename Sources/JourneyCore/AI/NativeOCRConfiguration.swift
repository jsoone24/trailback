import Foundation

/// Algorithm/configuration identity, not a downloaded model-weight digest or accuracy promise.
public struct NativeOCRConfiguration: Codable, Equatable, Sendable {
    public static let version = "native-ocr-v1"
    public static let minimumTextHeight: Float = 0.005
    public static let maximumObservations = 256
    public static let maximumTextBytes = 64 * 1024
    public let revision: Int
    public let languages: [String]
    public let fingerprint: String

    public init(revision: Int, languages: [String]) throws {
        guard revision > 0, revision <= 100, (1...8).contains(languages.count), Set(languages).count == languages.count,
              languages.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 40 && $0.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }) else { throw NativeOCRError.invalidInput }
        self.revision = revision; self.languages = languages
        struct Identity: Encodable {
            let version = NativeOCRConfiguration.version
            let revision: Int
            let languages: [String]
            let level = "accurate"
            let languageCorrection = false
            let automaticLanguageDetection = false
            let minimumTextHeight = NativeOCRConfiguration.minimumTextHeight
            let maximumObservations = NativeOCRConfiguration.maximumObservations
            let maximumTextBytes = NativeOCRConfiguration.maximumTextBytes
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        fingerprint = AIContentDigest.sha256(try encoder.encode(Identity(revision: revision, languages: languages)))
    }

    private enum CodingKeys: String, CodingKey { case revision, languages, fingerprint }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(revision: values.decode(Int.self, forKey: .revision), languages: values.decode([String].self, forKey: .languages))
        guard try values.decode(String.self, forKey: .fingerprint) == fingerprint else { throw NativeOCRError.invalidInput }
    }
}
