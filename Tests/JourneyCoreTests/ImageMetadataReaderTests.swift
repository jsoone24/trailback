import Foundation
import Testing
#if canImport(ImageIO)
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
#endif
@testable import JourneyCore

/// The photo facts read without ImageIO (Windows, Linux) are the ones ImageIO gives on a Mac. Synthetic
/// images only: an 8 x 6 JPEG with hand-written Exif, and on a Mac images ImageIO itself writes.
@Suite(.serialized)
struct ImageMetadataReaderTests {
    /// An 8 x 6 baseline JPEG without metadata (written by stb_image_write).
    static let tinyJPEG = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wCEAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRQBAwQEBQQFCQUFCRQNCw0UFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFP/AABEIAAYACAMBIgACEQEDEQH/xAGiAAABBQEBAQEBAQAAAAAAAAAAAQIDBAUGBwgJCgsQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+gEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoLEQACAQIEBAMEBwUEBAABAncAAQIDEQQFITEGEkFRB2FxEyIygQgUQpGhscEJIzNS8BVictEKFiQ04SXxFxgZGiYnKCkqNTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqCg4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2dri4+Tl5ufo6ery8/T19vf4+fr/2gAMAwEAAhEDEQA/AE+Fv7K+jfueYe38J/wr1T/hlfRvWH/vk/4V0Pwt/wCWP4V6pX2ma8QZl9Zf75nBwDxRm/8AYlP9+z//2Q==")!

    enum Value { case ascii(String), short(UInt16), long(UInt32), rationals([(UInt32, UInt32)]) }

    /// A big-endian TIFF structure with IFD0 and, when given, its Exif and GPS IFDs.
    static func tiff(_ ifd0: [(UInt16, Value)], exif: [(UInt16, Value)] = [], gps: [(UInt16, Value)] = []) -> [UInt8] {
        func ifdSize(_ n: Int) -> Int { 2 + 12 * n + 4 }
        var first = ifd0
        let ifd0At = 8
        let ifd0Count = first.count + (exif.isEmpty ? 0 : 1) + (gps.isEmpty ? 0 : 1)
        let exifAt = ifd0At + ifdSize(ifd0Count)
        let gpsAt = exifAt + (exif.isEmpty ? 0 : ifdSize(exif.count))
        var dataAt = gpsAt + (gps.isEmpty ? 0 : ifdSize(gps.count))
        if !exif.isEmpty { first.append((0x8769, .long(UInt32(exifAt)))) }
        if !gps.isEmpty { first.append((0x8825, .long(UInt32(gpsAt)))) }
        var out: [UInt8] = Array("MM".utf8) + [0, 42, 0, 0, 0, 8]
        var data: [UInt8] = []
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func write(_ entries: [(UInt16, Value)]) {
            out += be16(entries.count)
            for (tag, value) in entries.sorted(by: { $0.0 < $1.0 }) {
                var type = 0, count = 0, bytes: [UInt8] = []
                switch value {
                case .ascii(let text): type = 2; bytes = Array(text.utf8) + [0]; count = bytes.count
                case .short(let v): type = 3; count = 1; bytes = be16(Int(v)) + [0, 0]
                case .long(let v): type = 4; count = 1; bytes = be32(Int(v))
                case .rationals(let list): type = 5; count = list.count; bytes = list.flatMap { be32(Int($0.0)) + be32(Int($0.1)) }
                }
                out += be16(Int(tag)) + be16(type) + be32(count)
                if bytes.count <= 4 {
                    out += bytes + [UInt8](repeating: 0, count: 4 - bytes.count)
                } else {
                    out += be32(dataAt + data.count)
                    data += bytes
                    if data.count % 2 == 1 { data.append(0) }
                }
            }
            out += [0, 0, 0, 0]
        }
        write(first)
        if !exif.isEmpty { write(exif) }
        if !gps.isEmpty { write(gps) }
        _ = dataAt; dataAt = out.count
        return out + data
    }

    static let sampleTIFF = tiff(
        [(0x010F, .ascii("Canon")), (0x0110, .ascii("Canon EOS R5")), (0x0112, .short(6))],
        exif: [(0x9003, .ascii("2026:08:14 09:21:07")), (0x9011, .ascii("+09:00")), (0xA434, .ascii("RF24-105mm F4 L IS USM"))],
        gps: [(0x0001, .ascii("N")), (0x0002, .rationals([(37, 1), (33, 1), (595, 10)])),
              (0x0003, .ascii("E")), (0x0004, .rationals([(126, 1), (58, 1), (40, 1)])),
              (0x0007, .rationals([(0, 1), (21, 1), (7, 1)])), (0x001D, .ascii("2026:08:14")),
              (0x001F, .rationals([(47, 10)]))])

    /// The tiny JPEG with an APP1 Exif segment holding `tiff` right after its start marker.
    static func jpeg(withExif tiff: [UInt8]) -> Data {
        let body = Array("Exif\0\0".utf8) + tiff
        let length = body.count + 2
        var out = Data(tinyJPEG.prefix(2))
        out += Data([0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + body)
        out += tinyJPEG.dropFirst(2)
        return out
    }

    @Test func readsJPEGExifAsImageIOShapesIt() throws {
        let bytes = Self.jpeg(withExif: Self.sampleTIFF)
        #expect(ImageMetadataReader.typeIdentifier(bytes) == ImageTypeID.jpeg)
        let properties = try #require(ImageMetadataReader.properties(bytes))
        #expect((properties[ImageKey.pixelWidth] as? NSNumber)?.intValue == 8)
        #expect((properties[ImageKey.pixelHeight] as? NSNumber)?.intValue == 6)
        #expect((properties[ImageKey.orientation] as? NSNumber)?.intValue == 6)
        let tiff = try #require(properties[ImageKey.tiff] as? [String: Any])
        #expect(tiff[ImageKey.make] as? String == "Canon")
        #expect(tiff[ImageKey.model] as? String == "Canon EOS R5")
        let exif = try #require(properties[ImageKey.exif] as? [String: Any])
        #expect(exif[ImageKey.dateTimeOriginal] as? String == "2026:08:14 09:21:07")
        #expect(exif[ImageKey.offsetTimeOriginal] as? String == "+09:00")
        #expect(exif[ImageKey.lensModel] as? String == "RF24-105mm F4 L IS USM")
        let gps = try #require(properties[ImageKey.gps] as? [String: Any])
        #expect(gps[ImageKey.gpsLatitudeRef] as? String == "N")
        // ImageIO keeps GPS minutes to four places: 33'59.5" -> 33.9917', 58'40" -> 58.6667'.
        let latitude: Double = 37.0 + 33.9917 / 60.0
        let longitude: Double = 126.0 + 58.6667 / 60.0
        let readLatitude = try #require((gps[ImageKey.gpsLatitude] as? NSNumber)?.doubleValue)
        let readLongitude = try #require((gps[ImageKey.gpsLongitude] as? NSNumber)?.doubleValue)
        #expect(abs(readLatitude - latitude) < 1e-9)
        #expect(abs(readLongitude - longitude) < 1e-9)
        #expect(gps[ImageKey.gpsTimeStamp] as? String == "00:21:07")
        #expect(gps[ImageKey.gpsDateStamp] as? String == "2026:08:14")
        #expect((gps[ImageKey.gpsHPositioningError] as? NSNumber)?.doubleValue == 4.7)
        #if canImport(ImageIO)
        Self.expectSameAsImageIO(bytes)
        #endif
    }

    @Test func photoDecoderReadsTheSameFactsAndMakesAnUprightThumbnail() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImageMetadataReaderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.jpg")
        try Self.jpeg(withExif: Self.sampleTIFF).write(to: file)
        let result = try PhotoDecoder.decode(file)
        #expect(result.metadata.capturedAt == "2026:08:14 09:21:07")
        #expect(result.metadata.timezoneOffset == "+09:00")
        #expect(result.metadata.camera == "Canon Canon EOS R5")
        #expect(result.metadata.width == 8 && result.metadata.height == 6 && result.metadata.orientation == 6)
        // ImageIO keeps GPS minutes to four places: 33'59.5" -> 33.9917', 58'40" -> 58.6667'.
        let latitude: Double = 37.0 + 33.9917 / 60.0
        let longitude: Double = 126.0 + 58.6667 / 60.0
        #expect(abs((result.metadata.latitude ?? 0) - latitude) < 1e-9)
        #expect(abs((result.metadata.longitude ?? 0) - longitude) < 1e-9)
        #expect(result.metadata.horizontalPositioningErrorMeters == 4.7)
        #expect(result.metadata.gpsTimestamp == "2026:08:14 00:21:07")
        // Orientation 6 turns the 8 x 6 photo upright to 6 x 8.
        let thumbnail = try #require(result.thumbnail)
        let read = try #require(PhotoImageSource(data: thumbnail)?.properties())
        #expect((read[ImageKey.pixelWidth] as? NSNumber)?.intValue == 6)
        #expect((read[ImageKey.pixelHeight] as? NSNumber)?.intValue == 8)
    }

    @Test func noExifStillGivesTheSize() throws {
        let properties = try #require(ImageMetadataReader.properties(Self.tinyJPEG))
        #expect((properties[ImageKey.pixelWidth] as? NSNumber)?.intValue == 8)
        #expect(properties[ImageKey.gps] == nil && properties[ImageKey.exif] == nil)
        #expect(ImageMetadataReader.properties(Data("not an image at all".utf8)) == nil)
        // A cut or damaged Exif segment reads as no Exif, never a crash.
        var cut = Self.jpeg(withExif: Self.sampleTIFF)
        cut.replaceSubrange(40..<60, with: [UInt8](repeating: 0xEE, count: 20))
        _ = ImageMetadataReader.properties(cut)
        _ = ImageMetadataReader.properties(Self.jpeg(withExif: Array(Self.sampleTIFF.prefix(30))))
    }

    #if !canImport(ImageIO)
    @Test func orientationsTurnPixelsUpright() throws {
        // 2 x 1: red then blue. Orientation 6 (turn right) puts red on top of blue.
        let image = try #require(RasterImage(width: 2, height: 1, rgba: [255, 0, 0, 255, 0, 0, 255, 255]))
        let turned = RasterOps.oriented(image, 6)
        #expect(turned.width == 1 && turned.height == 2 && turned.rgba == [255, 0, 0, 255, 0, 0, 255, 255])
        let mirrored = RasterOps.oriented(image, 2)
        #expect(mirrored.rgba == [0, 0, 255, 255, 255, 0, 0, 255])
        let left = RasterOps.oriented(image, 8)
        #expect(left.width == 1 && left.rgba == [0, 0, 255, 255, 255, 0, 0, 255])
    }
    #endif

    #if canImport(ImageIO)
    @Test func keysAreImageIOsOwn() {
        #expect(ImageKey.pixelWidth == kCGImagePropertyPixelWidth as String)
        #expect(ImageKey.pixelHeight == kCGImagePropertyPixelHeight as String)
        #expect(ImageKey.orientation == kCGImagePropertyOrientation as String)
        #expect(ImageKey.exif == kCGImagePropertyExifDictionary as String)
        #expect(ImageKey.tiff == kCGImagePropertyTIFFDictionary as String)
        #expect(ImageKey.gps == kCGImagePropertyGPSDictionary as String)
        #expect(ImageKey.make == kCGImagePropertyTIFFMake as String)
        #expect(ImageKey.model == kCGImagePropertyTIFFModel as String)
        #expect(ImageKey.dateTimeOriginal == kCGImagePropertyExifDateTimeOriginal as String)
        #expect(ImageKey.offsetTimeOriginal == kCGImagePropertyExifOffsetTimeOriginal as String)
        #expect(ImageKey.lensModel == kCGImagePropertyExifLensModel as String)
        #expect(ImageKey.gpsLatitude == kCGImagePropertyGPSLatitude as String)
        #expect(ImageKey.gpsLatitudeRef == kCGImagePropertyGPSLatitudeRef as String)
        #expect(ImageKey.gpsLongitude == kCGImagePropertyGPSLongitude as String)
        #expect(ImageKey.gpsLongitudeRef == kCGImagePropertyGPSLongitudeRef as String)
        #expect(ImageKey.gpsTimeStamp == kCGImagePropertyGPSTimeStamp as String)
        #expect(ImageKey.gpsDateStamp == kCGImagePropertyGPSDateStamp as String)
        #expect(ImageKey.gpsHPositioningError == kCGImagePropertyGPSHPositioningError as String)
        #expect(ImageTypeID.jpeg == UTType.jpeg.identifier && ImageTypeID.png == UTType.png.identifier)
        #expect(ImageTypeID.heic == UTType.heic.identifier && ImageTypeID.heif == UTType.heif.identifier)
        #expect(ImageTypeID.tiff == UTType.tiff.identifier)
    }

    /// Every container ImageIO writes on this Mac, with Exif, TIFF and GPS facts: the reader agrees.
    @Test(arguments: [UTType.jpeg, .png, .heic, .tiff])
    func agreesWithImageIOOnWhatImageIOWrites(type: UTType) throws {
        let width = 64, height = 48
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 3,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T5"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2023:05:02 18:04:59",
                                             kCGImagePropertyExifOffsetTimeOriginal: "-04:00",
                                             kCGImagePropertyExifLensModel: "XF16-80mmF4 R OIS WR"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 40.748433, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 73.985656, kCGImagePropertyGPSLongitudeRef: "W",
                                            kCGImagePropertyGPSTimeStamp: "22:04:59", kCGImagePropertyGPSDateStamp: "2023:05:02",
                                            kCGImagePropertyGPSHPositioningError: 12.5]
        ]
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        Self.expectSameAsImageIO(data as Data)
    }

    /// The facts the core reads, compared one by one with ImageIO's.
    static func expectSameAsImageIO(_ bytes: Data, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let apple = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            Issue.record("ImageIO could not read the test image", sourceLocation: sourceLocation); return
        }
        #expect(ImageMetadataReader.typeIdentifier(bytes) == CGImageSourceGetType(source) as String?, sourceLocation: sourceLocation)
        guard let ours = ImageMetadataReader.properties(bytes) else {
            Issue.record("The reader could not read the test image", sourceLocation: sourceLocation); return
        }
        for key in [ImageKey.pixelWidth, ImageKey.pixelHeight, ImageKey.orientation] {
            #expect((ours[key] as? NSNumber) == (apple[key] as? NSNumber), "\(key)", sourceLocation: sourceLocation)
        }
        let groups: [(String, [String])] = [
            (ImageKey.tiff, [ImageKey.make, ImageKey.model]),
            (ImageKey.exif, [ImageKey.dateTimeOriginal, ImageKey.offsetTimeOriginal, ImageKey.lensModel]),
            (ImageKey.gps, [ImageKey.gpsLatitude, ImageKey.gpsLatitudeRef, ImageKey.gpsLongitude, ImageKey.gpsLongitudeRef,
                            ImageKey.gpsTimeStamp, ImageKey.gpsDateStamp, ImageKey.gpsHPositioningError])]
        for (group, keys) in groups {
            let mine = ours[group] as? [String: Any] ?? [:], theirs = apple[group] as? [String: Any] ?? [:]
            for key in keys {
                switch (mine[key], theirs[key]) {
                case (nil, nil): continue
                case (let a as String, let b as String): #expect(a == b, "\(group).\(key)", sourceLocation: sourceLocation)
                case (let a as NSNumber, let b as NSNumber): #expect(a.doubleValue == b.doubleValue, "\(group).\(key)", sourceLocation: sourceLocation)
                case (let a, let b): Issue.record("\(group).\(key): ours \(String(describing: a)), ImageIO \(String(describing: b))", sourceLocation: sourceLocation)
                }
            }
        }
    }
    #endif
}
