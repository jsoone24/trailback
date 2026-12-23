import Foundation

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
        guard let source = PhotoImageSource(url: url), source.count > 0, let properties = source.properties() else {
            throw LibraryError.decode(url.lastPathComponent)
        }
        let imageType = source.typeIdentifier
        if imageType == ImageTypeID.jpeg {
            try JPEGCompleteness.check(url)
        } else if imageType == ImageTypeID.png {
            try ImageContainerCompleteness.png(url)
        } else if imageType == ImageTypeID.heic || imageType == ImageTypeID.heif {
            try ImageContainerCompleteness.heif(url)
        } else if imageType == ImageTypeID.tiff {
            try TIFFCompleteness.check(url)
        }
        return result(from: source, properties: properties)
    }

    #if !canImport(Darwin)
    /// A JPEG, PNG, HEIC or TIFF read once: its bytes are read, checked for a whole file, decoded and hashed from memory, where `decode` and
    /// `FileDigest.sha256(of:)` each open the file again. Every open of a file costs a Windows virus scan or a network round
    /// trip. nil for any other kind of file (RAW), which `decode` and the digest read as before.
    static func decodeReadingOnce(_ url: URL) throws -> (result: Result, digest: String)? {
        let trace = ImportStageTrace.enabled
        var t = trace ? DispatchTime.now().uptimeNanoseconds : 0
        func lap(_ stage: Int) { if trace { let now = DispatchTime.now().uptimeNanoseconds; ImportStageTrace.add(stage, now - t); t = now } }
        #if os(Windows)
        guard let bytes = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? systemReadWholeFile(url.path) else { return nil }
        #else
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        #endif
        lap(0)
        guard bytes.count <= 256 << 20 else { return nil }   // a very large file is read as before, not held whole
        guard let source = PhotoImageSource(data: bytes), source.count > 0, let kind = source.typeIdentifier, let properties = source.properties() else { return nil }
        lap(1)
        // The same completeness check `decode` runs on the file, here on the bytes in hand.
        if kind == ImageTypeID.jpeg { try JPEGCompleteness.check(bytes) }
        else if kind == ImageTypeID.png { try ImageContainerCompleteness.png(bytes) }
        else if kind == ImageTypeID.heic || kind == ImageTypeID.heif { try ImageContainerCompleteness.heif(bytes) }
        else if kind == ImageTypeID.tiff { try TIFFCompleteness.check(bytes) }
        else { return nil }   // RAW and the rest are read as before
        lap(2)
        let decoded = result(from: source, properties: properties)
        lap(3)
        let digest = FileDigest.sha256(bytes)
        lap(4)
        ImportStageTrace.photoDone()
        return (decoded, digest)
    }
    #endif

    private static func result(from source: PhotoImageSource, properties: [String: Any]) -> Result {
        let exif = properties[ImageKey.exif] as? [String: Any] ?? [:]
        let tiff = properties[ImageKey.tiff] as? [String: Any] ?? [:]
        let gps = properties[ImageKey.gps] as? [String: Any] ?? [:]
        let make = tiff[ImageKey.make] as? String
        let model = tiff[ImageKey.model] as? String
        let camera = [make, model].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        var lat = coordinate(gps, value: ImageKey.gpsLatitude, ref: ImageKey.gpsLatitudeRef, positive: "N", negative: "S", limit: 90)
        var lon = coordinate(gps, value: ImageKey.gpsLongitude, ref: ImageKey.gpsLongitudeRef, positive: "E", negative: "W", limit: 180)
        // (0, 0) is what a camera writes when it has no fix: the photo has no position.
        if PhotoMetadata.isNoFix(latitude: lat, longitude: lon) { lat = nil; lon = nil }
        var metadata = PhotoMetadata(
            capturedAt: exif[ImageKey.dateTimeOriginal] as? String,
            timezoneOffset: validOffset(exif[ImageKey.offsetTimeOriginal] as? String),
            camera: camera.isEmpty ? nil : camera,
            lens: exif[ImageKey.lensModel] as? String,
            width: (properties[ImageKey.pixelWidth] as? NSNumber)?.intValue ?? 0,
            height: (properties[ImageKey.pixelHeight] as? NSNumber)?.intValue ?? 0,
            orientation: (properties[ImageKey.orientation] as? NSNumber)?.intValue ?? 1,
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
        guard let image = PhotoImageSource(data: data), let properties = image.properties(),
              let gps = properties[ImageKey.gps] as? [String: Any],
              let lat = coordinate(gps, value: ImageKey.gpsLatitude, ref: ImageKey.gpsLatitudeRef, positive: "N", negative: "S", limit: 90),
              let lon = coordinate(gps, value: ImageKey.gpsLongitude, ref: ImageKey.gpsLongitudeRef, positive: "E", negative: "W", limit: 180),
              lat == metadata.latitude, lon == metadata.longitude else {
            throw LibraryError.temporal(String(localized: "원본의 촬영 좌표가 보관한 기록과 일치하지 않아 위치 정확도를 추가하지 않았습니다."))
        }
        return horizontalError(gps)
    }

    /// GPS date and time (UTC) in EXIF form, when both are present and readable.
    static func gpsTimestamp(_ gps: [String: Any]) -> String? {
        guard let date = gps[ImageKey.gpsDateStamp] as? String,
              let time = gps[ImageKey.gpsTimeStamp] as? String else { return nil }
        let clock = time.split(separator: ".").first.map(String.init) ?? time
        let text = date.trimmingCharacters(in: .whitespaces) + " " + clock.trimmingCharacters(in: .whitespaces)
        return PhotoMetadata.captureDay(text) == nil ? nil : text
    }

    /// Header-only read of the positioning error and GPS time, for a file already checked against
    /// its import fingerprint and whose coordinate matches the stored one.
    static func gpsFacts(at url: URL, matching metadata: PhotoMetadata) -> (error: Double?, timestamp: String)? {
        guard let image = PhotoImageSource(url: url), let properties = image.properties(),
              let gps = properties[ImageKey.gps] as? [String: Any],
              let lat = coordinate(gps, value: ImageKey.gpsLatitude, ref: ImageKey.gpsLatitudeRef, positive: "N", negative: "S", limit: 90),
              let lon = coordinate(gps, value: ImageKey.gpsLongitude, ref: ImageKey.gpsLongitudeRef, positive: "E", negative: "W", limit: 180),
              lat == metadata.latitude, lon == metadata.longitude else { return nil }
        return (horizontalError(gps), gpsTimestamp(gps) ?? "")
    }

    /// Header-only read for a file already checked against its import fingerprint.
    static func horizontalError(at url: URL, matching metadata: PhotoMetadata) -> Double? {
        guard let image = PhotoImageSource(url: url), let properties = image.properties(),
              let gps = properties[ImageKey.gps] as? [String: Any],
              let lat = coordinate(gps, value: ImageKey.gpsLatitude, ref: ImageKey.gpsLatitudeRef, positive: "N", negative: "S", limit: 90),
              let lon = coordinate(gps, value: ImageKey.gpsLongitude, ref: ImageKey.gpsLongitudeRef, positive: "E", negative: "W", limit: 180),
              lat == metadata.latitude, lon == metadata.longitude else { return nil }
        return horizontalError(gps)
    }

    private static func horizontalError(_ gps: [String: Any]) -> Double? {
        guard let value = gps[ImageKey.gpsHPositioningError] as? NSNumber, !ImageKey.isBoolean(value),
              value.doubleValue.isFinite, value.doubleValue >= 0 else { return nil }
        return value.doubleValue
    }

    private static func coordinate(_ gps: [String: Any], value: String, ref: String, positive: String, negative: String, limit: Double) -> Double? {
        guard let n = (gps[value] as? NSNumber)?.doubleValue, n.isFinite, n >= 0, n <= limit,
              let direction = gps[ref] as? String, [positive, negative].contains(direction.uppercased()) else { return nil }
        return direction.uppercased() == negative ? -n : n
    }

    private static func validOffset(_ value: String?) -> String? {
        guard let value, value.range(of: #"^[+-](0[0-9]|1[0-4]):[0-5][0-9]$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    private static func thumbnail(_ source: PhotoImageSource) -> Data? {
        guard let image = source.thumbnail(maxPixelSize: 640) else { return nil }
        return PlatformImageEncoding.jpeg(image, quality: 0.82)
    }
}

#if !canImport(Darwin)
/// `TRAILBACK_TRACE_FILES=1` writes one line to standard error for each file the read-ahead handled: its running number, kind
/// (extension), size, the work wanted and the milliseconds it took on its thread. Never a name or a path.
enum ImportFileTrace {
    static let enabled = ProcessInfo.processInfo.environment["TRAILBACK_TRACE_FILES"] != nil
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static func note(kind: String, bytes: Int, want: IngestAhead.Want, started: UInt64) {
        let ms = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        lock.lock(); count += 1; let n = count; lock.unlock()
        FileHandle.standardError.write(Data("file-trace #\(n) kind=\(kind) bytes=\(bytes) want=\(want) ms=\(Int(ms))\n".utf8))
    }
}

/// `TRAILBACK_IMPORT_TRACE=1` prints, every N photos (default 1,000) read off the Mac, how long each step of the single read took (ms per photo,
/// summed over the reading threads): read, open and metadata, completeness check, metadata + thumbnail, digest.
enum ImportStageTrace {
    static let enabled = ProcessInfo.processInfo.environment["TRAILBACK_IMPORT_TRACE"] != nil
    static let interval = ProcessInfo.processInfo.environment["TRAILBACK_IMPORT_TRACE"].flatMap { Int($0) }.map { max($0, 1) } ?? 1000
    private static let lock = NSLock()
    nonisolated(unsafe) private static var nanos = [UInt64](repeating: 0, count: 9)
    nonisolated(unsafe) private static var photos = 0
    static func add(_ stage: Int, _ value: UInt64) { lock.lock(); nanos[stage] += value; lock.unlock() }
    /// The same, for a step of the import loop itself (stage 5 thumbnail write, 6 database save, 7 second fingerprint, 8 lookup).
    @inline(__always) static func time<T>(_ stage: Int, _ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { add(stage, DispatchTime.now().uptimeNanoseconds - start) }
        return try body()
    }
    static func photoDone() {
        guard enabled else { return }
        lock.lock(); defer { lock.unlock() }
        photos += 1
        guard photos.isMultiple(of: interval) else { return }
        let ms = nanos.map { String(format: "%.2f", Double($0) / 1e6 / Double(photos)) }
        FileHandle.standardError.write(Data("import trace (\(photos) photos, ms each): read \(ms[0]) open \(ms[1]) check \(ms[2]) decode \(ms[3]) digest \(ms[4]) | loop: thumb-write \(ms[5]) db-save \(ms[6]) fingerprint \(ms[7]) lookup \(ms[8]) | fast fingerprint: \(FastFingerprint.state)\n".utf8))
    }
}
#endif
