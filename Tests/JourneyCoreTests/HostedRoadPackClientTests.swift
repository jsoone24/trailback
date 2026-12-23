import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@testable import JourneyCore

/// A stand-in host for a road pack: answers the pack session's requests from a folder, by ranges, inside
/// this process. It is put on that session's own configuration, so no other session sees it and no
/// request of these tests leaves the process.
final class RoadPackHostStub: URLProtocol, @unchecked Sendable {
  struct Answer: Sendable {
    var status = 206
    var headers: [String: String] = [:]
    var body = Data()
    /// The request fails with this instead of being answered.
    var error: URLError.Code?
    /// Seconds before the answer.
    var delay = 0.0
    /// The host answers by sending the request on to this address (a 302).
    var sentOnTo: URL?
  }

  struct Request: Sendable {
    let name: String
    let range: Range<Int>?
    let headers: [String: String]
  }

  /// One host: a name no real host has, the folder it serves and what it was asked.
  final class Host: @unchecked Sendable {
    typealias Change = @Sendable (_ name: String, _ range: Range<Int>?, _ call: Int, _ answer: inout Answer) -> Void
    let name: String
    let folder: URL
    let packID: String
    private let lock = NSLock()
    private var log: [Request] = [], slept: [Double] = [], change: Change?

    /// `named`: the host's name when it must be a certain one (this Mac's own); one test at most uses each.
    init(serving folder: URL, packID: String, named: String = "pack-\(UUID().uuidString.lowercased()).test") {
      name = named; self.folder = folder; self.packID = packID
      RoadPackHostStub.hosts.withLock { $0[name] = Weak(host: self) }
    }
    deinit { RoadPackHostStub.hosts.withLock { $0[name] = nil } }

    var requests: [Request] { lock.withLock { log } }
    /// The ranges asked of the pack's files other than its directory.
    var ranges: [(name: String, range: Range<Int>)] { requests.compactMap { request in request.range.map { (request.name, $0) } } }
    var waits: [Double] { lock.withLock { slept } }
    func noteWait(_ seconds: Double) { lock.withLock { slept.append(seconds) } }
    /// Changes every answer from now on; nil answers truly again.
    func answering(_ change: Change?) { lock.withLock { self.change = change } }
    func forget() { lock.withLock { log = []; slept = [] } }

    func answer(_ request: URLRequest) -> Answer {
      let name = request.url?.lastPathComponent ?? ""
      var range: Range<Int>?
      if let header = request.value(forHTTPHeaderField: "Range"), header.hasPrefix("bytes=") {
        let ends = header.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        if ends.count == 2, ends[0] <= ends[1] { range = ends[0]..<(ends[1] + 1) }
      }
      let (call, change) = lock.withLock { () -> (Int, Change?) in
        log.append(Request(name: name, range: range, headers: request.allHTTPHeaderFields ?? [:]))
        return (log.count, self.change)
      }
      var answer = Answer()
      if request.url?.path == "/packs/\(packID)/\(name)", let file = try? Data(contentsOf: folder.appending(path: name)) {
        if let range, range.upperBound <= file.count {
          answer.body = file.subdata(in: range)
          answer.headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(file.count)"
        } else if range == nil {
          answer.status = 200; answer.body = file
        } else {
          answer.status = 416
        }
      } else {
        answer.status = 404
      }
      change?(name, range, call, &answer)
      return answer
    }
  }

  private struct Weak { weak var host: Host? }
  private static let hosts = Locked<[String: Weak]>([:])

  /// A value behind a lock.
  final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  #if canImport(Darwin)
  override func stopLoading() {}
  override func startLoading() { load() }
  #else
  // swift-corelibs starts and cancels loads on the session's own queue, so a host that holds its answer
  // back would hold the session too (no cancel, no time limit). Answer from another thread, and say
  // nothing once the load is stopped, as a load on its own thread does on macOS.
  private let stopped = Locked(false)
  override func stopLoading() { stopped.withLock { $0 = true } }
  override func startLoading() { nonisolated(unsafe) let load = self; DispatchQueue.global().async { load.load() } }
  #endif

  private var listener: URLProtocolClient? {
    #if canImport(Darwin)
    client
    #else
    stopped.withLock { $0 } ? nil : client
    #endif
  }

  private func load() {
    guard let url = request.url, let host = Self.hosts.withLock({ $0[url.host ?? ""]?.host }) else {
      listener?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
    }
    let answer = host.answer(request)
    if answer.delay > 0 { Thread.sleep(forTimeInterval: answer.delay) }
    if let code = answer.error { listener?.urlProtocol(self, didFailWithError: URLError(code)); return }
    if let target = answer.sentOnTo, let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]) {
      // The session's delegate decides whether the request goes on; when it does not, the 302 is the
      // answer, and when it does, this load is stopped and what it says after is not heard.
      var onward = request; onward.url = target
      listener?.urlProtocol(self, wasRedirectedTo: onward, redirectResponse: response)
      listener?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      listener?.urlProtocolDidFinishLoading(self)
      return
    }
    guard let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else { return }
    listener?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    listener?.urlProtocol(self, didLoad: answer.body)
    listener?.urlProtocolDidFinishLoading(self)
  }
}

/// The road pack fetched from a host: a synthetic store exported as a pack with 256-byte chunks, served by
/// ranges from a stand-in host inside the process. What comes through the host and the kept chunks is the
/// document the pack in its folder gives; a host that answers wrongly gives nothing and leaves nothing
/// kept; and an area source with the pack takes its areas from it without the public server.
struct HostedRoadPackClientTests {
  typealias Roads = OfflineRoadStoreTests
  typealias Packs = HostedRoadPackTests
  typealias Box = OpenStreetMapAreas.Box
  typealias Host = RoadPackHostStub.Host

  static let chunk = 1 << Packs.chunkLog2

  struct Hosted {
    let built: Packs.Built
    let host: Host
    /// Where the clients of this test keep their chunks.
    let root: URL

    /// A client of the stand-in host. Its waits between tries are noted, not waited.
    func client(root: URL? = nil, backOff: Duration = .seconds(300), mostBytesAtOnce: Int = 8 << 20) -> HostedRoadPackClient {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [RoadPackHostStub.self]
      let host = host
      return HostedRoadPackClient(baseURL: "https://\(host.name)/packs", packID: built.pack.packID, cacheRoot: root ?? self.root,
                                  configuration: configuration, backOff: backOff, mostBytesAtOnce: mostBytesAtOnce, sleep: { host.noteWait($0) })!
    }

    /// The names of everything kept for the pack, files a download left half way included.
    func kept(in root: URL? = nil) -> [String] {
      let folder = (root ?? self.root).appending(path: built.pack.packID)
      return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// Whether everything kept is the pack's own bytes: the directory whole, and each chunk the bytes
    /// of its file at the place its name says. A file left half way is not.
    func keptIsTrue(in root: URL? = nil) throws -> Bool {
      let folder = (root ?? self.root).appending(path: built.pack.packID)
      for name in kept(in: root) {
        let bytes = try Data(contentsOf: folder.appending(path: name))
        if name == HostedRoadPack.directoryName {
          guard bytes == (try Data(contentsOf: built.out.appending(path: name))) else { return false }
          continue
        }
        guard let dot = name.lastIndex(of: "."), let offset = Int(name[name.index(after: dot)...]),
              let file = try? Data(contentsOf: built.out.appending(path: String(name[..<dot]))), offset < file.count,
              bytes == file.subdata(in: offset..<min(file.count, offset + HostedRoadPackClientTests.chunk)) else { return false }
      }
      return true
    }

    /// The chunks the host was asked for, each by its file and where it starts.
    var chunksAsked: [String] {
      host.ranges.flatMap { asked in stride(from: asked.range.lowerBound, to: asked.range.upperBound, by: HostedRoadPackClientTests.chunk).map { "\(asked.name).\($0)" } }
    }
  }

  static func hosted(_ map: Roads.Map = Packs.wide()) throws -> Hosted {
    let built = try Packs.built(map, samples: 2)
    return Hosted(built: built, host: Host(serving: built.out, packID: built.pack.packID), root: built.folder.root.appending(path: "kept"))
  }

  /// A few areas of each kind: streets over several blocks, main roads, a batch of ferry boxes, one
  /// across the antimeridian, and ground with nothing mapped.
  static let areas: [OpenStreetMapAreas.Area] = [Packs.areas[0], Packs.areas[1], Packs.areas[2], Packs.areas[3], Packs.areas[7], Packs.areas[16],
                                                 Roads.streets(Box(south: 40, west: 40, north: 40.1, east: 40.1))]

  /// What a call ends with.
  static func failure(_ work: () async throws -> Data) async -> HostedRoadPackFailure? {
    do { _ = try await work(); return nil } catch let error as HostedRoadPackFailure { return error } catch { return .notKept }
  }

  // MARK: 1. The same documents, by whole chunks

  @Test func theHostsDocumentsAreTheFolderPacksAndEveryRangeIsOfWholeChunks() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client(mostBytesAtOnce: 4 * Self.chunk)
    // Nothing is the pack's until its directory is in hand, and making the client asks for nothing.
    #expect(!client.covers(Self.areas[0]) && hosted.host.requests.isEmpty)
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .notOpen)
    #expect(await client.open() && client.covers(Self.areas[0]) && client.opened?.packID == hosted.built.pack.packID)
    for area in Self.areas {
      let fromFolder = try hosted.built.pack.document(for: area)
      #expect(try await client.document(for: area) == fromFolder, "\(area)")
      #expect(try fromFolder == hosted.built.store.osmXML(for: area))
    }
    let streets = try await client.document(for: Self.areas[0])
    #expect(try Roads.ids(streets).count > 300)
    await #expect(throws: OpenStreetMapAreas.TooLarge.self) { try await client.document(for: Self.areas[0], limits: .init(maxWays: 2)) }

    // The directory once and whole; everything else by ranges of whole chunks, no more than four together.
    let requests = hosted.host.requests
    #expect(requests.filter { $0.range == nil }.map(\.name) == [HostedRoadPack.directoryName])
    #expect(requests.first?.name == HostedRoadPack.directoryName)
    let sizes = try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: hosted.built.out.path).map {
      ($0, try Data(contentsOf: hosted.built.out.appending(path: $0)).count)
    })
    let ranges = hosted.host.ranges
    #expect(ranges.count > 12 && ranges.contains { $0.name == HostedRoadPack.indexName } && Set(ranges.map(\.name)).count > 3)
    for asked in ranges {
      let size = try #require(sizes[asked.name])
      #expect(asked.range.lowerBound % Self.chunk == 0 && asked.range.count <= 4 * Self.chunk)
      #expect(asked.range.upperBound % Self.chunk == 0 || asked.range.upperBound == size)
    }
    #expect(ranges.contains { $0.range.count > Self.chunk })
    // No chunk is asked for twice, and what is kept is the pack's bytes.
    #expect(Set(hosted.chunksAsked).count == hosted.chunksAsked.count)
    #expect(try hosted.keptIsTrue() && Set(hosted.kept()) == Set(hosted.chunksAsked + [HostedRoadPack.directoryName]))
    // Each request names the bytes as stored and carries nothing of the user's.
    for request in requests {
      #expect(request.headers["Accept-Encoding"] == "identity" && request.headers["Cookie"] == nil && request.headers["Authorization"] == nil)
    }

    // Another launch: the kept directory and chunks answer, and the host is asked for nothing.
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .timedOut }
    let later = hosted.client()
    #expect(await later.open())
    for area in Self.areas { #expect(try await later.document(for: area) == hosted.built.pack.document(for: area)) }
    #expect(hosted.host.requests.isEmpty)
  }

  @Test func aCalculationsAreasAreFetchedTogetherAndNeighbouringChunksInOneRequest() async throws {
    let hosted = try Self.hosted()
    let most = 8 * Self.chunk
    let client = hosted.client(mostBytesAtOnce: most)
    try await client.prepare(Self.areas)
    // Chunks that lie one after another in a file came in one request, up to the most one request asks for.
    let ranges = hosted.host.ranges
    for name in Set(ranges.map(\.name)) {
      let own = ranges.filter { $0.name == name }.map(\.range).sorted { $0.lowerBound < $1.lowerBound }
      for (a, b) in zip(own, own.dropFirst()) { #expect(a.upperBound < b.lowerBound || a.count == most, "\(name) \(a) \(b)") }
    }
    #expect(ranges.contains { $0.range.count > Self.chunk } && Set(hosted.chunksAsked).count == hosted.chunksAsked.count)
    // The documents then need nothing more of the host, quarters of an area included.
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    for area in Self.areas { #expect(try await client.document(for: area) == hosted.built.pack.document(for: area)) }
    for quarter in try #require(OpenStreetMapAreas.quarters(Self.areas[0].box)) {
      #expect(try await client.document(for: Roads.streets(quarter)) == hosted.built.pack.document(for: Roads.streets(quarter)))
    }
    #expect(hosted.host.requests.isEmpty && !client.isBackedOff)
  }

  // MARK: 2. A host that answers wrongly

  @Test func aChunkThatDoesNotCheckIsAskedForOnceMoreAndNeverKept() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    // One byte of every range of the blocks is changed on the way; the length and the headers are right.
    hosted.host.answering { name, range, _, answer in
      if name.hasPrefix("roads.blk."), range != nil { answer.body[answer.body.startIndex] ^= 0x01 }
    }
    #expect(await client.open())
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .hash)
    let blocks = hosted.host.ranges.filter { $0.name.hasPrefix("roads.blk.") }
    #expect(!blocks.isEmpty)
    for asked in blocks { #expect(blocks.filter { $0.name == asked.name && $0.range == asked.range }.count == 2) }
    // The index chunks, which did check, are kept; nothing of the blocks is, whole or half.
    #expect(try hosted.keptIsTrue() && !hosted.kept().contains { $0.hasPrefix("roads.blk.") || $0.hasPrefix(".") })
    #expect(hosted.kept().contains { $0.hasPrefix(HostedRoadPack.indexName) })
    // For a while nothing more is asked of that host.
    hosted.host.forget()
    #expect(client.isBackedOff)
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .backedOff)
    #expect(hosted.host.requests.isEmpty)
    // Answering truly again, it is the pack's document.
    hosted.host.answering(nil)
    client.forgetFailure()
    #expect(try await client.document(for: Self.areas[0]) == hosted.built.pack.document(for: Self.areas[0]))
  }

  @Test func aHostThatIgnoresTheRangeOrNamesOtherBytesGivesNothing() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    #expect(await client.open())
    // 200 with the whole file where a range was asked for: refused at its headers, and not asked again.
    let files = hosted.built.out
    hosted.host.answering { name, range, _, answer in
      guard range != nil else { return }
      answer.status = 200; answer.headers = [:]
      answer.body = (try? Data(contentsOf: files.appending(path: name))) ?? Data()
    }
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .status(200, retryAfter: nil))
    #expect(!hosted.host.ranges.isEmpty && Set(hosted.host.ranges.map { "\($0.name) \($0.range)" }).count == hosted.host.ranges.count)
    #expect(hosted.kept() == [HostedRoadPack.directoryName] && hosted.host.waits.isEmpty)

    // 206 for the right bytes of a file of another size, for other bytes, or packed on the way.
    let wrong: [@Sendable (Range<Int>, inout RoadPackHostStub.Answer) -> Void] = [
      { range, answer in answer.headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/1" },
      { range, answer in answer.headers["Content-Range"] = "bytes \(range.lowerBound + 1)-\(range.upperBound)/999999" },
      { _, answer in answer.headers["Content-Range"] = nil },
      { _, answer in answer.headers["Content-Encoding"] = "gzip" }
    ]
    for change in wrong {
      client.forgetFailure(); hosted.host.forget()
      hosted.host.answering { _, range, _, answer in if let range { change(range, &answer) } }
      #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .notTheRange)
      #expect(hosted.kept() == [HostedRoadPack.directoryName])
    }
    // A file the host does not have.
    client.forgetFailure()
    hosted.host.answering { _, range, _, answer in if range != nil { answer.status = 404; answer.body = Data("not found".utf8) } }
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .status(404, retryAfter: nil))
    #expect(hosted.kept() == [HostedRoadPack.directoryName])
  }

  @Test func aBodyCutShortOrRunningOverIsTriedAgainThenGivenUp() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    #expect(await client.open())
    // The headers promise the range; the body ends a byte early.
    hosted.host.answering { _, range, _, answer in if range != nil { answer.body = answer.body.dropLast() } }
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .length)
    let asked = hosted.host.ranges
    #expect(!asked.isEmpty)
    for one in asked { #expect(asked.filter { $0.name == one.name && $0.range == one.range }.count == HostedRoadPackClient.attempts) }
    #expect(hosted.kept() == [HostedRoadPack.directoryName] && !hosted.host.waits.isEmpty)
    // A byte too many.
    client.forgetFailure()
    hosted.host.answering { _, range, _, answer in if range != nil { answer.body.append(0) } }
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .length)
    #expect(hosted.kept() == [HostedRoadPack.directoryName])
    // Once the host sends whole bodies again the document is the pack's.
    client.forgetFailure()
    hosted.host.answering(nil)
    #expect(try await client.document(for: Self.areas[0]) == hosted.built.pack.document(for: Self.areas[0]))
    #expect(try hosted.keptIsTrue())
  }

  @Test func aSilentHostIsTriedAFewTimesThenLeftAloneForAWhile() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    #expect(await client.open())
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .timedOut }
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .noAnswer)
    let asked = hosted.host.ranges
    #expect(!asked.isEmpty && asked.allSatisfy { $0.name == HostedRoadPack.indexName })
    for one in asked { #expect(asked.filter { $0.range == one.range }.count == HostedRoadPackClient.attempts) }
    #expect(hosted.kept() == [HostedRoadPack.directoryName])
    // Backed off: the next areas cost no request and no wait.
    hosted.host.forget()
    for area in Self.areas.prefix(3) { #expect(await Self.failure { try await client.document(for: area) } == .backedOff) }
    try await client.prepare(Self.areas)
    #expect(hosted.host.requests.isEmpty)

    // A Mac with no network is not tried again at all.
    client.forgetFailure()
    hosted.host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .noAnswer)
    #expect(Set(hosted.host.ranges.map { "\($0.range)" }).count == hosted.host.ranges.count && hosted.host.waits.isEmpty)

    // A busy host is waited for once, as long as it says and no longer than half a minute.
    for (after, waited) in [("7", 7.0), ("100000", HostedRoadPackClient.longestWait)] {
      client.forgetFailure(); hosted.host.forget()
      hosted.host.answering { _, range, call, answer in
        if range != nil, call == 1 { answer.status = 503; answer.headers = ["Retry-After": after]; answer.body = Data() }
      }
      let other = Self.areas[after == "7" ? 1 : 4]
      #expect(try await client.document(for: other) == hosted.built.pack.document(for: other))
      #expect(hosted.host.waits == [waited])
    }
    // A host that stays busy is given up.
    client.forgetFailure(); hosted.host.forget()
    hosted.host.answering { _, range, _, answer in if range != nil { answer.status = 429; answer.headers = [:] } }
    #expect(await Self.failure { try await client.document(for: Self.areas[3]) } == .status(429, retryAfter: nil))
    #expect(try hosted.keptIsTrue())
  }

  @Test func aDirectoryThatIsNotTheTrustedPacksIsNeverUsed() async throws {
    let hosted = try Self.hosted()
    // One byte of the directory changed on the way: every size still adds up, the id does not.
    hosted.host.answering { name, _, _, answer in
      if name == HostedRoadPack.directoryName { answer.body[answer.body.startIndex + 70] ^= 0x01 }
    }
    let client = hosted.client()
    #expect(await client.open() == false)
    #expect(client.opened == nil && !client.covers(Self.areas[0]) && hosted.kept().isEmpty)
    #expect(await Self.failure { try await client.document(for: Self.areas[0]) } == .notOpen)
    #expect(hosted.host.requests.count == 1 && client.isBackedOff)
    // Nothing more is asked for a while, and a calculation goes on without the pack.
    #expect(await client.open() == false)
    try await client.prepare(Self.areas)
    #expect(hosted.host.requests.count == 1)

    // A directory the host does not have, one sent as a range, and one far too long.
    let changes: [RoadPackHostStub.Host.Change] = [
      { _, _, _, answer in answer.status = 404; answer.body = Data() },
      { _, _, _, answer in answer.status = 206 },
      { _, _, _, answer in answer.body = Data(count: HostedRoadPackClient.mostDirectoryBytes + 1) }
    ]
    for change in changes {
      let other = hosted.client(root: hosted.root.appending(path: UUID().uuidString))
      hosted.host.answering(change)
      #expect(await other.open() == false && other.opened == nil)
    }
    #expect(hosted.kept().isEmpty)

    // A kept directory that was damaged is not used either: the host's is taken again.
    hosted.host.answering(nil)
    let folder = hosted.root.appending(path: hosted.built.pack.packID)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var damaged = try Data(contentsOf: hosted.built.out.appending(path: HostedRoadPack.directoryName))
    damaged[damaged.startIndex + 70] ^= 0x01
    try damaged.write(to: folder.appending(path: HostedRoadPack.directoryName))
    let fresh = hosted.client()
    #expect(await fresh.open() && fresh.opened?.packID == hosted.built.pack.packID)
    #expect(try hosted.keptIsTrue())
  }

  @Test func anAddressOrIDThatCannotBeAPackGivesNoClient() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "JourneyRoadPack-\(UUID())")
    let id = String(repeating: "0a", count: 32)
    #expect(HostedRoadPackClient(baseURL: "https://packs.test/roads", packID: id, cacheRoot: root) != nil)
    // Nothing hosted: no address, so no client, so nothing to ask.
    #expect(HostedRoadPackClient(baseURL: "", packID: id, cacheRoot: root) == nil)
    #expect(HostedRoadPackClient(baseURL: "http://packs.test/roads", packID: id, cacheRoot: root) == nil)
    #expect(HostedRoadPackClient(baseURL: "packs", packID: id, cacheRoot: root) == nil)
    for bad in ["", String(id.dropLast()), id.uppercased(), String(repeating: "zz", count: 32)] {
      #expect(HostedRoadPackClient(baseURL: "https://packs.test/roads", packID: bad, cacheRoot: root) == nil)
    }
    // A test run keeps nothing in the user's Caches folder and has no pack of the app's.
    #expect(HostedRoadPackCache.root == nil && HostedRoadPackClient.hosted == nil)
    #expect(!FileManager.default.fileExists(atPath: root.path))
  }

  /// A launch may name a pack on this Mac itself to stand in for the hosted one: taken for the Mac's own
  /// address and no other, by arguments or by the environment, and never written anywhere.
  @Test func aStandInNamedForALaunchIsTakenOnlyOnThisMacsOwnAddressAndNeverKept() throws {
    typealias Named = HostedRoadPackHost
    let root = FileManager.default.temporaryDirectory.appending(path: "JourneyRoadPack-\(UUID())")
    let id = String(repeating: "0a", count: 32)
    func arguments(_ address: String, _ id: String) -> [String] { ["Journey", Named.addressArgument, address, "-AppleLanguages", "(en)", Named.idArgument, id] }
    func environment(_ address: String, _ id: String) -> [String: String] { [Named.addressVariable: address, Named.idVariable: id, "HOME": "/nowhere"] }

    // This Mac's own address, by number or by name, over http or https: taken as written, and a client comes of it.
    for address in ["http://127.0.0.1:8765/packs", "http://localhost:8765/packs", "http://[::1]:8765/packs", "HTTP://LocalHost/packs", "https://127.0.0.1/packs"] {
      let named = Named.StandIn(baseURL: address, packID: id)
      #expect(Named.standIn(arguments: arguments(address, id), environment: [:]) == named, "\(address)")
      #expect(Named.standIn(arguments: ["JourneyTool", "replay-route-first"], environment: environment(address, id)) == named, "\(address)")
      #expect(HostedRoadPackClient(baseURL: address, packID: id, cacheRoot: root)?.packID == id, "\(address)")
    }
    // Any other host is passed over as if nothing had been said, whatever it is made to look like:
    // https too, a name that begins or ends with the address, the address as a user name, other
    // spellings of the number, other addresses of this Mac, other schemes, and no address at all.
    let others = ["http://packs.test/roads", "https://packs.test/roads", "http://127.0.0.1.packs.test/roads", "http://packs.test.localhost/roads",
                  "http://localhost.packs.test/roads", "http://127.0.0.1@packs.test/roads", "http://localhost:80@packs.test/roads",
                  "http://someone@127.0.0.1/roads", "http://localhost./roads", "http://127.1/roads", "http://2130706433/roads", "http://0.0.0.0/roads",
                  "http://192.168.0.2/roads", "http://[::ffff:127.0.0.1]/roads", "ftp://127.0.0.1/roads", "file:///packs", "127.0.0.1:8765/packs", "localhost", "",
                  // The address before a mark that only looks like the end of a host, written with other
                  // marks, or as an escape of another name; and longer or scoped spellings of the number.
                  "http://127.0.0.1\\@packs.test/roads", "http://packs.test\\@127.0.0.1/roads", "http://[::1]:80@packs.test/roads", "http://@127.0.0.1/roads",
                  "http://localhost%40packs.test/roads", "http://127.0.0.1%2epacks.test/roads", "http://127.0.0.1%2Fpacks.test/roads", "http://localhost%00.packs.test/roads",
                  "http://localhost\u{3002}packs.test/roads", "http://127.0.0.1\u{3002}packs.test/roads", "http://localhost\u{00AD}.packs.test/roads",
                  "http://127.0.0.1;packs.test/roads", "http://127.0.0.1,packs.test/roads", "http://127.0.0.1&packs.test/roads", "http://127.0.0.1 .packs.test/roads",
                  "http://127.0.0.1./roads", "http://0x7f.0.0.1/roads", "http://0177.0.0.1/roads", "http://127.0.0.01/roads", "http://[0:0:0:0:0:0:0:1]/roads",
                  "http://[::1%25lo0]/roads", "http://[::1].packs.test/roads", "http://packs.test/127.0.0.1", "http://packs.test?http://127.0.0.1/", "http://packs.test#@127.0.0.1/",
                  "http:127.0.0.1/roads", "http:///127.0.0.1/roads", " http://127.0.0.1/roads"]
    for address in others {
      #expect(Named.standIn(arguments: arguments(address, id), environment: [:]) == nil, "\(address)")
      #expect(Named.standIn(arguments: ["Journey"], environment: environment(address, id)) == nil, "\(address)")
    }
    // What follows the host changes nothing: with a mark after it that looks like another host's, the
    // address asked is still this Mac's own.
    for address in ["http://127.0.0.1:8765/packs#@packs.test/roads", "http://127.0.0.1:8765/packs?@packs.test/roads", "http://localhost:8765//packs.test/roads"] {
      #expect(Named.standIn(arguments: arguments(address, id), environment: [:]) != nil, "\(address)")
      let client = try #require(HostedRoadPackClient(baseURL: address, packID: id, cacheRoot: root), "\(address)")
      #expect(["127.0.0.1", "localhost"].contains(client.base.host ?? "") && client.base.port == 8765 && client.base.user == nil, "\(address)")
    }
    // Plain http is asked of this Mac alone, also when a client is made by hand.
    for address in ["http://packs.test/roads", "http://192.168.0.2/roads", "http://127.0.0.1@packs.test/roads", "http://localhost.packs.test/roads"] {
      #expect(HostedRoadPackClient(baseURL: address, packID: id, cacheRoot: root) == nil, "\(address)")
    }
    // One of the two without the other, or a name with nothing after it, is nothing said.
    let own = "http://127.0.0.1:8765/packs"
    #expect(Named.standIn(arguments: ["Journey", Named.addressArgument, own], environment: [:]) == nil)
    #expect(Named.standIn(arguments: ["Journey", Named.idArgument, id], environment: [:]) == nil)
    #expect(Named.standIn(arguments: ["Journey", Named.idArgument, id, Named.addressArgument], environment: [:]) == nil)
    #expect(Named.standIn(arguments: ["Journey"], environment: [Named.addressVariable: own]) == nil)
    #expect(Named.standIn(arguments: ["Journey"], environment: [Named.idVariable: id]) == nil)
    #expect(Named.standIn(arguments: ["Journey"], environment: [:]) == nil)
    // Arguments come before the environment, also when they name a host that is passed over.
    #expect(Named.standIn(arguments: arguments("http://localhost:1/a", id), environment: environment(own, id))?.baseURL == "http://localhost:1/a")
    #expect(Named.standIn(arguments: arguments("https://packs.test/roads", id), environment: environment(own, id)) == nil)
    #expect(Named.standIn(arguments: ["Journey", Named.addressArgument, own], environment: environment(own, id))?.baseURL == own)
    // An id that is no pack's still stands in, so the hosted pack's host is not asked: there is no pack.
    let noPack = try #require(Named.standIn(arguments: arguments(own, "not-an-id"), environment: [:]))
    #expect(HostedRoadPackClient(baseURL: noPack.baseURL, packID: noPack.packID, cacheRoot: root) == nil)

    // Nothing of it is written: a source made with the stand-in's client leaves Settings as they were,
    // and its chunks are kept apart from the hosted pack's.
    let suite = "road-pack-stand-in-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let named = try #require(Named.standIn(arguments: arguments(own, id), environment: [:]))
    let client = try #require(HostedRoadPackClient(baseURL: named.baseURL, packID: named.packID, cacheRoot: root))
    let source = OpenStreetMapAreaSource.current(defaults, hosted: client, withoutStores: true)
    #expect(source.pack === client && source.allowsPublicServer && source.store == nil)
    // swift-corelibs answers an empty domain where Apple's answers nil.
    #expect((defaults.persistentDomain(forName: suite) ?? [:]).isEmpty)
    #expect(UserDefaults.standard.object(forKey: String(Named.addressArgument.dropFirst())) == nil && UserDefaults.standard.object(forKey: String(Named.idArgument.dropFirst())) == nil)
    #expect(HostedRoadPackCache.folderName(standIn: true) != HostedRoadPackCache.folderName(standIn: false))
    #expect(client.cache.folder.path == root.appending(path: id).path && !FileManager.default.fileExists(atPath: root.path))
    // A test run names none.
    #expect(Named.launchStandIn == nil)
  }

  /// A stand-in on this Mac is asked at its own address and nowhere else: when it answers by sending the
  /// request on to another address, nothing is asked there and there is no pack, for the directory and
  /// for a chunk alike. A pack that is not on this Mac is followed where its host sends, as before.
#if canImport(Darwin) // swift-corelibs URLProtocol clients cannot report a redirect
  @Test func aStandInThatSendsTheRequestOnToAnotherAddressIsNotFollowed() async throws {
    let built = try Packs.built(Packs.wide(), samples: 2)
    let id = built.pack.packID
    let elsewhere = Host(serving: built.out, packID: id)
    let own = Host(serving: built.out, packID: id, named: "localhost")
    let onward: Host.Change = { [name = elsewhere.name] file, _, _, answer in answer.sentOnTo = URL(string: "https://\(name)/packs/\(id)/\(file)") }
    func client(_ address: String, keptIn folder: String) -> HostedRoadPackClient {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [RoadPackHostStub.self]
      return HostedRoadPackClient(baseURL: address, packID: id, cacheRoot: built.folder.root.appending(path: folder), configuration: configuration, sleep: { _ in })!
    }

    // The directory: asked of this Mac once, sent on, and not asked for where it was sent.
    own.answering(onward)
    let standIn = client("http://localhost:8765/packs", keptIn: "kept-own")
    #expect(await standIn.open() == false && standIn.opened == nil)
    #expect(own.requests.map(\.name) == [HostedRoadPack.directoryName] && elsewhere.requests.isEmpty)
    // A chunk, once the directory is in hand: the same.
    own.answering(nil); standIn.forgetFailure()
    #expect(await standIn.open())
    own.answering(onward)
    #expect(await Self.failure { try await standIn.document(for: Self.areas[0]) } != nil)
    #expect(own.ranges.isEmpty == false && elsewhere.requests.isEmpty)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: standIn.cache.folder.path)) ?? []) == [HostedRoadPack.directoryName])

    // A pack elsewhere whose host sends the request on is taken from where it was sent.
    let first = Host(serving: built.out, packID: id)
    first.answering(onward)
    let hosted = client("https://\(first.name)/packs", keptIn: "kept-hosted")
    #expect(await hosted.open() && hosted.opened?.packID == id)
    #expect(first.requests.map(\.name) == [HostedRoadPack.directoryName] && elsewhere.requests.map(\.name) == [HostedRoadPack.directoryName])
  }
#endif

  // MARK: 3. What is kept

  @Test func whatIsKeptIsCheckedWhenItIsReadAndFetchedAgainWhenItDoesNotCheck() async throws {
    let hosted = try Self.hosted()
    let area = Self.areas[0], expected = try hosted.built.pack.document(for: area)
    let first = hosted.client()
    #expect(await first.open())
    #expect(try await first.document(for: area) == expected)
    let folder = hosted.root.appending(path: hosted.built.pack.packID)
    let blocks = hosted.kept().filter { $0.hasPrefix("roads.blk.") }
    let indexChunk = try #require(hosted.kept().first { $0.hasPrefix(HostedRoadPack.indexName) })
    #expect(blocks.count > 6)
    // A chunk with a byte changed, one cut short and one gone, as a crash or a full disk leaves them.
    var changed = try Data(contentsOf: folder.appending(path: blocks[0]))
    changed[changed.startIndex] ^= 0x80
    try changed.write(to: folder.appending(path: blocks[0]))
    try Data(contentsOf: folder.appending(path: blocks[1])).dropLast(3).write(to: folder.appending(path: blocks[1]))
    try FileManager.default.removeItem(at: folder.appending(path: blocks[2]))
    var index = try Data(contentsOf: folder.appending(path: indexChunk))
    index[index.startIndex + 5] ^= 0x01
    try index.write(to: folder.appending(path: indexChunk))
    #expect(try !hosted.keptIsTrue())

    // With the host out of reach the damaged chunks give no document, and the ones that did not check are gone.
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .cannotConnectToHost }
    let offline = hosted.client()
    #expect(await offline.open())
    #expect(await Self.failure { try await offline.document(for: area) } == .noAnswer)
    #expect(!hosted.kept().contains(indexChunk) && !hosted.kept().contains { $0.hasPrefix(".") })

    // With the host back, only what was damaged is fetched again and the document is the pack's.
    hosted.host.forget()
    hosted.host.answering(nil)
    let online = hosted.client()
    #expect(await online.open())
    #expect(try await online.document(for: area) == expected)
    #expect(Set(hosted.chunksAsked) == [blocks[0], blocks[1], blocks[2], indexChunk])
    #expect(!hosted.host.requests.contains { $0.range == nil })
    #expect(try hosted.keptIsTrue())
  }

  @Test func theChunksReadLongestAgoGoFirstAndTheDirectoryStays() async throws {
    #expect(HostedRoadPackCache.capBytes == 512 * 1024 * 1024)
    let root = FileManager.default.temporaryDirectory.appending(path: "JourneyRoadPack-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = HostedRoadPackCache(root: root, packID: "pack")
    let files = FileManager.default, now = Date()
    func age(_ name: String, _ seconds: Double) throws {
      try files.setAttributes([.modificationDate: now.addingTimeInterval(-seconds)], ofItemAtPath: cache.folder.appending(path: name).path)
    }
    // Ten chunks of 100 bytes, the first read longest ago; a directory; and what two downloads left half way.
    for index in 0..<10 {
      try cache.keep(Data(repeating: UInt8(index), count: 100), as: "roads.blk.000", index * 100)
      try age("roads.blk.000.\(index * 100)", Double(10_000 - index * 600))
    }
    try cache.keep(Data(repeating: 7, count: 5_000), at: cache.directoryFile)
    try age(HostedRoadPack.directoryName, 90_000)
    for (name, seconds) in [(".part-old", 7_200.0), (".part-new", 30.0)] {
      try Data(repeating: 1, count: 50).write(to: cache.folder.appending(path: name))
      try age(name, seconds)
    }
    func kept() throws -> Set<String> { Set(try files.contentsOfDirectory(atPath: cache.folder.path)) }
    #expect(cache.holds("roads.blk.000", 300..<400) && !cache.holds("roads.blk.000", 300..<401) && !cache.holds("roads.blk.000", 1_000..<1_100))

    // Under the cap nothing goes but what an old download left.
    #expect(cache.prune(to: 1_000, now: now) == 0)
    #expect(try kept() == Set((0..<10).map { "roads.blk.000.\($0 * 100)" } + [HostedRoadPack.directoryName, ".part-new"]))
    // Reading a chunk makes it the newest.
    #expect(cache.read("roads.blk.000", 0..<100) == Data(repeating: 0, count: 100))
    #expect(cache.read("roads.blk.000", 0..<99) == nil && cache.read("roads.blk.000", 5_000..<5_100) == nil)
    // Over the cap the ones read longest ago go, until what is left fits.
    #expect(cache.prune(to: 450, now: now) == 600)
    #expect(try kept() == Set([0, 700, 800, 900].map { "roads.blk.000.\($0)" } + [HostedRoadPack.directoryName, ".part-new"]))
    #expect(cache.prune(to: 0, now: now) == 400)
    #expect(try kept() == [HostedRoadPack.directoryName, ".part-new"])

    // Kept chunks of a pack that was pruned away are fetched again, and another pack's folder goes when a pack is opened.
    let hosted = try Self.hosted()
    let stale = hosted.root.appending(path: String(repeating: "b", count: 64))
    try files.createDirectory(at: stale, withIntermediateDirectories: true)
    try Data([1]).write(to: stale.appending(path: "roads.idx.0"))
    let client = hosted.client()
    let area = Self.areas[0], expected = try hosted.built.pack.document(for: area)
    #expect(await client.open() && !files.fileExists(atPath: stale.path))
    #expect(try await client.document(for: area) == expected)
    let before = hosted.kept()
    client.prune()
    #expect(hosted.kept() == before)
    #expect(client.cache.prune(to: 0) > 0 && hosted.kept() == [HostedRoadPack.directoryName])
    #expect(try await client.document(for: area) == expected)
    #expect(try hosted.keptIsTrue() && hosted.kept().count == before.count)
    // Settings' "모두 지우기" removes every pack's chunks.
    HostedRoadPackCache.clear(hosted.root)
    #expect(try files.contentsOfDirectory(atPath: hosted.root.path).isEmpty)
  }

  @Test func everyoneWhoWantsAChunkSharesOneDownloadAndACancelledWaiterLeavesNothingBad() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client(mostBytesAtOnce: 2 * Self.chunk)
    #expect(await client.open())
    hosted.host.answering { _, range, _, answer in if range != nil { answer.delay = 0.01 } }
    let area = Self.areas[0], expected = try hosted.built.pack.document(for: area)
    let documents = try await withThrowingTaskGroup(of: Data.self) { group in
      for _ in 0..<8 { group.addTask { try await client.document(for: area) } }
      var all: [Data] = []
      for try await document in group { all.append(document) }
      return all
    }
    #expect(documents.count == 8 && documents.allSatisfy { $0 == expected })
    #expect(Set(hosted.chunksAsked).count == hosted.chunksAsked.count)
    #expect(hosted.host.ranges.allSatisfy { $0.range.count <= 2 * Self.chunk })

    // A calculation stopped while its chunks are on their way ends as cancelled, starts no back-off and
    // leaves only whole, true chunks.
    let other = Self.areas[4]
    hosted.host.answering { _, range, _, answer in if range != nil { answer.delay = 0.2 } }
    let stopped = Task { try await client.document(for: other) }
    try await Task.sleep(for: .milliseconds(50))
    stopped.cancel()
    await #expect(throws: CancellationError.self) { try await stopped.value }
    #expect(!client.isBackedOff)
    try await Task.sleep(for: .milliseconds(400))
    #expect(try hosted.keptIsTrue() && !hosted.kept().contains { $0.hasPrefix(".") })
    hosted.host.answering(nil)
    #expect(try await client.document(for: other) == hosted.built.pack.document(for: other))
  }

  // MARK: 4. In the library

  static let libraryAreas: [OpenStreetMapAreas.Area] = [
    Roads.streets(Roads.streetBox), Roads.streets(Box(south: 40, west: 40, north: 40.1, east: 40.1)),
    Roads.ferries([Box(south: 10.06, west: 20.06, north: 10.1, east: 20.1)]), Roads.ferries([Box(south: 10.19, west: 20.19, north: 10.23, east: 20.23)])
  ]

  @Test func withNoStoreAreasComeFromThePackWithoutThePublicServerAsTheStoreGivesThem() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    let (fixture, session) = try Roads.session()
    defer { fixture.clean() }
    let server = Roads.Server()
    var source = server.source(nil, allows: false)
    source.pack = client
    // Until the directory is in hand nothing is known to be the pack's; the estimate takes it first.
    #expect(try await session.openStreetMapFetchEstimate(Self.libraryAreas, source: source).local == 0)
    let fetched = try await session.fetchOpenStreetMapAreas(Self.libraryAreas, source: source)
    #expect(fetched == .init(added: 3, failed: 0, local: 0, skipped: 0, hosted: 4) && server.areas.isEmpty)
    #expect(try await session.openStreetMapFetchEstimate(Self.libraryAreas, source: source) == .init(streets: 0, main: 0, ferries: 0, local: 4, bytes: 0, seconds: 0))
    let requests = try await session.openStreetMapAreaRequests()
    #expect(requests.count == 4 && requests.first { $0.box == Self.libraryAreas[1].box }?.datasetID == nil)
    let datasets = try await session.networkDatasets()
    #expect(Set(datasets.map(\.title)) == ["OSM 자동 · 거리 · 10.00000,20.00000,10.10000,20.10000.osm", "OSM 자동 · 페리 · 10.06000,20.06000,10.23000,20.23000.osm"])
    #expect(datasets.allSatisfy { $0.attribution == "© OpenStreetMap contributors · ODbL" })

    // The same areas from the store itself are the same datasets, byte for byte.
    let (otherFixture, other) = try Roads.session()
    defer { otherFixture.clean() }
    let fromStore = try await other.fetchOpenStreetMapAreas(Self.libraryAreas, source: server.source(hosted.built.store, allows: false))
    #expect(fromStore == .init(added: 3, failed: 0, local: 4))
    #expect(Set(try await other.networkDatasets().map(\.contentDigest)) == Set(datasets.map(\.contentDigest)))

    // An area too large for one document is taken in quarters, from the kept chunks, as the store's is.
    let (smallFixture, small) = try Roads.session()
    defer { smallFixture.clean() }
    let (sameFixture, same) = try Roads.session()
    defer { sameFixture.clean() }
    hosted.host.forget()
    let limits = OfflineRoadStore.Limits(maxWays: 250)
    var limited = server.source(nil, allows: false, limits: limits)
    limited.pack = client
    let quartered = try await small.fetchOpenStreetMapAreas([Self.libraryAreas[0]], source: limited)
    #expect(quartered.failed == 0 && quartered.skipped == 0 && quartered.hosted > 1 && quartered.local == 0 && server.areas.isEmpty)
    let titles = try await small.networkDatasets().map(\.title)
    #expect(!titles.contains { $0.contains("10.00000,20.00000,10.10000,20.10000") } && titles.count > 1)
    let fromStoreQuartered = try await same.fetchOpenStreetMapAreas([Self.libraryAreas[0]], source: server.source(hosted.built.store, allows: false, limits: limits))
    #expect(fromStoreQuartered.added == quartered.added && fromStoreQuartered.local == quartered.hosted)
    #expect(Set(try await same.networkDatasets().map(\.contentDigest)) == Set(try await small.networkDatasets().map(\.contentDigest)))
    #expect(hosted.host.requests.isEmpty)
  }

  @Test func aPackThatCannotAnswerRemembersNothingAndThePublicServerIsAskedOnlyWhenAllowed() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    #expect(await client.open())
    hosted.host.answering { _, _, _, answer in answer.error = .timedOut }
    let (fixture, session) = try Roads.session()
    defer { fixture.clean() }
    let server = Roads.Server()
    var source = server.source(nil, allows: false)
    source.pack = client
    // Not allowed the public server: every area with roads is left for the next run, none is a failure and
    // none is remembered. The ground where the directory itself lists nothing needs no chunk, so the pack
    // still answers it: nothing is mapped there.
    let mapped = [Self.libraryAreas[0], Self.libraryAreas[2], Self.libraryAreas[3]]
    let first = try await session.fetchOpenStreetMapAreas(Self.libraryAreas, source: source)
    #expect(first == .init(added: 0, failed: 0, local: 0, skipped: 3, hosted: 1) && server.areas.isEmpty)
    #expect(try await session.openStreetMapAreaRequests().map(\.box) == [Self.libraryAreas[1].box])
    #expect(try await session.networkDatasets().isEmpty)
    #expect(hosted.kept() == [HostedRoadPack.directoryName])
    // Backed off, a second run asks the host for nothing.
    hosted.host.forget()
    #expect(try await session.fetchOpenStreetMapAreas(mapped, source: source) == .init(skipped: 3))
    #expect(hosted.host.requests.isEmpty)
    // Allowed the public server (the owner agreed), the areas the pack could not give go there.
    source.allowsPublicServer = true
    let second = try await session.fetchOpenStreetMapAreas(mapped, source: source)
    #expect(second.failed == 0 && second.skipped == 0 && second.hosted == 0 && server.areas.count == 2)
    #expect(try await session.openStreetMapAreaRequests().count == 4)

    // A pack whose directory cannot be had is no pack: the run is the run without one.
    let (otherFixture, other) = try Roads.session()
    defer { otherFixture.clean() }
    var closed = server.source(nil, allows: false)
    closed.pack = hosted.client(root: hosted.root.appending(path: "other"))
    #expect(try await other.fetchOpenStreetMapAreas(Self.libraryAreas, source: closed) == .init(skipped: 4))
    #expect(try await other.fetchOpenStreetMapAreas(Self.libraryAreas, source: server.source(nil, allows: false)) == .init(skipped: 4))
    #expect(try await other.openStreetMapAreaRequests().isEmpty)
  }

  /// Street areas along the thin lanes of the wide map: each reads blocks of its own, so none comes without the host.
  static let laneAreas: [OpenStreetMapAreas.Area] = (0..<6).map { step in
    Roads.streets(Box(south: 10.5 + Double(step) * 0.1, west: 20.5 + Double(step) * 0.1, north: 10.6 + Double(step) * 0.1, east: 20.6 + Double(step) * 0.1))
  }

  /// How many asks of the stand-in public server run at once.
  final class Busy: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0, most = 0, all = 0
    var peak: Int { lock.withLock { most } }
    var asked: Int { lock.withLock { all } }
    func enter() { lock.withLock { now += 1; all += 1; most = max(most, now) } }
    func leave() { lock.withLock { now -= 1 } }
  }

  @Test func areasThePackCannotGiveAreAskedOfThePublicServerTwoAtATime() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    #expect(await client.open())
    #expect(Self.laneAreas.allSatisfy(client.covers))
    hosted.host.answering { _, _, _, answer in answer.error = .timedOut }
    let (fixture, session) = try Roads.session()
    defer { fixture.clean() }
    await session.useRoutingWorkers(8)
    let busy = Busy()
    let source = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true, pack: client) { _ in
      busy.enter()
      defer { busy.leave() }
      try await Task.sleep(for: .milliseconds(40))
      return Data("<osm version='0.6'></osm>".utf8)
    }
    // The pack holds every area, so each is started alongside the others; when its host gives nothing they
    // all go on to the public server, which still gets no more than two queries at a time.
    let fetched = try await session.fetchOpenStreetMapAreas(Self.laneAreas, source: source)
    #expect(fetched == .init() && busy.asked == Self.laneAreas.count)
    #expect(busy.peak == 2)
    #expect(try await session.openStreetMapAreaRequests().count == Self.laneAreas.count)

    // A public server out of reach is found so by the first queries: the areas still waiting for a slot
    // fail the same way without being sent, and nothing is remembered of any.
    let (otherFixture, other) = try Roads.session()
    defer { otherFixture.clean() }
    await other.useRoutingWorkers(8)
    let gone = Busy()
    let unreachable = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true, pack: client) { _ in
      gone.enter()
      defer { gone.leave() }
      try await Task.sleep(for: .milliseconds(20))
      throw URLError(.cannotFindHost)
    }
    #expect(try await other.fetchOpenStreetMapAreas(Self.laneAreas, source: unreachable) == .init(failed: Self.laneAreas.count))
    #expect((1...2).contains(gone.asked))
    #expect(try await other.openStreetMapAreaRequests().isEmpty)
  }

  /// A pack of the whole world that holds one main road, under the drive of `RouteFirstWiringTests.drive`.
  static func hostedUnderTheDrive() throws -> Hosted {
    var roads = Roads.Map()
    roads.nodes[1] = Roads.Node(id: 1, lat: 1_000, lon: 9_900_000); roads.nodes[2] = Roads.Node(id: 2, lat: 1_000, lon: 10_600_000)
    roads.ways.append(Roads.Way(id: 1, tags: [("highway", "primary")], nodes: [1, 2]))
    return try hosted(roads)
  }

  /// 지도 받기… as the app goes through it: the size, what to do with it, the take without the public
  /// server, the size of what is left, and the take the owner agreed to.
  @Test func whatThePackCouldNotGiveIsPutToTheOwnerAndOnlyThatGoesToThePublicServer() async throws {
    let hosted = try Self.hostedUnderTheDrive()
    let client = hosted.client()
    let trip = try await RouteFirstWiringTests.trip(RouteFirstWiringTests.drive())
    defer { trip.fixture.clean() }
    let server = Roads.Server()
    // Fetching is on in Settings, no offline map is connected, and the pack's directory is kept from before.
    var source = server.source(nil, allows: true)
    source.pack = client
    #expect(await client.open())
    // Its host now gives none of the other files.
    hosted.host.answering { _, _, _, answer in answer.status = 404; answer.body = Data(); answer.headers = [:] }
    let estimate = try #require(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: source.forEstimate(ownerAsked: true)))
    #expect(estimate.local > 0 && estimate.networkAreas == 0)
    // Every area is the pack's: taken without asking, and the owner is asked afterwards when that is possible.
    #expect(source.step(for: estimate, asks: true) == .take(thenAsk: true))
    #expect(source.step(for: estimate, asks: false) == .take(thenAsk: false))
    // The offer after a run, which nobody pressed, takes what it can and puts no question while there is a pack:
    // what the pack did not give, its host could not be reached for.
    #expect(source.step(for: estimate, asks: true, unprompted: true) == .take(thenAsk: false))
    var unreached = estimate
    unreached.local = 0
    #expect(source.step(for: unreached, asks: true, unprompted: true) == .wait && source.step(for: unreached, asks: true) == .ask)
    var packless = source
    packless.pack = nil
    #expect(packless.step(for: unreached, asks: true, unprompted: true) == .ask)
    let taken = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: source.withoutPublicServer())
    #expect(taken.skipped > 0 && taken.failed == 0 && taken.added == 0 && server.areas.isEmpty)
    // With the pack still counted, nothing would be left to ask the owner about, on this press and every later one.
    #expect(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: source)?.networkAreas == 0)
    // What the pack did not give is the public server's, by name and number, and nothing was sent yet.
    hosted.host.forget()
    let rest = try #require(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: source.afterTakingWithoutPublicServer()))
    #expect(rest.networkAreas == taken.skipped && rest.local == 0 && rest.bytes > 0)
    #expect(hosted.host.requests.isEmpty && server.areas.isEmpty)
    // 받기: exactly the places the question named go to the public server.
    let agreed = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: source)
    #expect(agreed.failed == 0 && agreed.skipped == 0 && agreed.hosted == 0)
    #expect(server.areas.map(\.members.count).reduce(0, +) == rest.networkAreas)
    #expect(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: source)?.areas == 0)

    // A pack that gives its areas leaves nothing to ask about.
    let other = try await RouteFirstWiringTests.trip(RouteFirstWiringTests.drive())
    defer { other.fixture.clean() }
    hosted.host.answering(nil)
    client.forgetFailure()
    let given = try await other.session.fetchOpenStreetMapAreas(tripID: other.tripID, source: source.withoutPublicServer())
    #expect(given.skipped == 0 && given.hosted > 0 && given.added > 0)
    #expect(try await other.session.openStreetMapFetchEstimate(tripID: other.tripID, source: source.afterTakingWithoutPublicServer())?.areas == 0)
    #expect(server.areas.map(\.members.count).reduce(0, +) == rest.networkAreas)

    // Without a pack the steps are as they were: what the offline map holds first, then the question
    // only when something is known to be left; with fetching off, never a question.
    let none = OpenStreetMapAreaSource(store: hosted.built.store, allowsPublicServer: true)
    let mixed = OpenStreetMapFetchEstimate(streets: 1, main: 0, ferries: 0, local: 2, bytes: 1, seconds: 1)
    let local = OpenStreetMapFetchEstimate(streets: 0, main: 0, ferries: 0, local: 2, bytes: 0, seconds: 0)
    let network = OpenStreetMapFetchEstimate(streets: 1, main: 1, ferries: 0, bytes: 1, seconds: 1)
    #expect(none.step(for: mixed, asks: true) == .take(thenAsk: true) && none.step(for: mixed, asks: false) == .take(thenAsk: false))
    #expect(none.step(for: local, asks: true) == .take(thenAsk: false))
    #expect(none.step(for: network, asks: true) == .ask && none.step(for: network, asks: false) == .wait)
    #expect(none.withoutPublicServer().step(for: mixed, asks: true) == .take(thenAsk: false))
    #expect(none.withoutPublicServer().step(for: network, asks: true) == .notOffline)
    #expect(OpenStreetMapAreaSource(store: nil, allowsPublicServer: false).step(for: network, asks: true) == .notConnected)
    #expect(none.afterTakingWithoutPublicServer().store != nil && none.afterTakingWithoutPublicServer().allowsPublicServer)
  }

  /// While the offline map's drive is pending or refused, the offer nobody pressed asks the pack's host
  /// for nothing and still puts its question; the owner's own 지도 받기… takes what the pack holds.
  @Test func whileTheDriveIsHeldTheOfferAsksThePacksHostForNothingAndTheOwnersOwnAskStillTakes() async throws {
    let hosted = try Self.hostedUnderTheDrive()
    let client = hosted.client()
    let trip = try await RouteFirstWiringTests.trip(RouteFirstWiringTests.drive())
    defer { trip.fixture.clean() }
    let server = Roads.Server()
    var free = server.source(nil, allows: true)
    free.pack = client
    // With the drive answering (or none known) the offer counts what the pack holds, as the owner's ask does.
    #expect(free.forEstimate(ownerAsked: false).pack === client && free.forEstimate(ownerAsked: true).pack === client)
    for block in [OfflineStoreAccess.Block.pending, .denied] {
      var blocked = free
      blocked.block = block
      // The offer after a run: no pack, so no directory is asked for, and the question is still put.
      let offer = blocked.forEstimate(ownerAsked: false)
      #expect(offer.pack == nil && offer.allowsPublicServer && offer.block == block)
      let offered = try #require(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: offer))
      #expect(offered.local == 0 && offered.networkAreas > 0 && hosted.host.requests.isEmpty && hosted.kept().isEmpty)
      #expect(offer.step(for: offered, asks: true) == .ask && offer.step(for: offered, asks: false) == .wait)
      #expect(blocked.forEstimate(ownerAsked: true).pack === client)
    }
    // The owner's own ask: the directory is taken, the pack's areas are known, and the take that follows
    // runs with the source as it is, which the pack answers; the held source would take nothing.
    var blocked = free
    blocked.block = .pending
    let asked = blocked.forEstimate(ownerAsked: true)
    let estimate = try #require(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: asked))
    #expect(estimate.local > 0 && estimate.networkAreas == 0 && hosted.host.requests.map(\.name) == [HostedRoadPack.directoryName])
    #expect(asked.step(for: estimate, asks: true) == .take(thenAsk: true))
    #expect(!blocked.holdingPublicServerWhileBlocked().answersWithoutPublicServer)
    let taken = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: blocked.withoutPublicServer())
    #expect(taken.hosted > 0 && taken.added > 0 && taken.skipped == 0 && taken.failed == 0 && server.areas.isEmpty)
    #expect(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: blocked.afterTakingWithoutPublicServer())?.areas == 0)
  }

  @Test func theSwitchOffOrAStoreThatHoldsEverythingAsksThePacksHostForNothing() async throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    let suite = "road-pack-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // On unless turned off: the pack is fetched from, and nothing is asked of its host to say so.
    #expect(OpenStreetMapAreaSource.current(defaults, hosted: client).pack === client)
    #expect(await OpenStreetMapAreaSource.currentWithin(queues: suite, defaults, hosted: client).pack === client)
    // Off: no pack and no public server.
    defaults.set(false, forKey: OfflineRoadStore.publicServerKey)
    var off = OpenStreetMapAreaSource.current(defaults, hosted: client)
    let offWithin = await OpenStreetMapAreaSource.currentWithin(queues: suite, defaults, hosted: client)
    #expect(off.pack == nil && !off.allowsPublicServer && offWithin.pack == nil && !offWithin.allowsPublicServer)
    #expect(hosted.host.requests.isEmpty)
    // A store of this Mac may exist on a development machine: the run below is of the switch alone.
    off.store = nil
    let (fixture, session) = try Roads.session()
    defer { fixture.clean() }
    #expect(try await session.fetchOpenStreetMapAreas(Self.libraryAreas, source: off) == .init(skipped: 4))
    #expect(try await session.openStreetMapFetchEstimate(Self.libraryAreas, source: off).local == 0)
    #expect(hosted.host.requests.isEmpty && hosted.kept().isEmpty)

    // With a store that holds every area the pack's host is not asked either, directory included.
    let server = Roads.Server()
    var both = server.source(hosted.built.store, allows: true)
    both.pack = client
    #expect(try await session.fetchOpenStreetMapAreas(Self.libraryAreas, source: both) == .init(added: 3, failed: 0, local: 4))
    #expect(hosted.host.requests.isEmpty && server.areas.isEmpty)
  }

  @Test func aSourceWithAPackNeverAsksBeforeARunAndKeepsThePackWithoutThePublicServer() throws {
    let hosted = try Self.hosted()
    let client = hosted.client()
    let with = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true, pack: client)
    // No consent prompt before a run: the run takes what the pack holds and sends nothing to the public server.
    #expect(!with.asksBeforeSending && with.answersWithoutPublicServer)
    let run = with.forRun(ownerAgreedToSend: false)
    #expect(run.pack === client && !run.allowsPublicServer)
    #expect(with.forRun(ownerAgreedToSend: true).allowsPublicServer && with.forRun(ownerAgreedToSend: true).pack === client)
    #expect(with.withoutPublicServer().pack === client && !with.withoutPublicServer().allowsPublicServer)
    // While the offline map's drive has not answered, the pack is held with the public server.
    for block in [OfflineStoreAccess.Block.pending, .denied] {
      var blocked = with; blocked.block = block
      let held = blocked.holdingPublicServerWhileBlocked()
      #expect(held.pack == nil && !held.allowsPublicServer && !held.answersWithoutPublicServer)
    }
    #expect(with.holdingPublicServerWhileBlocked().pack === client)
    // Without a pack everything is as it was: the owner is asked before the trip's boxes go to the public server.
    let without = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true)
    #expect(without.pack == nil && without.asksBeforeSending && !without.answersWithoutPublicServer && !without.covers(Self.areas[0]))
    #expect(without.forRun(ownerAgreedToSend: false).pack == nil && OpenStreetMapAreaSource.publicOnly.pack == nil)
    // The one question: the store's coverage or the opened pack's.
    #expect(!with.covers(Self.areas[0]))
    #expect(OpenStreetMapAreaSource(store: hosted.built.store, allowsPublicServer: false).covers(Self.areas[0]))
    #expect(hosted.host.requests.isEmpty)
  }
}
