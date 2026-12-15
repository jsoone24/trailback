import Foundation

/// The exact retained scene image or an independently selected photo derivative.
public struct NativeOCRScope: Codable, Equatable, Sendable {
    public let sourceResultID: UUID?
    public let sourceJobID: UUID?
    public let photoID: UUID
    public let imageSHA256: String
    public let imageWidth: Int
    public let imageHeight: Int
    public let configuration: NativeOCRConfiguration
    var originalSHA256: String? = nil

    /// Nil for legacy originals and OCR tied to a previously retained scene.
    public internal(set) var storedPreviewSHA256: String? = nil

    func canonicalData() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
