import Foundation

/// A new orientation-correct JPEG, without original EXIF/GPS/TIFF dictionaries or filesystem paths.
/// This does not redact visual private information such as faces, signs or tickets.
enum AIPhotoImage {
    static func derive(from url: URL) throws -> (data: Data, width: Int, height: Int) {
        guard let source = PhotoImageSource(url: url) else { throw AIPhotoError.invalidImage }
        return try derive(source)
    }
    static func derive(from data: Data) throws -> (data: Data, width: Int, height: Int) {
        guard let source = PhotoImageSource(data: data) else { throw AIPhotoError.invalidImage }
        return try derive(source)
    }
    private static func derive(_ source: PhotoImageSource) throws -> (data: Data, width: Int, height: Int) {
        guard let image = source.thumbnail(maxPixelSize: 1536), image.width > 0, image.height > 0,
              max(image.width, image.height) <= 1536 else { throw AIPhotoError.invalidImage }
        guard let data = PlatformImageEncoding.jpeg(image, quality: 0.85), data.count <= 2 * 1024 * 1024 else { throw AIPhotoError.invalidImage }
        return (data, image.width, image.height)
    }
}
