import Foundation

/// Prepared immutable scope. Preparation does not execute Vision or grant consent.
public struct PhotoSimilarityInput: Sendable {
    public let scope: PhotoSimilarityScope
    public let request: AIExecutionRequest
}
