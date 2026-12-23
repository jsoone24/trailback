#if os(Windows) && canImport(CWIC)
import CWIC
import Foundation

/// Windows Imaging Component: JPEG first (the codec shrinks inside the inverse transform and is much faster than stb; stb
/// follows when it fails), and what stb does not read: HEIC/HEIF (with Microsoft's HEIF and
/// HEVC extensions), TIFF and camera RAW. When a codec is missing the decode fails and the next
/// backend gets its turn (the RAW preview reader for RAW files).
struct WICImageBackend: ImageDecodingBackend {
    func canDecode(typeIdentifier: String) -> Bool {
        ["public.jpeg", "public.heic", "public.heif", "public.tiff"].contains(typeIdentifier) || RawPreview.isRaw(typeIdentifier)
    }

    func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        var width: Int32 = 0, height: Int32 = 0
        let pixels = bytes.withUnsafeBytes { raw in
            cwic_decode_rgba(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, Int32(clamping: maxPixelSize ?? 0), &width, &height)
        }
        guard let pixels else { return nil }
        defer { cwic_free(pixels) }
        return RasterImage(width: Int(width), height: Int(height), rgba: Array(UnsafeBufferPointer(start: pixels, count: Int(width) * Int(height) * 4)))
    }
}
#endif
