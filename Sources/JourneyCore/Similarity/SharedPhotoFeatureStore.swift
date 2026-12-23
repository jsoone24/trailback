import Foundation
#if canImport(Vision)
import ImageIO
import UniformTypeIdentifiers
import Vision
#endif

/// What each photo's retained thumbnail (640 px) looks like, computed once on this Mac and kept in a
/// disposable cache file inside the library: the visual feature from Apple Vision, which finds the
/// same scene, and a 64-bit pixel (difference) hash, which finds the same picture after a messenger
/// resized and recompressed it. Only these derived numbers are stored, never pixels or metadata. The
/// Vision revision is pinned and part of the file name: prints of another revision are not comparable
/// and are never mixed. Deleting the file only costs time.
public enum SharedPhotoFeatureStore {
    #if canImport(Vision)
    public static let algorithm = "vision-featureprint-r2-thumb640-int8+dhash64-v2"
    static let revision = VNGenerateImageFeaturePrintRequestRevision2
    #else
    /// The registered engine's identity, so its vectors never mix with Vision's or another engine's.
    public static var algorithm: String { "\(PhotoFeatureEngines.current?.algorithm ?? "no-feature-engine")-thumb640-int8+dhash64-v2" }
    #endif
    static let magic: UInt32 = 0x4A53_4632   // "JSF2"

    /// A thumbnail file's identity: its size and modification time. A changed thumbnail is computed again.
    struct Key: Equatable { let bytes: Int64; let modified: Double }
    /// `hash` is 0 when the picture is too plain (sky, a wall) for its hash to tell copies apart.
    struct Entry { let key: Key; let scale: Float; let values: [Int8]; var hash: UInt64 = 0 }

    public struct Features: Sendable {
        public let vectors: [UUID: [Float]]
        public let hashes: [UUID: UInt64]
        public let computed: Int
        public let missing: Set<UUID>
    }

    public static func cacheURL(library: URL) -> URL {
        library.appendingPathComponent("SharedPhotoFeatures", isDirectory: true).appendingPathComponent("\(algorithm).bin")
    }

    /// The features of `ids`, from the cache or computed from the thumbnails, in the order given: at
    /// most `limit` new ones per call, so a large trip is completed over several runs. A photo without
    /// a usable thumbnail is reported as missing. Cancellable between batches of sixteen photos (between
    /// photos when worked one at a time); what was computed before a cancellation is kept.
    public static func vectors(for ids: [UUID], thumbnail: (UUID) -> URL, cache: URL, limit: Int,
        progress: (Int, Int) -> Void = { _, _ in }) async throws -> Features {
        try await vectors(for: ids, thumbnail: thumbnail, cache: cache, limit: limit, width: RoutingTuning.workers, progress: progress)
    }

    /// `vectors` with up to `width` thumbnails worked on at once (1: one at a time, as before).
    static func vectors(for ids: [UUID], thumbnail: (UUID) -> URL, cache: URL, limit: Int, width: Int,
        progress: (Int, Int) -> Void = { _, _ in }) async throws -> Features {
        var entries = load(cache)
        var vectors: [UUID: [Float]] = [:], hashes: [UUID: UInt64] = [:], missing = Set<UUID>()
        var pending: [(UUID, URL, Key)] = []
        // Each photo's thumbnail file is looked at and its kept feature read out alone: runs of photos side
        // by side, joined in order.
        enum Found { case missing, kept([Float], UInt64), pending(URL, Key) }
        let urls = ids.map(thumbnail), kept = entries
        let run = max(64, ids.count / (width * 4) + 1)
        let found = ParallelWork.mapInOrder(Array(stride(from: 0, to: ids.count, by: run)), width: width) { start in
            (start..<min(start + run, ids.count)).map { index -> Found in
                guard let key = key(of: urls[index]) else { return .missing }
                guard let entry = kept[ids[index]], entry.key == key else { return .pending(urls[index], key) }
                return .kept(entry.values.map { Float($0) * entry.scale }, entry.hash)
            }
        }.flatMap { $0 }
        for (id, found) in zip(ids, found) {
            switch found {
            case .missing: missing.insert(id)
            case let .kept(vector, hash): vectors[id] = vector; if hash != 0 { hashes[id] = hash }
            case let .pending(url, key): pending.append((id, url, key))
            }
        }
        let work = Array(pending.prefix(max(0, limit)))
        var computed = 0
        defer { if computed > 0 { save(entries, to: cache) } }
        func keep(_ found: ([Float], UInt64?)?, id: UUID, key: Key) {
            guard let (vector, hash) = found else { missing.insert(id); return }
            var entry = quantize(vector, key: key)
            entry.hash = hash ?? 0
            entries[id] = entry
            vectors[id] = entry.values.map { Float($0) * entry.scale }
            if let hash { hashes[id] = hash }
            computed += 1
        }
        if width > 1, work.count > 1 {
            // Sixteen thumbnails at a time, as many at once as there are workers: Vision blocks the threads
            // it runs on, so they are the vision queue's and `concurrentPerform`'s, never the concurrency
            // pool's. A batch is kept whole and in order; a cancellation is met between batches.
            for start in stride(from: 0, to: work.count, by: 16) {
                progress(start, work.count); await Task.yield()
                try Task.checkCancellation()
                let batch = work[start..<min(start + 16, work.count)].map(\.1)
                let found = try await onVisionQueue { try featuresInOrder(batch, width: width) }
                for ((id, _, key), found) in zip(work[start..<min(start + 16, work.count)], found) { keep(found, id: id, key: key) }
            }
        } else {
            for (index, (id, url, key)) in work.enumerated() {
                if index.isMultiple(of: 16) { progress(index, work.count); await Task.yield() }
                try Task.checkCancellation()
                #if os(Linux)
                keep(try? await onVisionQueue({ BackgroundWork.map([url], width: 1) { try? features(thumbnail: $0) }[0] }), id: id, key: key)
                #else
                keep(try? await onVisionQueue({ try features(thumbnail: url) }), id: id, key: key)
                #endif
            }
        }
        progress(work.count, work.count)
        return Features(vectors: vectors, hashes: hashes, computed: computed, missing: missing)
    }

    /// The features already kept for `ids`, without computing any: only those whose thumbnail is the
    /// one they were computed from. `held` reads the file once while it stays unchanged.
    public static func kept(_ ids: some Sequence<UUID>, thumbnail: (UUID) -> URL, cache: URL, in held: Kept) -> [UUID: PhotoSamePlace.Photo] {
        let entries = held.entries(cache)
        var result: [UUID: PhotoSamePlace.Photo] = [:]
        for id in ids where result[id] == nil {
            guard let entry = entries[id], let key = key(of: thumbnail(id)), entry.key == key else { continue }
            result[id] = PhotoSamePlace.Photo(id: id, vector: entry.values.map { Float($0) * entry.scale }, hash: entry.hash == 0 ? nil : entry.hash)
        }
        return result
    }

    /// The last cache file read, by its size and modification time: tens of megabytes for a large
    /// library, so one is held by each library session and goes with it.
    public final class Kept: @unchecked Sendable {
        public init() {}
        private let lock = NSLock()
        private var read: (url: URL, key: Key, entries: [UUID: Entry])?
        func entries(_ url: URL) -> [UUID: Entry] {
            guard let key = SharedPhotoFeatureStore.key(of: url) else { return [:] }
            lock.lock(); defer { lock.unlock() }
            if let read, read.url == url, read.key == key { return read.entries }
            let entries = SharedPhotoFeatureStore.load(url)
            read = (url, key, entries)
            return entries
        }
    }

    /// Vision blocks its caller while it works. Run on the concurrency pool, several such calls at once
    /// can take every pool thread and wait on each other, so this feature's Vision work (features and
    /// text) runs one piece of work at a time on its own queue, and the caller only suspends. A batch of
    /// features is one such piece: it spreads over `concurrentPerform`'s threads, never the pool's.
    static let visionQueue = DispatchQueue(label: "journey.shared-photo-vision", qos: .utility)
    static func onVisionQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            visionQueue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    /// `features` of each thumbnail, nil where it fails, in the order given, on up to `width` threads.
    /// Under `RoutingTuning.verifies` they are computed one at a time as well and compared the tolerant
    /// way (`RoutingTuning.expectAgreement`): a thumbnail replaced between the runs is not a fault.
    static func featuresInOrder(_ urls: [URL], width: Int) throws -> [([Float], UInt64?)?] {
        func inParallel() throws -> [([Float], UInt64?)?] {
            #if os(Linux)
            // Threads of their own at a low priority: the screen's calls keep the cores while the photos are being compared.
            return BackgroundWork.map(urls, width: width) { try? features(thumbnail: $0) }
            #else
            return try ParallelWork.orderedMap(urls, width: width, observesTask: false) { try? features(thumbnail: $0) }
            #endif
        }
        func inTurn() -> [([Float], UInt64?)?] { urls.map { try? features(thumbnail: $0) } }
        func same(_ a: [([Float], UInt64?)?], _ b: [([Float], UInt64?)?]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { (x: ([Float], UInt64?)?, y: ([Float], UInt64?)?) -> Bool in x?.0 == y?.0 && x?.1 == y?.1 }
        }
        let found = try inParallel()
        if RoutingTuning.verifies {
            RoutingTuning.expectAgreement(found, parallel: inParallel, plain: inTurn, same: same, "thumbnail features computed in parallel differ")
        }
        return found
    }

#if canImport(Vision)
    /// The feature and pixel hash of one JPEG thumbnail. Throws when Vision cannot run this revision here.
    static func features(thumbnail url: URL) throws -> ([Float], UInt64?) {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, (1...2_097_152).contains(size),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) >= 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width <= 2_048, image.height <= 2_048 else { throw AIPhotoError.invalidImage }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = CGImagePropertyOrientation(rawValue: (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1) ?? .up
        return (try vector(image: image, orientation: orientation), differenceHash(image, orientation: orientation))
    }

    static func vector(image: CGImage, orientation: CGImagePropertyOrientation = .up) throws -> [Float] {
        guard VNGenerateImageFeaturePrintRequest.supportedRevisions.contains(revision) else { throw AIPhotoError.invalidImage }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = revision
        request.imageCropAndScaleOption = .scaleFit
        try VNImageRequestHandler(cgImage: image, orientation: orientation).perform([request])
        guard let result = request.results?.first, result.requestRevision == revision, result.elementType == .float,
              (1...4096).contains(result.elementCount), result.data.count == result.elementCount * MemoryLayout<Float>.size else {
            throw AIPhotoError.invalidImage
        }
        let vector = result.data.withUnsafeBytes { bytes in (0..<result.elementCount).map { bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        guard vector.allSatisfy(\.isFinite) else { throw AIPhotoError.invalidImage }
        return vector
    }

    /// A 64-bit difference hash: the picture averaged down to 9 × 8 grey cells, one bit per pair of
    /// neighbouring cells in a row (is the right one brighter). Resizing and recompression flip only
    /// a few bits. Nil for a picture too plain to say anything (most neighbours equally bright), and
    /// for a thumbnail that is not stored upright (the library's thumbnails are).
    static func differenceHash(_ image: CGImage, orientation: CGImagePropertyOrientation = .up) -> UInt64? {
        guard orientation == .up else { return nil }
        let width = 36, height = 32   // 4 × 4 pixels per cell
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return differenceHash(gray: pixels, width: width, height: height)
    }

    /// Whether the upper third of a thumbnail is dark or bright: night against daylight, when two
    /// candidates of different hours need telling apart. Nil in between, or when it cannot be read.
    static func light(thumbnail url: URL) -> SharedPhotoRecovery.Light? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, (1...2_097_152).contains(size),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width <= 2_048, image.height <= 2_048 else { return nil }
        return upperLuminance(image).flatMap(SharedPhotoRecovery.Light.init(upperLuminance:))
    }

    /// The mean grey level (0…1) of the upper third of a picture stored upright.
    static func upperLuminance(_ image: CGImage) -> Double? {
        let width = 24, height = 18
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The buffer's first rows are the top of the picture.
        let top = pixels.prefix(width * (height / 3))
        return Double(top.reduce(0) { $0 + Int($1) }) / Double(top.count) / 255
    }

#else
    /// The feature and pixel hash of one JPEG thumbnail. Throws when no feature engine runs here.
    static func features(thumbnail url: URL) throws -> ([Float], UInt64?) {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, (1...2_097_152).contains(size),
              let source = PhotoImageSource(url: url), let image = source.image(),
              image.width <= 2_048, image.height <= 2_048 else { throw AIPhotoError.invalidImage }
        let orientation = (source.properties()?[ImageKey.orientation] as? NSNumber)?.intValue ?? 1
        return (try vector(image: image, orientation: orientation), differenceHash(image, orientation: orientation))
    }

    static func vector(image: RasterImage, orientation: Int = 1) throws -> [Float] {
        guard let engine = PhotoFeatureEngines.current else { throw AIPhotoError.invalidImage }
        let vector = try engine.vector(RasterOps.oriented(image, orientation))
        guard (1...4096).contains(vector.count), vector.allSatisfy(\.isFinite) else { throw AIPhotoError.invalidImage }
        return vector
    }

    /// The same 64-bit difference hash as on the Mac (see there), from the picture drawn at 36 × 32 grey.
    static func differenceHash(_ image: RasterImage, orientation: Int = 1) -> UInt64? {
        guard orientation == 1 else { return nil }
        let width = 36, height = 32
        guard let pixels = RasterOps.gray(image, width: width, height: height) else { return nil }
        return differenceHash(gray: pixels, width: width, height: height)
    }

    static func light(thumbnail url: URL) -> SharedPhotoRecovery.Light? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, (1...2_097_152).contains(size),
              let image = PhotoImageSource(url: url)?.image(), image.width <= 2_048, image.height <= 2_048 else { return nil }
        return upperLuminance(image).flatMap(SharedPhotoRecovery.Light.init(upperLuminance:))
    }

    static func upperLuminance(_ image: RasterImage) -> Double? {
        let width = 24, height = 18
        guard let pixels = RasterOps.gray(image, width: width, height: height) else { return nil }
        let top = pixels.prefix(width * (height / 3))
        return Double(top.reduce(0) { $0 + Int($1) }) / Double(top.count) / 255
    }

#endif

    static func differenceHash(gray pixels: [UInt8], width: Int, height: Int) -> UInt64? {
        var cells = [[Int]](repeating: [Int](repeating: 0, count: 9), count: 8)
        for y in 0..<height { for x in 0..<width { cells[y / 4][x / 4] += Int(pixels[y * width + x]) } }
        var hash: UInt64 = 0, flat = 0
        for row in 0..<8 {
            for column in 0..<8 {
                let left = cells[row][column], right = cells[row][column + 1]
                if abs(left - right) < 2 * 16 { flat += 1 }   // under two grey levels apart on average
                hash = hash << 1 | (right > left ? 1 : 0)
            }
        }
        return flat > 40 || hash == 0 ? nil : hash
    }

    static func key(of url: URL) -> Key? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0,
              let modified = values.contentModificationDate else { return nil }
        return Key(bytes: Int64(size), modified: modified.timeIntervalSince1970)
    }

    /// One byte per component, scaled by the largest one: about 0.02 of feature distance at most.
    static func quantize(_ vector: [Float], key: Key) -> Entry {
        let peak = vector.map(abs).max() ?? 0
        let scale = peak > 0 ? peak / 127 : 1
        return Entry(key: key, scale: scale, values: vector.map { Int8(max(-127, min(127, ($0 / scale).rounded()))) })
    }

    // MARK: File: magic, dimension, then per photo: 16-byte id, size, modified, scale, hash, values.

    static func load(_ url: URL) -> [UUID: Entry] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 8 else { return [:] }
        var offset = 0
        func read<T: FixedWidthInteger>(_: T.Type) -> T? {
            guard offset + MemoryLayout<T>.size <= data.count else { return nil }
            defer { offset += MemoryLayout<T>.size }
            return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        guard read(UInt32.self) == magic, let dimension = read(UInt32.self).map(Int.init), (1...4096).contains(dimension) else { return [:] }
        var entries: [UUID: Entry] = [:]
        while offset + 16 + 8 + 8 + 4 + 8 + dimension <= data.count {
            let id = data.withUnsafeBytes { bytes in UUID(uuid: bytes.loadUnaligned(fromByteOffset: offset, as: uuid_t.self)) }
            offset += 16
            guard let size = read(Int64.self), let modified = read(UInt64.self).map(Double.init(bitPattern:)),
                  let scale = read(UInt32.self).map(Float.init(bitPattern:)), scale.isFinite, scale > 0,
                  let hash = read(UInt64.self) else { return entries }
            // One copy of the bytes: a library of tens of thousands of photos is read in a moment.
            let values = data.withUnsafeBytes { bytes in Array(UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + dimension)]).bindMemory(to: Int8.self)) }
            offset += dimension
            entries[id] = Entry(key: Key(bytes: size, modified: modified), scale: scale, values: values, hash: hash)
        }
        return entries
    }

    static func save(_ entries: [UUID: Entry], to url: URL) {
        guard let dimension = entries.values.first?.values.count else { return }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(magic); append(UInt32(dimension))
        for (id, entry) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where entry.values.count == dimension {
            withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
            append(entry.key.bytes); append(entry.key.modified.bitPattern); append(entry.scale.bitPattern); append(entry.hash)
            entry.values.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        let folder = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try? ReplaceableFile.write(data, to: url)
    }
}
