import CoreGraphics
import Foundation

public struct PhotoDisplayPreview: @unchecked Sendable {
    /// Decoded and upright, ready to draw: no further decode on the main thread. A `CGImage` is immutable.
    public let image: CGImage
    public let isStoredPreview: Bool
    public init(image: CGImage, isStoredPreview: Bool) { self.image = image; self.isStoredPreview = isStoredPreview }
    /// The pixel length of the image's long side.
    public var longSide: Int { max(image.width, image.height) }
}
