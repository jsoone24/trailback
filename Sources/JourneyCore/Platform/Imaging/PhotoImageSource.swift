import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#elseif canImport(CStbImage)
import CStbImage
#if canImport(CTurboJPEG)
import CTurboJPEG
#endif
#if os(Windows) && canImport(CWIC)
import CWIC
#endif
#endif

// One seam for what the core does with photo files through ImageIO: read the type and properties,
// make an upright thumbnail no longer than a given side, and write it as JPEG.
//
// On a Mac `PhotoImageSource` is a `CGImageSource` and `PlatformImage` a `CGImage`, used with the same
// options as before. Elsewhere properties come from `ImageMetadataReader` and pixels from the
// registered `ImageDecodingBackend`s (JPEG and PNG through stb out of the box; a platform adds its own,
// such as WIC on Windows or libheif on Linux, with `ImageDecodingBackends.register`).

#if canImport(ImageIO)
public typealias PlatformImage = CGImage
#else
public typealias PlatformImage = RasterImage
#endif

/// Upright 8-bit RGBA pixels, row by row from the top: the decoded image where there is no CoreGraphics.
public struct RasterImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let rgba: [UInt8]
    public init?(width: Int, height: Int, rgba: [UInt8]) {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        self.width = width; self.height = height; self.rgba = rgba
    }
}

/// Decodes the pixels of image bytes off Apple platforms. Returns the image as stored, before the
/// orientation in its metadata is applied. `maxPixelSize` lets a backend decode smaller when it can;
/// the result may still be larger, and is scaled down after.
public protocol ImageDecodingBackend: Sendable {
    func canDecode(typeIdentifier: String) -> Bool
    func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage?
}

public enum ImageDecodingBackends {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var backends: [any ImageDecodingBackend] = defaults

    private static var defaults: [any ImageDecodingBackend] {
        #if os(Windows) && canImport(CWIC)
        return [WICImageBackend(), StbImageBackend(), TIFFImageBackend(), RawPreviewBackend()]
        #elseif !canImport(ImageIO) && canImport(CTurboJPEG) && canImport(CStbImage)
        return [TurboJPEGBackend(), StbImageBackend(), TIFFImageBackend(), RawPreviewBackend()]
        #elseif !canImport(ImageIO) && canImport(CStbImage)
        return [StbImageBackend(), TIFFImageBackend(), RawPreviewBackend()]
        #else
        return []
        #endif
    }

    /// Adds a backend ahead of the ones already there, so the latest that can decode a type wins.
    public static func register(_ backend: any ImageDecodingBackend) { lock.withLock { backends.insert(backend, at: 0) } }

    /// Adds a backend after the ones already there: tried only when they all fail (libheif after WIC).
    public static func registerFallback(_ backend: any ImageDecodingBackend) { lock.withLock { backends.append(backend) } }

    static func backends(for typeIdentifier: String) -> [any ImageDecodingBackend] {
        lock.withLock { backends.filter { $0.canDecode(typeIdentifier: typeIdentifier) } }
    }

    /// The first picture a backend for the type gives; the next one is tried when one fails
    /// (say WIC without its HEIF extension, then libheif or a preview reader).
    static func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        for backend in backends(for: typeIdentifier) {
            if let image = backend.decode(bytes, typeIdentifier: typeIdentifier, maxPixelSize: maxPixelSize) { return image }
        }
        return nil
    }
}

final class PhotoImageSource: @unchecked Sendable {
    #if canImport(ImageIO)
    let source: CGImageSource

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        self.source = source
    }
    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        self.source = source
    }
    var typeIdentifier: String? { CGImageSourceGetType(source) as String? }
    var count: Int { CGImageSourceGetCount(source) }
    /// Whether the whole first image is there (`CGImageSourceGetStatusAtIndex` is complete).
    var isComplete: Bool { CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete }
    func properties() -> [String: Any]? { CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] }

    /// Upright, no longer than `maxPixelSize` on its long side (the full size when nil).
    func thumbnail(maxPixelSize: Int?) -> PlatformImage? {
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        if let maxPixelSize { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The first image as stored, decoded now (orientation not applied).
    func image() -> PlatformImage? {
        CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    #else
    let bytes: Data
    let typeIdentifier: String?

    convenience init?(url: URL) {
        #if os(Windows)
        guard let bytes = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? systemReadWholeFile(url.path) else { return nil }
        #else
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        #endif
        self.init(data: bytes)
    }
    init?(data: Data) {
        guard let type = ImageMetadataReader.typeIdentifier(data) else { return nil }
        bytes = data; typeIdentifier = type
    }
    var count: Int { 1 }
    var isComplete: Bool { true }
    func properties() -> [String: Any]? { ImageMetadataReader.properties(bytes) }

    func thumbnail(maxPixelSize: Int?) -> PlatformImage? {
        guard let typeIdentifier,
              let stored = ImageDecodingBackends.decode(bytes, typeIdentifier: typeIdentifier, maxPixelSize: maxPixelSize) else { return nil }
        let orientation = (properties()?["Orientation"] as? NSNumber)?.intValue ?? 1
        return Self.scaledDown(RasterOps.oriented(stored, orientation), maxPixelSize: maxPixelSize)
    }

    /// An upright picture with its longer side brought down to `maxPixelSize` (unchanged when it is not longer).
    static func scaledDown(_ upright: RasterImage, maxPixelSize: Int?) -> RasterImage? {
        guard let maxPixelSize, maxPixelSize > 0, max(upright.width, upright.height) > maxPixelSize else { return upright }
        let scale = Double(maxPixelSize) / Double(max(upright.width, upright.height))
        return RasterOps.resized(upright, width: max(1, Int((Double(upright.width) * scale).rounded())),
                                 height: max(1, Int((Double(upright.height) * scale).rounded())))
    }

    func image() -> PlatformImage? {
        guard let typeIdentifier else { return nil }
        return ImageDecodingBackends.decode(bytes, typeIdentifier: typeIdentifier, maxPixelSize: nil)
    }
    #endif
}

/// JPEG bytes of a decoded image for callers outside the module (the service's large previews off the Mac).
public enum PlatformImageJPEG {
    public static func data(_ image: PlatformImage, quality: Double) -> Data? { PlatformImageEncoding.jpeg(image, quality: quality) }
}

enum PlatformImageEncoding {
    /// One 8-bit grey value per pixel, row by row from the top.
    static func gray(_ image: PlatformImage) -> [UInt8]? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        #if canImport(ImageIO)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
        #else
        // Rec. 601 luma, rounded: what a device-grey drawing of sRGB comes closest to.
        var pixels = [UInt8](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            let r = Double(image.rgba[index * 4]), g = Double(image.rgba[index * 4 + 1]), b = Double(image.rgba[index * 4 + 2])
            pixels[index] = UInt8(min(255, (0.299 * r + 0.587 * g + 0.114 * b).rounded()))
        }
        return pixels
        #endif
    }

    /// JPEG bytes at `quality` (0…1), without metadata.
    static func jpeg(_ image: PlatformImage, quality: Double) -> Data? {
        #if canImport(ImageIO)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
        #elseif canImport(CStbImage)
        var length = 0
        let quality = Int32(max(1, min(100, (quality * 100).rounded())))
        #if os(Windows) && canImport(CWIC)
        // WIC's own JPEG encoder (4:2:0 at the same quality); stb below when it fails.
        if let bytes = image.rgba.withUnsafeBufferPointer({ cwic_encode_jpeg($0.baseAddress, Int32(image.width), Int32(image.height), quality, &length) }) {
            defer { cwic_free(bytes) }
            return Data(bytes: bytes, count: length)
        }
        #endif
        #if canImport(CTurboJPEG)
        // libturbojpeg when the system has it (several times faster); stb below otherwise.
        if cturbo_available() == 1,
           let bytes = image.rgba.withUnsafeBufferPointer({ cturbo_encode_jpeg($0.baseAddress, Int32(image.width), Int32(image.height), quality, &length) }) {
            defer { cturbo_free_encoded(bytes) }
            return Data(bytes: bytes, count: length)
        }
        #endif
        guard let bytes = image.rgba.withUnsafeBufferPointer({ cstb_encode_jpeg($0.baseAddress, Int32(image.width), Int32(image.height), quality, &length) }) else { return nil }
        defer { cstb_free(bytes) }
        return Data(bytes: bytes, count: length)
        #else
        return nil
        #endif
    }
}

#if !canImport(ImageIO)
enum RasterOps {
    /// Applies an EXIF orientation (1…8) so that the result is upright.
    static func oriented(_ image: RasterImage, _ orientation: Int) -> RasterImage {
        guard (2...8).contains(orientation) else { return image }
        let w = image.width, h = image.height
        let swaps = orientation >= 5
        let ow = swaps ? h : w, oh = swaps ? w : h
        var out = [UInt8](repeating: 0, count: ow * oh * 4)
        image.rgba.withUnsafeBufferPointer { source in
            out.withUnsafeMutableBufferPointer { target in
                for y in 0..<h {
                    for x in 0..<w {
                        // Where the stored pixel (x, y) lands in the upright image.
                        let (tx, ty): (Int, Int)
                        switch orientation {
                        case 2: (tx, ty) = (w - 1 - x, y)
                        case 3: (tx, ty) = (w - 1 - x, h - 1 - y)
                        case 4: (tx, ty) = (x, h - 1 - y)
                        case 5: (tx, ty) = (y, x)
                        case 6: (tx, ty) = (h - 1 - y, x)
                        case 7: (tx, ty) = (h - 1 - y, w - 1 - x)
                        default: (tx, ty) = (y, w - 1 - x) // 8
                        }
                        let from = (y * w + x) * 4, to = (ty * ow + tx) * 4
                        target[to] = source[from]; target[to + 1] = source[from + 1]
                        target[to + 2] = source[from + 2]; target[to + 3] = source[from + 3]
                    }
                }
            }
        }
        return RasterImage(width: ow, height: oh, rgba: out)!
    }

    static func resized(_ image: RasterImage, width: Int, height: Int) -> RasterImage? {
        #if canImport(CStbImage)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let done = image.rgba.withUnsafeBufferPointer { source in
            out.withUnsafeMutableBufferPointer { cstb_resize_rgba(source.baseAddress, Int32(image.width), Int32(image.height), $0.baseAddress, Int32(width), Int32(height)) }
        }
        return done == 1 ? RasterImage(width: width, height: height, rgba: out) : nil
        #else
        return nil
        #endif
    }
}

#if canImport(CStbImage)
/// JPEG and PNG through stb_image: the backend every platform without ImageIO has.
struct StbImageBackend: ImageDecodingBackend {
    func canDecode(typeIdentifier: String) -> Bool { typeIdentifier == "public.jpeg" || typeIdentifier == "public.png" }
    func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        guard bytes.count <= Int(Int32.max) else { return nil }
        var width: Int32 = 0, height: Int32 = 0
        // A thumbnail of a large JPEG: decode it at a quarter of its size when that still leaves enough pixels.
        if typeIdentifier == "public.jpeg", let maxPixelSize, maxPixelSize > 0 {
            let small: UnsafeMutablePointer<UInt8>? = bytes.withUnsafeBytes { raw in
                let base = raw.bindMemory(to: UInt8.self).baseAddress
                var w: Int32 = 0, h: Int32 = 0
                guard cstb_info(base, Int32(bytes.count), &w, &h) == 1, Int(max(w, h)) / 4 >= maxPixelSize else { return nil }
                return cstb_decode_jpeg_quarter(base, Int32(bytes.count), &width, &height)
            }
            if let small {
                defer { cstb_free(small) }
                return RasterImage(width: Int(width), height: Int(height), rgba: Array(UnsafeBufferPointer(start: small, count: Int(width) * Int(height) * 4)))
            }
        }
        let pixels = bytes.withUnsafeBytes { raw in
            cstb_decode_rgba(raw.bindMemory(to: UInt8.self).baseAddress, Int32(bytes.count), &width, &height)
        }
        guard let pixels else { return nil }
        defer { cstb_free(pixels) }
        return RasterImage(width: Int(width), height: Int(height), rgba: Array(UnsafeBufferPointer(start: pixels, count: Int(width) * Int(height) * 4)))
    }
}
#endif
#endif

/// A small JPEG made from a stored preview (the library's 640 px thumbnail), for lists that show many photos at once.
public enum SmallThumbnail {
    public static func jpeg(fromFile url: URL, maxPixelSize: Int, quality: Double = 0.8) -> Data? {
        guard let source = PhotoImageSource(url: url), let image = source.thumbnail(maxPixelSize: maxPixelSize) else { return nil }
        return PlatformImageJPEG.data(image, quality: quality)
    }
}
