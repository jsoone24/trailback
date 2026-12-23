#if canImport(CHeifRuntime) && !canImport(ImageIO)
import CHeifRuntime
import Foundation

/// HEIC/HEIF pixels from a libheif loaded at run time: the copy shipped beside the program on Windows,
/// for PCs without Microsoft's HEIF and HEVC extensions (WIC is tried first). The picture comes back as
/// ImageIO gives it on the Mac: cropped, not turned, since the core applies the EXIF orientation.
public struct HeifRuntimeBackend: ImageDecodingBackend {
    /// Loads libheif from `library` (a full path), or by its usual names. Nil, with the reason, when it
    /// is not there or too old.
    public static func load(_ library: URL?, error: inout String) -> HeifRuntimeBackend? {
        var message = [CChar](repeating: 0, count: 512)
        let opened = library.map { url in url.withUnsafeFileSystemRepresentation { cheifrt_open($0, &message, Int32(message.count)) } }
            ?? cheifrt_open(nil, &message, Int32(message.count))
        guard opened == 1 else { error = String(cString: message); return nil }
        return HeifRuntimeBackend()
    }

    private init() {}

    public func canDecode(typeIdentifier: String) -> Bool {
        typeIdentifier == "public.heic" || typeIdentifier == "public.heif"
    }

    public func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        var missingReference = false
        if let image = Self.decodeOnce(bytes, missingReference: &missingReference) { return image }
        // A depth map or alpha plane that points at an item no longer in the file: read the photo
        // without its auxiliary images, as ImageIO does.
        guard missingReference, let mended = HeifReferences.droppingAuxiliaryLinks(bytes) else { return nil }
        return Self.decodeOnce(mended, missingReference: &missingReference)
    }

    private static func decodeOnce(_ bytes: Data, missingReference: inout Bool) -> RasterImage? {
        var width: Int32 = 0, height: Int32 = 0, missing: Int32 = 0
        var pixels: UnsafeMutablePointer<UInt8>?
        let status = bytes.withUnsafeBytes { buffer in
            cheifrt_decode(buffer.baseAddress, buffer.count, &width, &height, &pixels, &missing)
        }
        missingReference = missing != 0
        guard status == 0, let pixels, width > 0, height > 0 else { return nil }
        defer { cheifrt_free(pixels) }
        return RasterImage(width: Int(width), height: Int(height), rgba: Array(UnsafeBufferPointer(start: pixels, count: Int(width) * Int(height) * 4)))
    }
}
#endif
