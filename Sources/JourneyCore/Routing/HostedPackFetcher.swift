import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What fetching needs to know of a hosted pack once its directory is in hand: the pack's other files,
/// numbered from 0, each with its name, its size and the size of its chunks, and what every chunk must
/// be. The road pack and the place pack each say this of their own files; the fetching and the keeping
/// are the same for both (`HostedPackFetcher`, `HostedPackKeptChunks`).
protocol HostedPackListing: Sendable {
    func fileName(_ file: Int) -> String
    func fileSize(_ file: Int) -> Int
    func chunkLog2(_ file: Int) -> Int
    /// The chunk that starts at `offset` of the file `name`; nil for a name or a place that is none.
    func chunk(named name: String, at offset: Int) -> HostedRoadPackChunk?
    /// Whether the bytes are the chunk the directory lists: its length and its hash.
    func lists(_ bytes: Data, as chunk: HostedRoadPackChunk) -> Bool
}

extension HostedPackListing {
    /// The bytes of its file a chunk is: the last chunk of a file is short.
    func range(of chunk: HostedRoadPackChunk) -> Range<Int> {
        let start = chunk.index << chunkLog2(chunk.file)
        return start..<min(fileSize(chunk.file), start + (1 << chunkLog2(chunk.file)))
    }
}

/// A pack's files read from the kept chunks alone: a chunk that is not kept is `missing`, and so is one
/// that does not have the hash the directory lists, which is removed. Nothing is fetched here: this is
/// read on the thread that makes a document or answers a question.
struct HostedPackKeptChunks<Listing: HostedPackListing>: HostedRoadPackSource {
    let cache: HostedRoadPackCache
    /// The pack's directory, for what each chunk must be.
    let listed: Listing

    func read(_ name: String, _ range: Range<Int>) throws -> Data {
        guard let chunk = listed.chunk(named: name, at: range.lowerBound), listed.range(of: chunk) == range else { throw OfflineRoadStore.Unavailable.io }
        guard let bytes = cache.read(name, range) else { throw OfflineRoadStore.Unavailable.missing }
        guard listed.lists(bytes, as: chunk) else {
            cache.remove(name, range.lowerBound)
            throw OfflineRoadStore.Unavailable.missing
        }
        return bytes
    }
}

/// The source of a pack whose directory alone is in hand.
struct HostedPackNoFiles: HostedRoadPackSource {
    func read(_ name: String, _ range: Range<Int>) throws -> Data { throw OfflineRoadStore.Unavailable.missing }
}

/// When a host last failed, and why. A fetcher asks nothing of its host for a while after a failure;
/// the fetchers of every pack the app takes from one host share one of these (`shared(for:)`), so a host
/// that is down or busy costs one wait whichever pack found it so, and is left alone by all of them
/// until the wait is over. What is wrong with one pack alone is kept by that pack's fetcher
/// (`HostedPackFetcher.own`).
final class HostedPackHostFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var failedAt: ContinuousClock.Instant?
    private var last: HostedRoadPackFailure?

    func note(_ failure: HostedRoadPackFailure) { lock.withLock { failedAt = .now; last = failure } }
    func forget() { lock.withLock { failedAt = nil; last = nil } }
    /// Why the host failed last, while that is remembered.
    var failure: HostedRoadPackFailure? { lock.withLock { last } }
    /// The failure remembered and when it was.
    var latest: (failure: HostedRoadPackFailure, at: ContinuousClock.Instant)? {
        lock.withLock { if let last, let failedAt { (last, failedAt) } else { nil } }
    }
    /// Whether the host failed no longer ago than `backOff`.
    func isRecent(within backOff: Duration) -> Bool { lock.withLock { failedAt.map { ContinuousClock.now - $0 < backOff } ?? false } }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: [String: HostedPackHostFailures] = [:]

    /// The one for the host of an address: its scheme, name and port, whatever the path.
    static func shared(for base: URL) -> HostedPackHostFailures {
        let scheme = base.scheme?.lowercased() ?? ""
        let key = "\(scheme)://\(base.host?.lowercased() ?? ""):\(base.port ?? (scheme == "http" ? 80 : 443))"
        return lock.withLock {
            if let known = hosts[key] { return known }
            let new = HostedPackHostFailures()
            hosts[key] = new
            return new
        }
    }
}

/// Fetches the files of one hosted pack and keeps them on this Mac: the directory whole, everything else
/// by range requests of whole chunks, each chunk checked against what the directory lists before any is
/// kept. What a pack's files are and which chunks a question needs is the pack's own business
/// (`HostedRoadPackClient`, `HostedPlacePackClient`); how they are asked for, checked and kept is here,
/// once.
///
/// Only https is asked, and plain http of this Mac itself alone (a stand-in pack of one launch). What the
/// host is told: which chunks of which file are wanted, and this Mac's address; never a coordinate, a
/// time, a name or a photo. A failure is quiet: the caller sees that the chunks are not kept and goes on
/// as it does without a pack. After a failure nothing is asked of the host for `backOff`, so a host that
/// is down costs one wait, not one per question, and not one per pack either (`HostedPackHostFailures`).
/// A failure that says something of this pack only (a file the host does not have, bytes that do not
/// check, a range not kept to, a chunk this Mac could not keep) quiets this fetcher alone: another pack
/// on the same host is still fetched.
final class HostedPackFetcher: @unchecked Sendable {
    typealias Chunk = HostedRoadPackChunk

    let base: URL
    let packID: String, folder: String
    let cache: HostedRoadPackCache
    /// How long nothing is asked of the host after it failed.
    let backOff: Duration
    /// The most one request asks for, so a slow host or a run stopped half way loses little.
    let mostBytesAtOnce: Int
    private let transport: HostedRoadPackTransport
    private let sleep: @Sendable (Double) async throws -> Void
    private let work = HostedRoadPackWork()
    /// The host's failures: this fetcher's own, or those every fetcher of that host shares.
    let failures: HostedPackHostFailures
    /// What failed for this pack alone. The same record as `failures` when nothing is shared.
    private let own: HostedPackHostFailures

    /// How often one request is made before its chunks are given up for this calculation.
    static let attempts = 3
    /// The longest a host's "retry after" is waited for.
    static let longestWait = 30.0

    /// Nil when there is nothing to fetch from: an empty or unusable address (only https is asked, and
    /// plain http of this Mac itself alone), or an id that is not a SHA-256 in lowercase hex.
    /// `directoryName` is the pack's directory file, as the host and the kept copy name it. With
    /// `sharesFailures` the quiet time after a failure is the host's, shared with every other fetcher
    /// of that host made so; without, this fetcher's own.
    /// `folder` is where the host keeps the pack's files under the address: the id unless named (the
    /// app's own pack is under a release tag, which may not be a bare hash).
    init?(baseURL: String, packID: String, folder: String? = nil, cacheRoot: URL, directoryName: String, configuration: URLSessionConfiguration, backOff: Duration,
          mostBytesAtOnce: Int, sharesFailures: Bool, sleep: @escaping @Sendable (Double) async throws -> Void) {
        guard !baseURL.isEmpty, let base = URL(string: baseURL), base.host?.isEmpty == false,
              base.scheme?.lowercased() == "https" || (base.scheme?.lowercased() == "http" && HostedRoadPackHost.isOwnHost(base)),
              HostedRoadPackCache.isPackID(packID) else { return nil }
        self.base = base; self.packID = packID; self.folder = folder ?? packID
        cache = HostedRoadPackCache(root: cacheRoot, packID: packID, directoryName: directoryName)
        self.backOff = backOff; self.mostBytesAtOnce = mostBytesAtOnce; self.sleep = sleep
        own = HostedPackHostFailures()
        failures = sharesFailures ? .shared(for: base) : own
        transport = HostedRoadPackTransport(configuration: configuration)
    }

    deinit { transport.invalidate() }

    // MARK: Failures

    var isBackedOff: Bool { failures.isRecent(within: backOff) || own.isRecent(within: backOff) }
    /// Lets the host be asked again at once.
    func forgetFailure() { failures.forget(); own.forget() }

    /// Whether a failure is the host's, whatever was asked of it: no answer at all, or an answer that
    /// it is busy or broken (408, 429, any 5xx, or one that is not HTTP). Anything else is this pack's.
    static func isHostWide(_ failure: HostedRoadPackFailure) -> Bool {
        switch failure {
        case .noAnswer: true
        case .status(let code, _): code == 0 || code == 408 || code == 429 || code >= 500
        default: false
        }
    }

    private func note(_ error: Error) {
        let failure = error as? HostedRoadPackFailure ?? (error is URLError ? .noAnswer : .notKept)
        (Self.isHostWide(failure) ? failures : own).note(failure)
    }

    /// Why the last fetch failed: the later of the host's failure and this pack's own.
    private var lastFailure: HostedRoadPackFailure? {
        guard let host = failures.latest else { return own.failure }
        guard let mine = own.latest else { return host.failure }
        return mine.at >= host.at ? mine.failure : host.failure
    }

    /// Runs one download; a failure that is not a cancellation starts the back-off.
    private func attempt(_ download: () async throws -> Void) async {
        do { try await download() }
        catch is CancellationError {}
        catch { note(error) }
    }

    // MARK: Asking

    private func url(_ name: String) -> URL { base.appendingPathComponent(folder).appendingPathComponent(name) }

    /// One request for bytes of the pack's file `name`, made again a few times when the host may answer
    /// the next time: a busy host (429 or 503) once, after the wait it names, at most `longestWait`; a
    /// gateway error, a timeout, a connection lost or a body cut short after a moment. Anything else
    /// fails at once: a host that ignores ranges or names other bytes will do so again, and a Mac
    /// without a network has none.
    private func request(_ name: String, _ expect: HostedRoadPackTransport.Expect) async throws -> Data {
        var waited = false
        for attempt in 1...Self.attempts {
            let again = attempt < Self.attempts
            do { return try await transport.get(url(name), expect) }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch let HostedRoadPackFailure.status(code, after) where (code == 429 || code == 503) && again && !waited {
                waited = true
                try await sleep(min(max(after ?? 5, 1), Self.longestWait))
            }
            catch let HostedRoadPackFailure.status(code, _) where [500, 502, 504].contains(code) && again { try await sleep(Double(attempt)) }
            catch HostedRoadPackFailure.length where again { try await sleep(Double(attempt)) }
            catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) && again { try await sleep(Double(attempt)) }
        }
        throw HostedRoadPackFailure.notKept
    }

    // MARK: The directory

    /// Has the pack's directory taken by `adopt`, which throws for bytes that are not the pack's: the
    /// kept copy when `adopt` takes it, else the host's, no longer than `most` bytes, which is kept once
    /// `adopt` has taken it; the folders of other packs beside this one's then go. `isOpen` says whether
    /// a directory was taken. False when it cannot be had now; nothing is asked while backed off.
    func directory(atMost most: Int, isOpen: @escaping @Sendable () -> Bool, adopt: @escaping @Sendable (Data) throws -> Void) async -> Bool {
        if isOpen() { return true }
        if let kept = try? Data(contentsOf: cache.directoryFile), (try? adopt(kept)) != nil { return true }
        guard !isBackedOff else { return false }
        await work.ensure([.directory], kept: { _ in isOpen() }, together: { _ in 1 }) { _ in
            await self.attempt {
                let data = try await self.request(self.cache.directoryName, .whole(atMost: most))
                try adopt(data)
                try? self.cache.keep(data, at: self.cache.directoryFile)
                self.cache.removeOtherPacks()
            }
        }
        return isOpen()
    }

    // MARK: Chunks

    /// Fetches chunks of one file that lie one after another with one range request and keeps them. Each
    /// chunk is checked against the directory's hash before any is kept; bytes that do not check are
    /// asked for once more and then given up, and nothing of them is kept.
    private func fetch(_ group: [Chunk], of pack: some HostedPackListing) async throws {
        guard let first = group.first, let last = group.last else { return }
        let name = pack.fileName(first.file), range = pack.range(of: first).lowerBound..<pack.range(of: last).upperBound
        var askedAgain = false
        while true {
            let body = try await request(name, .range(range, of: pack.fileSize(first.file)))
            var pieces: [(offset: Int, bytes: Data)] = []
            for chunk in group {
                let own = pack.range(of: chunk)
                let piece = body.subdata(in: (body.startIndex + own.lowerBound - range.lowerBound)..<(body.startIndex + own.upperBound - range.lowerBound))
                guard pack.lists(piece, as: chunk) else { break }
                pieces.append((own.lowerBound, piece))
            }
            if pieces.count == group.count {
                for piece in pieces { try cache.keep(piece.bytes, as: name, piece.offset) }
                return
            }
            guard !askedAgain else { throw HostedRoadPackFailure.hash }
            askedAgain = true
        }
    }

    /// Has the chunks kept: those missing are fetched, unless the host failed a moment ago. Everyone who
    /// wants a chunk at once shares one download of it, neighbours in a file share a request, and no
    /// more than a few requests go at a time (`HostedRoadPackWork`). Throws when a chunk is not kept
    /// after all, with the reason the host failed for, and when the caller's task is cancelled.
    func ensure(_ chunks: Set<Chunk>, of pack: some HostedPackListing) async throws {
        let cache = cache
        let kept: @Sendable (Chunk) -> Bool = { cache.holds(pack.fileName($0.file), pack.range(of: $0)) }
        let missing = chunks.filter { !kept($0) }
        guard !missing.isEmpty else { return }
        guard !isBackedOff else { throw HostedRoadPackFailure.backedOff }
        let most = mostBytesAtOnce
        await work.ensure(Array(missing), kept: kept, together: { max(1, most >> pack.chunkLog2($0)) }) { group in
            await self.attempt { try await self.fetch(group, of: pack) }
        }
        try Task.checkCancellation()
        guard missing.allSatisfy(kept) else { throw lastFailure ?? .notKept }
    }

    /// Reads each of the chunks back from what is kept and checks it against the directory, as a reader
    /// will; one that is not there or does not check is removed. True when every one is kept and true.
    /// Each chunk counts as read now.
    func kept(_ chunks: Set<Chunk>, of pack: some HostedPackListing) -> Bool {
        var all = true
        for chunk in chunks {
            let name = pack.fileName(chunk.file), range = pack.range(of: chunk)
            if let bytes = cache.read(name, range), pack.lists(bytes, as: chunk) { continue }
            cache.remove(name, range.lowerBound)
            all = false
        }
        return all
    }
}
