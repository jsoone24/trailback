import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where the place pack the app fetches from is hosted, and which pack it trusts.
public enum HostedPlacePackHost {
    /// The address packs are hosted under is the road pack's: a place pack's files are
    /// `<baseURL>/pack-<packID>/places.dir`, `places.blk.NNN`, `names.<code>.dir` and `names.<code>.blk`.
    public static var baseURL: String { HostedRoadPackHost.baseURL }
    /// The pack the app trusts: the SHA-256 of its `places.dir`, as `export-place-pack` prints it. It is
    /// an id of its own, so places can be exported again without the roads. Empty while nothing is
    /// hosted: then there is no place pack and nothing is asked of any host for one.
    public static let packID = "5d2d1111089df4cf4395d3180d1723af6d2950461768d1d8b3f9dac91d8ea776"

    /// A place pack on this Mac itself that stands in for the hosted one during one launch, as a road
    /// pack can (`HostedRoadPackHost.StandIn`). It is named by the road pack's address argument and an
    /// id of its own,
    ///
    ///     -JourneyRoadPackURL http://127.0.0.1:<port>/<path>   -JourneyPlacePackID <64 hex digits>
    ///
    /// or by `JOURNEY_ROAD_PACK_URL` and `JOURNEY_PLACE_PACK_ID` in the environment, under the same
    /// rules: both must be given the same way, arguments come before the environment, the address's
    /// host must be this Mac's own, and nothing of it is kept for the next launch.
    public static let idArgument = "-JourneyPlacePackID", idVariable = "JOURNEY_PLACE_PACK_ID"

    /// The stand-in place pack this launch names; nil for nearly every launch.
    public static let launchStandIn = standIn(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)

    public static func standIn(arguments: [String], environment: [String: String]) -> HostedRoadPackHost.StandIn? {
        HostedRoadPackHost.standIn(arguments: arguments, environment: environment, idArgument: idArgument, idVariable: idVariable)
    }

    /// What a launch fetches places from, given the stand-ins it names: the stand-in place pack when it
    /// names one; none at all when it names a stand-in road pack and no place pack, so a launch that
    /// stands in for the host never asks the hosted place pack's host; else the hosted pack above.
    static func source(roads: HostedRoadPackHost.StandIn?, places: HostedRoadPackHost.StandIn?) -> HostedRoadPackHost.Source? {
        HostedRoadPackHost.source(standIn: places, other: roads, hosted: packID)
    }

    /// The folder under the app's Caches folder where place packs' chunks are kept: one of its own, so
    /// that opening a place pack never removes a road pack's chunks, nor a road pack a place pack's,
    /// and a stand-in's apart from the hosted pack's.
    static func folderName(standIn: Bool) -> String { standIn ? "PlacePackStandIn" : "PlacePack" }
}

/// The place pack's files as they are fetched (`HostedPackFetcher`): the parts first, then each listed
/// language's names file, then each listed language's names directory. A names file has a size and
/// chunks only in a pack opened with that language. A names directory is one chunk, the whole file,
/// which must have the size and the SHA-256 `places.dir` lists for it.
extension HostedPlacePack: HostedPackListing {
    typealias Chunk = HostedRoadPackChunk

    /// A chunk size no file reaches: a file of such chunks is one chunk.
    private static let wholeLog2 = 62

    /// A part, or the names file of a language this pack was opened with.
    private func chunked(_ file: Int) -> File? {
        if partSizes.indices.contains(file) { return part(file) }
        let language = file - partSizes.count
        guard listed.indices.contains(language) else { return nil }
        return names.first { $0.language == listed[language].code }?.file
    }

    /// The language whose names directory a file number is.
    private func namesDirectory(_ file: Int) -> Listed? {
        let language = file - partSizes.count - listed.count
        return listed.indices.contains(language) ? listed[language] : nil
    }

    func fileName(_ file: Int) -> String {
        if partSizes.indices.contains(file) { return Self.partName(file) }
        if let directory = namesDirectory(file) { return Self.namesDirectoryName(directory.code) }
        let language = file - partSizes.count
        return listed.indices.contains(language) ? Self.namesBlockName(listed[language].code) : ""
    }
    func fileSize(_ file: Int) -> Int { namesDirectory(file)?.size ?? chunked(file)?.size ?? 0 }
    func chunkLog2(_ file: Int) -> Int { namesDirectory(file) != nil ? Self.wholeLog2 : chunked(file)?.chunkLog2 ?? chunkLog2 }

    func chunk(named name: String, at offset: Int) -> Chunk? {
        let file: Int
        if let part = Int(name.dropFirst("places.blk.".count)), partSizes.indices.contains(part), Self.partName(part) == name { file = part }
        else if let language = listed.firstIndex(where: { Self.namesBlockName($0.code) == name }) { file = partSizes.count + language }
        else if let language = listed.firstIndex(where: { Self.namesDirectoryName($0.code) == name }) { file = partSizes.count + listed.count + language }
        else { return nil }
        let log2 = chunkLog2(file)
        guard offset >= 0, offset < fileSize(file), offset & ((1 << log2) - 1) == 0 else { return nil }
        return Chunk(file: file, index: offset >> log2)
    }

    func lists(_ bytes: Data, as chunk: Chunk) -> Bool {
        if let directory = namesDirectory(chunk.file) {
            return chunk.index == 0 && bytes.count == directory.size && FileDigest.sha256(bytes) == directory.digest
        }
        guard let file = chunked(chunk.file), chunk.index >= 0 else { return false }
        let at = (file.hashStart + chunk.index) * Self.hashBytes
        return at + Self.hashBytes <= file.hashes.count && bytes.count == range(of: chunk).count
            && SHA256.hash(data: bytes).prefix(Self.hashBytes).elementsEqual(file.hashes[at..<(at + Self.hashBytes)])
    }

    /// The one chunk a listed language's names directory is; nil for a language the pack does not list.
    func namesDirectoryChunk(_ language: String) -> Chunk? {
        listed.firstIndex { $0.code == language }.map { Chunk(file: partSizes.count + listed.count + $0, index: 0) }
    }

    /// The chunks a reader of this pack reads for questions about the boxes, as `Rows` reads them: the
    /// blocks of every entry of the groups whose box meets a box, with the wide rows whenever places of
    /// any group are asked for, and those entries' names in every language the pack was opened with.
    func chunks(_ boxes: [E7Box], groups: Set<Group>) -> Set<Chunk> {
        var read = groups
        if !groups.isDisjoint(with: [.settlement, .landmark, .rest]) { read.insert(.wide) }
        var wanted = Set<Int>()
        for box in boxes {
            for index in finder.entries(meeting: box, in: entries) where read.contains(entries[index].group) { wanted.insert(index) }
        }
        var chunks = Set<Chunk>()
        func take(_ file: Int, _ range: Range<Int>, _ log2: Int) {
            for index in (range.lowerBound >> log2)...((range.upperBound - 1) >> log2) { chunks.insert(Chunk(file: file, index: index)) }
        }
        for index in wanted {
            let place = place(of: entries[index])
            take(place.part, place.range, chunkLog2)
            for names in names {
                guard let block = names.blocks[index], let language = listed.firstIndex(where: { $0.code == names.language }) else { continue }
                take(partSizes.count + language, block.offset..<(block.offset + block.length), names.chunkLog2)
            }
        }
        return chunks
    }
}

/// A place pack on a host, read through the chunks kept on this Mac, as the road pack is
/// (`HostedRoadPackClient`): fetch first, read after. Before a calculation asks its place questions,
/// `prepare` fetches the chunks those questions read, with range requests, each checked against the
/// directory's hashes before it is kept; `store` then gives a place store that answers from the kept
/// chunks alone, with the reader a pack in a folder is read with. A question that reaches a chunk that
/// is not kept throws `OfflinePlaceStore.Unavailable.missing` and never answers "nothing here".
///
/// What the host is told: which chunks of which file are wanted, and this Mac's address; never a
/// coordinate, a name or a photo. A failure shows nothing and starts the host's quiet time
/// (`HostedPackHostFailures`), which the road pack's client shares when both are the app's own.
public final class HostedPlacePackClient: @unchecked Sendable {
    public var base: URL { fetcher.base }
    public var packID: String { fetcher.packID }
    public var cache: HostedRoadPackCache { fetcher.cache }
    let fetcher: HostedPackFetcher
    private let lock = NSLock()
    /// The bytes of `places.dir`, and the pack they are with no language opened: what the pack lists.
    private var directory: Data?
    private var listing: HostedPlacePack?
    /// The names directories in hand, by language, and the pack opened with each set of languages asked for.
    private var namesDirectories: [String: Data] = [:]
    private var packs: [[String]: HostedPlacePack] = [:]

    /// The most the kept chunks take after a calculation: 128 MiB. A week's trip reads a few megabytes;
    /// the whole world's pack is some 430 MB.
    public static let capBytes = 128 << 20
    /// The directory of the whole world is under two megabytes; more than this is not one.
    static let mostDirectoryBytes = 64 << 20

    /// The pack the app is built to fetch from; nil while none is hosted (`HostedPlacePackHost`). For a
    /// launch that names a stand-in place pack on this Mac, that one instead; and none for a launch that
    /// names a stand-in road pack only.
    public static let hosted: HostedPlacePackClient? = {
        guard let source = HostedPlacePackHost.source(roads: HostedRoadPackHost.launchStandIn, places: HostedPlacePackHost.launchStandIn),
              let root = HostedRoadPackCache.root(named: HostedPlacePackHost.folderName(standIn: source.standIn)) else { return nil }
        return HostedPlacePackClient(baseURL: source.baseURL, packID: source.packID,
                                     folder: source.standIn ? nil : HostedRoadPackHost.tagPrefix + source.packID, cacheRoot: root)
    }()

    /// Nil when there is nothing to fetch from: an empty or unusable address (only https is asked, and
    /// plain http of this Mac itself alone), or an id that is not a SHA-256 in lowercase hex. The quiet
    /// time after the host failed is shared with every other pack fetched from that host.
    public convenience init?(baseURL: String, packID: String, folder: String? = nil, cacheRoot: URL) {
        self.init(baseURL: baseURL, packID: packID, folder: folder, cacheRoot: cacheRoot, configuration: HostedRoadPackTransport.configuration, sharesFailures: true)
    }

    init?(baseURL: String, packID: String, folder: String? = nil, cacheRoot: URL, configuration: URLSessionConfiguration, backOff: Duration = .seconds(300),
          mostBytesAtOnce: Int = 8 << 20, sharesFailures: Bool = false,
          sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        guard let fetcher = HostedPackFetcher(baseURL: baseURL, packID: packID, folder: folder, cacheRoot: cacheRoot, directoryName: HostedPlacePack.directoryName,
                                              configuration: configuration, backOff: backOff, mostBytesAtOnce: mostBytesAtOnce,
                                              sharesFailures: sharesFailures, sleep: sleep) else { return nil }
        self.fetcher = fetcher
    }

    // MARK: State

    /// The pack as its directory lists it, with no language opened, once the directory is in hand (`open`).
    public var opened: HostedPlacePack? { lock.withLock { listing } }

    var isBackedOff: Bool { fetcher.isBackedOff }
    /// Lets the host be asked again at once.
    func forgetFailure() { fetcher.forgetFailure() }

    // MARK: Opening

    /// Takes the pack's directory: the kept copy when it has the pack's id, else the host's, which is
    /// kept when it has. False when it cannot be had now; nothing is asked while backed off.
    @discardableResult
    public func open() async -> Bool {
        await fetcher.directory(atMost: Self.mostDirectoryBytes, isOpen: { self.opened != nil }) { try self.adopt($0) }
    }

    /// The pack of a directory's bytes, which must have the id the app trusts.
    private func adopt(_ bytes: Data) throws {
        let listing = try HostedPlacePack(directory: bytes, source: HostedPackNoFiles(), expecting: packID)
        lock.withLock { directory = bytes; self.listing = listing }
    }

    /// The languages of those asked for that the pack lists, each once, in code order.
    private static func codes(_ languages: [String], of listing: HostedPlacePack) -> [String] {
        Set(languages).intersection(listing.listedLanguages).sorted()
    }

    /// The pack opened with the names of these languages and read from the kept chunks. Nothing is
    /// fetched here: nil until the directory and the names directory of each language are in hand, from
    /// an earlier `prepare` or kept on this Mac. A kept names directory that does not check is removed.
    private func pack(_ codes: [String]) -> HostedPlacePack? {
        let (directory, listing, known, pack) = lock.withLock { (self.directory, self.listing, namesDirectories, packs[codes]) }
        if let pack { return pack }
        guard let directory, let listing else { return nil }
        let kept = HostedPackKeptChunks(cache: cache, listed: listing)
        var given: [String: Data] = [:]
        for code in codes {
            if let bytes = known[code] { given[code] = bytes; continue }
            guard let size = listing.listed.first(where: { $0.code == code })?.size,
                  let bytes = try? kept.read(HostedPlacePack.namesDirectoryName(code), 0..<size) else { return nil }
            given[code] = bytes
        }
        guard let listed = try? HostedPlacePack(directory: directory, names: given, source: HostedPackNoFiles(), expecting: packID) else { return nil }
        let opened = listed.reading(from: HostedPackKeptChunks(cache: cache, listed: listed))
        lock.withLock { packs[codes] = opened; namesDirectories.merge(given) { known, _ in known } }
        return opened
    }

    // MARK: Fetching

    /// Boxes, and the groups of rows the questions about them read.
    public typealias Ask = (boxes: [E7Box], groups: Set<HostedPlacePack.Group>)

    /// Before a calculation asks its place questions: the directory, the names directory of each of
    /// `languages` the pack lists, then every chunk a reader with those languages reads for the
    /// questions, all asked for together so neighbours in a file share a request.
    ///
    /// Each ask is the boxes one kind of question puts to the rows, not the spots themselves, with the
    /// groups that kind reads: the name of a spot reads landmarks at the spot and settlements 15 km
    /// around it, airports are asked for 50 km around a cell, and so on. Asking each kind for its own
    /// boxes keeps the widest boxes from bringing every group. The wide rows are fetched with any group
    /// of places, as they are read with any.
    ///
    /// True when everything is kept and was read back true. Whatever cannot be had is left, and a
    /// question that reaches it throws `missing`; a later `prepare` fetches what is still missing.
    /// Throws only when the calculation is cancelled.
    @discardableResult
    public func prepare(boxes: [E7Box], groups: Set<HostedPlacePack.Group>, languages: [String]) async throws -> Bool {
        try await prepare([(boxes, groups)], languages: languages)
    }

    @discardableResult
    public func prepare(_ asks: [Ask], languages: [String]) async throws -> Bool {
        let ready = await open()
        try Task.checkCancellation()
        guard ready, let listing = opened else { return false }
        do {
            let codes = Self.codes(languages, of: listing)
            var pack = pack(codes)
            if pack == nil {
                try await fetcher.ensure(Set(codes.compactMap(listing.namesDirectoryChunk)), of: listing)
                pack = self.pack(codes)
            }
            guard let pack else { return false }
            let chunks = asks.reduce(into: Set<HostedRoadPackChunk>()) { $0.formUnion(pack.chunks($1.boxes, groups: $1.groups)) }
            try await fetcher.ensure(chunks, of: pack)
            // What a crash or a full disk left under a chunk's name is found now, not by the reader:
            // each kept chunk is read back and checked, and one that does not check is fetched once more.
            if !fetcher.kept(chunks, of: pack) { try await fetcher.ensure(chunks, of: pack) }
            return true
        }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return false
        }
    }

    /// The place store that answers from the chunks kept on this Mac alone, with names in those of
    /// `languages` the pack lists: what `prepare` was given the same languages for. Nil until the
    /// directory and those languages' names directories are in hand. It holds places and airports only
    /// (`OfflinePlaceStore.holdsTransit`), and a question that reaches a chunk not kept throws
    /// `OfflinePlaceStore.Unavailable.missing`.
    public func store(languages: [String]) -> OfflinePlaceStore? {
        // A launch that has not asked the host yet reads the directory it kept before.
        if opened == nil, let kept = try? Data(contentsOf: cache.directoryFile) { try? adopt(kept) }
        guard let listing = opened, let pack = pack(Self.codes(languages, of: listing)) else { return nil }
        return OfflinePlaceStore(pack: pack, at: cache.folder)
    }

    /// After a calculation: the kept chunks back to their cap, the least recently read first. The
    /// directory stays; a names directory goes like a chunk and is fetched again when it is next needed.
    public func prune() { cache.prune(to: Self.capBytes) }
}
