import Foundation
#if canImport(MapKit)
import ImageIO
import MapKit
import UniformTypeIdentifiers
#endif

/// Makes the map pictures of a book off the main thread, a few at a time, and keeps them for as
/// long as the book is being edited: making the preview again (or saving after it) asks Apple Maps
/// only for an area it has not drawn yet. A picture that cannot be made is simply missing, and the
/// book prints that map as a schematic; nothing here fails an export.
public actor BookMapSnapshots {
    public typealias Source = @Sendable (BookMapFrame) async -> BookMapBackground?
    /// The picture's size in points: about 1.6 times the printed figure, so street names stay
    /// readable on paper while the picture stays small enough to keep a hundred of.
    public static let pictureSize = CGSize(width: 800, height: (800 / BookMapFrame.aspect).rounded())
    /// MapKit draws at most half the world's width in one picture, whatever its size, and near that
    /// width it may show a little less than asked. A wider map (an ocean crossing, a trip around
    /// the globe) is joined from a few pictures. The same holds for its height.
    public static let widestPicture = 0.45

    private var cache: [BookMapFrame: BookMapBackground] = [:]
    private var order: [BookMapFrame] = []
    private let limit: Int
    private let source: Source

    /// - Parameters:
    ///   - limit: how many pictures are kept; the oldest is dropped first.
    ///   - source: where a picture comes from. The default asks MapKit; a test gives its own.
    public init(limit: Int = 256, source: @escaping Source = BookMapSnapshots.snapshot) {
        self.limit = max(1, limit); self.source = source
    }

    /// The pictures for the book's maps, by map ID. At most `concurrency` are in the making at once.
    /// Cancelling the calling task stops the ones under way and returns what is already there.
    /// When the first few all fail (no network), the rest are not asked for.
    public func backgrounds(for book: BookSnapshot, concurrency: Int = 3) async -> [UUID: BookMapBackground] {
        var result: [UUID: BookMapBackground] = [:]
        var waiting: [BookMapFrame: [UUID]] = [:], frames: [BookMapFrame] = []
        for plan in book.mapPlans {
            if let kept = cache[plan.frame] { result[plan.id] = kept; continue }
            if waiting[plan.frame] == nil { frames.append(plan.frame) }
            waiting[plan.frame, default: []].append(plan.id)
        }
        guard !frames.isEmpty, !Task.isCancelled else { return result }
        let source = source
        var made = 0, failed = 0
        await withTaskGroup(of: (BookMapFrame, BookMapBackground?).self) { group in
            var next = frames.makeIterator()
            for _ in 0..<max(1, concurrency) {
                guard let frame = next.next() else { break }
                group.addTask { (frame, await source(frame)) }
            }
            for await (frame, picture) in group {
                if let picture {
                    made += 1
                    keep(picture, for: frame)
                    for id in waiting[frame] ?? [] { result[id] = picture }
                } else { failed += 1 }
                if Task.isCancelled || (made == 0 && failed >= 3) { group.cancelAll(); continue }
                if let frame = next.next() { group.addTask { (frame, await source(frame)) } }
            }
        }
        return result
    }

    private func keep(_ picture: BookMapBackground, for frame: BookMapFrame) {
        if cache.updateValue(picture, forKey: frame) == nil { order.append(frame) }
        while order.count > limit { cache[order.removeFirst()] = nil }
    }

    /// The pictures a frame is asked for in: itself, or a grid of equal parts (west to east, north
    /// to south) when it is wider or taller than one picture can show. Each part is asked a little
    /// larger than its share, because MapKit may show slightly less or shift a picture; the overlap
    /// keeps the joined map whole. Nothing for a frame no flat map shows.
    static func tiles(of frame: BookMapFrame) -> [BookMapFrame] {
        guard frame.width > 0, frame.height > 0, frame.width <= 1.000_001, frame.height <= 1.000_001 else { return [] }
        guard frame.width > widestPicture || frame.height > widestPicture else { return [frame] }
        let extra = 0.08
        func parts(_ length: Double) -> Int { length > widestPicture / (1 + 2 * extra) ? Int((length * (1 + 2 * extra) / widestPicture).rounded(.up)) : 1 }
        let columns = parts(frame.width), rows = parts(frame.height)
        let wide = frame.width / Double(columns), tall = frame.height / Double(rows)
        return (0..<rows).flatMap { row -> [BookMapFrame] in
            let top = max(0, frame.y + Double(row) * tall - tall * extra), bottom = min(1, frame.y + Double(row + 1) * tall + tall * extra)
            return (0..<columns).map { column in
                let x = frame.x + Double(column) * wide - wide * extra
                return BookMapFrame(x: x - floor(x), y: top, width: wide * (1 + 2 * extra), height: bottom - top)
            }
        }
    }

#if canImport(MapKit)
    /// One picture from MapKit: a flat, light standard map without points of interest. Nil when
    /// MapKit cannot draw it (offline), when it takes longer than `timeout`, or when cancelled.
    public static func snapshot(_ frame: BookMapFrame) async -> BookMapBackground? {
        await snapshot(frame, timeout: 25)
    }

    static func snapshot(_ frame: BookMapFrame, timeout: TimeInterval) async -> BookMapBackground? {
        let tiles = tiles(of: frame)
        guard tiles.count > 1 else { return await picture(frame, size: pictureSize, timeout: timeout) }
        var parts: [BookMapBackground] = []
        for tile in tiles {
            // Each part is as sharp as a single picture of its share of the figure.
            let size = CGSize(width: (pictureSize.width * tile.width / frame.width).rounded(), height: (pictureSize.height * tile.height / frame.height).rounded())
            guard let part = await picture(tile, size: size, timeout: timeout) else { return nil }
            parts.append(part)
        }
        return joined(parts, asked: frame)
    }

    /// One picture of the asked area from the parts made for it, each drawn where its own area falls.
    static func joined(_ parts: [BookMapBackground], asked: BookMapFrame) -> BookMapBackground? {
        let images = parts.compactMap { part -> (CGImage, BookMapFrame)? in
            guard let source = CGImageSourceCreateWithData(part.image as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), part.frame.width > 0, part.frame.height > 0 else { return nil }
            return (image, part.frame)
        }
        guard !images.isEmpty, images.count == parts.count, asked.width > 0, asked.height > 0 else { return nil }
        // As many pixels for the whole as the parts have for their own areas, within reason.
        let density = images.map { Double($0.0.width) / $0.1.width }.max() ?? 0
        let width = Int(min(3200, max(1, (density * asked.width).rounded())))
        let height = Int(max(1, (Double(width) * asked.height / asked.width).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.97, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        for (image, frame) in images {
            // The copy of the world that puts this part inside the asked area.
            var x = frame.x - asked.x
            x += (asked.width / 2 - (x + frame.width / 2)).rounded()
            let rect = CGRect(x: x / asked.width * Double(width), y: (1 - (frame.y - asked.y + frame.height) / asked.height) * Double(height),
                width: frame.width / asked.width * Double(width), height: frame.height / asked.height * Double(height))
            context.draw(image, in: rect)
        }
        guard let whole = context.makeImage(), let data = jpeg(whole) else { return nil }
        return BookMapBackground(image: data, frame: asked)
    }

    static func picture(_ frame: BookMapFrame, size: CGSize, timeout: TimeInterval) async -> BookMapBackground? {
        guard !Task.isCancelled, frame.width > 0, frame.height > 0, frame.width <= 0.5 else { return nil }
        let world = MKMapRect.world.size.width
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: frame.x * world, y: frame.y * world, width: frame.width * world, height: frame.height * world)
        options.size = size
        options.appearance = NSAppearance(named: .aqua)
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        configuration.pointOfInterestFilter = .excludingAll
        configuration.showsTraffic = false
        options.preferredConfiguration = configuration
        let work = Work(MKMapSnapshotter(options: options))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard work.wait(continuation) else { return }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { work.finish(nil) }
                work.snapshotter.start(with: DispatchQueue.global(qos: .userInitiated)) { snapshot, _ in
                    work.finish(snapshot.flatMap { background($0, asked: frame) })
                }
            }
        } onCancel: { work.finish(nil) }
    }

    /// One snapshot under way. It ends once: with its picture, or with nothing when it is cancelled
    /// or late, which also stops MapKit's work.
    private final class Work: @unchecked Sendable {
        let snapshotter: MKMapSnapshotter
        private let lock = NSLock()
        private var continuation: CheckedContinuation<BookMapBackground?, Never>?
        private var finished = false
        init(_ snapshotter: MKMapSnapshotter) { self.snapshotter = snapshotter }

        /// False when the work already ended (cancelled before it began): the caller has its answer.
        func wait(_ continuation: CheckedContinuation<BookMapBackground?, Never>) -> Bool {
            lock.lock()
            if finished { lock.unlock(); continuation.resume(returning: nil); return false }
            self.continuation = continuation
            lock.unlock()
            return true
        }
        func finish(_ picture: BookMapBackground?) {
            lock.lock()
            let first = !finished, waiting = continuation
            finished = true; continuation = nil
            lock.unlock()
            guard first else { return }
            if picture == nil { snapshotter.cancel() }
            waiting?.resume(returning: picture)
        }
    }

    /// The picture as JPEG data with the area it really shows, read back from where MapKit says two
    /// points of the asked area fell: MapKit may round the area, and the lines must follow the picture.
    private static func background(_ snapshot: MKMapSnapshotter.Snapshot, asked: BookMapFrame) -> BookMapBackground? {
        let size = snapshot.image.size
        guard size.width > 0, size.height > 0, let image = snapshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        func point(_ u: Double, _ v: Double) -> CGPoint {
            snapshot.point(for: CLLocationCoordinate2D(latitude: BookMapFrame.latitude(y: asked.y + asked.height * v),
                longitude: BookMapFrame.longitude(x: asked.x + asked.width * u)))
        }
        let a = point(0.25, 0.25), b = point(0.75, 0.75)
        let perX = Double(b.x - a.x) / (asked.width / 2), perY = Double(b.y - a.y) / (asked.height / 2)
        guard perX.isFinite, perY.isFinite, perX > 0, perY != 0 else { return nil }
        // The picture's vertical axis may run up or down; either way its two edges give the area.
        let edge = asked.y + asked.height / 4 - Double(a.y) / perY, other = edge + Double(size.height) / perY
        let frame = BookMapFrame(x: asked.x + asked.width / 4 - Double(a.x) / perX, y: min(edge, other),
            width: Double(size.width) / perX, height: abs(Double(size.height) / perY))
        // A picture that shows clearly less than the asked area would cut the day's lines off.
        guard frame.width >= asked.width * 0.9, frame.height >= asked.height * 0.9 else { return nil }
        guard let data = jpeg(image) else { return nil }
        return BookMapBackground(image: data, frame: frame)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }
#else
    /// No map pictures are drawn here yet (MapKit is Apple's), so every map prints as the schematic
    /// with its note, as it does on a Mac that is offline. A tile renderer can be given as `source`.
    public static func snapshot(_ frame: BookMapFrame) async -> BookMapBackground? { nil }
#endif
}
