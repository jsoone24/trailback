import Crypto
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation

/// The place store's places and airports laid out as static files a host can serve with range requests,
/// so the place questions (`OfflinePlaceStore.Reader`) are answered without the store being on this Mac.
/// Stops and public-transport lines are not in a pack.
///
/// A pack is these files in a folder; every number is little-endian.
///
/// `places.dir`, read whole. Its SHA-256 in lowercase hex is the pack's id.
/// - magic "JRNYPPK1" (8 bytes), format u32 = 2
/// - build id, then osm_base: each a u16 length, then UTF-8 (the store's own)
/// - coverage: south, west, north, east, i32 each, in 1e-7 degrees
/// - chunk_log2 u8, max_length u32, max_raw_size u32 (the longest block as stored, and the largest raw size)
/// - part_count u16, then the size of each part, u64
/// - language_count u8, then for each language in code order: its code (u8 length, then ASCII), the size
///   of its `names.<code>.dir` (u32) and that file's SHA-256 (32 bytes)
/// - entry_count u32, then the entries, 32 bytes each: cell_lat i16, cell_lon i16, group u8, three unused
///   bytes, length u32, raw_size u32, and the box that holds the box of every row of the block: min_lon,
///   max_lon, min_lat, max_lat, i32 each. A block's offset among the parts put end to end is the sum of
///   the lengths before it.
/// - the first 16 bytes of the SHA-256 of each chunk of each part in order. Chunks are counted from the
///   start of each file, so the last chunk of a file is short.
///
/// `places.blk.000`, `.001`, …: one block (LZ4) for each entry, in the entries' order. A block may lie
/// across chunks but never across parts. Its rows are those of one group whose box has its centre in one
/// 1-degree cell (`HostedRoadPack.cell(of:)`), sorted by key. The groups (`Group`): settlements; squares,
/// parks, gardens and landmarks of rank 15 or more; other rows whose box is more than 0.05 degrees wide
/// or tall; airports; the rest; and the areas that name a spot by their outline (islands, protected and
/// administrative areas: every class from 11 to 19), in three groups by how far their box reaches (up
/// to 0.05, up to 0.5 and over 0.5 degrees), so each block's box stays close to its cell. The entries
/// of every group but the rest come first,
/// by cell (`HostedRoadPack.cellOrder`) and then group; the rest come after them all, by cell, so what
/// naming a trip reads lies together and the rest is never taken along with it.
///
/// A place block unpacked: a varint row count, then for each row: the key less the key before (zigzag),
/// class u8, rank u8, flags (varint), the point's latitude and longitude less the cell's south-west
/// corner (zigzag each), how far the box reaches south, north, west and east of the point (zigzag each),
/// area (varint), population (0 for none, else its zigzag plus 1), Wikidata id (0 for none, 1 and then a
/// string for one that is not "Q" and a number, else the number plus 2), the local name (0 for none,
/// else its length plus 1 and then UTF-8), and the footprint as the store keeps it (its length, 0 for
/// none, then its bytes). An airport block: a row count, then for each row: id less the id before, the
/// point, the box and the area as for a place, then IATA code, ICAO code, local name and kind as strings,
/// and the footprint.
///
/// `names.<code>.dir` and `names.<code>.blk`: the names in one language (ko, en and those of
/// `OfflineNames.otherLanguages` the store holds, each by its lowercase code), for the rows
/// that have one. The directory, read whole and checked against the hash `places.dir` lists:
/// - magic "JRNYPNM1", format u32 = 2, the code (u8 length, then ASCII)
/// - chunk_log2 u8, max_length u32, max_raw_size u32, the size of the `.blk` file u64
/// - entry_count u32, then 12 bytes for each entry of `places.dir` that has names, in order: its place
///   among those entries u32, length u32, raw_size u32 (offsets are the sum of the lengths before)
/// - the first 16 bytes of the SHA-256 of each chunk of the `.blk` file.
/// A names block unpacked: a varint count, then for each named row in order: its place in the block less
/// the place of the named row before (the first as it is), then 0 when the name is the local name, else
/// the name's length plus 1 and then UTF-8.
public struct HostedPlacePack: Sendable, Equatable {
    public static let directoryName = "places.dir"
    public static func partName(_ index: Int) -> String { String(format: "places.blk.%03d", index) }
    public static func namesDirectoryName(_ language: String) -> String { "names.\(language).dir" }
    public static func namesBlockName(_ language: String) -> String { "names.\(language).blk" }

    static let magic = Array("JRNYPPK1".utf8), namesMagic = Array("JRNYPNM1".utf8)
    /// 2 since the areas' groups were added: a reader of format 1 knows none of them.
    static let format: UInt32 = 2
    /// The formats a pack is read in: a pack of format 1 is the same but for having no areas' groups,
    /// so it answers as it did.
    static let readableFormats: ClosedRange<UInt32> = 1...format
    static let entryBytes = 32, namesEntryBytes = 12, hashBytes = HostedPackChunkedFile.hashBytes
    /// Chunks from 16 bytes (tests) to 1 GiB, as the road pack's.
    public static let chunkLog2s = HostedRoadPack.chunkLog2s
    /// A row whose box is wider or taller than this (0.05 degrees) is filed in the wide group, so the
    /// blocks of every other group reach at most half of it past their cell.
    static let wideLimit: Int64 = 500_000
    /// Landmarks of at least this rank are filed with the squares, parks and gardens; the others in the rest.
    static let landmarkRank = 15
    /// The largest block unpacked that is read (what `OfflineRoadBytes.unlz4` takes).
    static let maximumRawBytes = 64 << 20

    /// What the rows of one block are, numbered as stored.
    public enum Group: UInt8, CaseIterable, Sendable {
        /// Cities down to localities (classes 1–9).
        case settlement = 0
        /// Squares, parks and gardens of any rank, and every other landmark of rank 15 or more.
        case landmark = 1
        /// Rows of any class whose box is wider or taller than 0.05 degrees.
        case wide = 2
        case airport = 3
        /// Landmarks under rank 15: read only by questions that ask for every place.
        case rest = 4
        /// Islands, islets, protected and administrative areas (classes 11–19) whose box reaches at
        /// most 0.05 degrees, at most 0.5 degrees, and further.
        case area = 5, areaWide = 6, areaVast = 7

        static let areas: Set<Group> = [.area, .areaWide, .areaVast]

        var letter: String {
            switch self {
            case .settlement: "S"; case .landmark: "L"; case .wide: "W"; case .airport: "A"; case .rest: "R"
            case .area: "B"; case .areaWide: "BW"; case .areaVast: "BV"
            }
        }
    }

    public let buildID: String
    /// The time of the OpenStreetMap data, as the store it was made from gave it.
    public let osmBase: String
    public let coverage: E7Box
    /// The SHA-256 of `places.dir`, lowercase hex.
    public let packID: String
    /// The languages the pack has names in, in code order.
    public var listedLanguages: [String] { listed.map(\.code) }
    /// The languages whose names this pack was opened with and gives.
    public var languages: [String] { names.map(\.language) }
    /// The bytes of the pack's files: the directory, the parts, and the names of the languages opened.
    public var sizeBytes: Int { directoryBytes + partStarts[partStarts.count - 1] + names.reduce(0) { $0 + $1.directoryBytes + $1.size } }

    let directoryBytes: Int
    let chunkLog2: Int, maximumLength: Int, maximumRawSize: Int
    let partSizes: [Int]
    /// Where each part starts among the parts put end to end, and after the last, where they end.
    let partStarts: [Int]
    let listed: [Listed]
    let entries: [Entry]
    /// The chunk hashes of the parts, 16 bytes each, and the place in them of the first chunk of each part.
    let hashes: [UInt8]
    let hashStarts: [Int]
    let names: [Names]
    let finder: Finder
    private(set) var source: any HostedRoadPackSource

    /// One language as `places.dir` lists it.
    struct Listed: Equatable, Sendable {
        let code: String, size: Int, digest: String
    }

    /// One directory entry: the block of one cell and one group.
    struct Entry: Equatable, Sendable {
        let lat: Int16, lon: Int16
        let group: Group
        /// Where the block lies among the parts put end to end.
        let offset: Int, length: Int, rawSize: Int
        /// The box that holds the box of every row of the block.
        let box: OfflineRoadBounds
    }

    /// A names block: where it lies in its language's `.blk` file.
    struct NamesBlock: Equatable, Sendable {
        let offset: Int, length: Int, rawSize: Int
    }

    /// One language's `names.<code>.dir`.
    struct Names: Equatable, Sendable {
        let language: String
        let directoryBytes: Int
        let chunkLog2: Int
        /// The size of the `.blk` file.
        let size: Int
        /// The names block of an entry of `places.dir`, by the entry's place; none for an entry no row of
        /// which has a name in this language.
        let blocks: [Int: NamesBlock]
        let hashes: [UInt8]
        var file: File { File(name: HostedPlacePack.namesBlockName(language), size: size, chunkLog2: chunkLog2, hashes: hashes, hashStart: 0) }
    }

    /// One file read in checked chunks: its name, size and chunk size, and where its chunk hashes are.
    struct File {
        let name: String, size: Int, chunkLog2: Int
        let hashes: [UInt8], hashStart: Int
    }

    /// Two packs are the same when they are the same `places.dir` opened with the same languages,
    /// wherever their bytes come from.
    public static func == (a: HostedPlacePack, b: HostedPlacePack) -> Bool {
        a.packID == b.packID && a.names == b.names
    }

    // MARK: Opening

    /// Opens the pack in a folder: reads and checks `places.dir` and the directory of each of `languages`
    /// the pack has; nothing else is read. `expecting` is the pack id the caller trusts
    /// (`init(directory:names:source:expecting:)`). A folder with no pack, or one that lacks the directory
    /// of a language it lists, is `missing`.
    public static func open(_ folder: URL, expecting packID: String? = nil, languages: [String] = ["ko", "en"]) throws -> HostedPlacePack {
        try mapped {
            let source = HostedRoadPackFolder(folder)
            func whole(_ name: String) throws -> Data {
                guard let size = WindowsFileGuard.fileSize(atPath: folder.appending(path: name).path) else { throw OfflineRoadStore.Unavailable.missing }
                return try source.read(name, 0..<Int(size))
            }
            let directory = try whole(directoryName)
            // The directory alone says which languages there are.
            let bare = try HostedPlacePack(parsing: directory, names: [:], source: source, expecting: packID)
            var given: [String: Data] = [:]
            for language in Set(languages) where bare.listedLanguages.contains(language) { given[language] = try whole(namesDirectoryName(language)) }
            return try HostedPlacePack(parsing: directory, names: given, source: source, expecting: packID)
        }
    }

    /// A pack from the bytes of its `places.dir` and of the `names.<code>.dir` of the languages to read
    /// (by code), its other files read through `source`. The bytes are taken as they come from a host:
    /// not a pack, or a pack of a format it cannot read (`readableFormats`), is `notAStore`; one cut short, with bytes left over, out
    /// of order or whose sizes do not add up is `io`, and so is a language directory `places.dir` does
    /// not list or that does not have the hash it lists.
    ///
    /// Nothing inside `places.dir` checks `places.dir`: its hashes are of the other files. So a directory
    /// that comes from a host, or from a copy that may be damaged, is opened with `expecting`, the pack
    /// id known from somewhere trusted (the export prints it): bytes with another SHA-256 are `io`,
    /// before any of them is used.
    public init(directory: Data, names: [String: Data] = [:], source: any HostedRoadPackSource, expecting expected: String? = nil) throws {
        self = try Self.mapped { try HostedPlacePack(parsing: directory, names: names, source: source, expecting: expected) }
    }

    private init(parsing directory: Data, names given: [String: Data], source: any HostedRoadPackSource, expecting expected: String?) throws {
        let damaged = OfflineRoadStore.Unavailable.io
        let id = FileDigest.sha256(directory)
        if let expected, expected != id { throw damaged }
        var fields = OfflineRoadBytes.Fields(Array(directory))
        guard directory.count >= Self.magic.count + 4, try fields.bytes(Self.magic.count) == Self.magic[...],
              Self.readableFormats.contains(try fields.load(UInt32.self)) else { throw OfflineRoadStore.Unavailable.notAStore }
        func text(_ length: Int) throws -> String {
            guard let text = String(bytes: try fields.bytes(length), encoding: .utf8) else { throw damaged }
            return text
        }
        buildID = try text(Int(try fields.load(UInt16.self)))
        osmBase = try text(Int(try fields.load(UInt16.self)))
        let south = try fields.load(Int32.self), west = try fields.load(Int32.self), north = try fields.load(Int32.self), east = try fields.load(Int32.self)
        coverage = E7Box(south: Int64(south), west: Int64(west), north: Int64(north), east: Int64(east))
        chunkLog2 = Int(try fields.load(UInt8.self))
        maximumLength = Int(try fields.load(UInt32.self)); maximumRawSize = Int(try fields.load(UInt32.self))
        guard Self.chunkLog2s.contains(chunkLog2), maximumRawSize <= Self.maximumRawBytes else { throw damaged }

        var sizes: [Int] = [], starts = [0], hashStarts: [Int] = [], chunks = 0
        for _ in 0..<Int(try fields.load(UInt16.self)) {
            let size = try fields.size()
            guard size > 0 else { throw damaged }
            sizes.append(size); starts.append(try Self.sum(starts[starts.count - 1], size))
            hashStarts.append(chunks); chunks = try Self.sum(chunks, try Self.chunks(size, chunkLog2))
        }
        partSizes = sizes; partStarts = starts; self.hashStarts = hashStarts

        var listed: [Listed] = []
        for _ in 0..<Int(try fields.load(UInt8.self)) {
            let code = try text(Int(try fields.load(UInt8.self)))
            let size = Int(try fields.load(UInt32.self))
            let digest = try fields.bytes(32).map { String(format: "%02x", $0) }.joined()
            guard Self.isLanguageCode(code), listed.last.map({ $0.code < code }) ?? true else { throw damaged }
            listed.append(Listed(code: code, size: size, digest: digest))
        }
        self.listed = listed

        let count = Int(try fields.load(UInt32.self))
        guard count <= fields.left / Self.entryBytes else { throw damaged }
        var entries: [Entry] = [], next = 0, part = 0, order: UInt64?
        entries.reserveCapacity(count)
        for _ in 0..<count {
            let lat = try fields.load(Int16.self), lon = try fields.load(Int16.self)
            guard let group = Group(rawValue: try fields.load(UInt8.self)), (-90...89).contains(lat), (-180...179).contains(lon) else { throw damaged }
            _ = try fields.bytes(3)
            let length = Int(try fields.load(UInt32.self)), rawSize = Int(try fields.load(UInt32.self))
            let box = try fields.bounds()
            // The entries are in the one order an export writes, so a cell and group is there once.
            let key = Self.order(lat: lat, lon: lon, group: group)
            guard length > 0, length <= maximumLength, rawSize > 0, rawSize <= maximumRawSize, box.minLat <= box.maxLat, box.minLon <= box.maxLon,
                  order.map({ $0 < key }) ?? true else { throw damaged }
            order = key
            // The blocks lie one after another, each whole within one part.
            while part < sizes.count, starts[part + 1] <= next { part += 1 }
            guard part < sizes.count, length <= starts[part + 1] - next else { throw damaged }
            entries.append(Entry(lat: lat, lon: lon, group: group, offset: next, length: length, rawSize: rawSize, box: box))
            next += length
        }
        guard next == starts[starts.count - 1], fields.left / Self.hashBytes == chunks, fields.left % Self.hashBytes == 0 else { throw damaged }
        self.entries = entries
        hashes = Array(try fields.bytes(fields.left))
        finder = Finder(entries)

        var opened: [Names] = []
        for code in given.keys.sorted() {
            guard let bytes = given[code], let entry = listed.first(where: { $0.code == code }), bytes.count == entry.size,
                  FileDigest.sha256(bytes) == entry.digest else { throw damaged }
            opened.append(try Self.namesDirectory(bytes, language: code, entries: entries.count))
        }
        names = opened
        packID = id
        directoryBytes = directory.count
        self.source = source
    }

    /// One language's directory from its bytes, already checked against the hash `places.dir` lists.
    private static func namesDirectory(_ directory: Data, language: String, entries: Int) throws -> Names {
        let damaged = OfflineRoadStore.Unavailable.io
        var fields = OfflineRoadBytes.Fields(Array(directory))
        guard try fields.bytes(namesMagic.count) == namesMagic[...], readableFormats.contains(try fields.load(UInt32.self)),
              try fields.bytes(Int(try fields.load(UInt8.self))) == Array(language.utf8)[...] else { throw damaged }
        let log2 = Int(try fields.load(UInt8.self))
        let maximumLength = Int(try fields.load(UInt32.self)), maximumRawSize = Int(try fields.load(UInt32.self))
        let size = try fields.size()
        guard chunkLog2s.contains(log2), maximumRawSize <= maximumRawBytes else { throw damaged }
        let count = Int(try fields.load(UInt32.self))
        guard count <= fields.left / namesEntryBytes else { throw damaged }
        var blocks: [Int: NamesBlock] = [:], next = 0, last = -1
        blocks.reserveCapacity(count)
        for _ in 0..<count {
            let entry = Int(try fields.load(UInt32.self)), length = Int(try fields.load(UInt32.self)), rawSize = Int(try fields.load(UInt32.self))
            guard entry > last, entry < entries, length > 0, length <= maximumLength, rawSize > 0, rawSize <= maximumRawSize else { throw damaged }
            blocks[entry] = NamesBlock(offset: next, length: length, rawSize: rawSize)
            last = entry; next += length
        }
        guard next == size, fields.left == (try chunks(size, log2)) * hashBytes else { throw damaged }
        return Names(language: language, directoryBytes: directory.count, chunkLog2: log2, size: size, blocks: blocks, hashes: Array(try fields.bytes(fields.left)))
    }

    /// A language code as a file name carries it: 2 to 16 lowercase letters, digits or hyphens.
    static func isLanguageCode(_ code: String) -> Bool {
        (2...16).contains(code.utf8.count) && code.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
    }

    private static func sum(_ a: Int, _ b: Int) throws -> Int {
        let (value, overflow) = a.addingReportingOverflow(b)
        guard !overflow else { throw OfflineRoadStore.Unavailable.io }
        return value
    }

    /// How many chunks a file of `size` bytes is.
    private static func chunks(_ size: Int, _ log2: Int) throws -> Int { try sum(size, (1 << log2) - 1) >> log2 }

    /// The same pack with its files read through another source: the chunks a host sent, kept on this
    /// Mac, in place of the host itself.
    func reading(from source: any HostedRoadPackSource) -> HostedPlacePack {
        var pack = self
        pack.source = source
        return pack
    }

    // MARK: Errors

    /// A pack is read with the road pack's byte source and field readers, which throw the road store's
    /// errors. Whoever asks the place store sees its own: bytes that are not here (a chunk not kept on
    /// this Mac, a file that is gone) are `missing`, a folder macOS does not allow is `permission`, and
    /// everything else that does not check or unpack is `io`. Any other error passes as it is.
    static func placeError(_ error: Error) -> Error {
        switch error {
        case let error as OfflineRoadStore.Unavailable:
            switch error {
            case .missing: OfflinePlaceStore.Unavailable.missing
            case .permission: OfflinePlaceStore.Unavailable.permission
            case .notAStore: OfflinePlaceStore.Unavailable.notAStore
            case .incomplete, .io: OfflinePlaceStore.Unavailable.io
            }
        case is OfflineRoadStoreBuilder.BuildError: OfflinePlaceStore.Unavailable.io
        default: error
        }
    }

    static func mapped<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch { throw placeError(error) }
    }

    // MARK: Groups and order

    /// The group a place row is filed in. The export and the reader both go by this.
    static func group(placeClass: Int, rank: Int, box: OfflineRoadBounds) -> Group {
        switch placeClass {
        case 1...9, OfflinePlaceKinds.squareClass, 20...: break
        default: return box.exceeds(areaVastLimit) ? .areaVast : box.exceeds(wideLimit) ? .areaWide : .area
        }
        if box.exceeds(wideLimit) { return .wide }
        switch placeClass {
        case 1...9: return .settlement
        case OfflinePlaceKinds.squareClass, OfflinePlaceKinds.parkClass, OfflinePlaceKinds.gardenClass: return .landmark
        default: return rank >= landmarkRank ? .landmark : .rest
        }
    }
    /// An area whose box is wider or taller than this (0.5 degrees) is filed in `areaVast`.
    static let areaVastLimit: Int64 = 5_000_000

    /// The groups that can hold a place row of `kinds`: the wide rows always, the areas for a question
    /// that asks for islands or areas, and the rest only for one that asks for landmarks under rank 15.
    static func groups(for kinds: OfflinePlaceKinds) -> Set<Group> {
        var groups: Set<Group> = [.wide]
        if kinds.settlements || kinds.cities { groups.insert(.settlement) }
        if kinds.squares != nil || kinds.open != nil || kinds.landmarks != nil { groups.insert(.landmark) }
        if kinds.islands || kinds.areas { groups.formUnion(Group.areas) }
        if kinds.landmarks.map({ $0 < landmarkRank }) ?? false { groups.insert(.rest) }
        return groups
    }

    /// Where an entry comes in the directory and its block in the parts: every group but the rest by
    /// cell (`HostedRoadPack.cellOrder`) and then group, and after them all the rest, by cell.
    static func order(lat: Int16, lon: Int16, group: Group) -> UInt64 {
        (group == .rest ? 1 << 40 : 0) | UInt64(HostedRoadPack.cellOrder(lat: lat, lon: lon)) << 8 | UInt64(group.rawValue)
    }

    /// Finds the entries whose box meets a box without looking at every entry: each entry is listed
    /// under every 1-degree cell its own box reaches, and one whose box reaches more than a few cells
    /// under none of them but in a short list that is always looked at. Only a way to get to the
    /// entries: whether one is read is decided by its box and the box asked for, nothing else.
    struct Finder: Sendable {
        private var cells: [Int32: [Int32]] = [:]
        private var wide: [Int32] = []
        private static let most = 16, mostAsked = 1_024

        init(_ entries: [Entry]) {
            for (index, entry) in entries.enumerated() {
                let lats = Self.cells(Int64(entry.box.minLat), Int64(entry.box.maxLat), 90), lons = Self.cells(Int64(entry.box.minLon), Int64(entry.box.maxLon), 180)
                guard lats.count * lons.count <= Self.most else { wide.append(Int32(index)); continue }
                for lat in lats { for lon in lons { cells[Self.key(lat, lon), default: []].append(Int32(index)) } }
            }
        }

        /// The 1-degree cells a stretch of latitude (limit 90) or longitude (limit 180) reaches, kept on the grid.
        private static func cells(_ low: Int64, _ high: Int64, _ limit: Int64) -> ClosedRange<Int64> {
            func floored(_ value: Int64) -> Int64 { value >= 0 ? value / 10_000_000 : -((-value + 9_999_999) / 10_000_000) }
            let first = min(limit - 1, max(-limit, floored(low)))
            return first...max(first, min(limit - 1, floored(high)))
        }
        private static func key(_ lat: Int64, _ lon: Int64) -> Int32 { Int32((lat + 90) * 360 + lon + 180) }

        /// The places in `entries` of those whose box meets `box`, edges included, in order.
        func entries(meeting box: E7Box, in entries: [Entry]) -> [Int] {
            var found: [Int] = []
            func take(_ index: Int) { if HostedRoadPack.meets(entries[index].box, box) { found.append(index) } }
            let lats = Self.cells(box.south, box.north, 90), lons = Self.cells(box.west, box.east, 180)
            // A box given the wrong way round, or over a great many cells, is asked of every entry.
            guard box.south <= box.north, box.west <= box.east, lats.count * lons.count <= Self.mostAsked else {
                for index in entries.indices { take(index) }
                return found
            }
            for index in wide { take(Int(index)) }
            for lat in lats { for lon in lons { for index in cells[Self.key(lat, lon)] ?? [] { take(Int(index)) } } }
            found.sort()
            // An entry listed under two of the cells asked for is read once.
            var once: [Int] = []
            for index in found where once.last != index { once.append(index) }
            return once
        }
    }

    // MARK: Checked reads

    /// The reads of one reader. Every byte comes through here, in whole chunks checked against the
    /// hashes of the directory that lists the file: a chunk shorter than it should be, or with another
    /// hash, is an error. The chunk read last is held, since neighbouring blocks lie in one chunk. Used
    /// by one thread, as a store connection is.
    final class Session {
        let pack: HostedPlacePack
        private var held: (name: String, chunk: Int, bytes: Data)?

        init(_ pack: HostedPlacePack) { self.pack = pack }

        func bytes(_ file: File, _ range: Range<Int>) throws -> Data {
            guard range.lowerBound >= 0, range.upperBound <= file.size else { throw OfflineRoadStore.Unavailable.io }
            var out = Data()
            guard !range.isEmpty else { return out }
            out.reserveCapacity(range.count)
            for chunk in (range.lowerBound >> file.chunkLog2)...((range.upperBound - 1) >> file.chunkLog2) {
                let start = chunk << file.chunkLog2, end = min(file.size, start + (1 << file.chunkLog2))
                let bytes = try self.chunk(file, chunk, start..<end)
                let from = max(range.lowerBound, start) - start, to = min(range.upperBound, end) - start
                out.append(bytes[(bytes.startIndex + from)..<(bytes.startIndex + to)])
            }
            return out
        }

        private func chunk(_ file: File, _ index: Int, _ range: Range<Int>) throws -> Data {
            if let held, held.name == file.name, held.chunk == index { return held.bytes }
            let bytes = try pack.source.read(file.name, range)
            let at = (file.hashStart + index) * HostedPlacePack.hashBytes
            guard bytes.count == range.count,
                  SHA256.hash(data: bytes).prefix(HostedPlacePack.hashBytes).elementsEqual(file.hashes[at..<(at + HostedPlacePack.hashBytes)]) else {
                throw OfflineRoadStore.Unavailable.io
            }
            held = (file.name, index, bytes)
            return bytes
        }

        /// The block of one entry, unpacked.
        func block(_ entry: Entry) throws -> [UInt8] {
            let place = pack.place(of: entry)
            let stored = try bytes(pack.part(place.part), place.range)
            return try stored.withUnsafeBytes { try OfflineRoadBytes.unlz4($0, rawSize: entry.rawSize) }
        }

        /// The names of one language for the rows of the entry at `index`: each named row's place in
        /// the block, and its name, nil when that is the local name. Empty when no row has one.
        func names(_ names: Names, entry index: Int) throws -> [(row: Int, name: String?)] {
            guard let block = names.blocks[index] else { return [] }
            let stored = try bytes(names.file, block.offset..<(block.offset + block.length))
            return try HostedPlacePack.decodeNames(stored.withUnsafeBytes { try OfflineRoadBytes.unlz4($0, rawSize: block.rawSize) })
        }
    }

    /// The part an entry's block lies in, and the bytes of that part.
    func place(of entry: Entry) -> (part: Int, range: Range<Int>) {
        // The last part that starts at or before the block; the directory was checked when it was opened.
        var low = 0, high = partSizes.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if partStarts[middle] <= entry.offset { low = middle } else { high = middle - 1 }
        }
        let start = entry.offset - partStarts[low]
        return (low, start..<(start + entry.length))
    }

    func part(_ index: Int) -> File {
        File(name: Self.partName(index), size: partSizes[index], chunkLog2: chunkLog2, hashes: hashes, hashStart: hashStarts[index])
    }

    // MARK: Rows

    /// The pack as the reader's row source. A block is unpacked the first time a question reaches it and
    /// its rows are kept for the reader's life: one spot's name looks through a few hundred rows of the
    /// same cells as the spot before it.
    ///
    /// An entry whose bytes cannot be had (a chunk not kept on this Mac) throws
    /// `OfflinePlaceStore.Unavailable.missing`, and one that does not check or unpack `io`. Nothing is
    /// ever answered from part of what a box needs: only where the directory has no entry meeting the
    /// box is there nothing there.
    final class Rows: OfflinePlaceRowSource {
        let pack: HostedPlacePack
        private let session: Session
        private var places: [Int: [OfflinePlaceRow]] = [:]
        private var airports: [Int: [OfflineAirportRow]] = [:]

        init(_ pack: HostedPlacePack) { self.pack = pack; session = Session(pack) }

        /// The inequality the store asks of its R*Trees.
        private static func meets(_ row: E7Box, _ box: E7Box) -> Bool {
            row.west <= box.east && row.east >= box.west && row.south <= box.north && row.north >= box.south
        }

        func places(meeting box: E7Box, _ kinds: OfflinePlaceKinds, details: Bool, _ body: (OfflinePlaceRow) throws -> Void) throws {
            let groups = HostedPlacePack.groups(for: kinds)
            for index in pack.finder.entries(meeting: box, in: pack.entries) where groups.contains(pack.entries[index].group) {
                for row in try placeRows(index) where kinds.takes(placeClass: row.placeClass, rank: row.rank) && Self.meets(row.box, box) { try body(row) }
            }
        }

        func airports(meeting box: E7Box, footprints: Bool, _ body: (OfflineAirportRow) throws -> Void) throws {
            for index in pack.finder.entries(meeting: box, in: pack.entries) where pack.entries[index].group == .airport {
                for row in try airportRows(index) where Self.meets(row.box, box) { try body(row) }
            }
        }

        /// Each key at its point, among what `landmarks(in:minRank:squares:)` is asked for: the pack has
        /// no list of keys. A key given no point cannot be looked for, which is not the same as not being there.
        func names(of keys: Set<Int64>, at points: [Int64: E7Point]) throws -> [Int64: OfflineNames] {
            guard keys.allSatisfy({ points[$0] != nil }) else { throw OfflinePlaceStore.Lookup.notHeld }
            var found: [Int64: OfflineNames] = [:]
            for key in keys.sorted() {
                guard let point = points[key] else { continue }
                let here = E7Box(south: Int64(point.lat), west: Int64(point.lon), north: Int64(point.lat), east: Int64(point.lon))
                try places(meeting: here, .landmarks(minRank: HostedPlacePack.landmarkRank, squares: true), details: false) { row in
                    if row.key == key { found[key] = row.names }
                }
            }
            return found
        }

        /// The rows of a place entry, kept once read.
        private func placeRows(_ index: Int) throws -> [OfflinePlaceRow] {
            if let rows = places[index] { return rows }
            let rows = try loadPlaces(index)
            places[index] = rows
            return rows
        }

        /// The rows of an airport entry, kept once read.
        private func airportRows(_ index: Int) throws -> [OfflineAirportRow] {
            if let rows = airports[index] { return rows }
            let rows = try loadAirports(index)
            airports[index] = rows
            return rows
        }

        /// The rows of a place entry read from the pack, with their names in the languages it was opened with.
        func loadPlaces(_ index: Int) throws -> [OfflinePlaceRow] {
            try HostedPlacePack.mapped {
                let entry = pack.entries[index]
                var rows = try HostedPlacePack.decodePlaces(session.block(entry), entry)
                for names in pack.names {
                    for named in try session.names(names, entry: index) {
                        guard rows.indices.contains(named.row) else { throw OfflineRoadStore.Unavailable.io }
                        try HostedPlacePack.set(named.name, names.language, &rows[named.row].names)
                    }
                }
                return rows
            }
        }

        /// The rows of an airport entry read from the pack, with their names in the languages it was opened with.
        func loadAirports(_ index: Int) throws -> [OfflineAirportRow] {
            try HostedPlacePack.mapped {
                let entry = pack.entries[index]
                var rows = try HostedPlacePack.decodeAirports(session.block(entry), entry)
                for names in pack.names {
                    for named in try session.names(names, entry: index) {
                        guard rows.indices.contains(named.row) else { throw OfflineRoadStore.Unavailable.io }
                        try HostedPlacePack.set(named.name, names.language, &rows[named.row].names)
                    }
                }
                return rows
            }
        }
    }

    /// Puts a name read from a language's file where the store's names keep that language; nil is the
    /// local name again. A language `OfflineNames` has no place for is left out.
    static func set(_ name: String?, _ language: String, _ names: inout OfflineNames) throws {
        guard let value = name ?? names.name else { throw OfflineRoadStore.Unavailable.io }
        names.set(value, language: language)
    }

    /// The name the store keeps in a language, for the languages a pack is written with.
    static func name(_ names: OfflineNames, _ language: String) -> String? { names.named(language) }
}

// MARK: - Blocks

extension HostedPlacePack {
    /// The bytes of a block read one field after another; anything that does not fit is a damaged pack.
    struct BlockReader {
        var reader: OfflineRoadBytes.Reader
        init(_ bytes: [UInt8]) { reader = OfflineRoadBytes.Reader(bytes) }
        var left: Int { reader.bytes.count - reader.at }

        mutating func byte() throws -> Int {
            guard left >= 1 else { throw OfflineRoadStore.Unavailable.io }
            defer { reader.at += 1 }
            return Int(reader.bytes[reader.at])
        }
        /// A count of things that each take at least one byte.
        mutating func count() throws -> Int { try reader.count(left) }
        /// A varint that must be a number this Mac counts to.
        mutating func number() throws -> Int {
            guard let value = Int(exactly: try reader.varint()) else { throw OfflineRoadStore.Unavailable.io }
            return value
        }
        /// A zigzag number no larger either way than a whole turn in 1e-7 degrees, or than `limit`.
        mutating func step(_ limit: Int64 = 3_600_000_000) throws -> Int64 {
            let value = try reader.zigzag()
            guard value >= -limit, value <= limit else { throw OfflineRoadStore.Unavailable.io }
            return value
        }
        mutating func bytes(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, count <= left else { throw OfflineRoadStore.Unavailable.io }
            defer { reader.at += count }
            return reader.bytes[reader.at..<(reader.at + count)]
        }
        /// A string kept as its length plus 1, 0 for none.
        mutating func text() throws -> String? {
            let word = try number()
            guard word > 0 else { return nil }
            return String(decoding: try bytes(word - 1), as: UTF8.self)
        }
        /// A footprint kept as its length, 0 for none.
        mutating func blob() throws -> [UInt8]? {
            let count = try number()
            return count > 0 ? Array(try bytes(count)) : nil
        }
        /// A point kept as its distance from a cell's south-west corner, and the box around it.
        mutating func pointAndBox(_ entry: Entry) throws -> (E7Point, E7Box) {
            let lat = Int64(entry.lat) * 10_000_000 + (try step()), lon = Int64(entry.lon) * 10_000_000 + (try step())
            let south = lat - (try step()), north = lat + (try step()), west = lon - (try step()), east = lon + (try step())
            guard abs(lat) <= 900_000_000, abs(lon) <= 1_800_000_000,
                  [south, north, west, east].allSatisfy({ $0 >= Int64(Int32.min) && $0 <= Int64(Int32.max) }) else { throw OfflineRoadStore.Unavailable.io }
            return (E7Point(lat: Int32(lat), lon: Int32(lon)), E7Box(south: south, west: west, north: north, east: east))
        }
        func finish() throws {
            guard left == 0 else { throw OfflineRoadStore.Unavailable.io }
        }
    }

    static func put(_ text: String?, _ out: inout [UInt8]) {
        guard let text else { out.append(0); return }
        let bytes = Array(text.utf8)
        OfflineRoadBytes.varint(UInt64(bytes.count) + 1, &out); out += bytes
    }

    static func put(_ point: E7Point, _ box: E7Box, lat: Int16, lon: Int16, _ out: inout [UInt8]) {
        OfflineRoadBytes.zigzag(Int64(point.lat) - Int64(lat) * 10_000_000, &out); OfflineRoadBytes.zigzag(Int64(point.lon) - Int64(lon) * 10_000_000, &out)
        OfflineRoadBytes.zigzag(Int64(point.lat) - box.south, &out); OfflineRoadBytes.zigzag(box.north - Int64(point.lat), &out)
        OfflineRoadBytes.zigzag(Int64(point.lon) - box.west, &out); OfflineRoadBytes.zigzag(box.east - Int64(point.lon), &out)
    }

    /// The Wikidata id's number when the id is "Q" and that number written plainly, so it can be kept as a number.
    static func wikidataNumber(_ text: String) -> UInt64? {
        guard text.utf8.first == 0x51, let number = UInt64(text.dropFirst()), number < UInt64.max - 2, "Q\(number)" == text else { return nil }
        return number
    }

    /// A place block from its rows, which are sorted here by key (rows of one key stay in the order given).
    static func encodePlaces(_ rows: [OfflinePlaceRow], lat: Int16, lon: Int16) -> [UInt8] {
        var out: [UInt8] = []
        OfflineRoadBytes.varint(UInt64(rows.count), &out)
        var last: Int64 = 0
        for row in rows {
            OfflineRoadBytes.zigzag(row.key &- last, &out); last = row.key
            out.append(UInt8(truncatingIfNeeded: row.placeClass)); out.append(UInt8(truncatingIfNeeded: row.rank))
            OfflineRoadBytes.varint(UInt64(bitPattern: Int64(row.flags)), &out)
            put(row.point, row.box, lat: lat, lon: lon, &out)
            OfflineRoadBytes.varint(UInt64(bitPattern: Int64(row.areaSquareMetres)), &out)
            if let population = row.population {
                let value = Int64(population)
                OfflineRoadBytes.varint(UInt64(bitPattern: (value << 1) ^ (value >> 63)) &+ 1, &out)
            } else { out.append(0) }
            if let wikidata = row.wikidata {
                if let number = wikidataNumber(wikidata) { OfflineRoadBytes.varint(number + 2, &out) }
                else { out.append(1); OfflineRoadBytes.varint(UInt64(wikidata.utf8.count), &out); out += Array(wikidata.utf8) }
            } else { out.append(0) }
            put(row.names.name, &out)
            OfflineRoadBytes.varint(UInt64(row.footprint?.count ?? 0), &out); out += row.footprint ?? []
        }
        return out
    }

    /// The rows of a place block, with their local names only.
    static func decodePlaces(_ raw: [UInt8], _ entry: Entry) throws -> [OfflinePlaceRow] {
        var block = BlockReader(raw)
        let count = try block.count()
        var rows: [OfflinePlaceRow] = []
        rows.reserveCapacity(count)
        var key: Int64 = 0
        for _ in 0..<count {
            key = key &+ (try block.reader.zigzag())
            let placeClass = try block.byte(), rank = try block.byte(), flags = try block.number()
            let (point, box) = try block.pointAndBox(entry)
            let area = try block.number()
            let populationWord = try block.reader.varint()
            let population: Int? = populationWord == 0 ? nil : Int(Int64(bitPattern: (populationWord - 1) >> 1) ^ -Int64(bitPattern: (populationWord - 1) & 1))
            let wikidataWord = try block.reader.varint()
            let wikidata: String?
            switch wikidataWord {
            case 0: wikidata = nil
            case 1: wikidata = String(decoding: try block.bytes(try block.number()), as: UTF8.self)
            default: wikidata = "Q\(wikidataWord - 2)"
            }
            let name = try block.text(), footprint = try block.blob()
            rows.append(OfflinePlaceRow(key: key, placeClass: placeClass, rank: rank, point: point, areaSquareMetres: area,
                names: OfflineNames(name: name), box: box, population: population, wikidata: wikidata, flags: flags, footprint: footprint))
        }
        try block.finish()
        return rows
    }

    /// An airport block from its rows, sorted by id.
    static func encodeAirports(_ rows: [OfflineAirportRow], lat: Int16, lon: Int16) -> [UInt8] {
        var out: [UInt8] = []
        OfflineRoadBytes.varint(UInt64(rows.count), &out)
        var last: Int64 = 0
        for row in rows {
            OfflineRoadBytes.zigzag(row.id &- last, &out); last = row.id
            put(row.point, row.box, lat: lat, lon: lon, &out)
            OfflineRoadBytes.varint(UInt64(bitPattern: Int64(row.areaSquareMetres)), &out)
            put(row.iata, &out); put(row.icao, &out); put(row.names.name, &out); put(row.kind, &out)
            OfflineRoadBytes.varint(UInt64(row.footprint?.count ?? 0), &out); out += row.footprint ?? []
        }
        return out
    }

    /// The rows of an airport block, with their local names only.
    static func decodeAirports(_ raw: [UInt8], _ entry: Entry) throws -> [OfflineAirportRow] {
        var block = BlockReader(raw)
        let count = try block.count()
        var rows: [OfflineAirportRow] = []
        rows.reserveCapacity(count)
        var id: Int64 = 0
        for _ in 0..<count {
            id = id &+ (try block.reader.zigzag())
            let (point, box) = try block.pointAndBox(entry)
            let area = try block.number()
            let iata = try block.text(), icao = try block.text(), name = try block.text(), kind = try block.text()
            rows.append(OfflineAirportRow(id: id, point: point, iata: iata, icao: icao, names: OfflineNames(name: name), kind: kind,
                                          areaSquareMetres: area, box: box, footprint: try block.blob()))
        }
        try block.finish()
        return rows
    }

    /// A names block for one language from the names of a block's rows in order: only the rows that have
    /// a name in it, and for a name that is the local name only the mark that it is. Nil when no row has one.
    static func encodeNames(_ rows: [OfflineNames], language: String) -> (raw: [UInt8], named: Int, same: Int)? {
        var out: [UInt8] = [], named = 0, same = 0, last = 0
        for (row, names) in rows.enumerated() {
            guard let name = name(names, language) else { continue }
            OfflineRoadBytes.varint(UInt64(row - last), &out); last = row
            if name == names.name { out.append(0); same += 1 } else { put(name, &out) }
            named += 1
        }
        guard named > 0 else { return nil }
        var head: [UInt8] = []
        OfflineRoadBytes.varint(UInt64(named), &head)
        return (head + out, named, same)
    }

    static func decodeNames(_ raw: [UInt8]) throws -> [(row: Int, name: String?)] {
        var block = BlockReader(raw)
        let count = try block.count()
        var found: [(row: Int, name: String?)] = []
        found.reserveCapacity(count)
        var row = 0
        for index in 0..<count {
            let step = try block.number()
            guard index == 0 || step > 0, step <= Int(Int32.max) - row else { throw OfflineRoadStore.Unavailable.io }
            row += step
            found.append((row, try block.text()))
        }
        try block.finish()
        return found
    }
}

// MARK: - A pack as a place store

extension OfflinePlaceStore {
    /// A hosted pack read as a place store. `url` says where its files are (a folder, or where its
    /// chunks are kept). It answers the place and airport questions as the store it was made from does,
    /// in the languages the pack was opened with, and holds no stops or lines (`holdsTransit`).
    public init(pack: HostedPlacePack, at url: URL) {
        self.init(url: url, buildID: pack.buildID, osmBase: pack.osmBase, coverage: pack.coverage, sizeBytes: Int64(pack.sizeBytes), counts: [:], pack: pack,
                  nameLanguages: pack.languages.filter(OfflineNames.otherLanguages.contains))
    }

    /// Opens the pack in a folder as a place store (`HostedPlacePack.open`).
    public static func open(pack folder: URL, expecting packID: String? = nil, languages: [String] = ["ko", "en"]) throws -> OfflinePlaceStore {
        OfflinePlaceStore(pack: try HostedPlacePack.open(folder, expecting: packID, languages: languages), at: folder)
    }
}

// MARK: - Export

extension HostedPlacePack {
    /// The languages a pack is written with names in, in code order: Korean, English, and the other
    /// languages the store holds (`OfflineNames.otherLanguages`). Each is a file pair of its own that a
    /// reader fetches only for its own language, so a language more costs a reader of another nothing.
    public static func exportLanguages(of store: OfflinePlaceStore) throws -> [String] {
        let held = try OfflinePlaceStore.open(store.url, languages: OfflineNames.otherLanguages.sorted()).nameLanguages
        return Set(["en", "ko"] + held).sorted()
    }

    public struct ExportOptions: Sendable {
        /// The most bytes one part may hold: just under 2 GiB, so any host takes a part as one file.
        public var partBytes = Int(Int32.max)
        /// 64 KiB chunks, for the parts and the names. A cell's blocks are kilobytes, so a larger chunk
        /// would be most of what a trip takes.
        public var chunkLog2 = 16
        /// How many spots the finished pack and the store are both asked about: at least one.
        public var samples = 200
        public init() {}
    }

    /// How many spots an export may be asked to compare: never none.
    public static let sampleCounts = 1...1_000_000

    public struct ExportReport: Sendable, Equatable {
        public struct Group: Sendable, Equatable {
            public let name: String
            public var entries = 0, rows = 0, bytes = 0, rawBytes = 0
        }
        public struct Language: Sendable, Equatable {
            public let code: String
            /// Rows with a name in the language, and how many of those names are the local name.
            public var names = 0, same = 0
            public var entries = 0, bytes = 0, rawBytes = 0, directoryBytes = 0
        }
        public var groups: [Group] = []
        public var languages: [Language] = []
        public var packID = ""
        public var parts = 0, entries = 0
        public var blockBytes = 0, rawBytes = 0, directoryBytes = 0
        /// Rows read back from the pack and found the same as the store's, field for field.
        public var rowsCompared = 0
        /// Spots both were asked about, and the questions asked there that both answered alike.
        public var spotsCompared = 0, answersCompared = 0
        public var costs: [Cost] = []
    }

    /// The smallest, the usual and the largest of something counted over many places.
    public struct Spread: Sendable, Equatable {
        public let p50: Int, p95: Int, max: Int
        init(_ values: [Int]) {
            let sorted = values.sorted()
            func at(_ fraction: Double) -> Int { sorted.isEmpty ? 0 : sorted[Swift.min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction + 0.5))] }
            p50 = at(0.5); p95 = at(0.95); max = sorted.last ?? 0
        }
    }

    /// What naming a trip in one area takes from the pack: over every 1-degree cell that has anything
    /// (`cells` 1), or every 2 × 2 block of cells that has (`cells` 2), the bytes of the blocks filed
    /// there and of the wide blocks filed elsewhere that reach in, with their names in the languages
    /// opened. `raw` is unpacked, `stored` as the files keep them, and `fetched` the whole chunks those
    /// lie in, which is what a range client asks a host for. Without `rest`, the blocks only a search
    /// of every place reads are left out.
    public struct Cost: Sendable, Equatable {
        public let cells: Int, rest: Bool, areas: Int
        public let raw: Spread, stored: Spread, fetched: Spread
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
            case .store(let what): "장소·노선 자료가 예상한 모양이 아닙니다: \(what)"
            case .io(let what): "장소 묶음을 쓰지 못했습니다: \(what)"
            case .mismatch(let what): "장소 묶음이 장소·노선 자료와 다르게 답합니다: \(what)"
            }
        }
    }

    /// One row of the store's place R*Tree on its way into a block: where its block comes in the pack
    /// (`order`), its row number in the store, the cell of its box and the box.
    private struct Slot {
        let order: UInt64
        let id: UInt32
        let lat: Int16, lon: Int16
        let box: OfflineRoadBounds
    }

    /// The rows of one block to be: places (a run of `Slot`s) or airports.
    private struct Run {
        let order: UInt64
        let lat: Int16, lon: Int16
        let group: Group
        let rows: Range<Int>
    }

    /// Makes the pack of a place store in a new folder `out`, written as `<out>.part` and renamed once
    /// it has been checked; an `out` that exists is refused. `log` is told the counts as they are known.
    /// The store is only read. The same store gives the same files, byte for byte, and so the same pack id.
    ///
    /// Checked afterwards, on the files as written and through the reader the app uses: every block is
    /// read back and each of its rows is the store's row, field for field, names in both languages and
    /// footprint included, under the cell and group it belongs to and inside its entry's box; and at
    /// `samples` spots spread over the whole store, the name of the place, the landmarks, airports and
    /// places by name around it, the names of those landmarks by key and the sign candidates are what the
    /// store answers. Any difference throws and leaves `<out>.part` for a look. A store that cannot be
    /// laid out as asked or that is not as the builder writes it (`refused`, `store`) leaves nothing.
    @discardableResult
    public static func export(store url: URL, to out: URL, options: ExportOptions = ExportOptions(),
                              log: (String) -> Void = { _ in }) throws -> ExportReport {
        let files = FileManager.default
        guard chunkLog2s.contains(options.chunkLog2), options.partBytes > 0 else {
            throw ExportError.refused("조각 크기는 2의 \(chunkLog2s.lowerBound)…\(chunkLog2s.upperBound)제곱, 묶음 크기는 1바이트 이상이어야 합니다.")
        }
        guard sampleCounts.contains(options.samples) else {
            throw ExportError.refused("비교할 지점 수(samples)는 \(sampleCounts.lowerBound)…\(sampleCounts.upperBound)이어야 합니다.")
        }
        guard !files.fileExists(atPath: out.path) else { throw ExportError.refused("이미 있습니다: \(out.path)") }
        let store = try OfflinePlaceStore.open(url)

        // A folder left by a run that stopped is used again only if nothing but a pack's files is in it
        // (`packFiles`), and only those are removed.
        let folder = URL(fileURLWithPath: out.path + ".part", isDirectory: true)
        if files.fileExists(atPath: folder.path) {
            guard let left = packFiles(in: folder) else { throw ExportError.refused("장소 묶음이 아닌 파일이 있습니다: \(folder.path)") }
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
            switch error {
            case .refused, .store:
                for name in packFiles(in: folder) ?? [] { try? files.removeItem(at: folder.appending(path: name)) }
                rmdir(folder.path)
            case .io, .mismatch: break
            }
            throw error
        }
    }

    /// The names in a folder when all of them are a pack's files; nil when anything else is there. A
    /// pack's file is a plain file (not a folder, not a link) named `places.dir`, as `partName` names a
    /// part, or as a language's two files are named.
    private static func packFiles(in folder: URL) -> [String]? {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names {
            let part = name.hasPrefix("places.blk.") ? Int(name.dropFirst("places.blk.".count)) : nil
            var named = name == directoryName || part.map { $0 >= 0 && $0 <= Int(UInt16.max) && partName($0) == name } == true
            if name.hasPrefix("names."), name.hasSuffix(".dir") || name.hasSuffix(".blk") {
                named = isLanguageCode(String(name.dropFirst("names.".count).dropLast(4)))
            }
            // The attributes are the entry's own: a link is not followed.
            let type = (try? files.attributesOfItem(atPath: folder.appending(path: name).path))?[.type] as? FileAttributeType
            guard named, type == .typeRegular else { return nil }
        }
        return names
    }

    /// Writes the pack's files into `folder` and checks them against the store (`export`).
    private static func write(_ store: OfflinePlaceStore, into folder: URL, options: ExportOptions, log: (String) -> Void) throws -> ExportReport {
        let files = FileManager.default
        let connection = try OfflinePlaceStore.Connection(store.url)
        let exportLanguages = try exportLanguages(of: store)
        connection.nameLanguages = exportLanguages.filter(OfflineNames.otherLanguages.contains)
        let buildID = Array(store.buildID.utf8), base = Array(store.osmBase.utf8)
        guard buildID.count <= Int(UInt16.max), base.count <= Int(UInt16.max) else { throw ExportError.store("build_id, osm_base") }
        func io(_ what: String) -> Error { ExportError.io(what) }
        func packed(_ raw: [UInt8]) throws -> Data {
            guard !raw.isEmpty, raw.count <= maximumRawBytes else { throw ExportError.refused("블록 하나가 \(maximumRawBytes)바이트보다 큽니다.") }
            do { return Data(try OfflineRoadBytes.lz4(raw)) } catch { throw ExportError.io("LZ4") }
        }

        // 1. Where every place goes: its box, class and rank are all in the R*Tree, so the rows
        // themselves are read only once their order in the pack is known.
        var slots = ContiguousArray<Slot>()
        try connection.rows("SELECT id, min_lon, max_lon, min_lat, max_lat, class, rank FROM place_box", []) { row in
            guard let id = UInt32(exactly: row.int(0)), id > 0, let minLon = Int32(exactly: row.int(1)), let maxLon = Int32(exactly: row.int(2)),
                  let minLat = Int32(exactly: row.int(3)), let maxLat = Int32(exactly: row.int(4)), minLon <= maxLon, minLat <= maxLat else {
                throw ExportError.store("place_box \(row.int(0))")
            }
            let box = OfflineRoadBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
            let cell = HostedRoadPack.cell(of: box)
            let group = group(placeClass: Int(row.int(5)), rank: Int(row.int(6)), box: box)
            slots.append(Slot(order: order(lat: cell.lat, lon: cell.lon, group: group), id: id, lat: cell.lat, lon: cell.lon, box: box))
        }
        slots.sort { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }
        var placeCount: Int64 = -1
        try connection.rows("SELECT count(*) FROM place", []) { placeCount = $0.int(0) }
        guard placeCount == Int64(slots.count), zip(slots, slots.dropFirst()).allSatisfy({ $0.order != $1.order || $0.id != $1.id }) else {
            throw ExportError.store("place \(placeCount)줄 · place_box \(slots.count)줄")
        }
        log("장소 \(slots.count)곳의 자리를 정했습니다.")

        // The airports, few enough to hold: every one that has a box, as a question finds them.
        var airports: [(order: UInt64, lat: Int16, lon: Int16, row: OfflineAirportRow)] = []
        let everywhere = E7Box(south: Int64(Int32.min), west: Int64(Int32.min), north: Int64(Int32.max), east: Int64(Int32.max))
        do {
            try connection.airports(meeting: everywhere, footprints: true) { row in
                guard let bounds = bounds(row.box), abs(Int64(row.point.lat)) <= 900_000_000, abs(Int64(row.point.lon)) <= 1_800_000_000,
                      row.areaSquareMetres >= 0 else { throw ExportError.store("airport \(row.id)") }
                let cell = HostedRoadPack.cell(of: bounds)
                airports.append((order(lat: cell.lat, lon: cell.lon, group: .airport), cell.lat, cell.lon, row))
            }
        } catch OfflinePlaceStore.Unavailable.io { throw ExportError.store("airport footprint") }
        airports.sort { $0.order != $1.order ? $0.order < $1.order : $0.row.id < $1.row.id }

        // The blocks to be, in the pack's order.
        var runs: [Run] = []
        var start = 0
        while start < slots.count {
            var end = start + 1
            while end < slots.count, slots[end].order == slots[start].order { end += 1 }
            let group = Group(rawValue: UInt8(slots[start].order & 0xFF)) ?? .rest
            runs.append(Run(order: slots[start].order, lat: slots[start].lat, lon: slots[start].lon, group: group, rows: start..<end))
            start = end
        }
        start = 0
        while start < airports.count {
            var end = start + 1
            while end < airports.count, airports[end].order == airports[start].order { end += 1 }
            runs.append(Run(order: airports[start].order, lat: airports[start].lat, lon: airports[start].lon, group: .airport, rows: start..<end))
            start = end
        }
        runs.sort { $0.order < $1.order }
        guard runs.count <= Int(UInt32.max) else { throw ExportError.store("blocks") }

        /// The store's rows of one run of places, in key order (rows of one key in row order).
        func placeRows(_ run: Run) throws -> [OfflinePlaceRow] {
            var rows: [OfflinePlaceRow] = []
            rows.reserveCapacity(run.rows.count)
            for slot in slots[run.rows] {
                var found = false
                try connection.rows("SELECT p.osm, p.class, p.rank, p.lat, p.lon, p.area_m2, p.name, p.name_ko, p.name_en, p.population, p.wikidata, p.flags, p.footprint\(connection.otherNameColumns("p.osm")) FROM place p WHERE p.id = ?1", [Int64(slot.id)]) { row in
                    let placeClass = row.int(1), rank = row.int(2), population = row.optionalInt(9)
                    guard !found, (0...255).contains(placeClass), (0...255).contains(rank), abs(row.int(3)) <= 900_000_000, abs(row.int(4)) <= 1_800_000_000,
                          row.int(5) >= 0, row.int(11) >= 0, (population ?? 0) >= 0, (population ?? 0) < Int64.max / 4,
                          Self.group(placeClass: Int(placeClass), rank: Int(rank), box: slot.box) == run.group else {
                        throw ExportError.store("place \(slot.id)")
                    }
                    let footprint: [UInt8]?
                    do { footprint = try row.blob(12) } catch { throw ExportError.store("place \(slot.id) footprint") }
                    found = true
                    rows.append(OfflinePlaceRow(key: row.int(0), placeClass: Int(placeClass), rank: Int(rank),
                        point: E7Point(lat: Int32(row.int(3)), lon: Int32(row.int(4))), areaSquareMetres: Int(row.int(5)),
                        names: OfflineNames(name: row.text(6), ko: row.text(7), en: row.text(8), other: connection.otherNames(row, from: 13)),
                        box: E7Box(south: Int64(slot.box.minLat), west: Int64(slot.box.minLon), north: Int64(slot.box.maxLat), east: Int64(slot.box.maxLon)),
                        population: population.map(Int.init), wikidata: row.text(10), flags: Int(row.int(11)), footprint: footprint))
                }
                guard found else { throw ExportError.store("place \(slot.id)") }
            }
            return rows.enumerated().sorted { $0.element.key != $1.element.key ? $0.element.key < $1.element.key : $0.offset < $1.offset }.map(\.element)
        }

        // 2. The blocks into parts, and each language's names beside them.
        typealias ChunkedFile = HostedPackChunkedFile
        var partSizes: [Int] = [], partHashes: [UInt8] = []
        var part: ChunkedFile?
        func closePart() throws {
            guard let current = part else { return }
            try current.close()
            partSizes.append(current.size); partHashes += current.hashes
            part = nil
        }
        var nameFiles: [ChunkedFile] = [], nameEntries: [[UInt8]] = [], nameMaxima: [(length: Int, raw: Int)] = []
        var report = ExportReport()
        for language in exportLanguages {
            nameFiles.append(try ChunkedFile(folder.appending(path: namesBlockName(language)), chunkLog2: options.chunkLog2, failure: io))
            nameEntries.append([]); nameMaxima.append((0, 0))
            report.languages.append(.init(code: language))
        }
        report.groups = Group.allCases.map { .init(name: $0.letter) }
        var directory: [UInt8] = [], maximumLength = 0, maximumRawSize = 0, total = 0
        for (ordinal, run) in runs.enumerated() {
            let raw: [UInt8], names: [OfflineNames]
            var union: OfflineRoadBounds
            if run.group == .airport {
                let rows = airports[run.rows].map(\.row)
                raw = encodeAirports(rows, lat: run.lat, lon: run.lon); names = rows.map(\.names)
                guard var all = bounds(rows[0].box) else { throw ExportError.store("airport \(rows[0].id)") }
                for row in rows.dropFirst() { if let box = bounds(row.box) { all.add(box) } }
                union = all
            } else {
                let rows = try placeRows(run)
                raw = encodePlaces(rows, lat: run.lat, lon: run.lon); names = rows.map(\.names)
                union = slots[run.rows.lowerBound].box
                for slot in slots[run.rows] { union.add(slot.box) }
            }
            let stored = try packed(raw)
            guard stored.count <= options.partBytes else { throw ExportError.refused("블록 하나(\(stored.count)바이트)가 묶음 하나보다 큽니다.") }
            if let current = part, current.size + stored.count > options.partBytes { try closePart() }
            if part == nil {
                guard partSizes.count < Int(UInt16.max) else { throw ExportError.refused("묶음이 너무 많습니다. --part-bytes를 키워 주세요.") }
                part = try ChunkedFile(folder.appending(path: partName(partSizes.count)), chunkLog2: options.chunkLog2, failure: io)
            }
            try part?.write(stored)
            OfflineRoadBytes.putLE(run.lat, &directory); OfflineRoadBytes.putLE(run.lon, &directory)
            directory += [run.group.rawValue, 0, 0, 0]
            OfflineRoadBytes.putLE(UInt32(stored.count), &directory); OfflineRoadBytes.putLE(UInt32(raw.count), &directory)
            OfflineRoadBytes.put(union, &directory)
            maximumLength = max(maximumLength, stored.count); maximumRawSize = max(maximumRawSize, raw.count)
            total += stored.count
            let group = Int(run.group.rawValue)
            report.groups[group].entries += 1; report.groups[group].rows += run.rows.count
            report.groups[group].bytes += stored.count; report.groups[group].rawBytes += raw.count
            report.rawBytes += raw.count
            for (index, language) in exportLanguages.enumerated() {
                guard let block = encodeNames(names, language: language) else { continue }
                let stored = try packed(block.raw)
                try nameFiles[index].write(stored)
                OfflineRoadBytes.putLE(UInt32(ordinal), &nameEntries[index])
                OfflineRoadBytes.putLE(UInt32(stored.count), &nameEntries[index]); OfflineRoadBytes.putLE(UInt32(block.raw.count), &nameEntries[index])
                nameMaxima[index] = (max(nameMaxima[index].length, stored.count), max(nameMaxima[index].raw, block.raw.count))
                report.languages[index].names += block.named; report.languages[index].same += block.same
                report.languages[index].entries += 1; report.languages[index].bytes += stored.count; report.languages[index].rawBytes += block.raw.count
            }
            if (ordinal + 1) % 10_000 == 0 { log("블록 \(ordinal + 1)/\(runs.count)") }
        }
        try closePart()
        guard partSizes.reduce(0, +) == total else { throw ExportError.io("parts") }

        // 3. Each language's directory, then the pack's, which lists them by hash.
        var languageTable: [UInt8] = []
        for (index, language) in exportLanguages.enumerated() {
            try nameFiles[index].close()
            var head = namesMagic
            OfflineRoadBytes.putLE(format, &head)
            head.append(UInt8(language.utf8.count)); head += Array(language.utf8)
            head.append(UInt8(options.chunkLog2))
            OfflineRoadBytes.putLE(UInt32(nameMaxima[index].length), &head); OfflineRoadBytes.putLE(UInt32(nameMaxima[index].raw), &head)
            OfflineRoadBytes.putLE(UInt64(nameFiles[index].size), &head)
            OfflineRoadBytes.putLE(UInt32(nameEntries[index].count / namesEntryBytes), &head)
            let whole = Data(head + nameEntries[index] + nameFiles[index].hashes)
            guard whole.count <= Int(UInt32.max) else { throw ExportError.refused("\(namesDirectoryName(language))이 너무 큽니다.") }
            do { try whole.write(to: folder.appending(path: namesDirectoryName(language))) } catch { throw ExportError.io(namesDirectoryName(language)) }
            languageTable.append(UInt8(language.utf8.count)); languageTable += Array(language.utf8)
            OfflineRoadBytes.putLE(UInt32(whole.count), &languageTable); languageTable += Array(SHA256.hash(data: whole))
            report.languages[index].directoryBytes = whole.count
        }
        func clamped(_ value: Int64) -> Int32 { Int32(max(Int64(Int32.min), min(Int64(Int32.max), value))) }
        var head = magic
        OfflineRoadBytes.putLE(format, &head)
        OfflineRoadBytes.putLE(UInt16(buildID.count), &head); head += buildID
        OfflineRoadBytes.putLE(UInt16(base.count), &head); head += base
        for value in [store.coverage.south, store.coverage.west, store.coverage.north, store.coverage.east] { OfflineRoadBytes.putLE(clamped(value), &head) }
        head.append(UInt8(options.chunkLog2))
        OfflineRoadBytes.putLE(UInt32(maximumLength), &head); OfflineRoadBytes.putLE(UInt32(maximumRawSize), &head)
        OfflineRoadBytes.putLE(UInt16(partSizes.count), &head)
        for size in partSizes { OfflineRoadBytes.putLE(UInt64(size), &head) }
        head.append(UInt8(exportLanguages.count)); head += languageTable
        OfflineRoadBytes.putLE(UInt32(runs.count), &head)
        let whole = Data(head + directory + partHashes)
        do { try whole.write(to: folder.appending(path: directoryName)) } catch { throw ExportError.io(directoryName) }
        report.packID = FileDigest.sha256(whole)
        report.parts = partSizes.count; report.entries = runs.count
        report.blockBytes = total; report.directoryBytes = whole.count
        for group in report.groups { log("\(group.name): 블록 \(group.entries)개 · \(group.rows)줄 · \(group.bytes)바이트 (풀면 \(group.rawBytes))") }
        for language in report.languages {
            log("\(language.code): 이름 \(language.names)개 (현지 이름과 같은 것 \(language.same)) · 블록 \(language.entries)개 \(language.bytes)바이트 · 목록 \(language.directoryBytes)바이트")
        }
        log("묶음 \(partSizes.count)개 \(total)바이트 · 칸 목록 \(runs.count)줄 \(whole.count)바이트")

        // 4. The files as written, read back the way the app reads them: every row of every block.
        let pack = try Self.open(folder, languages: exportLanguages)
        func fileSize(_ name: String) -> Int? { ((try? files.attributesOfItem(atPath: folder.appending(path: name).path))?[.size] as? NSNumber)?.intValue }
        guard pack.packID == report.packID, pack.buildID == store.buildID, pack.osmBase == store.osmBase, pack.entries.count == runs.count,
              pack.languages == exportLanguages, partSizes.indices.allSatisfy({ fileSize(partName($0)) == partSizes[$0] }),
              exportLanguages.indices.allSatisfy({ fileSize(namesBlockName(exportLanguages[$0])) == nameFiles[$0].size }) else {
            throw ExportError.mismatch("파일 크기 또는 머리말")
        }
        func holds(_ entry: Entry, _ box: E7Box) -> Bool {
            guard let bounds = bounds(box) else { return false }
            let cell = HostedRoadPack.cell(of: bounds)
            return cell.lat == entry.lat && cell.lon == entry.lon && entry.box.minLat <= bounds.minLat && entry.box.maxLat >= bounds.maxLat
                && entry.box.minLon <= bounds.minLon && entry.box.maxLon >= bounds.maxLon
        }
        // A reader of its own every so often: what one keeps is not needed here.
        var rows = Rows(pack)
        for (index, run) in runs.enumerated() {
            let entry = pack.entries[index]
            guard entry.lat == run.lat, entry.lon == run.lon, entry.group == run.group else { throw ExportError.mismatch("칸 \(run.lat),\(run.lon)의 순서") }
            if run.group == .airport {
                let read = try rows.loadAirports(index)
                guard read == airports[run.rows].map(\.row), read.allSatisfy({ holds(entry, $0.box) }) else {
                    throw ExportError.mismatch("칸 \(run.lat),\(run.lon)의 공항")
                }
            } else {
                let read = try rows.loadPlaces(index)
                guard read == (try placeRows(run)), read.allSatisfy({ row in
                    holds(entry, row.box) && bounds(row.box).map { Self.group(placeClass: row.placeClass, rank: row.rank, box: $0) } == entry.group
                }) else { throw ExportError.mismatch("칸 \(run.lat),\(run.lon) \(run.group.letter)의 장소") }
            }
            report.rowsCompared += run.rows.count
            if (index + 1) % 10_000 == 0 { rows = Rows(pack); log("다시 읽은 블록 \(index + 1)/\(runs.count)") }
        }
        log("다시 읽은 \(report.rowsCompared)줄이 모두 같습니다.")

        // 5. Spots spread over the whole store, asked of both.
        try compare(store, with: pack, at: folder, slots: slots, samples: options.samples, report: &report)
        log("지점 \(report.spotsCompared)곳에서 물은 \(report.answersCompared)가지 답이 같습니다.")

        // 6. What a trip takes, from the directory.
        report.costs = pack.costs()
        func megabytes(_ spread: Spread) -> String {
            [spread.p50, spread.p95, spread.max].map { String(format: "%.3f", Double($0) / 1e6) }.joined(separator: "/")
        }
        for cost in report.costs {
            log("\(cost.cells == 1 ? "칸 하나" : "칸 2×2") \(cost.rest ? "(R 포함)" : "(R 제외)") \(cost.areas)곳, MB p50/p95/최대: 풀면 \(megabytes(cost.raw)) · 저장 \(megabytes(cost.stored)) · 조각 단위 \(megabytes(cost.fetched))")
        }
        return report
    }

    /// A row's box as 32-bit numbers; nil when it is not one.
    private static func bounds(_ box: E7Box) -> OfflineRoadBounds? {
        guard let south = Int32(exactly: box.south), let north = Int32(exactly: box.north), let west = Int32(exactly: box.west),
              let east = Int32(exactly: box.east), south <= north, west <= east else { return nil }
        return OfflineRoadBounds(minLat: south, maxLat: north, minLon: west, maxLon: east)
    }

    /// Asks the store and the pack the same questions at `samples` spots taken evenly from the places in
    /// the pack's order (so from every part of it, the rest included), at the middle of each place's box
    /// and a little way off, and throws at the first answer that differs.
    private static func compare(_ store: OfflinePlaceStore, with pack: HostedPlacePack, at folder: URL, slots: ContiguousArray<Slot>,
                                samples: Int, report: inout ExportReport) throws {
        guard !slots.isEmpty else { return }
        // The store read in every language the pack was written with, as the pack is.
        let fromStore = try OfflinePlaceStore.open(store.url, languages: pack.languages).reader(), fromPack = try OfflinePlaceStore(pack: pack, at: folder).reader()
        let count = min(samples, slots.count)
        for sample in 0..<count {
            let box = slots[sample * slots.count / count].box
            let middle = E7Point(lat: Int32((Int64(box.minLat) + Int64(box.maxLat)) / 2), lon: Int32((Int64(box.minLon) + Int64(box.maxLon)) / 2))
            let aside = E7Point(lat: Int32(max(-900_000_000, min(900_000_000, Int64(middle.lat) + 20_000))),
                                lon: Int32(max(-1_800_000_000, min(1_800_000_000, Int64(middle.lon) - 30_000))))
            for point in [middle, aside] {
                guard let coordinate = point.coordinate else { continue }
                func differs(_ what: String) -> ExportError { .mismatch("\(what) (\(point.latitude), \(point.longitude))") }
                let name = try fromStore.placeName(at: coordinate)
                guard try fromPack.placeName(at: coordinate) == name else { throw differs("장소 이름") }
                let near = OfflinePlaceGeometry.box(around: point, metres: 1_000)
                let landmarks = try fromStore.landmarks(in: near, minRank: landmarkRank, squares: true)
                guard try fromPack.landmarks(in: near, minRank: landmarkRank, squares: true) == landmarks else { throw differs("명소") }
                guard try fromPack.landmarks(in: near, minRank: 0) == fromStore.landmarks(in: near, minRank: 0) else { throw differs("모든 명소") }
                let far = OfflinePlaceGeometry.box(around: point, metres: 50_000)
                guard try fromPack.airports(in: far) == fromStore.airports(in: far) else { throw differs("공항") }
                // The landmarks' names by key, each at the point the library keeps for it.
                let kept = landmarks.prefix(40).map(RecallLandmarkCandidate.init)
                let keys = kept.map(\.key), points = Dictionary(kept.map { ($0.key, $0.point) }, uniquingKeysWith: { first, _ in first })
                guard try fromPack.names(of: keys, at: points) == fromStore.names(of: keys) else { throw differs("열쇠로 찾은 이름") }
                let stations = Set([SignPlaceCandidate.Kind.station])
                func byKey(_ candidates: [SignPlaceCandidate]) -> [SignPlaceCandidate] {
                    candidates.filter { !stations.contains($0.kind) }.sorted { $0.key != $1.key ? $0.key < $1.key : $0.kind.rawValue < $1.kind.rawValue }
                }
                guard byKey(try fromPack.signCandidates(in: near)) == byKey(try fromStore.signCandidates(in: near)) else { throw differs("표지판 후보") }
                report.answersCompared += 6
                if let word = name?.name.split(separator: " ").first.map(String.init) {
                    guard try fromPack.places(named: word, near: coordinate, radius: 5_000) == fromStore.places(named: word, near: coordinate, radius: 5_000) else {
                        throw differs("이름으로 찾은 장소")
                    }
                    report.answersCompared += 1
                }
            }
            report.spotsCompared += 1
        }
    }

    /// What a trip in one cell, and in one 2 × 2 block of cells, takes from the pack (`Cost`), over
    /// every cell or block that has anything.
    func costs() -> [Cost] {
        func key(_ lat: Int, _ lon: Int) -> Int { (lat + 91) * 400 + lon + 181 }
        var own: [Int: [Int]] = [:]
        for (index, entry) in entries.enumerated() { own[key(Int(entry.lat), Int(entry.lon)), default: []].append(index) }
        let wide = entries.indices.filter { entries[$0].group == .wide }
        /// The entries a trip anywhere in the block of `size` × `size` cells reads: those filed there,
        /// and the wide ones filed elsewhere whose box reaches in.
        func read(_ lat: Int, _ lon: Int, _ size: Int) -> [Int] {
            var found: [Int] = []
            for a in 0..<size { for b in 0..<size { found += own[key(lat + a, lon + b)] ?? [] } }
            let inside = E7Box(south: Int64(lat) * 10_000_000, west: Int64(lon) * 10_000_000,
                               north: Int64(lat + size) * 10_000_000 - 1, east: Int64(lon + size) * 10_000_000 - 1)
            for index in wide where HostedRoadPack.meets(entries[index].box, inside) {
                let entry = entries[index]
                if !((lat..<(lat + size)).contains(Int(entry.lat)) && (lon..<(lon + size)).contains(Int(entry.lon))) { found.append(index) }
            }
            return found
        }
        func measure(_ indices: [Int], rest: Bool) -> (raw: Int, stored: Int, fetched: Int) {
            var raw = 0, stored = 0, fetched = 0
            var chunks = Set<Int>(), nameChunks = [Set<Int>](repeating: [], count: names.count)
            for index in indices where rest || entries[index].group != .rest {
                let entry = entries[index], place = place(of: entry)
                raw += entry.rawSize; stored += entry.length
                for chunk in (place.range.lowerBound >> chunkLog2)...((place.range.upperBound - 1) >> chunkLog2) where chunks.insert(place.part << 40 | chunk).inserted {
                    fetched += min(partSizes[place.part], (chunk + 1) << chunkLog2) - chunk << chunkLog2
                }
                for (language, names) in names.enumerated() {
                    guard let block = names.blocks[index] else { continue }
                    raw += block.rawSize; stored += block.length
                    for chunk in (block.offset >> names.chunkLog2)...((block.offset + block.length - 1) >> names.chunkLog2) where nameChunks[language].insert(chunk).inserted {
                        fetched += min(names.size, (chunk + 1) << names.chunkLog2) - chunk << names.chunkLog2
                    }
                }
            }
            return (raw, stored, fetched)
        }
        var costs: [Cost] = []
        for size in [1, 2] {
            // Every block of that size with something filed in it, each once.
            var corners = Set<Int>(), areas: [(Int, Int)] = []
            for entry in entries {
                for a in 0..<size { for b in 0..<size {
                    let lat = Int(entry.lat) - a, lon = Int(entry.lon) - b
                    if corners.insert(key(lat, lon)).inserted { areas.append((lat, lon)) }
                } }
            }
            let read = areas.map { read($0.0, $0.1, size) }
            for rest in [false, true] {
                let measured = read.map { measure($0, rest: rest) }.filter { $0.stored > 0 }
                costs.append(Cost(cells: size, rest: rest, areas: measured.count, raw: Spread(measured.map(\.raw)),
                                  stored: Spread(measured.map(\.stored)), fetched: Spread(measured.map(\.fetched))))
            }
        }
        return costs
    }
}
