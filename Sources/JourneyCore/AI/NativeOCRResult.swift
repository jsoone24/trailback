import Foundation

public struct NativeOCRResult: Identifiable, Codable, Sendable {
    public let id: UUID
    public let jobID: UUID
    public let rawID: UUID
    public let responseSHA256: String
    public let reading: NativeOCRReading
    public let createdAt: Date
}
