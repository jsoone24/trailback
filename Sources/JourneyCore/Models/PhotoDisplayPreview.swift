import Foundation

public struct PhotoDisplayPreview: @unchecked Sendable {
    /// Decoded and upright, ready to draw: no further decode on the main thread. A `CGImage` (on a Mac)
    /// or a `RasterImage` (elsewhere) is immutable.
    public let image: PlatformImage
    public let isStoredPreview: Bool
    public init(image: PlatformImage, isStoredPreview: Bool) { self.image = image; self.isStoredPreview = isStoredPreview }
    /// The pixel length of the image's long side.
    public var longSide: Int { max(image.width, image.height) }
}
