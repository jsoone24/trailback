import Testing
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import JourneyCore

struct ArchiveFixture {
    let root: URL
    var source: URL { root.appendingPathComponent("Photos") }
    var library: URL { root.appendingPathComponent("Test.journeylibrary") }
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyTest-\(UUID())")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        // Copies and compaction see a roomy disk whatever the test machine has left; a test sets less.
        ArchiveSnapshots.setRoomForTests(Self.roomyDisk, under: root)
    }
    static let roomyDisk: Int64 = 100_000_000_000
    func clean() { try? FileManager.default.removeItem(at: root); ArchiveSnapshots.setRoomForTests(nil, under: root) }
    func photo(_ relative: String, includeMetadata: Bool = true, orientation: Int = 1, includeGPS: Bool = true, includeUTCOffset: Bool = true, camera: String = "X-T5", wallTime: String = "2026:06:14 23:15:30", longitudeEast: Double = 151.2, gpsUTC: String? = nil) throws -> URL {
        let url = source.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var metadata: [CFString: Any] = includeMetadata ? [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: wallTime, "OffsetTimeOriginal": "+09:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: camera],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: longitudeEast, kCGImagePropertyGPSLongitudeRef: "E"]
        ] : [:]
        if !includeUTCOffset, var exif = metadata[kCGImagePropertyExifDictionary] as? [String: Any] {
            exif.removeValue(forKey: "OffsetTimeOriginal")
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        if let gpsUTC, var gps = metadata[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
            let parts = gpsUTC.split(separator: " ")
            gps[kCGImagePropertyGPSDateStamp] = String(parts[0]); gps[kCGImagePropertyGPSTimeStamp] = String(parts[1])
            metadata[kCGImagePropertyGPSDictionary] = gps
        }
        if !includeGPS { metadata.removeValue(forKey: kCGImagePropertyGPSDictionary) }
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: url.path)
        return url
    }
}
