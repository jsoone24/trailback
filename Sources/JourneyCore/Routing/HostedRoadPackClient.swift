import Crypto
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where the road pack the app fetches from is hosted, and which pack it trusts.
public enum HostedRoadPackHost {
    /// The address packs are hosted under: a pack's files are `<baseURL>/pack-<packID>/roads.dir`,
    /// `roads.idx` and `roads.blk.NNN` (on a host that serves a release's files under its tag, the
    /// address up to the tag, with the pack's id as the tag). Only https is asked. Empty while nothing
    /// is hosted: then there is no pack, nothing is asked of any host, and every calculation goes as it
    /// does without one.
    public static let baseURL = "https://github.com/jsoone24/trailback/releases/download"
    /// The pack the app trusts: the SHA-256 of its `roads.dir`, as `export-road-pack` prints it. A
    /// directory a host sends is used only when it has this hash, and it lists the hash of every chunk of
    /// the other files, so nothing a host sends is used unchecked.
    /// What goes before a hosted pack's id in its folder (a release tag that is a bare hash is refused).
    public static let tagPrefix = "pack-"
    public static let packID = "da5e9bab3793ebd39791a2916aa6f93be74ae169736751ee1fd78b485675538f"

    /// A pack on this Mac itself that stands in for the hosted one during one launch, so the fetching can
    /// be checked without a public host. It is named by two launch arguments,
    ///
    ///     -JourneyRoadPackURL http://127.0.0.1:<port>/<path>   -JourneyRoadPackID <64 hex digits>
    ///
    /// or, for JourneyTool, whose commands count their arguments, by the same two in the environment:
    /// `JOURNEY_ROAD_PACK_URL` and `JOURNEY_ROAD_PACK_ID`. Arguments come before the environment.
    /// It is taken only when the address's host is this Mac's own: exactly `127.0.0.1`, `::1` or
    /// `localhost`, over http or https. Any other host, one name without the other, or an address that is
    /// none is passed over as if nothing had been said, and the pack above is used. Nothing of it is read
    /// from or written to UserDefaults, so the next launch without the arguments knows nothing of it.
    /// A launch that names one never asks the pack above's host, also when the id is not a pack's (then
    /// there is no pack), nor any address the stand-in sends a request on to (`HostedRoadPackTransport`);
    /// it keeps its chunks in a folder of their own (`HostedRoadPackCache.root`), and
    /// the app neither reopens the last library by itself nor remembers the one it opens, since areas
    /// taken from a stand-in are kept in whichever library is open.
    public struct StandIn: Equatable, Sendable {
        public let baseURL: String, packID: String
    }
    public static let addressArgument = "-JourneyRoadPackURL", idArgument = "-JourneyRoadPackID"
    public static let addressVariable = "JOURNEY_ROAD_PACK_URL", idVariable = "JOURNEY_ROAD_PACK_ID"

    /// The stand-in this launch names; nil for nearly every launch.
    public static let launchStandIn = standIn(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)

    /// The stand-in the arguments name, else the one the environment names; nil unless both the address
    /// and the id are given and the address's host is this Mac's own.
    public static func standIn(arguments: [String], environment: [String: String]) -> StandIn? {
        standIn(arguments: arguments, environment: environment, idArgument: idArgument, idVariable: idVariable)
    }

    /// The same for a pack of another kind (`HostedPlacePackHost`): the address is the one named here,
    /// the id has names of that kind's own.
    static func standIn(arguments: [String], environment: [String: String], idArgument: String, idVariable: String) -> StandIn? {
        func value(after name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        let named: (address: String, id: String)
        if let address = value(after: addressArgument), let id = value(after: idArgument) { named = (address, id) }
        else if let address = environment[addressVariable], let id = environment[idVariable] { named = (address, id) }
        else { return nil }
        guard let url = URL(string: named.address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), isOwnHost(url) else { return nil }
        return StandIn(baseURL: named.address, packID: named.id)
    }

    /// A pack one launch fetches from, and whether it is a stand-in.
    struct Source: Equatable {
        let baseURL: String, packID: String, standIn: Bool
    }

    /// What a launch fetches one kind of pack from, given the stand-in it names for that kind and the
    /// one it names for the other kind (roads and places): its own stand-in when it names one; nothing
    /// at all when it names a stand-in for the other kind only, so a launch that stands in for the host
    /// never asks the hosted pack's host; else the pack of id `hosted` the app is built with.
    static func source(standIn: StandIn?, other: StandIn?, hosted packID: String) -> Source? {
        if let standIn { return Source(baseURL: standIn.baseURL, packID: standIn.packID, standIn: true) }
        return other == nil ? Source(baseURL: baseURL, packID: packID, standIn: false) : nil
    }

    /// Whether an address's host is this Mac's own loopback address, by its exact name: no other spelling
    /// of the number, no name that only begins or ends with it, and no name or password before it.
    static func isOwnHost(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, var host = url.host?.lowercased() else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return ["127.0.0.1", "::1", "localhost"].contains(host)
    }
}

/// Why the hosted pack gave no answer. Whatever the reason, the caller goes on as it does without a
/// pack: nothing is shown for it, and nothing is remembered about the area.
public enum HostedRoadPackFailure: Error, Equatable, Sendable {
    /// The host answered with another status than the one asked for: 206 for a range (a host that
    /// ignores the range answers 200 with the whole file), 200 for the directory.
    case status(Int, retryAfter: Double?)
    /// A 206 for other bytes, for a file of another size, or packed on the way.
    case notTheRange
    /// Fewer or more bytes than asked for.
    case length
    /// A chunk whose bytes do not have the hash the directory lists.
    case hash
    /// Not asked: the host failed a moment ago (`HostedPackFetcher.backOff`).
    case backedOff
    /// The directory is not in hand.
    case notOpen
    /// A chunk could not be kept on this Mac.
    case notKept
    /// The host gave no answer: no network, no such host, a timeout, a connection lost.
    case noAnswer
}

/// One chunk of one file of a pack, the files numbered as the pack lists them (`HostedPackListing`).
struct HostedRoadPackChunk: Hashable, Comparable, Sendable {
    let file: Int, index: Int
    /// The pack's directory, which is fetched whole and takes its turn with the chunks.
    static let directory = HostedRoadPackChunk(file: -1, index: 0)
    static func < (a: Self, b: Self) -> Bool { (a.file, a.index) < (b.file, b.index) }
}

/// The road pack's files as they are fetched (`HostedPackFetcher`): the index is file 0, part `n` is
/// file `n + 1`.
extension HostedRoadPack: HostedPackListing {
    typealias Chunk = HostedRoadPackChunk

    func fileName(_ file: Int) -> String { file == 0 ? Self.indexName : Self.partName(file - 1) }
    func fileSize(_ file: Int) -> Int { file == 0 ? indexBytes : partSizes[file - 1] }
    func chunkLog2(_ file: Int) -> Int { file == 0 ? indexChunkLog2 : blockChunkLog2 }

    /// The chunk that starts at `offset` of the file `name`; nil for a name or a place that is none.
    func chunk(named name: String, at offset: Int) -> Chunk? {
        let file: Int
        if name == Self.indexName { file = 0 }
        else if let part = Int(name.dropFirst("roads.blk.".count)), partSizes.indices.contains(part), Self.partName(part) == name { file = part + 1 }
        else { return nil }
        let log2 = chunkLog2(file)
        guard offset >= 0, offset < fileSize(file), offset & ((1 << log2) - 1) == 0 else { return nil }
        return Chunk(file: file, index: offset >> log2)
    }

    /// Whether the bytes are the chunk the directory lists: its length and its hash.
    func lists(_ bytes: Data, as chunk: Chunk) -> Bool {
        let at = (hashStarts[chunk.file] + chunk.index) * Self.hashBytes
        return bytes.count == range(of: chunk).count
            && SHA256.hash(data: bytes).prefix(Self.hashBytes).elementsEqual(hashes[at..<(at + Self.hashBytes)])
    }

    /// The chunks of the index that `plan` reads for the boxes: those of every directory entry of the
    /// groups whose box meets a box.
    func indexChunks(_ boxes: [E7Box], groups: [OfflineRoadGroup]) -> Set<Chunk> {
        var chunks = Set<Chunk>()
        for cell in cells where groups.contains(cell.group) && boxes.contains(where: { Self.meets(cell.box, $0) }) {
            let first = (cell.first * Self.entryBytes) >> indexChunkLog2, last = ((cell.first + cell.count) * Self.entryBytes - 1) >> indexChunkLog2
            for index in first...last { chunks.insert(Chunk(file: 0, index: index)) }
        }
        return chunks
    }

    /// The chunks of the parts that hold the blocks.
    func blockChunks(_ blocks: [Block]) throws -> Set<Chunk> {
        var chunks = Set<Chunk>()
        for block in blocks {
            let place = try place(of: block)
            for index in (place.range.lowerBound >> blockChunkLog2)...((place.range.upperBound - 1) >> blockChunkLog2) {
                chunks.insert(Chunk(file: place.file, index: index))
            }
        }
        return chunks
    }
}

// MARK: - Kept chunks

/// The chunks of a hosted pack kept on this Mac, one file each, under the Caches folder (which macOS may
/// empty, and which is not backed up): what a trip needed once is not fetched again. The least recently
/// read are removed once they are more than `capBytes` together.
///
/// A chunk is written beside its name and renamed into place, so a reader (another calculation, another
/// copy of the app) sees a whole chunk or none; and every chunk read back is checked against the
/// directory's hash before it is used (`HostedPackKeptChunks`), so what a crash, a full disk or
/// anything else left there is never taken for the pack's.
public struct HostedRoadPackCache: Sendable {
    /// The most the kept chunks take after a calculation: 512 MiB.
    public static let capBytes = 512 << 20

    /// Where road packs' chunks are kept; nil in a test run, which leaves nothing in the user's Caches
    /// folder. A launch that names a stand-in pack on this Mac (`HostedRoadPackHost.StandIn`) keeps its
    /// chunks in a folder beside the hosted pack's, so neither removes or reads the other's.
    public static var root: URL? { root(named: folderName(standIn: HostedRoadPackHost.launchStandIn != nil)) }
    static func folderName(standIn: Bool) -> String { standIn ? "RoadPackStandIn" : "RoadPack" }

    /// The folder of that name under the app's Caches folder. Each kind of pack keeps its packs in a
    /// folder of its own, since opening a pack removes the folders beside its own (`removeOtherPacks`).
    static func root(named name: String) -> URL? {
        let process = ProcessInfo.processInfo.processName
        guard !process.contains("xctest"), !process.contains("swiftpm-testing") else { return nil }
        return AppIdentity.cachesFolder?.appendingPathComponent(name, isDirectory: true)
    }

    /// The folder of one pack: `<root>/<packID>`.
    public let folder: URL
    /// The name of the pack's directory, which is kept whole under its own name and never removed for room.
    public let directoryName: String
    static let partial = ".part-"

    public init(root: URL, packID: String, directoryName: String = HostedRoadPack.directoryName) {
        folder = root.appendingPathComponent(packID, isDirectory: true)
        self.directoryName = directoryName
    }

    func file(_ name: String, _ offset: Int) -> URL { folder.appendingPathComponent("\(name).\(offset)") }
    var directoryFile: URL { folder.appendingPathComponent(directoryName) }

    /// Whether a chunk of that length is kept. What it holds is checked when it is read.
    func holds(_ name: String, _ range: Range<Int>) -> Bool {
        var info = stat()
        return stat(file(name, range.lowerBound).path, &info) == 0 && Int(info.st_size) == range.count
    }

    /// A kept chunk, and it counts as read now; nil when it is not kept whole.
    func read(_ name: String, _ range: Range<Int>) -> Data? {
        let path = file(name, range.lowerBound).path
        var info = stat()
        guard stat(path, &info) == 0, Int(info.st_size) == range.count,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count == range.count else { return nil }
        // The time it was last read is its modification time, moved on at most once a minute.
        if Int(time(nil)) - systemModificationSeconds(info) > 60 { systemTouch(path) }
        return data
    }

    func keep(_ bytes: Data, as name: String, _ offset: Int) throws { try keep(bytes, at: file(name, offset)) }

    func keep(_ bytes: Data, at url: URL) throws {
        let temporary = folder.appendingPathComponent(Self.partial + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: temporary)
        } catch {
            unlink(temporary.path)
            throw HostedRoadPackFailure.notKept
        }
        guard rename(temporary.path, url.path) == 0 else {
            unlink(temporary.path)
            throw HostedRoadPackFailure.notKept
        }
    }

    func remove(_ name: String, _ offset: Int) { unlink(file(name, offset).path) }

    /// Removes the chunks read longest ago until those left are `cap` bytes or fewer, and what a download
    /// that never finished left behind an hour or more ago. The directory stays. Returns the bytes removed.
    @discardableResult
    public func prune(to cap: Int = capBytes, now: Date = Date()) -> Int {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var chunks: [(url: URL, size: Int, read: Date)] = [], total = 0, removed = 0
        for file in files {
            let name = file.lastPathComponent
            guard name != directoryName else { continue }
            let values = try? file.resourceValues(forKeys: Set(keys))
            let size = values?.fileSize ?? 0, read = values?.contentModificationDate ?? .distantPast
            if name.hasPrefix(Self.partial) {
                if now.timeIntervalSince(read) >= 3_600 { unlink(file.path) }
                continue
            }
            chunks.append((file, size, read)); total += size
        }
        for chunk in chunks.sorted(by: { ($0.read, $0.url.path) < ($1.read, $1.url.path) }) where total > cap {
            guard unlink(chunk.url.path) == 0 else { continue }
            total -= chunk.size; removed += chunk.size
        }
        return removed
    }

    /// Removes every pack's kept chunks: they are fetched again when a trip needs them.
    public static func clear(_ root: URL? = root) {
        guard let root, let packs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for pack in packs { try? FileManager.default.removeItem(at: pack) }
    }

    /// Removes the folders beside this pack's that are named as a pack is: the chunks of a pack the app
    /// no longer uses. Only what lies in this pack's own root goes, so packs of another kind, kept under
    /// another root, stay; and nothing with another kind of name goes, whatever folder the root is.
    func removeOtherPacks() {
        let root = folder.deletingLastPathComponent()
        guard let packs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for pack in packs where pack.lastPathComponent != folder.lastPathComponent && Self.isPackID(pack.lastPathComponent) {
            try? FileManager.default.removeItem(at: pack)
        }
    }

    /// Whether a name is a pack's id: a SHA-256 in lowercase hex.
    static func isPackID(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

// MARK: - Transport

/// Asks a host for bytes of a file and takes nothing but exactly those: the answer to a range must be a
/// 206 that names the bytes asked for and the size of the file the directory lists, and its body that
/// many bytes; anything else is refused as soon as it shows (a 200 with the whole file is stopped at its
/// headers, a body that runs over at the byte it does). One session for every request: no cookie,
/// credential or cache is kept, and the bytes are asked for as they are stored (`identity`), since the
/// ranges count the file's own bytes.
final class HostedRoadPackTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Expect: Sendable {
        /// These bytes of a file of this size.
        case range(Range<Int>, of: Int)
        /// The whole file, when it is no longer than this.
        case whole(atMost: Int)

        var mostBytes: Int {
            switch self {
            case .range(let range, _): range.count
            case .whole(let most): most
            }
        }
    }

    private struct Pending {
        let expect: Expect
        var body = Data()
        var failure: HostedRoadPackFailure?
        /// Off macOS: where the host sent the request, which `get` then asks itself.
        var sentOn: URL?
        let done: CheckedContinuation<Data, Error>
    }

    /// Off macOS a request that is sent on is not followed by the session: swift-corelibs URLSession
    /// can stop the whole process on an internal `try!` (libcurl error 43) when several requests on one
    /// session are redirected at once, as GitHub's release downloads are. `get` asks the new address
    /// itself instead, as a fresh request.
    private struct SentOn: Error { let url: URL }
    private static let mostHops = 5

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private var session: URLSession?

    /// No request waits on a silent host longer than a quarter of a minute.
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCredentialStorage = nil
        configuration.urlCache = nil; configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15; configuration.timeoutIntervalForResource = 300
        configuration.httpMaximumConnectionsPerHost = HostedRoadPackWork.requestsAtOnce
        return configuration
    }

    init(configuration: URLSessionConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// The session keeps this object until it is told to let go.
    func invalidate() { session?.invalidateAndCancel() }

    /// The request carries the file's address, the range and a generic client name, nothing else: the
    /// languages this Mac is set to, which the system would add of itself, are not sent either.
    func get(_ url: URL, _ expect: Expect) async throws -> Data {
        var url = url
        for _ in 0...Self.mostHops {
            do { return try await getOnce(url, expect) } catch let sent as SentOn { url = sent.url }
        }
        throw HostedRoadPackFailure.status(302, retryAfter: nil)
    }

    private func getOnce(_ url: URL, _ expect: Expect) async throws -> Data {
        guard let session else { throw HostedRoadPackFailure.notOpen }
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        request.setValue(OpenStreetMapAreas.userAgent, forHTTPHeaderField: "User-Agent")
        if case .range(let range, _) = expect {
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { pending[task.taskIdentifier] = Pending(expect: expect, done: continuation) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    /// Why an answer's headers are not what was asked for; nil when they are.
    static func refusal(_ response: URLResponse, _ expect: Expect) -> HostedRoadPackFailure? {
        guard let http = response as? HTTPURLResponse else { return .status(0, retryAfter: nil) }
        let wanted: Int = if case .range = expect { 206 } else { 200 }
        guard http.statusCode == wanted else {
            let after = http.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return .status(http.statusCode, retryAfter: after)
        }
        if let encoding = http.value(forHTTPHeaderField: "Content-Encoding"), encoding.lowercased() != "identity" { return .notTheRange }
        switch expect {
        case .range(let range, let size):
            // "bytes 0-1048575/52428800"
            let named = http.value(forHTTPHeaderField: "Content-Range")?.replacingOccurrences(of: " ", with: "").lowercased()
            guard named == "bytes\(range.lowerBound)-\(range.upperBound - 1)/\(size)" else { return .notTheRange }
        case .whole(let most):
            if http.expectedContentLength > Int64(most) { return .length }
        }
        return nil
    }

    /// A pack on this Mac itself (`HostedRoadPackHost.StandIn`) is asked at its own address and nowhere
    /// else: when it answers by sending the request on to another address, the request is not sent on,
    /// and the answer is refused like any other that is not the bytes asked for. A pack elsewhere is
    /// followed where its host sends.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let ownHost = task.originalRequest?.url.map(HostedRoadPackHost.isOwnHost) ?? false
        #if canImport(Darwin)
        completionHandler(ownHost ? nil : request)
        #else
        if !ownHost, let next = request.url {
            lock.withLock { pending[task.taskIdentifier]?.sentOn = next }
        }
        completionHandler(nil)
        #endif
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let refused = lock.withLock { () -> Bool in
            guard let entry = pending[dataTask.taskIdentifier] else { return true }
            // The redirect answer itself; its body is not wanted.
            if entry.sentOn != nil { return true }
            let failure = Self.refusal(response, entry.expect)
            pending[dataTask.taskIdentifier]?.failure = failure
            return failure != nil
        }
        completionHandler(refused ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock { () -> Bool in
            guard let entry = pending[dataTask.taskIdentifier], entry.failure == nil else { return false }
            guard entry.body.count + data.count <= entry.expect.mostBytes else {
                pending[dataTask.taskIdentifier]?.failure = .length
                pending[dataTask.taskIdentifier]?.body = Data()
                return true
            }
            pending[dataTask.taskIdentifier]?.body.append(data)
            return false
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let entry = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let next = entry.sentOn { entry.done.resume(throwing: SentOn(url: next)) }
        else if let failure = entry.failure { entry.done.resume(throwing: failure) }
        else if let error { entry.done.resume(throwing: error) }
        else if case .range(let range, _) = entry.expect, entry.body.count != range.count { entry.done.resume(throwing: HostedRoadPackFailure.length) }
        else { entry.done.resume(returning: entry.body) }
    }
}

// MARK: - One download at a time per chunk

/// Shares the downloads of a pack's chunks among everything that wants them at once (several areas of
/// one calculation, a drawing beside a route search): a chunk on its way is waited for, not asked for
/// again; chunks that lie one after another in a file are asked for in one request, up to `together` of
/// them; and no more than `requestsAtOnce` requests go at a time. A waiter whose task is cancelled
/// stops waiting at once, and a download nobody waits for any more is cancelled.
actor HostedRoadPackWork {
    typealias Chunk = HostedRoadPackChunk
    static let requestsAtOnce = 4

    private final class Waiter: @unchecked Sendable {
        var left: Int
        var resume: CheckedContinuation<Void, Never>?
        init(left: Int) { self.left = left }
    }
    private struct Run {
        let task: Task<Void, Never>
        let chunks: [Chunk]
        var waiters: [Waiter] = []
    }
    private var runs: [UUID: Run] = [:]
    private var inFlight: [Chunk: UUID] = [:]
    private var going = 0
    private var queued: [CheckedContinuation<Void, Never>] = []

    /// Returns once every chunk is kept, was tried and failed, or the caller's task is cancelled; the
    /// caller looks at what is kept. `fetch` is given runs of chunks of one file that lie one after
    /// another, and keeps them or does not; `kept` says whether a chunk needs no fetching.
    func ensure(_ chunks: [Chunk], kept: @Sendable (Chunk) -> Bool, together: @Sendable (Int) -> Int,
                fetch: @escaping @Sendable ([Chunk]) async -> Void) async {
        var ids: [UUID] = [], mine: [Chunk] = []
        for chunk in Set(chunks).sorted() where !kept(chunk) {
            if let id = inFlight[chunk] { if !ids.contains(id) { ids.append(id) } } else { mine.append(chunk) }
        }
        for group in Self.joined(mine, together: together) {
            let id = UUID()
            let task = Task {
                await self.enter()
                if !Task.isCancelled { await fetch(group) }
                self.leave()
                self.finished(id, group)
            }
            runs[id] = Run(task: task, chunks: group)
            for chunk in group { inFlight[chunk] = id }
            ids.append(id)
        }
        guard !ids.isEmpty else { return }
        let waiter = Waiter(left: ids.count), waited = ids
        for id in ids { runs[id]?.waiters.append(waiter) }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if waiter.left == 0 { continuation.resume() } else { waiter.resume = continuation }
            }
        } onCancel: { Task { await self.abandon(waiter, waited) } }
    }

    /// Chunks of one file that lie one after another, at most `together` of that file's in a run. The
    /// directory is always a run of its own.
    static func joined(_ chunks: [Chunk], together: (Int) -> Int) -> [[Chunk]] {
        var runs: [[Chunk]] = []
        for chunk in chunks {
            if let last = runs.last?.last, chunk.file >= 0, last.file == chunk.file, last.index + 1 == chunk.index,
               runs[runs.count - 1].count < max(1, together(chunk.file)) {
                runs[runs.count - 1].append(chunk)
            } else {
                runs.append([chunk])
            }
        }
        return runs
    }

    private func enter() async {
        if going < Self.requestsAtOnce { going += 1; return }
        await withCheckedContinuation { queued.append($0) }
    }

    private func leave() {
        if queued.isEmpty { going -= 1 } else { queued.removeFirst().resume() }
    }

    private func finished(_ id: UUID, _ group: [Chunk]) {
        for chunk in group where inFlight[chunk] == id { inFlight[chunk] = nil }
        guard let run = runs.removeValue(forKey: id) else { return }
        for waiter in run.waiters {
            waiter.left -= 1
            if waiter.left == 0 { waiter.resume?.resume(); waiter.resume = nil }
        }
    }

    private func abandon(_ waiter: Waiter, _ ids: [UUID]) {
        guard waiter.left > 0 else { return }
        waiter.left = 0
        waiter.resume?.resume(); waiter.resume = nil
        for id in ids {
            guard var run = runs[id] else { continue }
            run.waiters.removeAll { $0 === waiter }
            runs[id] = run
            guard run.waiters.isEmpty else { continue }
            // Nobody waits for it any more. Whoever wants its chunks from now on starts a download of
            // their own and does not join one that is being stopped.
            run.task.cancel()
            for chunk in run.chunks where inFlight[chunk] == id { inFlight[chunk] = nil }
        }
    }
}

// MARK: - The pack on a host

/// A road pack on a host, read through the chunks kept on this Mac: the chunks an area needs are fetched
/// with range requests, checked against the directory's hashes and kept (`HostedPackFetcher`), and the
/// area's document is then made from the kept chunks alone, by the same reader a pack in a folder is read
/// with. So a document from here is the document the pack's own store gives, or there is none: a chunk
/// that cannot be had or does not check throws, and the caller goes on as it does without a pack.
///
/// What the host is told: which chunks (of the size the directory names) of which file are wanted, in the order of the files,
/// and this Mac's address; never a coordinate, a time, a name or a photo. After a failure nothing is
/// asked of the host for `backOff`, so a host that is down costs one wait, not one per area or per edit.
public final class HostedRoadPackClient: @unchecked Sendable {
    public var base: URL { fetcher.base }
    public var packID: String { fetcher.packID }
    public var cache: HostedRoadPackCache { fetcher.cache }
    /// How long nothing is asked of the host after it failed.
    var backOff: Duration { fetcher.backOff }
    let fetcher: HostedPackFetcher
    private let lock = NSLock()
    private var pack: HostedRoadPack?

    /// The most one request asks for: 8 MiB, so a slow host or a run stopped half way loses little.
    var mostBytesAtOnce: Int { fetcher.mostBytesAtOnce }
    /// The directory of the whole world is a few megabytes; more than this is not one.
    static let mostDirectoryBytes = 64 << 20
    /// How often one request is made before its chunks are given up for this calculation.
    static let attempts = HostedPackFetcher.attempts
    /// The longest a host's "retry after" is waited for.
    static let longestWait = HostedPackFetcher.longestWait

    /// The pack the app is built to fetch from; nil while none is hosted (`HostedRoadPackHost`). For a
    /// launch that names a stand-in on this Mac, that one instead, and never the hosted one; and none
    /// for a launch that names a stand-in place pack only (`HostedRoadPackHost.source`).
    public static let hosted: HostedRoadPackClient? = {
        guard let source = HostedRoadPackHost.source(standIn: HostedRoadPackHost.launchStandIn, other: HostedPlacePackHost.launchStandIn, hosted: HostedRoadPackHost.packID),
              let root = HostedRoadPackCache.root(named: HostedRoadPackCache.folderName(standIn: source.standIn)) else { return nil }
        return HostedRoadPackClient(baseURL: source.baseURL, packID: source.packID,
                                    folder: source.standIn ? nil : HostedRoadPackHost.tagPrefix + source.packID, cacheRoot: root)
    }()

    /// Nil when there is nothing to fetch from: an empty or unusable address (only https is asked, and
    /// plain http of this Mac itself alone), or an id that is not a SHA-256 in lowercase hex.
    /// The quiet time after the host failed is shared with every other pack fetched from that host
    /// (`HostedPackHostFailures`).
    public convenience init?(baseURL: String, packID: String, folder: String? = nil, cacheRoot: URL) {
        self.init(baseURL: baseURL, packID: packID, folder: folder, cacheRoot: cacheRoot, configuration: HostedRoadPackTransport.configuration, sharesFailures: true)
    }

    init?(baseURL: String, packID: String, folder: String? = nil, cacheRoot: URL, configuration: URLSessionConfiguration, backOff: Duration = .seconds(300),
          mostBytesAtOnce: Int = 8 << 20, sharesFailures: Bool = false,
          sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        guard let fetcher = HostedPackFetcher(baseURL: baseURL, packID: packID, folder: folder, cacheRoot: cacheRoot, directoryName: HostedRoadPack.directoryName,
                                              configuration: configuration, backOff: backOff, mostBytesAtOnce: mostBytesAtOnce,
                                              sharesFailures: sharesFailures, sleep: sleep) else { return nil }
        self.fetcher = fetcher
    }

    // MARK: State

    /// The pack, once its directory is in hand (`open`).
    public var opened: HostedRoadPack? { lock.withLock { pack } }

    /// Whether the pack holds the whole of the area. False until the directory is in hand: an area is
    /// taken for the pack's only when it is known to be.
    public func covers(_ area: OpenStreetMapAreas.Area) -> Bool { opened?.covers(area) ?? false }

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
    private func adopt(_ directory: Data) throws {
        let listed = try HostedRoadPack(directory: directory, source: HostedPackNoFiles(), expecting: packID)
        let pack = listed.reading(from: HostedPackKeptChunks(cache: cache, listed: listed))
        lock.withLock { self.pack = pack }
    }

    // MARK: Fetching

    /// Has every chunk the areas' documents read kept: the chunks of the index their boxes reach, then,
    /// read from those, the chunks of the blocks. All the areas' chunks are asked for together, so
    /// neighbours in a file share a request whichever area wants them.
    private func fill(_ pack: HostedRoadPack, for areas: [OpenStreetMapAreas.Area]) async throws {
        var asks: [(boxes: [E7Box], groups: [OfflineRoadGroup])] = [], index = Set<HostedRoadPackChunk>()
        for area in areas {
            let boxes = try OfflineRoadStore.boxes(area), groups = OfflineRoadStore.groups(area)
            asks.append((boxes, groups)); index.formUnion(pack.indexChunks(boxes, groups: groups))
        }
        try await fetcher.ensure(index, of: pack)
        var blocks = Set<HostedRoadPackChunk>()
        let session = HostedRoadPack.Session(pack)
        for ask in asks {
            try Task.checkCancellation()
            blocks.formUnion(try pack.blockChunks(try pack.plan(ask.boxes, groups: ask.groups, session: session)))
        }
        try await fetcher.ensure(blocks, of: pack)
    }

    /// Before a calculation takes its areas: the directory, and every chunk of the areas the pack holds,
    /// fetched together. Whatever cannot be had is left: those areas then get no document from here.
    /// Throws only when the calculation is cancelled.
    public func prepare(_ areas: [OpenStreetMapAreas.Area]) async throws {
        let ready = await open()
        try Task.checkCancellation()
        guard ready, let pack = opened else { return }
        do { try await fill(pack, for: areas.filter(pack.covers)) }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation() }
    }

    /// The area's document, as `HostedRoadPack.document` makes it from the kept chunks; chunks not kept
    /// yet are fetched first (none, for an area `prepare` was given, or a quarter of one). Throws when
    /// the pack cannot answer now, and `OpenStreetMapAreas.TooLarge` as the store does.
    public func document(for area: OpenStreetMapAreas.Area, limits: OfflineRoadStore.Limits = .standard) async throws -> Data {
        guard let pack = opened else { throw HostedRoadPackFailure.notOpen }
        do {
            try await fill(pack, for: [area])
            return try pack.document(for: area, limits: limits)
        } catch OfflineRoadStore.Unavailable.missing {
            // A kept chunk went meanwhile (removed as least recently read, or it did not check): once more.
            try await fill(pack, for: [area])
            return try pack.document(for: area, limits: limits)
        }
    }

    /// After a calculation: the kept chunks back to their cap, the least recently read first.
    public func prune() { cache.prune() }
}
