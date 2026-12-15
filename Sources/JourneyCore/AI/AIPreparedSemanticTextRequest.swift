import Foundation

public struct AIPreparedSemanticTextRequest: Sendable {
    public let inputFingerprint: String
    public let body: Data
    public let request: AIExecutionRequest
}
