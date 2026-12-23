#if !canImport(ImageIO)
import Foundation
@testable import JourneyCore

/// JPEG test photos for platforms without ImageIO (Linux, Windows), with the EXIF that ImageIO would write
/// for the same ImageIO-shaped dictionary ("Orientation", "{TIFF}", "{Exif}", "{GPS}"). Covers only the
/// keys the fixtures use.
enum FixtureJPEG {
    static func data(_ image: RasterImage, quality: Double, metadata: [String: Any]) -> Data? {
        guard let jpeg = PlatformImageEncoding.jpeg(image, quality: quality) else { return nil }
        guard !metadata.isEmpty else { return jpeg }
        let tiff = EXIFWriter.tiff(metadata)
        var segment = Data([0xFF, 0xE1])
        let length = 2 + 6 + tiff.count
        segment.append(contentsOf: [UInt8(length >> 8), UInt8(length & 0xFF)])
        segment.append(contentsOf: Array("Exif".utf8) + [0, 0])
        segment.append(tiff)
        // The APP1 segment goes right after the start-of-image marker.
        return jpeg.prefix(2) + segment + jpeg.dropFirst(2)
    }
}

/// A little-endian TIFF block holding IFD0, an Exif IFD and a GPS IFD.
private enum EXIFWriter {
    enum Value {
        case ascii(String), short(UInt16), long(UInt32), rationals([(UInt32, UInt32)])
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        return (value as? NSNumber)?.doubleValue
    }

    static func tiff(_ metadata: [String: Any]) -> Data {
        let tiffKeys = metadata["{TIFF}"] as? [String: Any] ?? [:]
        let exifKeys = metadata["{Exif}"] as? [String: Any] ?? [:]
        let gpsKeys = metadata["{GPS}"] as? [String: Any] ?? [:]

        var exif: [(UInt16, Value)] = []
        if let value = exifKeys["DateTimeOriginal"] as? String { exif.append((0x9003, .ascii(value))) }
        if let value = exifKeys["OffsetTimeOriginal"] as? String { exif.append((0x9011, .ascii(value))) }
        if let value = exifKeys["LensModel"] as? String { exif.append((0xA434, .ascii(value))) }

        var gps: [(UInt16, Value)] = []
        if let value = gpsKeys["LatitudeRef"] as? String { gps.append((0x0001, .ascii(value))) }
        if let value = number(gpsKeys["Latitude"]) { gps.append((0x0002, .rationals(degrees(value)))) }
        if let value = gpsKeys["LongitudeRef"] as? String { gps.append((0x0003, .ascii(value))) }
        if let value = number(gpsKeys["Longitude"]) { gps.append((0x0004, .rationals(degrees(value)))) }
        if let value = gpsKeys["TimeStamp"] as? String {
            let parts = value.split(separator: ":").map { Double($0) ?? 0 }
            gps.append((0x0007, .rationals(parts.map { (UInt32(($0 * 1000).rounded()), 1000) })))
        }
        if let value = number(gpsKeys["HPositioningError"]) { gps.append((0x001F, .rationals([(UInt32((value * 1000).rounded()), 1000)]))) }
        if let value = gpsKeys["DateStamp"] as? String { gps.append((0x001D, .ascii(value))) }

        var ifd0: [(UInt16, Value)] = []
        if let value = tiffKeys["Make"] as? String { ifd0.append((0x010F, .ascii(value))) }
        if let value = tiffKeys["Model"] as? String { ifd0.append((0x0110, .ascii(value))) }
        if let value = number(metadata["Orientation"]) { ifd0.append((0x0112, .short(UInt16(value)))) }

        // Layout: header (8), IFD0, Exif IFD, GPS IFD, each followed by its own out-of-line values.
        let ifd0Count = ifd0.count + (exif.isEmpty ? 0 : 1) + (gps.isEmpty ? 0 : 1)
        let ifd0Size = ifdSize(entries: ifd0Count, values: ifd0.map(\.1))
        let exifSize = exif.isEmpty ? 0 : ifdSize(entries: exif.count, values: exif.map(\.1))
        let exifOffset = 8 + ifd0Size, gpsOffset = exifOffset + exifSize
        if !exif.isEmpty { ifd0.append((0x8769, .long(UInt32(exifOffset)))) }
        if !gps.isEmpty { ifd0.append((0x8825, .long(UInt32(gpsOffset)))) }

        var out = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        out.append(ifd(ifd0, at: 8))
        if !exif.isEmpty { out.append(ifd(exif, at: exifOffset)) }
        if !gps.isEmpty { out.append(ifd(gps, at: gpsOffset)) }
        return out
    }

    private static func degrees(_ value: Double) -> [(UInt32, UInt32)] {
        let whole = abs(value), d = whole.rounded(.down), minutes = (whole - d) * 60, m = minutes.rounded(.down)
        let seconds = (minutes - m) * 60
        // As ImageIO writes it: whole degrees, whole minutes, seconds to 1/100.
        return [(UInt32(d), 1), (UInt32(m), 1), (UInt32((seconds * 100).rounded()), 100)]
    }

    private static func bytes(_ value: Value) -> (type: UInt16, count: UInt32, data: [UInt8]) {
        switch value {
        case .ascii(let text): let data = Array(text.utf8) + [0]; return (2, UInt32(data.count), data)
        case .short(let number): return (3, 1, le16(number))
        case .long(let number): return (4, 1, le32(number))
        case .rationals(let pairs): return (5, UInt32(pairs.count), pairs.flatMap { le32($0.0) + le32($0.1) })
        }
    }

    private static func ifdSize(entries: Int, values: [Value]) -> Int {
        2 + entries * 12 + 4 + values.map { let data = bytes($0).data; return data.count > 4 ? data.count + data.count % 2 : 0 }.reduce(0, +)
    }

    private static func ifd(_ entries: [(UInt16, Value)], at offset: Int) -> Data {
        let sorted = entries.sorted { $0.0 < $1.0 }
        var table = le16(UInt16(sorted.count)), extra: [UInt8] = []
        let extraOffset = offset + 2 + sorted.count * 12 + 4
        for (tag, value) in sorted {
            let (type, count, data) = bytes(value)
            table += le16(tag) + le16(type) + le32(count)
            if data.count <= 4 {
                table += data + [UInt8](repeating: 0, count: 4 - data.count)
            } else {
                table += le32(UInt32(extraOffset + extra.count))
                extra += data + (data.count % 2 == 1 ? [0] : [])
            }
        }
        return Data(table + le32(0) + extra)
    }

    private static func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
    private static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) } }
}
#endif
