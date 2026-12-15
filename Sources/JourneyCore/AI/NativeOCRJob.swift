import Foundation

public struct NativeOCRJob: Identifiable, Codable, Sendable {
    public let id: UUID
    public let reservationID: UUID
    public let scope: NativeOCRScope
    public let request: AIExecutionRequest
    public let imageRawID: UUID
    public let createdAt: Date
}
