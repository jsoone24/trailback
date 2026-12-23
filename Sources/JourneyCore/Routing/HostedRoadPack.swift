import Crypto
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation

/// Where the bytes of a hosted road pack come from: a folder on this Mac now, a host answering range
/// requests behind a kept copy of the chunks later.
public protocol HostedRoadPackSource: Sendable {
    /// Bytes `range` of the pack's file `name`. The pack checks what comes back (its length, and the
    /// hash of each chunk), so a source only fetches; it is always asked for whole chunks.
    func read(_ name: String, _ range: Range<Int>) throws -> Data
}

/// A pack's files in a folder. Read with plain reads and never mapped into memory, as the road store is:
/// a drive unplugged mid-read gives an error, not a crash.
public struct HostedRoadPackFolder: HostedRoadPackSource {
    public let folder: URL
    public init(_ folder: URL) { self.folder = folder }

    /// The bytes of the range that the file holds: fewer than asked when the file ends first.
    public func read(_ name: String, _ range: Range<Int>) throws -> Data {
        let descriptor = systemOpen(folder.appending(path: name).path, O_RDONLY)
        guard descriptor >= 0 else {
            switch errno {
            case EPERM, EACCES: throw OfflineRoadStore.Unavailable.permission
            case ENOENT, ENOTDIR: throw OfflineRoadStore.Unavailable.missing
            default: throw OfflineRoadStore.Unavailable.io
            }
        }
        defer { systemClose(descriptor) }
        var data = Data(count: range.count)
        var done = 0
        while done < range.count {
            let got = data.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return 0 }
                return systemPositionalRead(descriptor, base + done, range.count - done, range.lowerBound + done)
            }
            if got < 0 {
                if errno == EINTR { continue }
                throw OfflineRoadStore.Unavailable.io
            }
            if got == 0 { break }
            done += got
        }
        data.removeLast(range.count - done)
        return data
    }
}

/// The road store's blocks laid out as static files a host can serve with range requests, so an area is
/// answered with the document `OfflineRoadStore.osmXML` gives for it without the store being on this Mac.
///
/// A pack is three kinds of file in a folder; every number is little-endian.
///
/// `roads.dir`, read whole. Its SHA-256 in lowercase hex is the pack's id.
/// - magic "JRNYRPK1" (8 bytes), format u32 = 1
/// - build id, 32 bytes: the store's build id (64 hex digits) as the bytes the digits spell
/// - osm_base: u16 length, then UTF-8
/// - coverage: south, west, north, east, i32 each, in 1e-7 degrees
/// - idx_bytes u64, idx_chunk_log2 u8, blk_chunk_log2 u8, max_length u32, max_raw_size u32
///   (the longest block as stored, and the largest raw size)
/// - part_count u16, then the size of each part, u64
/// - entry_count u32, then the directory entries, 32 bytes each: cell_lat i16, cell_lon i16, group u8,
///   three unused bytes, first u32 and count u32 (in index entries), and the box that holds every box of
///   the run: min_lon, max_lon, min_lat, max_lat, i32 each (the R*Tree's column order)
/// - the first 16 bytes of the SHA-256 of each chunk of `roads.idx`, then of each chunk of each part in
///   order. Chunks are counted from the start of each file, so the last chunk of a file is short.
///
/// `roads.idx`, 32-byte entries, one for each row of the store's R*Trees: box (min_lon, max_lon, min_lat,
/// max_lat, i32 each), offset u64, length u32, raw_size u32. The offset counts through the parts put end
/// to end. There is no block id: the blocks are written in id order, so offset order is id order. A block
/// across the antimeridian has two rows, so two entries with the same offset. Each entry is filed under
/// the 1-degree cell of the centre of its own box (`cell(of:)`); the entries are sorted by cell
/// (`cellOrder`), then group, then offset, and a directory entry names one run of one cell and group.
///
/// `roads.blk.000`, `.001`, …: the blocks exactly as the store keeps them (LZ4), in id order. A block may
/// lie across chunks but never across parts.
public struct HostedRoadPack: Sendable {
    public static let directoryName = "roads.dir", indexName = "roads.idx"
    public static func partName(_ index: Int) -> String { String(format: "roads.blk.%03d", index) }

    static let magic = Array("JRNYRPK1".utf8)
    static let format: UInt32 = 1
    static let entryBytes = 32, hashBytes = HostedPackChunkedFile.hashBytes
    /// Chunks from 16 bytes (tests) to 1 GiB; a chunk is held whole while it is checked.
    public static let chunkLog2s = 4...30

    public let buildID: String
    /// The time of the OpenStreetMap data, as the store it was made from gave it.
    public let osmBase: String
    public let coverage: E7Box
    /// The SHA-256 of `roads.dir`, lowercase hex: a different pack has a different id, so chunks kept
    /// from one are never taken for another's.
    public let packID: String

    let indexBytes: Int, indexChunkLog2: Int, blockChunkLog2: Int
    let maximumLength: Int, maximumRawSize: Int
    let partSizes: [Int]
    /// Where each part starts among the parts put end to end, and after the last, where they end.
    let partStarts: [Int]
    let cells: [Cell]
    /// The chunk hashes, 16 bytes each: the index's, then each part's.
    let hashes: [UInt8]
    /// The place in `hashes` of the first chunk of each file: the index is file 0, part `n` is file `n + 1`.
    let hashStarts: [Int]
    private(set) var source: any HostedRoadPackSource

    /// One directory entry: a run of index entries of one cell and one group.
    struct Cell: Equatable, Sendable {
        let lat: Int16, lon: Int16
        let group: OfflineRoadGroup
        let first: Int, count: Int
        /// The box that holds the box of every entry of the run.
        let box: OfflineRoadBounds
    }

    /// One block as the index names it: where it lies among the parts put end to end, and its raw size.
    struct Block: Equatable, Hashable, Sendable {
        let offset: Int, length: Int, rawSize: Int
    }

    // MARK: Opening

    /// Opens the pack in a folder: reads and checks `roads.dir`; nothing else is read. `expecting` is
    /// the pack id the caller trusts (`init(directory:source:expecting:)`).
    public static func open(_ folder: URL, expecting packID: String? = nil) throws -> HostedRoadPack {
        let file = folder.appending(path: directoryName)
        guard let size = WindowsFileGuard.fileSize(atPath: file.path) else { throw OfflineRoadStore.Unavailable.missing }
        let source = HostedRoadPackFolder(folder)
        return try HostedRoadPack(directory: source.read(directoryName, 0..<Int(size)), source: source, expecting: packID)
    }

    /// A pack from the bytes of its `roads.dir`, its other files read through `source`. The bytes are
    /// taken as they come from a host: not a pack, or a pack of another format, is `notAStore`; one cut
    /// short, with bytes left over, or whose sizes do not add up is `io`.
    ///
    /// Nothing inside `roads.dir` checks `roads.dir`: the chunk hashes are of the other files. A
    /// directory with one changed box still opens, and an answer then leaves out the runs that box no
    /// longer reaches, with no error. So a directory that comes from a host, or from a copy that may be
    /// damaged, is opened with `expecting`, the pack id known from somewhere trusted (the export prints
    /// it): bytes with another SHA-256 are `io`, before any of them is used. Without it the directory is
    /// taken as it is.
    public init(directory: Data, source: any HostedRoadPackSource, expecting expected: String? = nil) throws {
        let damaged = OfflineRoadStore.Unavailable.io
        let id = FileDigest.sha256(directory)
        if let expected, expected != id { throw damaged }
        var fields = OfflineRoadBytes.Fields(Array(directory))
        guard directory.count >= Self.magic.count + 4, try fields.bytes(Self.magic.count) == Self.magic[...],
              try fields.load(UInt32.self) == Self.format else { throw OfflineRoadStore.Unavailable.notAStore }
        buildID = try fields.bytes(32).map { String(format: "%02x", $0) }.joined()
        let baseLength = Int(try fields.load(UInt16.self))
        guard let base = String(bytes: try fields.bytes(baseLength), encoding: .utf8) else { throw damaged }
        osmBase = base
        let south = try fields.load(Int32.self), west = try fields.load(Int32.self), north = try fields.load(Int32.self), east = try fields.load(Int32.self)
        coverage = E7Box(south: Int64(south), west: Int64(west), north: Int64(north), east: Int64(east))
        indexBytes = try fields.size()
        indexChunkLog2 = Int(try fields.load(UInt8.self)); blockChunkLog2 = Int(try fields.load(UInt8.self))
        guard indexBytes % Self.entryBytes == 0, Self.chunkLog2s.contains(indexChunkLog2), Self.chunkLog2s.contains(blockChunkLog2) else { throw damaged }
        maximumLength = Int(try fields.load(UInt32.self)); maximumRawSize = Int(try fields.load(UInt32.self))

        var sizes: [Int] = [], starts = [0], hashStarts = [0]
        var chunks = try Self.chunks(indexBytes, indexChunkLog2)
        let partCount = Int(try fields.load(UInt16.self))
        for _ in 0..<partCount {
            let size = try fields.size()
            guard size > 0 else { throw damaged }
            sizes.append(size); starts.append(try Self.sum(starts[starts.count - 1], size))
            hashStarts.append(chunks); chunks = try Self.sum(chunks, try Self.chunks(size, blockChunkLog2))
        }
        partSizes = sizes; partStarts = starts; self.hashStarts = hashStarts

        var cells: [Cell] = [], next = 0
        let count = Int(try fields.load(UInt32.self))
        guard count <= fields.left / Self.entryBytes else { throw damaged }
        cells.reserveCapacity(count)
        for _ in 0..<count {
            let lat = try fields.load(Int16.self), lon = try fields.load(Int16.self)
            guard let group = OfflineRoadGroup(rawValue: try fields.load(UInt8.self)) else { throw damaged }
            _ = try fields.bytes(3)
            let first = Int(try fields.load(UInt32.self)), length = Int(try fields.load(UInt32.self))
            // The runs lie one after another and together are the whole index.
            guard first == next, length > 0 else { throw damaged }
            next = first + length
            cells.append(Cell(lat: lat, lon: lon, group: group, first: first, count: length, box: try fields.bounds()))
        }
        guard next == indexBytes / Self.entryBytes, fields.left / Self.hashBytes == chunks, fields.left % Self.hashBytes == 0 else { throw damaged }
        self.cells = cells
        hashes = Array(try fields.bytes(fields.left))
        packID = id
        self.source = source
    }

    private static func sum(_ a: Int, _ b: Int) throws -> Int {
        let (value, overflow) = a.addingReportingOverflow(b)
        guard !overflow else { throw OfflineRoadStore.Unavailable.io }
        return value
    }

    /// How many chunks a file of `size` bytes is.
    private static func chunks(_ size: Int, _ log2: Int) throws -> Int { try sum(size, (1 << log2) - 1) >> log2 }

    // MARK: Cells

    /// The 1-degree cell an index entry is filed under: that of the centre of its own box, rounded down
    /// (so -0.5° is cell -1), and kept on the grid: latitude -90…89, longitude -180…179, so a box whose
    /// centre is at +90° or +180° goes in the last cell.
    static func cell(of box: OfflineRoadBounds) -> (lat: Int16, lon: Int16) {
        // Twice the centre, by twice a degree, without a half.
        func floored(_ sum: Int64) -> Int64 { sum >= 0 ? sum / 20_000_000 : -((-sum + 19_999_999) / 20_000_000) }
        return (Int16(min(89, max(-90, floored(Int64(box.minLat) + Int64(box.maxLat))))),
                Int16(min(179, max(-180, floored(Int64(box.minLon) + Int64(box.maxLon))))))
    }

    /// The fixed order of the cells in the index: the Hilbert index of the cell's south-west corner on the
    /// same 65536 × 65536 curve the store packs its blocks along (`OfflineRoadGeometry.hilbert`), so cells
    /// near each other on the ground are mostly near each other in the file. Two cells never share an
    /// index: a degree is more than 180 steps of that grid either way.
    static func cellOrder(lat: Int16, lon: Int16) -> UInt32 {
        OfflineRoadGeometry.hilbert(lat: Int32(lat) * 10_000_000, lon: Int32(lon) * 10_000_000)
    }

    /// Whether a box of the pack meets a box asked for, edges included: the inequality the store asks of
    /// its R*Trees (`OfflineRoadStore.Connection.blocks`).
    static func meets(_ bounds: OfflineRoadBounds, _ box: E7Box) -> Bool {
        Int64(bounds.minLon) <= box.east && Int64(bounds.maxLon) >= box.west && Int64(bounds.minLat) <= box.north && Int64(bounds.maxLat) >= box.south
    }

    // MARK: Checked reads

    /// The reads of one answer. Every byte comes through here, in whole chunks checked against the
    /// directory's hashes: a chunk shorter than the directory says, or with another hash, is an error.
    /// The chunk read last is held, since an answer reads the index and then the blocks in file order and
    /// several lie in one chunk. Used by one thread, as a store connection is.
    final class Session {
        let pack: HostedRoadPack
        private var held: (file: Int, chunk: Int, bytes: Data)?

        init(_ pack: HostedRoadPack) { self.pack = pack }

        /// Bytes `range` of a file: the index is file 0, part `n` is file `n + 1`.
        func bytes(_ file: Int, _ range: Range<Int>) throws -> Data {
            let size = file == 0 ? pack.indexBytes : pack.partSizes[file - 1]
            let log2 = file == 0 ? pack.indexChunkLog2 : pack.blockChunkLog2
            guard range.lowerBound >= 0, range.upperBound <= size else { throw OfflineRoadStore.Unavailable.io }
            var out = Data()
            guard !range.isEmpty else { return out }
            out.reserveCapacity(range.count)
            for chunk in (range.lowerBound >> log2)...((range.upperBound - 1) >> log2) {
                let start = chunk << log2, end = min(size, start + (1 << log2))
                let bytes = try self.chunk(file, chunk, start..<end)
                let from = max(range.lowerBound, start) - start, to = min(range.upperBound, end) - start
                out.append(bytes[(bytes.startIndex + from)..<(bytes.startIndex + to)])
            }
            return out
        }

        private func chunk(_ file: Int, _ index: Int, _ range: Range<Int>) throws -> Data {
            if let held, held.file == file, held.chunk == index { return held.bytes }
            let bytes = try pack.source.read(file == 0 ? HostedRoadPack.indexName : HostedRoadPack.partName(file - 1), range)
            let at = (pack.hashStarts[file] + index) * HostedRoadPack.hashBytes
            guard bytes.count == range.count,
                  SHA256.hash(data: bytes).prefix(HostedRoadPack.hashBytes).elementsEqual(pack.hashes[at..<(at + HostedRoadPack.hashBytes)]) else {
                throw OfflineRoadStore.Unavailable.io
            }
            held = (file, index, bytes)
            return bytes
        }

        /// The index entries of one directory entry, each with its own box.
        func entries(of cell: Cell) throws -> [(box: OfflineRoadBounds, block: Block)] {
            let slice = try bytes(0, (cell.first * HostedRoadPack.entryBytes)..<((cell.first + cell.count) * HostedRoadPack.entryBytes))
            var fields = OfflineRoadBytes.Fields(Array(slice))
            var entries: [(box: OfflineRoadBounds, block: Block)] = []
            entries.reserveCapacity(cell.count)
            for _ in 0..<cell.count {
                let box = try fields.bounds()
                let offset = try fields.size(), length = Int(try fields.load(UInt32.self)), rawSize = Int(try fields.load(UInt32.self))
                // What the header does not allow is refused here, before anything is read or unpacked by it.
                guard length > 0, length <= pack.maximumLength, rawSize > 0, rawSize <= pack.maximumRawSize else { throw OfflineRoadStore.Unavailable.io }
                entries.append((box, Block(offset: offset, length: length, rawSize: rawSize)))
            }
            return entries
        }

        /// A block's bytes as the store keeps them. A block lies within one part.
        func blob(_ block: Block) throws -> Data {
            let place = try pack.place(of: block)
            return try bytes(place.file, place.range)
        }
    }

    /// Where a block's bytes are: the file (part `n` is file `n + 1`) and the bytes of it. A block the
    /// parts do not hold whole is a damaged pack.
    func place(of block: Block) throws -> (file: Int, range: Range<Int>) {
        // The last part that starts at or before the block.
        var low = 0, high = partSizes.count
        while low < high {
            let middle = (low + high) / 2
            if partStarts[middle + 1] <= block.offset { low = middle + 1 } else { high = middle }
        }
        guard block.offset >= 0, low < partSizes.count, block.length <= partStarts[low + 1] - block.offset else {
            throw OfflineRoadStore.Unavailable.io
        }
        let start = block.offset - partStarts[low]
        return (low + 1, start..<(start + block.length))
    }

    /// The same pack with its files read through another source: the chunks a host sent, kept on this
    /// Mac, in place of the host itself.
    func reading(from source: any HostedRoadPackSource) -> HostedRoadPack {
        var pack = self
        pack.source = source
        return pack
    }

    // MARK: Answering

    /// Whether the pack holds the whole of the area: its box and each of its parts, by the rule of
    /// `OfflineRoadStore.covers`.
    public func covers(_ area: OpenStreetMapAreas.Area) -> Bool {
        ([area.box] + area.parts).allSatisfy { E7Box($0).map(coverage.contains) ?? false }
    }

    /// The blocks to read for the boxes, in offset order, which is the store's block id order: of the
    /// directory entries of those groups whose box meets a box, the index entries whose own box meets
    /// one, each block once. These are the blocks the store's R*Trees give for the same boxes.
    func plan(_ boxes: [E7Box], groups: [OfflineRoadGroup], session: Session? = nil) throws -> [Block] {
        let session = session ?? Session(self)
        var found: [Int: Block] = [:]
        for cell in cells where groups.contains(cell.group) && boxes.contains(where: { Self.meets(cell.box, $0) }) {
            for entry in try session.entries(of: cell) where boxes.contains(where: { Self.meets(entry.box, $0) }) {
                // The two entries of a block across the antimeridian name the same bytes.
                if let earlier = found[entry.block.offset], earlier != entry.block { throw OfflineRoadStore.Unavailable.io }
                found[entry.block.offset] = entry.block
            }
        }
        return found.values.sorted { $0.offset < $1.offset }
    }

    /// The area as the document `OfflineRoadStore.osmXML` gives for it from the store the pack was made
    /// from, byte for byte, and `OpenStreetMapAreas.TooLarge` where the store throws it: the same blocks
    /// in the same order go through the same loop. Anything that cannot be read or does not check (a
    /// chunk cut short or with another hash, a block that does not unpack) throws; a document with part
    /// of the area missing is never given.
    public func document(for area: OpenStreetMapAreas.Area, limits: OfflineRoadStore.Limits = .standard) throws -> Data {
        let boxes = try OfflineRoadStore.boxes(area)
        let session = Session(self)
        let blocks = try plan(boxes, groups: OfflineRoadStore.groups(area), session: session)
        return try OfflineRoadStore.collect(blocks, boxes: boxes, limits: limits) { ($0.rawSize, try session.blob($0)) }.document(osmBase: osmBase)
    }
}

extension OfflineRoadBytes {
    /// Reads little-endian fields of a pack file one after another; a read past the end is a damaged pack.
    struct Fields {
        let all: [UInt8]
        var at = 0
        init(_ all: [UInt8]) { self.all = all }
        var left: Int { all.count - at }

        mutating func load<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            guard left >= MemoryLayout<T>.size else { throw OfflineRoadStore.Unavailable.io }
            defer { at += MemoryLayout<T>.size }
            return all.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: T.self)) }
        }
        mutating func bytes(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, left >= count else { throw OfflineRoadStore.Unavailable.io }
            defer { at += count }
            return all[at..<(at + count)]
        }
        /// A u64 size or offset, which this Mac must be able to count to.
        mutating func size() throws -> Int {
            guard let value = Int(exactly: try load(UInt64.self)) else { throw OfflineRoadStore.Unavailable.io }
            return value
        }
        /// A box in the R*Tree's column order: min_lon, max_lon, min_lat, max_lat.
        mutating func bounds() throws -> OfflineRoadBounds {
            let minLon = try load(Int32.self), maxLon = try load(Int32.self), minLat = try load(Int32.self), maxLat = try load(Int32.self)
            return OfflineRoadBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        }
    }

    /// A box in the R*Tree's column order, as `Fields.bounds` reads it.
    static func put(_ box: OfflineRoadBounds, _ out: inout [UInt8]) {
        for value in [box.minLon, box.maxLon, box.minLat, box.maxLat] { putLE(value, &out) }
    }
}

// MARK: - Export

/// Writes one file of a hosted pack (roads or places), taking the hash of each chunk as its bytes go by:
/// the first `hashBytes` bytes of the SHA-256 of each chunk, counted from the start of the file, so the
/// last chunk is short. A write that fails throws what `failure` makes of the file's path.
final class HostedPackChunkedFile {
    /// How many bytes of a chunk's SHA-256 a pack's directory keeps.
    static let hashBytes = 16
    private let handle: FileHandle
    private let url: URL
    private let chunk: Int
    private let failure: (String) -> Error
    private var hasher = SHA256(), inChunk = 0, pending = Data()
    private(set) var size = 0
    private(set) var hashes: [UInt8] = []

    init(_ url: URL, chunkLog2: Int, failure: @escaping (String) -> Error) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else {
            throw failure(url.path)
        }
        self.handle = handle; self.url = url; chunk = 1 << chunkLog2; self.failure = failure
    }

    func write(_ data: Data) throws {
        var rest = data[...]
        while !rest.isEmpty {
            let taken = rest.prefix(chunk - inChunk)
            hasher.update(data: taken)
            inChunk += taken.count; rest = rest.dropFirst(taken.count)
            if inChunk == chunk { seal() }
        }
        pending.append(data); size += data.count
        if pending.count >= 1 << 20 { try flush() }
    }

    func close() throws {
        if inChunk > 0 { seal() }
        try flush()
        do { try handle.close() } catch { throw failure(url.path) }
    }

    private func seal() {
        hashes += hasher.finalize().prefix(Self.hashBytes)
        hasher = SHA256(); inChunk = 0
    }
    private func flush() throws {
        guard !pending.isEmpty else { return }
        do { try handle.write(contentsOf: pending) } catch { throw failure(url.path) }
        pending.removeAll(keepingCapacity: true)
    }
}

extension HostedRoadPack {
    public struct ExportOptions: Sendable {
        /// The most bytes one part may hold: just under 2 GiB, so any host takes a part as one file.
        public var partBytes = Int(Int32.max)
        /// 64 KiB chunks, for the index and for the parts. Measured on the whole world's pack against
        /// one-week trips: smaller chunks make the directory, which every user takes whole, grow faster
        /// than a trip shrinks, and larger ones make a trip take up to twice the bytes it reads.
        public var indexChunkLog2 = 16, blockChunkLog2 = 16
        /// How many random boxes of each group the finished pack is compared with the store on: at least
        /// one, so a pack is never given its name without having answered as the store does.
        public var samples = 100
        public init() {}
    }

    public struct ExportReport: Sendable, Equatable {
        /// For each group, how many blocks it has and how many index entries (a block across the
        /// antimeridian has two).
        public struct Group: Sendable, Equatable {
            public let name: String
            public var blocks = 0, entries = 0
        }
        public var groups: [Group] = []
        public var packID = ""
        public var parts = 0, cells = 0
        public var blockBytes = 0, indexBytes = 0, directoryBytes = 0
        /// Blocks read back from the pack and found the same as the store's.
        public var blocksCompared = 0
        /// Boxes whose blocks by the pack's index were the R*Trees' blocks, and areas whose document from
        /// the pack was the store's (`tooLarge` of them too large for one document, from both alike).
        public var boxesCompared = 0, documentsCompared = 0, tooLarge = 0
    }

    public enum ExportError: Error, LocalizedError, Equatable {
        /// Nothing was written: the destination is taken, or an option cannot be used.
        case refused(String)
        /// The store is not as the builder writes it, so no pack is made of it and what was written is removed.
        case store(String)
        /// A file of the pack could not be written.
        case io(String)
        /// The finished pack does not answer as the store does; it is left as `<out>.part`.
        case mismatch(String)
        public var errorDescription: String? {
            switch self {
            case .refused(let what): what
            case .store(let what): "오프라인 지도가 예상한 모양이 아닙니다: \(what)"
            case .io(let what): "도로 묶음을 쓰지 못했습니다: \(what)"
            case .mismatch(let what): "도로 묶음이 오프라인 지도와 다르게 답합니다: \(what)"
            }
        }
    }

    /// One row of an R*Tree on its way into the index: its cell, its group, the block it names (by its
    /// place in id order) and its box.
    private struct Row {
        let order: UInt32, lat: Int16, lon: Int16, group: UInt8, block: UInt32
        let box: OfflineRoadBounds
    }

    /// Makes the pack of a store in a new folder `out`, written as `<out>.part` and renamed once it has
    /// been checked; an `out` that exists is refused. `log` is told the counts as they are known.
    ///
    /// Checked while writing: the store's blocks are numbered upwards, each has one row in the R*Tree of
    /// its own group and none elsewhere (and at most one second row, with the negative id), and the
    /// blocks lie one after another and add up to the parts. Checked afterwards, on the files as written
    /// and through the reader the app uses: every index entry is under the cell of its own box and inside
    /// its run's box, every block read back is the store's, and for `samples` random boxes of each group
    /// the blocks the index gives are the R*Tree's and the document of an area around it is the store's,
    /// byte for byte. A tree with fewer rows than `samples` is compared on every row, and a tree that
    /// gives fewer boxes than that is a difference, as is an area neither the store nor the pack can
    /// answer. Any difference throws and leaves `<out>.part` for a look. A store that cannot be laid out
    /// as asked (a block larger than a part) or that is not as the builder writes it (`refused`, `store`)
    /// leaves nothing: the files written so far are removed.
    @discardableResult
    public static func export(store url: URL, to out: URL, options: ExportOptions = ExportOptions(),
                              log: (String) -> Void = { _ in }) throws -> ExportReport {
        let files = FileManager.default
        guard chunkLog2s.contains(options.indexChunkLog2), chunkLog2s.contains(options.blockChunkLog2), options.partBytes > 0 else {
            throw ExportError.refused("조각 크기는 2의 \(chunkLog2s.lowerBound)…\(chunkLog2s.upperBound)제곱, 묶음 크기는 1바이트 이상이어야 합니다.")
        }
        guard sampleCounts.contains(options.samples) else {
            throw ExportError.refused("비교할 상자 수(samples)는 \(sampleCounts.lowerBound)…\(sampleCounts.upperBound)이어야 합니다.")
        }
        guard !files.fileExists(atPath: out.path) else { throw ExportError.refused("이미 있습니다: \(out.path)") }
        let store = try OfflineRoadStore.open(url)

        // A folder left by a run that stopped is used again only if nothing but a pack's files is in it
        // (`packFiles`), and only those are removed.
        let folder = URL(fileURLWithPath: out.path + ".part", isDirectory: true)
        if files.fileExists(atPath: folder.path) {
            guard let left = packFiles(in: folder) else { throw ExportError.refused("도로 묶음이 아닌 파일이 있습니다: \(folder.path)") }
            for name in left {
                do { try files.removeItem(at: folder.appending(path: name)) } catch { throw ExportError.io(folder.appending(path: name).path) }
            }
        }
        do { try files.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw ExportError.io(folder.path) }
        do {
            let report = try write(store, into: folder, options: options, log: log)
            do { try files.moveItem(at: folder, to: out) } catch { throw ExportError.io(out.path) }
            return report
        } catch let error as ExportError {
            // No pack is made of a store that is refused or is not a store as built, so nothing is left
            // of one; a pack that was written and differs stays for a look.
            switch error {
            case .refused, .store:
                for name in packFiles(in: folder) ?? [] { try? files.removeItem(at: folder.appending(path: name)) }
                rmdir(folder.path)
            case .io, .mismatch: break
            }
            throw error
        }
    }

    /// How many random boxes of each group an export may be asked to compare: never none.
    public static let sampleCounts = 1...1_000_000

    /// The names in a folder when all of them are a pack's files; nil when anything else is there. A
    /// pack's file is a plain file (not a folder, not a link) named `roads.dir`, `roads.idx` or as
    /// `partName` names a part: a name that only starts like a part's is somebody else's.
    private static func packFiles(in folder: URL) -> [String]? {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names {
            let part = name.hasPrefix("roads.blk.") ? Int(name.dropFirst("roads.blk.".count)) : nil
            let named = name == directoryName || name == indexName || part.map { $0 >= 0 && $0 <= Int(UInt16.max) && partName($0) == name } == true
            // The attributes are the entry's own: a link is not followed.
            let type = (try? files.attributesOfItem(atPath: folder.appending(path: name).path))?[.type] as? FileAttributeType
            guard named, type == .typeRegular else { return nil }
        }
        return names
    }

    /// Writes the pack's files into `folder` and checks them against the store (`export`).
    private static func write(_ store: OfflineRoadStore, into folder: URL, options: ExportOptions, log: (String) -> Void) throws -> ExportReport {
        let files = FileManager.default
        let connection = try OfflineRoadStore.Connection(store.url)
        guard let buildID = hexBytes(store.buildID), buildID.count == 32 else { throw ExportError.store("build_id \(store.buildID)") }
        let base = Array(store.osmBase.utf8)
        guard base.count <= Int(UInt16.max) else { throw ExportError.store("osm_base") }

        // 1. The blocks, in id order, into parts.
        var ids: [Int64] = [], offsets: [Int] = [], lengths: [UInt32] = [], rawSizes: [UInt32] = [], groups: [UInt8] = []
        var partSizes: [Int] = [], partHashes: [UInt8] = []
        typealias ChunkedFile = HostedPackChunkedFile
        var part: ChunkedFile?
        var total = 0
        func closePart() throws {
            guard let current = part else { return }
            try current.close()
            partSizes.append(current.size); partHashes += current.hashes
            part = nil
        }
        try connection.eachBlock { id, group, rawSize, data in
            guard id > ids.last ?? 0, let group = UInt8(exactly: group), OfflineRoadGroup(rawValue: group) != nil,
                  let rawSize = UInt32(exactly: rawSize), rawSize > 0, let length = UInt32(exactly: data.count) else {
                throw ExportError.store("block \(id)")
            }
            guard data.count <= options.partBytes else { throw ExportError.refused("블록 \(id)(\(data.count)바이트)이 묶음 하나보다 큽니다.") }
            if let current = part, current.size + data.count > options.partBytes { try closePart() }
            if part == nil {
                guard partSizes.count < Int(UInt16.max) else { throw ExportError.refused("묶음이 너무 많습니다. --part-bytes를 키워 주세요.") }
                part = try ChunkedFile(folder.appending(path: partName(partSizes.count)), chunkLog2: options.blockChunkLog2) { ExportError.io($0) }
            }
            try part?.write(data)
            ids.append(id); offsets.append(total); lengths.append(length); rawSizes.append(rawSize); groups.append(group)
            total += data.count
        }
        try closePart()
        guard partSizes.reduce(0, +) == total, ids.count <= Int(UInt32.max) else { throw ExportError.store("blocks") }
        /// Where a block id is in id order, if the store has it.
        func position(of id: Int64) -> Int? {
            var low = 0, high = ids.count
            while low < high {
                let middle = (low + high) / 2
                if ids[middle] < id { low = middle + 1 } else { high = middle }
            }
            return low < ids.count && ids[low] == id ? low : nil
        }

        // 2. The rows of the three trees: every block once in its own group's, perhaps once more with the negative id.
        var rows: [Row] = []
        rows.reserveCapacity(ids.count)
        var firstRows = [UInt8](repeating: 0, count: ids.count), secondRows = [UInt8](repeating: 0, count: ids.count)
        var report = ExportReport()
        for group in OfflineRoadGroup.allCases {
            var counted = ExportReport.Group(name: group.tree)
            try connection.eachBox(of: group.tree) { id, box in
                guard id != 0, id != .min, let block = position(of: abs(id)), groups[block] == group.rawValue,
                      (id > 0 ? firstRows[block] : secondRows[block]) == 0 else { throw ExportError.store("\(group.tree) \(id)") }
                if id > 0 { firstRows[block] = 1; counted.blocks += 1 } else { secondRows[block] = 1 }
                counted.entries += 1
                let own = Self.cell(of: box)
                rows.append(Row(order: cellOrder(lat: own.lat, lon: own.lon), lat: own.lat, lon: own.lon, group: group.rawValue, block: UInt32(block), box: box))
            }
            report.groups.append(counted)
            log("\(group.tree): 블록 \(counted.blocks)개 · 색인 \(counted.entries)줄")
        }
        if let missing = firstRows.firstIndex(of: 0) { throw ExportError.store("블록 \(ids[missing])의 상자가 없습니다") }
        guard rows.count <= Int(UInt32.max) else { throw ExportError.store("rows") }

        // 3. The index, by cell, group and offset, and the directory's runs.
        rows.sort { a, b in
            if a.order != b.order { return a.order < b.order }
            if a.lat != b.lat { return a.lat < b.lat }
            if a.lon != b.lon { return a.lon < b.lon }
            if a.group != b.group { return a.group < b.group }
            if a.block != b.block { return a.block < b.block }
            return a.box.minLon < b.box.minLon
        }
        let index = try ChunkedFile(folder.appending(path: indexName), chunkLog2: options.indexChunkLog2) { ExportError.io($0) }
        var directory: [UInt8] = [], cells = 0
        var buffer: [UInt8] = []
        var start = 0
        while start < rows.count {
            let first = rows[start]
            var end = start, union = first.box
            while end < rows.count, rows[end].lat == first.lat, rows[end].lon == first.lon, rows[end].group == first.group {
                let row = rows[end], block = Int(row.block)
                union.add(row.box)
                OfflineRoadBytes.put(row.box, &buffer)
                OfflineRoadBytes.putLE(UInt64(offsets[block]), &buffer)
                OfflineRoadBytes.putLE(lengths[block], &buffer); OfflineRoadBytes.putLE(rawSizes[block], &buffer)
                end += 1
            }
            try index.write(Data(buffer)); buffer.removeAll(keepingCapacity: true)
            OfflineRoadBytes.putLE(first.lat, &directory); OfflineRoadBytes.putLE(first.lon, &directory)
            directory += [first.group, 0, 0, 0]
            OfflineRoadBytes.putLE(UInt32(start), &directory); OfflineRoadBytes.putLE(UInt32(end - start), &directory)
            OfflineRoadBytes.put(union, &directory)
            cells += 1; start = end
        }
        try index.close()
        guard index.size == rows.count * entryBytes, cells <= Int(UInt32.max) else { throw ExportError.io(indexName) }

        // 4. The directory.
        func clamped(_ value: Int64) -> Int32 { Int32(max(Int64(Int32.min), min(Int64(Int32.max), value))) }
        var head = magic
        OfflineRoadBytes.putLE(format, &head)
        head += buildID
        OfflineRoadBytes.putLE(UInt16(base.count), &head); head += base
        for value in [store.coverage.south, store.coverage.west, store.coverage.north, store.coverage.east] { OfflineRoadBytes.putLE(clamped(value), &head) }
        OfflineRoadBytes.putLE(UInt64(index.size), &head)
        head += [UInt8(options.indexChunkLog2), UInt8(options.blockChunkLog2)]
        OfflineRoadBytes.putLE(lengths.max() ?? 0, &head); OfflineRoadBytes.putLE(rawSizes.max() ?? 0, &head)
        OfflineRoadBytes.putLE(UInt16(partSizes.count), &head)
        for size in partSizes { OfflineRoadBytes.putLE(UInt64(size), &head) }
        OfflineRoadBytes.putLE(UInt32(cells), &head)
        let whole = Data(head + directory + index.hashes + partHashes)
        do { try whole.write(to: folder.appending(path: directoryName)) } catch { throw ExportError.io(directoryName) }
        report.packID = FileDigest.sha256(whole)
        report.parts = partSizes.count; report.cells = cells
        report.blockBytes = total; report.indexBytes = index.size; report.directoryBytes = whole.count
        log("묶음 \(partSizes.count)개 \(total)바이트 · 색인 \(index.size)바이트 · 칸 목록 \(cells)줄 \(whole.count)바이트")

        // 5. The files as written, read back the way the app reads them.
        let pack = try Self.open(folder)
        func fileSize(_ name: String) -> Int? { ((try? files.attributesOfItem(atPath: folder.appending(path: name).path))?[.size] as? NSNumber)?.intValue }
        guard pack.packID == report.packID, pack.buildID == store.buildID, pack.osmBase == store.osmBase, fileSize(indexName) == index.size,
              partSizes.indices.allSatisfy({ fileSize(partName($0)) == partSizes[$0] }) else { throw ExportError.mismatch("파일 크기 또는 머리말") }
        let session = Session(pack)
        // Every index entry names a block of the store as the store has it, and every block is named.
        var named = [Bool](repeating: false, count: ids.count)
        for cell in pack.cells {
            for entry in try session.entries(of: cell) {
                let own = Self.cell(of: entry.box)
                var low = 0, high = offsets.count
                while low < high {
                    let middle = (low + high) / 2
                    if offsets[middle] < entry.block.offset { low = middle + 1 } else { high = middle }
                }
                guard own.lat == cell.lat, own.lon == cell.lon, cell.box.minLon <= entry.box.minLon, cell.box.maxLon >= entry.box.maxLon,
                      cell.box.minLat <= entry.box.minLat, cell.box.maxLat >= entry.box.maxLat, groups.indices.contains(low), groups[low] == cell.group.rawValue,
                      entry.block == Block(offset: offsets[low], length: Int(lengths[low]), rawSize: Int(rawSizes[low])) else {
                    throw ExportError.mismatch("칸 \(cell.lat),\(cell.lon)의 색인")
                }
                named[low] = true
            }
        }
        if let missing = named.firstIndex(of: false) { throw ExportError.mismatch("색인에 블록 \(ids[missing])이 없습니다") }
        var compared = 0
        try connection.eachBlock { id, _, rawSize, data in
            guard compared < ids.count, ids[compared] == id, Int(rawSizes[compared]) == rawSize,
                  try session.blob(Block(offset: offsets[compared], length: Int(lengths[compared]), rawSize: rawSize)) == data else {
                throw ExportError.mismatch("블록 \(id)")
            }
            compared += 1
        }
        guard compared == ids.count else { throw ExportError.mismatch("블록 수") }
        report.blocksCompared = compared
        log("다시 읽은 블록 \(compared)개가 모두 같습니다.")

        // 6. Random boxes of each group: the same blocks, then the same document for an area around each.
        func places(of blockIDs: Set<Int64>) -> [Int] { blockIDs.compactMap { position(of: $0).map { offsets[$0] } }.sorted() }
        for sampled in OfflineRoadStore.sampledKinds {
            let group = sampled.group
            // Every box asked for, or every row of a tree that has fewer: a comparison of nothing passes nothing.
            let sampleBoxes = try connection.randomBoxes(group.tree, count: options.samples)
            let rowCount = report.groups.first { $0.name == group.tree }?.entries ?? 0
            guard sampleBoxes.count == min(options.samples, rowCount) else {
                throw ExportError.mismatch("\(group.tree)의 상자 \(sampleBoxes.count)곳 (\(min(options.samples, rowCount))곳이어야 합니다)")
            }
            for box in sampleBoxes {
                let found = Set(try connection.blocks(in: group.tree, box))
                guard try pack.plan([box], groups: [group]).map(\.offset) == places(of: found), !found.isEmpty else {
                    throw ExportError.mismatch("\(group.tree) \(box.metaValue)의 블록")
                }
                let area = OfflineRoadStore.area(sampled.kind, around: box, degrees: sampled.degrees)
                let boxes = try OfflineRoadStore.boxes(area), asked = OfflineRoadStore.groups(area)
                var wanted = Set<Int64>()
                for other in asked { for part in boxes { wanted.formUnion(try connection.blocks(in: other.tree, part)) } }
                guard try pack.plan(boxes, groups: asked).map(\.offset) == places(of: wanted) else {
                    throw ExportError.mismatch("\(sampled.kind.rawValue) \(area.box.overpass)의 블록")
                }
                report.boxesCompared += 2
                let fromStore = Result { try store.osmXML(for: area) }, fromPack = Result { try pack.document(for: area) }
                switch (fromStore, fromPack) {
                case let (.success(a), .success(b)) where a == b: break
                case (.failure(OpenStreetMapAreas.TooLarge.tooLarge), .failure(OpenStreetMapAreas.TooLarge.tooLarge)): report.tooLarge += 1
                default: throw ExportError.mismatch("\(sampled.kind.rawValue) \(area.box.overpass)의 문서")
                }
                report.documentsCompared += 1
            }
        }
        log("상자 \(report.boxesCompared)곳의 블록과 구역 \(report.documentsCompared)곳의 문서가 같습니다 (너무 커서 나눌 곳 \(report.tooLarge)).")
        return report
    }

    /// The bytes a string of hex digits spells, lowercase only: what the directory keeps of a build id.
    private static func hexBytes(_ text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = OfflineRoadStoreBuilder.hex(digits[index]), let low = OfflineRoadStoreBuilder.hex(digits[index + 1]) else { return nil }
            bytes.append(UInt8(high << 4 | low))
        }
        return bytes.map { String(format: "%02x", $0) }.joined() == text ? bytes : nil
    }
}
