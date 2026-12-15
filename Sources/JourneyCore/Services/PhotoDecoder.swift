import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PhotoDecoder {
    /// Camera RAW files macOS ImageIO reads (a test checks each against `CGImageSourceCopyTypeIdentifiers`).
    /// Import, RAW+rendered pairing and the RAW clock reading all use this one list.
    public static let rawExtensions: Set<String> = [
        "3fr", "arw", "cr2", "cr3", "crw", "dcr", "dng", "erf", "fff", "iiq", "mos", "mrw",
        "nef", "nrw", "orf", "pef", "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw"
    ]
    public static let supportedExtensions: Set<String> = rawExtensions.union(["jpg", "jpeg", "heic", "heif", "hif", "png", "tif", "tiff"])

    public struct Result: Sendable {
        public let metadata: PhotoMetadata
        public let thumbnail: Data?
    }

    public static func decode(_ url: URL) throws -> Result {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            throw LibraryError.decode(url.lastPathComponent)
        }
        let imageType = CGImageSourceGetType(source) as String?
        if imageType == UTType.jpeg.identifier {
            try JPEGCompleteness.check(url)
        } else if imageType == UTType.png.identifier {
            try ImageContainerCompleteness.png(url)
        } else if imageType == UTType.heic.identifier || imageType == UTType.heif.identifier {
            try ImageContainerCompleteness.heif(url)
        } else if imageType == UTType.tiff.identifier {
            try TIFFCompleteness.check(url)
        }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
        let make = tiff[kCGImagePropertyTIFFMake as String] as? String
        let model = tiff[kCGImagePropertyTIFFModel as String] as? String
        let camera = [make, model].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        var lat = coordinate(gps, value: kCGImagePropertyGPSLatitude, ref: kCGImagePropertyGPSLatitudeRef, positive: "N", negative: "S", limit: 90)
        var lon = coordinate(gps, value: kCGImagePropertyGPSLongitude, ref: kCGImagePropertyGPSLongitudeRef, positive: "E", negative: "W", limit: 180)
        // (0, 0) is what a camera writes when it has no fix: the photo has no position.
        if PhotoMetadata.isNoFix(latitude: lat, longitude: lon) { lat = nil; lon = nil }
        var metadata = PhotoMetadata(
            capturedAt: exif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
            timezoneOffset: validOffset(exif["OffsetTimeOriginal"] as? String),
            camera: camera.isEmpty ? nil : camera,
            lens: exif[kCGImagePropertyExifLensModel as String] as? String,
            width: (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0,
            height: (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0,
            orientation: (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1,
            latitude: lon == nil ? nil : lat,
            longitude: lat == nil ? nil : lon
        )
        if lat != nil, lon != nil {
            metadata.horizontalPositioningErrorMeters = horizontalError(gps)
            metadata.gpsTimestamp = gpsTimestamp(gps) ?? ""
        }
        return Result(metadata: metadata, thumbnail: thumbnail(source))
    }

    /// Parse exactly the bytes whose digest matched the archived original; do not decode a preview.
    static func horizontalError(in data: Data, matching metadata: PhotoMetadata) throws -> Double? {
        guard let image = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any],
              let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = coordinate(gps, value: kCGImagePropertyGPSLatitude, ref: kCGImagePropertyGPSLatitudeRef, positive: "N", negative: "S", limit: 90),
              let lon = coordinate(gps, value: kCGImagePropertyGPSLongitude, ref: kCGImagePropertyGPSLongitudeRef, positive: "E", negative: "W", limit: 180),
              lat == metadata.latitude, lon == metadata.longitude else {
            throw LibraryError.temporal(String(localized: "원본의 촬영 좌표가 보관한 기록과 일치하지 않아 위치 정확도를 추가하지 않았습니다."))
        }
        return horizontalError(gps)
    }

    /// GPS date and time (UTC) in EXIF form, when both are present and readable.
    static func gpsTimestamp(_ gps: [String: Any]) -> String? {
        guard let date = gps[kCGImagePropertyGPSDateStamp as String] as? String,
              let time = gps[kCGImagePropertyGPSTimeStamp as String] as? String else { return nil }
        let clock = time.split(separator: ".").first.map(String.init) ?? time
        let text = date.trimmingCharacters(in: .whitespaces) + " " + clock.trimmingCharacters(in: .whitespaces)
        return PhotoMetadata.captureDay(text) == nil ? nil : text
    }

    /// Header-only read of the positioning error and GPS time, for a file already checked against
    /// its import fingerprint and whose coordinate matches the stored one.
    static func gpsFacts(at url: URL, matching metadata: PhotoMetadata) -> (error: Double?, timestamp: String)? {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any],
              let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = coordinate(gps, value: kCGImagePropertyGPSLatitude, ref: kCGImagePropertyGPSLatitudeRef, positive: "N", negative: "S", limit: 90),
              let lon = coordinate(gps, value: kCGImagePropertyGPSLongitude, ref: kCGImagePropertyGPSLongitudeRef, positive: "E", negative: "W", limit: 180),
              lat == metadata.latitude, lon == metadata.longitude else { return nil }
        return (horizontalError(gps), gpsTimestamp(gps) ?? "")
    }

    /// Header-only read for a file already checked against its import fingerprint.
    static func horizontalError(at url: URL, matching metadata: PhotoMetadata) -> Double? {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any],
              let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = coordinate(gps, value: kCGImagePropertyGPSLatitude, ref: kCGImagePropertyGPSLatitudeRef, positive: "N", negative: "S", limit: 90),
              let lon = coordinate(gps, value: kCGImagePropertyGPSLongitude, ref: kCGImagePropertyGPSLongitudeRef, positive: "E", negative: "W", limit: 180),
              lat == metadata.latitude, lon == metadata.longitude else { return nil }
        return horizontalError(gps)
    }

    private static func horizontalError(_ gps: [String: Any]) -> Double? {
        guard let value = gps[kCGImagePropertyGPSHPositioningError as String] as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite, value.doubleValue >= 0 else { return nil }
        return value.doubleValue
    }

    private static func coordinate(_ gps: [String: Any], value: CFString, ref: CFString, positive: String, negative: String, limit: Double) -> Double? {
        guard let n = (gps[value as String] as? NSNumber)?.doubleValue, n.isFinite, n >= 0, n <= limit,
              let direction = gps[ref as String] as? String, [positive, negative].contains(direction.uppercased()) else { return nil }
        return direction.uppercased() == negative ? -n : n
    }

    private static func validOffset(_ value: String?) -> String? {
        guard let value, value.range(of: #"^[+-](0[0-9]|1[0-4]):[0-5][0-9]$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    private static func thumbnail(_ source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
