import Foundation

public struct NativeOCRInput: Sendable {
    public let scope: NativeOCRScope
    public let request: AIExecutionRequest
    public let imageJPEG: Data
}
