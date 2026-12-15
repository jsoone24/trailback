import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A new orientation-correct JPEG, without original EXIF/GPS/TIFF dictionaries or filesystem paths.
/// This does not redact visual private information such as faces, signs or tickets.
enum AIPhotoImage {
    static func derive(from url: URL) throws -> (data: Data, width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw AIPhotoError.invalidImage }
        return try derive(source)
    }
    static func derive(from data: Data) throws -> (data: Data, width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw AIPhotoError.invalidImage }
        return try derive(source)
    }
    private static func derive(_ source: CGImageSource) throws -> (data: Data, width: Int, height: Int) {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536, kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), image.width > 0, image.height > 0,
              max(image.width, image.height) <= 1536 else { throw AIPhotoError.invalidImage }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw AIPhotoError.invalidImage }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination), data.length <= 2 * 1024 * 1024 else { throw AIPhotoError.invalidImage }
        return (data as Data, image.width, image.height)
    }
}
