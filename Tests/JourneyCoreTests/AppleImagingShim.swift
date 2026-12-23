#if !canImport(ImageIO)
import Foundation
@testable import JourneyCore

// Just enough of CoreGraphics and ImageIO, off Apple platforms, for the test fixtures that draw flat test
// images and write them as JPEG or PNG with ImageIO-shaped metadata. Reading goes through the core's own
// image seam (`PhotoImageSource`), so a test reads its fixture back the way the app would on that platform.

typealias CFString = String
typealias CFURL = URL
typealias CFData = Data
typealias CFMutableData = NSMutableData
typealias CFDictionary = [String: Any]
typealias CGImage = RasterImage
typealias CGImageSource = PhotoImageSource

// MARK: Metadata keys (the same strings ImageIO uses)

let kCGImagePropertyOrientation = "Orientation"
let kCGImagePropertyPixelWidth = "PixelWidth"
let kCGImagePropertyPixelHeight = "PixelHeight"
let kCGImagePropertyExifDictionary = "{Exif}"
let kCGImagePropertyTIFFDictionary = "{TIFF}"
let kCGImagePropertyGPSDictionary = "{GPS}"
let kCGImagePropertyExifDateTimeOriginal = "DateTimeOriginal"
let kCGImagePropertyExifOffsetTimeOriginal = "OffsetTimeOriginal"
let kCGImagePropertyExifLensModel = "LensModel"
let kCGImagePropertyTIFFMake = "Make"
let kCGImagePropertyTIFFModel = "Model"
let kCGImagePropertyGPSLatitude = "Latitude"
let kCGImagePropertyGPSLatitudeRef = "LatitudeRef"
let kCGImagePropertyGPSLongitude = "Longitude"
let kCGImagePropertyGPSLongitudeRef = "LongitudeRef"
let kCGImagePropertyGPSTimeStamp = "TimeStamp"
let kCGImagePropertyGPSDateStamp = "DateStamp"
let kCGImagePropertyGPSHPositioningError = "HPositioningError"
let kCGImageDestinationLossyCompressionQuality = "kCGImageDestinationLossyCompressionQuality"
let kCGImageSourceThumbnailMaxPixelSize = "kCGImageSourceThumbnailMaxPixelSize"
let kCGImageSourceShouldCache = "kCGImageSourceShouldCache"
let kCGImageSourceCreateThumbnailWithTransform = "kCGImageSourceCreateThumbnailWithTransform"
let kCGImageSourceCreateThumbnailFromImageAlways = "kCGImageSourceCreateThumbnailFromImageAlways"

struct UTType: Hashable {
    let identifier: String
    init(_ identifier: String) { self.identifier = identifier }
    static let jpeg = UTType("public.jpeg"), png = UTType("public.png"), tiff = UTType("public.tiff")
    static let heic = UTType("public.heic"), heif = UTType("public.heif")
}

// MARK: Drawing

struct CGColor {
    let components: [Double]
    init(red: Double, green: Double, blue: Double, alpha: Double) { components = [red, green, blue, alpha] }
    init(gray: Double, alpha: Double) { components = [gray, gray, gray, alpha] }
}

struct CGColorSpace {
    static let sRGB = "kCGColorSpaceSRGB"
    let name: String?
    init?(name: String) { self.name = name }
}
func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace(name: "DeviceRGB")! }
func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace(name: "DeviceGray")! }

enum CGImageAlphaInfo: UInt32 { case none = 0, premultipliedLast = 1, noneSkipLast = 5 }

/// An RGBA or gray canvas with CoreGraphics' bottom-left origin; `data` is its pixel memory, rows from the top.
final class CGContext {
    let width: Int, height: Int
    private let components: Int
    let data: UnsafeMutableRawPointer?
    private var fill: [UInt8] = [0, 0, 0, 255]

    init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) {
        guard width > 0, height > 0, data == nil else { return nil }
        self.width = width; self.height = height
        components = space.name == "DeviceGray" ? 1 : 4
        let memory = UnsafeMutableRawPointer.allocate(byteCount: width * height * components, alignment: 16)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: width * height * components)
        self.data = memory
    }
    deinit { data?.deallocate() }

    func setFillColor(_ color: CGColor) {
        fill = color.components.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
    }

    /// Calls `body` with each pixel (column, row from the top) whose centre lies in `rect`.
    private func each(in rect: CGRect, _ body: (Int, Int) -> Void) {
        let x0 = max(0, Int(rect.minX.rounded())), x1 = min(width, Int(rect.maxX.rounded()))
        let y0 = max(0, Int(rect.minY.rounded())), y1 = min(height, Int(rect.maxY.rounded()))
        guard x0 < x1, y0 < y1 else { return }
        for y in y0..<y1 { for x in x0..<x1 { body(x, height - 1 - y) } }
    }

    private func put(_ x: Int, _ row: Int, _ rgba: [UInt8]) {
        let bytes = data!.assumingMemoryBound(to: UInt8.self), i = (row * width + x) * components
        if components == 1 {
            let r = Int(rgba[0]) * 299, g = Int(rgba[1]) * 587, b = Int(rgba[2]) * 114
            bytes[i] = UInt8((r + g + b) / 1000)
        } else {
            bytes[i] = rgba[0]; bytes[i + 1] = rgba[1]; bytes[i + 2] = rgba[2]; bytes[i + 3] = 255
        }
    }

    func fill(_ rect: CGRect) { each(in: rect) { put($0, $1, fill) } }

    func fillEllipse(in rect: CGRect) {
        let cx = rect.midX, cy = rect.midY, rx = rect.width / 2, ry = rect.height / 2
        guard rx > 0, ry > 0 else { return }
        each(in: rect) { x, row in
            let px = (CGFloat(x) + 0.5 - cx) / rx, py = (CGFloat(height - 1 - row) + 0.5 - cy) / ry
            if px * px + py * py <= 1 { put(x, row, fill) }
        }
    }

    /// Draws `image` scaled into `rect` (nearest neighbour).
    func draw(_ image: CGImage, in rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        each(in: rect) { x, row in
            let u = (CGFloat(x) + 0.5 - rect.minX) / rect.width
            let v = (CGFloat(height - 1 - row) + 0.5 - rect.minY) / rect.height
            let sx = min(image.width - 1, max(0, Int(u * CGFloat(image.width))))
            let sy = min(image.height - 1, max(0, image.height - 1 - Int(v * CGFloat(image.height))))
            let i = (sy * image.width + sx) * 4
            put(x, row, Array(image.rgba[i..<(i + 4)]))
        }
    }

    func makeImage() -> CGImage? {
        let bytes = data!.assumingMemoryBound(to: UInt8.self), count = width * height
        let rgba = components == 4 ? Array(UnsafeBufferPointer(start: bytes, count: count * 4))
            : (0..<count).flatMap { [bytes[$0], bytes[$0], bytes[$0], 255] }
        return RasterImage(width: width, height: height, rgba: rgba)
    }
}

// MARK: Writing

final class CGImageDestination {
    enum Target { case url(URL), data(NSMutableData) }
    let target: Target, type: String
    var image: CGImage?, properties: [String: Any] = [:]
    init(_ target: Target, _ type: String) { self.target = target; self.type = type }
}

func CGImageDestinationCreateWithURL(_ url: URL, _ type: String, _ count: Int, _ options: [String: Any]?) -> CGImageDestination? {
    CGImageDestination(.url(url), type)
}
func CGImageDestinationCreateWithData(_ data: NSMutableData, _ type: String, _ count: Int, _ options: [String: Any]?) -> CGImageDestination? {
    CGImageDestination(.data(data), type)
}
func CGImageDestinationAddImage(_ destination: CGImageDestination, _ image: CGImage, _ properties: [String: Any]?) {
    destination.image = image
    destination.properties = properties ?? [:]
}
func CGImageDestinationFinalize(_ destination: CGImageDestination) -> Bool {
    guard let image = destination.image else { return false }
    let bytes: Data?
    switch destination.type {
    case UTType.png.identifier: bytes = FixturePNG.data(image)
    case UTType.jpeg.identifier:
        let quality = (destination.properties[kCGImageDestinationLossyCompressionQuality] as? NSNumber)?.doubleValue ?? 0.9
        var metadata = destination.properties
        metadata.removeValue(forKey: kCGImageDestinationLossyCompressionQuality)
        bytes = FixtureJPEG.data(image, quality: quality, metadata: metadata)
    default: bytes = nil
    }
    guard let bytes else { return false }
    switch destination.target {
    case .url(let url): return (try? bytes.write(to: url)) != nil
    case .data(let data): data.append(bytes); return true
    }
}

// MARK: Reading

enum CGImageSourceStatus: Int32 { case statusComplete = 0 }

func CGImageSourceCreateWithData(_ data: Data, _ options: [String: Any]?) -> CGImageSource? { PhotoImageSource(data: data) }
func CGImageSourceCreateWithURL(_ url: URL, _ options: [String: Any]?) -> CGImageSource? { PhotoImageSource(url: url) }
func CGImageSourceCreateImageAtIndex(_ source: CGImageSource, _ index: Int, _ options: [String: Any]?) -> CGImage? { source.image() }
func CGImageSourceCopyPropertiesAtIndex(_ source: CGImageSource, _ index: Int, _ options: [String: Any]?) -> [String: Any]? { source.properties() }
func CGImageSourceGetType(_ source: CGImageSource) -> String? { source.typeIdentifier }
func CGImageSourceGetStatus(_ source: CGImageSource) -> CGImageSourceStatus { .statusComplete }
func CGImageSourceGetStatusAtIndex(_ source: CGImageSource, _ index: Int) -> CGImageSourceStatus { .statusComplete }
func CGImageSourceCreateThumbnailAtIndex(_ source: CGImageSource, _ index: Int, _ options: [String: Any]?) -> CGImage? {
    source.thumbnail(maxPixelSize: (options?[kCGImageSourceThumbnailMaxPixelSize] as? NSNumber)?.intValue)
}

/// An uncompressed (stored-deflate) RGBA PNG.
enum FixturePNG {
    static func data(_ image: CGImage) -> Data {
        func be32(_ value: UInt32) -> [UInt8] { (0..<4).reversed().map { UInt8((value >> (8 * $0)) & 0xFF) } }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let typed = Array(type.utf8) + body
            return be32(UInt32(body.count)) + typed + be32(CRC32.checksum(typed))
        }
        var raw: [UInt8] = []
        raw.reserveCapacity((image.width * 4 + 1) * image.height)
        for row in 0..<image.height {
            raw.append(0)
            raw += image.rgba[(row * image.width * 4)..<((row + 1) * image.width * 4)]
        }
        var zlib: [UInt8] = [0x78, 0x01]
        var offset = 0
        repeat {
            let size = min(65_535, raw.count - offset)
            let last: UInt8 = offset + size == raw.count ? 1 : 0
            zlib += [last, UInt8(size & 0xFF), UInt8(size >> 8), UInt8(~size & 0xFF), UInt8((~size >> 8) & 0xFF)]
            zlib += raw[offset..<(offset + size)]
            offset += size
        } while offset < raw.count
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in raw { a = (a + UInt32(byte)) % 65_521; b = (b + a) % 65_521 }
        zlib += be32(b << 16 | a)
        let header = be32(UInt32(image.width)) + be32(UInt32(image.height)) + [8, 6, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", zlib) + chunk("IEND", []))
    }
}
#endif
