#if canImport(CTurboJPEG)
import CTurboJPEG
import Foundation

/// JPEG through libturbojpeg where the system has it: the inverse transform shrinks the picture to the size a thumbnail needs, and
/// the whole decode is several times faster than stb's. Without the library, or for a file it does not take, the next backend (stb) decodes.
struct TurboJPEGBackend: ImageDecodingBackend {
    func canDecode(typeIdentifier: String) -> Bool { typeIdentifier == "public.jpeg" && cturbo_available() == 1 }

    func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        guard bytes.count <= Int(Int32.max) else { return nil }
        var width: Int32 = 0, height: Int32 = 0
        let pixels = bytes.withUnsafeBytes { raw in
            cturbo_decode_rgba(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, Int32(clamping: maxPixelSize ?? 0), &width, &height)
        }
        guard let pixels else { return nil }
        defer { cturbo_free(pixels) }
        return RasterImage(width: Int(width), height: Int(height), rgba: Array(UnsafeBufferPointer(start: pixels, count: Int(width) * Int(height) * 4)))
    }
}
#endif
