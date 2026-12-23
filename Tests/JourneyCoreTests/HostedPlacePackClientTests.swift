import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@testable import JourneyCore

/// The place pack fetched from a host: the synthetic store of `HostedPlacePackTests`, exported as a pack
/// with 256-byte chunks and served by ranges from a stand-in host inside the process (`RoadPackHostStub`).
/// Only the chunks the questions read are asked for; what comes through the host and the kept chunks is
/// what the store file answers; a host that answers wrongly leaves nothing kept; and a chunk that is not
/// kept is never read as "nothing here". No request leaves the process and every name and position is
/// made up.
struct HostedPlacePackClientTests {
  typealias Packs = HostedPlacePackTests
  typealias Host = RoadPackHostStub.Host
  typealias Group = HostedPlacePack.Group

  static let chunk = 1 << Packs.chunkLog2
  /// Everything that names a spot, finds landmarks to visit and finds airports reads; not the rest.
  static let naming: Set<Group> = [.settlement, .landmark, .airport]

  struct Hosted {
    let built: Packs.Built
    let host: Host
    /// Where the clients of this test keep their chunks.
    let root: URL

    /// A client of the stand-in host. Its waits between tries are noted, not waited.
    func client(root: URL? = nil, backOff: Duration = .seconds(300), mostBytesAtOnce: Int = 8 << 20, sharesFailures: Bool = false) -> HostedPlacePackClient {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [RoadPackHostStub.self]
      let host = host
      return HostedPlacePackClient(baseURL: "https://\(host.name)/packs", packID: built.pack.packID, cacheRoot: root ?? self.root, configuration: configuration,
                                   backOff: backOff, mostBytesAtOnce: mostBytesAtOnce, sharesFailures: sharesFailures, sleep: { host.noteWait($0) })!
    }

    var folder: URL { root.appending(path: built.pack.packID) }

    /// The names of everything kept for the pack, files a download left half way included.
    func kept() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// Whether everything kept is the pack's own bytes: the directory whole, a names directory whole
    /// under its name and ".0", and each chunk the bytes of its file at the place its name says.
    func keptIsTrue() throws -> Bool {
      for name in kept() {
        let bytes = try Data(contentsOf: folder.appending(path: name))
        if name == HostedPlacePack.directoryName {
          guard bytes == (try Data(contentsOf: built.out.appending(path: name))) else { return false }
          continue
        }
        guard let dot = name.lastIndex(of: "."), let offset = Int(name[name.index(after: dot)...]),
              let file = try? Data(contentsOf: built.out.appending(path: String(name[..<dot]))), offset < file.count else { return false }
        let whole = name[..<dot].hasSuffix(".dir")
        guard bytes == (whole ? file : file.subdata(in: offset..<min(file.count, offset + HostedPlacePackClientTests.chunk))) else { return false }
      }
      return true
    }

    /// What the host was asked for by range, each chunk by its file and where it starts; a names
    /// directory, which is one range of its whole file, by its name and ".0".
    var chunksAsked: [String] {
      host.ranges.flatMap { asked in
        asked.name.hasSuffix(".dir") ? ["\(asked.name).\(asked.range.lowerBound)"]
          : stride(from: asked.range.lowerBound, to: asked.range.upperBound, by: HostedPlacePackClientTests.chunk).map { "\(asked.name).\($0)" }
      }
    }

    /// The size of a file of the pack.
    func size(_ name: String) throws -> Int { try Data(contentsOf: built.out.appending(path: name)).count }

    /// What a reader with `languages` reads for questions about `boxes`, worked out here from the
    /// directory's entries one by one, not by the client: the chunks under each block of `groups` whose
    /// box meets a box and under its names in each language, and each language's names directory.
    func needed(_ boxes: [E7Box], _ groups: Set<Group>, _ languages: [String]) -> Set<String> {
      let pack = built.pack, chunk = HostedPlacePackClientTests.chunk
      var out = Set(languages.map { "names.\($0).dir.0" })
      func take(_ name: String, _ start: Int, _ length: Int) {
        for at in stride(from: start / chunk * chunk, to: start + length, by: chunk) { out.insert("\(name).\(at)") }
      }
      for (index, entry) in pack.entries.enumerated() where groups.contains(entry.group) && boxes.contains(where: { HostedRoadPack.meets(entry.box, $0) }) {
        var part = 0, start = entry.offset
        while start >= pack.partSizes[part] { start -= pack.partSizes[part]; part += 1 }
        take(HostedPlacePack.partName(part), start, entry.length)
        for names in pack.names where languages.contains(names.language) {
          if let block = names.blocks[index] { take(HostedPlacePack.namesBlockName(names.language), block.offset, block.length) }
        }
      }
      return out
    }

    /// The bytes of chunks named as `needed` names them.
    func bytes(of chunks: Set<String>) throws -> Int {
      try chunks.reduce(0) { total, name in
        let dot = try #require(name.lastIndex(of: ".")), file = String(name[..<dot]), offset = try #require(Int(name[name.index(after: dot)...]))
        return total + (file.hasSuffix(".dir") ? try size(file) : min(HostedPlacePackClientTests.chunk, try size(file) - offset))
      }
    }

    /// How many requests fetch the chunks when neighbours in a file share one: the stretches of chunks
    /// that lie one after another.
    func stretches(_ chunks: Set<String>) -> Int {
      var byFile: [String: [Int]] = [:]
      for name in chunks {
        guard let dot = name.lastIndex(of: "."), let offset = Int(name[name.index(after: dot)...]) else { continue }
        byFile[String(name[..<dot]), default: []].append(offset)
      }
      return byFile.values.reduce(0) { total, offsets in
        let sorted = offsets.sorted()
        return total + 1 + zip(sorted, sorted.dropFirst()).filter { $1 - $0 != HostedPlacePackClientTests.chunk }.count
      }
    }
  }

  static func hosted(_ features: [String] = Packs.world(perCorner: 160)) throws -> Hosted {
    let built = try Packs.built(features, samples: 4)
    return Hosted(built: built, host: Host(serving: built.out, packID: built.pack.packID), root: built.folder.appending(path: "kept"))
  }

  /// Spots around the corner where four cells meet in the north-east.
  static let spots: [E7Point] = (0..<24).map { E7Point(latitude: 9.95 + Double($0 % 6) * 0.02, longitude: 19.95 + Double($0 / 6) * 0.03) }

  /// The boxes the questions of `ask` put to the rows for a spot: 15 km for its name, 1 km for
  /// landmarks, 50 km for airports.
  static func boxes(_ spots: [E7Point]) -> [E7Box] {
    spots.flatMap { [OfflinePlaceGeometry.box(around: $0, metres: 15_000), OfflinePlaceGeometry.box(around: $0, metres: 1_000), OfflinePlaceGeometry.box(around: $0, metres: 50_000)] }
  }

  /// Asks both stores the name of each spot, the landmarks to visit around it with their names by key,
  /// and the airports around it, and expects the same values; returns how many answers held something.
  @discardableResult
  static func expectSameAnswers(_ store: OfflinePlaceStore, _ hosted: OfflinePlaceStore, at spots: [E7Point]) throws -> Int {
    let fromStore = try store.reader(), fromPack = try hosted.reader()
    var found = 0
    for spot in spots {
      let coordinate = try #require(spot.coordinate)
      let name = try fromStore.placeName(at: coordinate)
      #expect(try fromPack.placeName(at: coordinate) == name, "name at \(spot)")
      let near = OfflinePlaceGeometry.box(around: spot, metres: 1_000)
      let landmarks = try fromStore.landmarks(in: near, minRank: 15, squares: true)
      #expect(try fromPack.landmarks(in: near, minRank: 15, squares: true) == landmarks, "landmarks at \(spot)")
      let kept = landmarks.map(RecallLandmarkCandidate.init)
      let at = Dictionary(kept.map { ($0.key, $0.point) }, uniquingKeysWith: { first, _ in first })
      #expect(try fromPack.names(of: kept.map(\.key), at: at) == fromStore.names(of: kept.map(\.key)), "names by key at \(spot)")
      let wide = OfflinePlaceGeometry.box(around: spot, metres: 50_000)
      let airports = try fromStore.airports(in: wide)
      #expect(try fromPack.airports(in: wide) == airports, "airports at \(spot)")
      found += (name == nil ? 0 : 1) + (landmarks.isEmpty ? 0 : 1) + (airports.isEmpty ? 0 : 1)
    }
    return found
  }

  /// The place store's own error a question threw.
  static func unavailable(_ body: () throws -> Void) -> OfflinePlaceStore.Unavailable? { Packs.unavailable(body) }

  // MARK: 1. Only what the questions read

  @Test func onlyTheChunksTheQuestionsReadAreAskedForAndTheAnswersAreTheStores() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let client = hosted.client()
    // Making the client asks for nothing, and there is no store before anything is in hand.
    #expect(hosted.host.requests.isEmpty && client.opened == nil && client.store(languages: ["ko", "en"]) == nil)

    // One cell's corner, Korean names only: the directory whole, the Korean names directory, and the
    // chunks under the blocks and Korean names the box meets. Nothing of the English names or the rest.
    let cell = [Packs.e7(10.0, 20.0, 10.1, 20.1)]
    #expect(try await client.prepare(boxes: cell, groups: Self.naming, languages: ["ko"]))
    let read: Set<Group> = [.settlement, .landmark, .wide, .airport]
    let forCell = hosted.needed(cell, read, ["ko"])
    #expect(Set(hosted.chunksAsked) == forCell && hosted.chunksAsked.count == forCell.count)
    #expect(hosted.host.requests.filter { $0.range == nil }.map(\.name) == [HostedPlacePack.directoryName])
    #expect(hosted.host.requests.first?.name == HostedPlacePack.directoryName)
    #expect(hosted.host.ranges.reduce(0) { $0 + $1.range.count } == (try hosted.bytes(of: forCell)))
    #expect(hosted.host.ranges.count == hosted.stretches(forCell))
    #expect(forCell.contains { $0.hasPrefix("places.blk.") } && forCell.contains { $0.hasPrefix("names.ko.blk.") } && !hosted.chunksAsked.contains { $0.hasPrefix("names.en.") })
    #expect(try hosted.keptIsTrue() && Set(hosted.kept()) == forCell.union([HostedPlacePack.directoryName]))
    let cellRequests = hosted.host.ranges.count, cellBytes = try hosted.bytes(of: forCell)

    // The same again asks nothing.
    hosted.host.forget()
    #expect(try await client.prepare(boxes: cell, groups: Self.naming, languages: ["ko"]))
    #expect(hosted.host.requests.isEmpty)

    // The block of four cells around the corner: only what the one cell did not bring.
    let block = [Packs.e7(9, 19, 11, 21)]
    #expect(try await client.prepare(boxes: block, groups: Self.naming, languages: ["ko"]))
    let forBlock = hosted.needed(block, read, ["ko"])
    #if canImport(Compression)
    #expect(forBlock.isSuperset(of: forCell) && forBlock.count > forCell.count * 2)
    #else
    // The portable LZ4 encoder packs blocks to other sizes than Apple's, so the chunk count lands on 2x.
    #expect(forBlock.isSuperset(of: forCell) && forBlock.count >= forCell.count * 2)
    #endif
    #expect(Set(hosted.chunksAsked) == forBlock.subtracting(forCell) && hosted.chunksAsked.count == forBlock.count - forCell.count)
    #expect(hosted.host.ranges.reduce(0) { $0 + $1.range.count } == (try hosted.bytes(of: forBlock)) - cellBytes)
    #expect(hosted.host.ranges.count == hosted.stretches(forBlock.subtracting(forCell)) && !hosted.host.requests.contains { $0.range == nil })
    let blockRequests = hosted.host.ranges.count
    #expect(cellRequests > 1 && blockRequests > 1)

    // Another language: its names directory and its names for those blocks, nothing else.
    hosted.host.forget()
    #expect(try await client.prepare(boxes: block, groups: Self.naming, languages: ["ko", "en"]))
    let forEnglish = hosted.needed(block, read, ["ko", "en"]).subtracting(forBlock)
    #expect(Set(hosted.chunksAsked) == forEnglish && hosted.chunksAsked.allSatisfy { $0.hasPrefix("names.en.") })
    let englishDirectory = try hosted.size("names.en.dir")
    #expect(hosted.host.ranges.first.map { $0.name == "names.en.dir" && $0.range == 0..<englishDirectory } == true)
    #expect(hosted.host.ranges.reduce(0) { $0 + $1.range.count } == (try hosted.bytes(of: forEnglish)))
    #expect(try hosted.keptIsTrue() && Set(hosted.kept()) == forBlock.union(forEnglish).union([HostedPlacePack.directoryName]))

    // Every range is of whole chunks, and each request names the bytes as stored and nothing of the user's.
    for asked in hosted.host.ranges where !asked.name.hasSuffix(".dir") {
      let size = try hosted.size(asked.name)
      #expect(asked.range.lowerBound % Self.chunk == 0 && (asked.range.upperBound % Self.chunk == 0 || asked.range.upperBound == size))
    }
    for request in hosted.host.requests {
      #expect(request.headers["Accept-Encoding"] == "identity" && request.headers["Cookie"] == nil && request.headers["Authorization"] == nil)
      // Not the languages this Mac is set to, which the system adds when the request names none.
      #expect(request.headers["Accept-Language"] == "*")
      #expect(Set(request.headers.keys).isSubset(of: ["Accept-Encoding", "Accept-Language", "User-Agent", "Range"]), "\(request.headers.keys.sorted())")
    }

    // With the host out of reach, the kept chunks answer as the store file does.
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    let store = try #require(client.store(languages: ["ko", "en"]))
    #expect(!store.holdsTransit && store.buildID == hosted.built.store.buildID && store.coverage == hosted.built.store.coverage)
    let inside = Self.spots.filter { spot in Self.boxes([spot]).allSatisfy { $0.south >= 90_000_000 && $0.north <= 110_000_000 && $0.west >= 190_000_000 && $0.east <= 210_000_000 } }
    #expect(inside.count == Self.spots.count)
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: inside) > inside.count * 2)
    // A question that reads the rest, which was not asked for, is not answered "none".
    let near = OfflinePlaceGeometry.box(around: Self.spots[7], metres: 6_000)
    #expect(try !hosted.built.store.landmarks(in: near, minRank: 0).isEmpty)
    #expect(Self.unavailable { _ = try store.landmarks(in: near, minRank: 0) } == .missing)
    // Opened with Korean alone, the names come without the English ones and read nothing more.
    let korean = try #require(client.store(languages: ["ko"]))
    let spot = try #require(Self.spots[7].coordinate)
    #expect(try korean.placeName(at: spot) != nil)
    #expect(hosted.host.requests.isEmpty && !client.isBackedOff)

    // Another launch with no network: the kept directory, names directories and chunks answer.
    let later = hosted.client()
    #expect(try Self.expectSameAnswers(hosted.built.store, try #require(later.store(languages: ["en", "ko"])), at: Array(inside.prefix(6))) > 6)
    #expect(hosted.host.requests.isEmpty)
    // With the host back, the rest is fetched for the box asked and the question is answered.
    hosted.host.answering(nil)
    #expect(try await later.prepare(boxes: [near], groups: [.landmark, .rest], languages: ["ko", "en"]))
    #expect(hosted.chunksAsked.contains { $0.hasPrefix("places.blk.") } && !hosted.host.requests.contains { $0.range == nil })
    #expect(try later.store(languages: ["ko", "en"])?.landmarks(in: near, minRank: 0) == hosted.built.store.landmarks(in: near, minRank: 0))
  }

  @Test func eachKindOfQuestionBringsItsOwnGroupsForItsOwnBoxes() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let client = hosted.client()
    // Two spots in one of the four cells. Landmarks 1 km around each, settlements 15 km around,
    // airports 50 km around: what a spot's name, the landmarks to visit and the airports read, each
    // for its own boxes.
    let spots = Array(Self.spots.prefix(2))
    let near = spots.map { OfflinePlaceGeometry.box(around: $0, metres: 1_000) }
    let around = spots.map { OfflinePlaceGeometry.box(around: $0, metres: 15_000) }
    let far = spots.map { OfflinePlaceGeometry.box(around: $0, metres: 50_000) }
    #expect(near.allSatisfy { $0.north < 100_000_000 && $0.east < 200_000_000 })
    #expect(try await client.prepare([(near, [.landmark]), (around, [.settlement]), (far, [.airport])], languages: ["ko", "en"]))
    let languages = ["ko", "en"]
    let needed = hosted.needed(near, [.landmark, .wide], languages).union(hosted.needed(around, [.settlement, .wide], languages)).union(hosted.needed(far, [.airport], languages))
    #expect(Set(hosted.chunksAsked) == needed && hosted.chunksAsked.count == needed.count)
    // Fewer than every group for every box: the landmarks of the three other cells stay on the host.
    let everything = hosted.needed(Self.boxes(spots), [.settlement, .landmark, .wide, .airport], languages)
    #expect(needed.isSubset(of: everything) && needed.count < everything.count)
    // And still every answer.
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    #expect(try Self.expectSameAnswers(hosted.built.store, try #require(client.store(languages: languages)), at: spots) > spots.count * 2)
    #expect(hosted.host.requests.isEmpty)
  }

  @Test func oneCalculationsBoxesAreFetchedTogetherAndNoRequestAsksForMoreThanItsShare() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let most = 4 * Self.chunk
    let client = hosted.client(mostBytesAtOnce: most)
    let boxes = Self.boxes(Self.spots)
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    let ranges = hosted.host.ranges.filter { !$0.name.hasSuffix(".dir") }
    #expect(ranges.allSatisfy { $0.range.count <= most } && ranges.contains { $0.range.count == most })
    // Neighbours in a file came in one request, up to the most one request asks for.
    for name in Set(ranges.map(\.name)) {
      let own = ranges.filter { $0.name == name }.map(\.range).sorted { $0.lowerBound < $1.lowerBound }
      for (a, b) in zip(own, own.dropFirst()) { #expect(a.upperBound < b.lowerBound || a.count == most, "\(name) \(a) \(b)") }
    }
    #expect(Set(hosted.chunksAsked).count == hosted.chunksAsked.count)
    #expect(Set(hosted.chunksAsked) == hosted.needed(boxes, [.settlement, .landmark, .wide, .airport], ["ko", "en"]))
    let store = try #require(client.store(languages: ["ko", "en"]))
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: Self.spots) > Self.spots.count * 2)
  }

  // MARK: 2. A host that answers wrongly

  @Test func bytesThatDoNotCheckOrAreNotTheLengthAskedAreRefusedAndNothingOfThemIsKept() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let boxes = Self.boxes(Array(Self.spots.prefix(4)))
    let spot = try #require(Self.spots[0].coordinate)

    // One byte of every range of the parts changed on the way; the length and the headers are right.
    let client = hosted.client()
    hosted.host.answering { name, range, _, answer in
      if name.hasPrefix("places.blk."), range != nil { answer.body[answer.body.startIndex] ^= 0x01 }
    }
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]) == false)
    let parts = hosted.host.ranges.filter { $0.name.hasPrefix("places.blk.") }
    #expect(!parts.isEmpty)
    for asked in parts { #expect(parts.filter { $0.name == asked.name && $0.range == asked.range }.count == 2) }
    #expect(try hosted.keptIsTrue() && !hosted.kept().contains { $0.hasPrefix("places.blk.") || $0.hasPrefix(".") })
    // What is not kept is missing to the reader, never an answer of "none"; and the host is left alone.
    let store = try #require(client.store(languages: ["ko", "en"]))
    #expect(Self.unavailable { _ = try store.placeName(at: spot) } == .missing)
    #expect(Self.unavailable { _ = try store.airports(in: boxes[2]) } == .missing)
    hosted.host.forget()
    #expect(client.isBackedOff)
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]) == false)
    #expect(hosted.host.requests.isEmpty)

    // A body cut short, and one that runs over: tried again, then given up, and nothing kept.
    for change in [-3, 3] {
      let other = hosted.client(root: hosted.root.appending(path: "length\(change)"))
      hosted.host.forget()
      hosted.host.answering { name, range, _, answer in
        guard name.hasPrefix("places.blk."), range != nil else { return }
        if change < 0 { answer.body = answer.body.dropLast(-change) } else { answer.body.append(Data(count: change)) }
      }
      #expect(try await other.prepare(boxes: boxes, groups: Self.naming, languages: ["ko"]) == false)
      let asked = hosted.host.ranges.filter { $0.name.hasPrefix("places.blk.") }
      #expect(!asked.isEmpty && asked.allSatisfy { one in asked.filter { $0.name == one.name && $0.range == one.range }.count == HostedPackFetcher.attempts })
      let kept = (try? FileManager.default.contentsOfDirectory(atPath: other.cache.folder.path)) ?? []
      #expect(!kept.contains { $0.hasPrefix("places.blk.") || $0.hasPrefix(".") } && other.isBackedOff)
    }

    // A host that ignores the range and sends the whole file, and one that names other bytes.
    let changes: [Host.Change] = [
      { name, range, _, answer in if range != nil { answer.status = 200; answer.headers = [:] } },
      { name, range, _, answer in if let range { answer.headers["Content-Range"] = "bytes \(range.lowerBound + 1)-\(range.upperBound)/999999" } }
    ]
    for (index, change) in changes.enumerated() {
      let other = hosted.client(root: hosted.root.appending(path: "range\(index)"))
      hosted.host.answering(change)
      #expect(try await other.prepare(boxes: boxes, groups: Self.naming, languages: ["ko"]) == false)
      // Not even the names directory, which is asked by range too: only the pack's directory is kept.
      #expect(((try? FileManager.default.contentsOfDirectory(atPath: other.cache.folder.path)) ?? []) == [HostedPlacePack.directoryName])
      #expect(other.store(languages: ["ko"]) == nil && other.store(languages: []) != nil)
    }

    // A names directory with a byte changed does not have the hash the pack's directory lists.
    let named = hosted.client(root: hosted.root.appending(path: "names"))
    hosted.host.forget()
    hosted.host.answering { name, _, _, answer in if name == "names.ko.dir" { answer.body[answer.body.startIndex + 20] ^= 0x01 } }
    #expect(try await named.prepare(boxes: boxes, groups: Self.naming, languages: ["ko"]) == false)
    #expect(hosted.host.ranges.map(\.name) == ["names.ko.dir", "names.ko.dir"] && named.store(languages: ["ko"]) == nil)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: named.cache.folder.path)) ?? []) == [HostedPlacePack.directoryName])

    // Answering truly again, the first client's questions are the store's.
    hosted.host.answering(nil)
    client.forgetFailure()
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: Array(Self.spots.prefix(4))) > 4)
    #expect(try hosted.keptIsTrue())
  }

  @Test func aDirectoryThatIsNotTheTrustedPacksIsNeverUsed() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    // One byte of the directory changed on the way: every size still adds up, the id does not.
    hosted.host.answering { name, _, _, answer in
      if name == HostedPlacePack.directoryName { answer.body[answer.body.startIndex + 60] ^= 0x01 }
    }
    let client = hosted.client()
    #expect(await client.open() == false)
    #expect(client.opened == nil && hosted.kept().isEmpty && client.store(languages: ["ko"]) == nil)
    #expect(try await client.prepare(boxes: Self.boxes(Self.spots), groups: Self.naming, languages: ["ko"]) == false)
    #expect(hosted.host.requests.count == 1 && client.isBackedOff)

    // A kept directory that was damaged is not used either: the host's is taken again.
    hosted.host.answering(nil)
    try FileManager.default.createDirectory(at: hosted.folder, withIntermediateDirectories: true)
    var damaged = try Data(contentsOf: hosted.built.out.appending(path: HostedPlacePack.directoryName))
    damaged[damaged.startIndex + 60] ^= 0x01
    try damaged.write(to: hosted.folder.appending(path: HostedPlacePack.directoryName))
    let fresh = hosted.client()
    #expect(fresh.store(languages: []) == nil)
    #expect(await fresh.open() && fresh.opened?.packID == hosted.built.pack.packID && fresh.opened?.listedLanguages == ["en", "ko"])
    #expect(try hosted.keptIsTrue())
  }

  @Test func anAddressOrIDThatCannotBeAPackGivesNoClientAndATestRunHasNone() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "JourneyPlacePack-\(UUID())")
    let id = String(repeating: "0b", count: 32)
    #expect(HostedPlacePackClient(baseURL: "https://packs.test/places", packID: id, cacheRoot: root)?.cache.directoryName == HostedPlacePack.directoryName)
    #expect(HostedPlacePackClient(baseURL: "", packID: id, cacheRoot: root) == nil)
    #expect(HostedPlacePackClient(baseURL: "http://packs.test/places", packID: id, cacheRoot: root) == nil)
    #expect(HostedPlacePackClient(baseURL: "http://127.0.0.1:8765/packs", packID: id, cacheRoot: root) != nil)
    for bad in ["", String(id.dropLast()), id.uppercased()] { #expect(HostedPlacePackClient(baseURL: "https://packs.test/places", packID: bad, cacheRoot: root) == nil) }
    // The app's own pack is hosted beside the road pack under an id a client takes; a test run still has
    // no client, so nothing is asked.
    #expect(HostedPlacePackHost.packID.count == 64 && HostedPlacePackHost.baseURL == HostedRoadPackHost.baseURL)
    #expect(HostedPlacePackClient(baseURL: HostedPlacePackHost.baseURL, packID: HostedPlacePackHost.packID, cacheRoot: root) != nil)
    #expect(HostedPlacePackClient.hosted == nil && HostedRoadPackCache.root(named: HostedPlacePackHost.folderName(standIn: false)) == nil)
    #expect(!FileManager.default.fileExists(atPath: root.path))
  }

  // MARK: 3. A stand-in for one launch

  @Test func aStandInPlacePackIsNamedByTheRoadPacksAddressAndAnIDOfItsOwn() throws {
    typealias Roads = HostedRoadPackHost
    typealias Places = HostedPlacePackHost
    let roadID = String(repeating: "0a", count: 32), placeID = String(repeating: "0b", count: 32)
    let own = "http://127.0.0.1:8765/packs"
    // By arguments or by the environment, beside the road pack's or without it.
    let both = ["Journey", Roads.addressArgument, own, Roads.idArgument, roadID, Places.idArgument, placeID]
    #expect(Places.standIn(arguments: both, environment: [:]) == Roads.StandIn(baseURL: own, packID: placeID))
    #expect(Roads.standIn(arguments: both, environment: [:]) == Roads.StandIn(baseURL: own, packID: roadID))
    #expect(Places.standIn(arguments: ["Journey", Roads.addressArgument, own, Places.idArgument, placeID], environment: [:])?.packID == placeID)
    #expect(Places.standIn(arguments: ["JourneyTool"], environment: [Roads.addressVariable: own, Places.idVariable: placeID])?.packID == placeID)
    // Without an id of its own there is no stand-in place pack, whatever the road pack's is.
    #expect(Places.standIn(arguments: ["Journey", Roads.addressArgument, own, Roads.idArgument, roadID], environment: [:]) == nil)
    #expect(Places.standIn(arguments: ["Journey", Places.idArgument, placeID], environment: [:]) == nil)
    #expect(Places.standIn(arguments: ["Journey"], environment: [Roads.addressVariable: own, Roads.idVariable: roadID]) == nil)
    // The address and the id are given the same way, and arguments come before the environment.
    #expect(Places.standIn(arguments: ["Journey", Places.idArgument, placeID], environment: [Roads.addressVariable: own]) == nil)
    #expect(Places.standIn(arguments: ["Journey", Roads.addressArgument, "http://localhost:1/a", Places.idArgument, placeID],
                           environment: [Roads.addressVariable: own, Places.idVariable: roadID]) == Roads.StandIn(baseURL: "http://localhost:1/a", packID: placeID))
    // Only this Mac's own address, as for roads.
    for address in ["https://packs.test/places", "http://127.0.0.1.packs.test/places", "http://127.0.0.1@packs.test/places", "http://192.168.0.2/places", "http://localhost./places", ""] {
      #expect(Places.standIn(arguments: ["Journey", Roads.addressArgument, address, Places.idArgument, placeID], environment: [:]) == nil, "\(address)")
      #expect(Places.standIn(arguments: ["Journey"], environment: [Roads.addressVariable: address, Places.idVariable: placeID]) == nil, "\(address)")
    }

    // What a launch fetches places from: its stand-in place pack; none at all when it names a stand-in
    // road pack only, so that launch never asks the hosted pack's host; else the app's own pack.
    let road = Roads.StandIn(baseURL: own, packID: roadID), place = Roads.StandIn(baseURL: own, packID: placeID)
    #expect(Places.source(roads: road, places: place) == Roads.Source(baseURL: own, packID: placeID, standIn: true))
    #expect(Places.source(roads: nil, places: place) == Roads.Source(baseURL: own, packID: placeID, standIn: true))
    #expect(Places.source(roads: road, places: nil) == nil)
    #expect(Places.source(roads: nil, places: nil) == Roads.Source(baseURL: Places.baseURL, packID: Places.packID, standIn: false))
    // And the same the other way round: a launch that names a stand-in place pack only has no road pack.
    #expect(Roads.source(standIn: road, other: place, hosted: Roads.packID) == Roads.Source(baseURL: own, packID: roadID, standIn: true))
    #expect(Roads.source(standIn: road, other: nil, hosted: Roads.packID) == Roads.Source(baseURL: own, packID: roadID, standIn: true))
    #expect(Roads.source(standIn: nil, other: place, hosted: Roads.packID) == nil)
    #expect(Roads.source(standIn: nil, other: nil, hosted: Roads.packID) == Roads.Source(baseURL: Roads.baseURL, packID: Roads.packID, standIn: false))
    #expect(HostedRoadPackClient.hosted == nil)
    // An id that is no pack's still stands in: there is no pack then, and the hosted one is not asked.
    let noPack = try #require(Places.standIn(arguments: ["Journey", Roads.addressArgument, own, Places.idArgument, "not-an-id"], environment: [:]))
    let root = FileManager.default.temporaryDirectory.appending(path: "JourneyPlacePack-\(UUID())")
    #expect(Places.source(roads: nil, places: noPack)?.standIn == true && HostedPlacePackClient(baseURL: noPack.baseURL, packID: noPack.packID, cacheRoot: root) == nil)
    // Four folders: a stand-in's chunks apart from the hosted pack's, and places apart from roads.
    #expect(Set([Places.folderName(standIn: false), Places.folderName(standIn: true), HostedRoadPackCache.folderName(standIn: false), HostedRoadPackCache.folderName(standIn: true)]).count == 4)
    // A test run names none.
    #expect(Places.launchStandIn == nil)
  }

#if canImport(Darwin) // swift-corelibs URLProtocol clients cannot report a redirect
  @Test func aStandInThatSendsTheRequestOnToAnotherAddressIsNotFollowed() async throws {
    let built = try Packs.built(Packs.world(perCorner: 40), samples: 2); defer { built.clean() }
    // This Mac's own address by its number; one test at most serves each of its names.
    let own = Host(serving: built.out, packID: built.pack.packID, named: "127.0.0.1")
    let elsewhere = Host(serving: built.out, packID: built.pack.packID)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RoadPackHostStub.self]
    let client = HostedPlacePackClient(baseURL: "http://127.0.0.1:8765/packs", packID: built.pack.packID, cacheRoot: built.folder.appending(path: "kept"),
                                       configuration: configuration, sleep: { _ in })!
    own.answering { name, _, _, answer in answer.sentOnTo = URL(string: "https://\(elsewhere.name)/packs/\(built.pack.packID)/\(name)") }
    #expect(await client.open() == false && client.opened == nil)
    #expect(own.requests.count == 1 && elsewhere.requests.isEmpty)
    // The same for a chunk once the directory is in hand.
    own.answering(nil); client.forgetFailure()
    #expect(await client.open())
    own.answering { name, _, _, answer in answer.sentOnTo = URL(string: "https://\(elsewhere.name)/packs/\(built.pack.packID)/\(name)") }
    #expect(try await client.prepare(boxes: [Packs.e7(9, 19, 11, 21)], groups: Self.naming, languages: ["ko"]) == false)
    #expect(elsewhere.requests.isEmpty)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: client.cache.folder.path)) ?? []) == [HostedPlacePack.directoryName])
  }
#endif

  // MARK: 4. What is kept

  @Test func aChunkThatIsNotKeptOrDoesNotCheckIsMissingToTheReaderAndFetchedAgain() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let spots = Array(Self.spots.prefix(8)), boxes = Self.boxes(spots)
    let client = hosted.client()
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    let store = try #require(client.store(languages: ["ko", "en"]))
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: spots) > spots.count)

    // The chunks one spot's name reads: one gone, one with a byte changed, one cut short, as a crash
    // or a full disk leaves them; and a names chunk gone.
    let spot = try #require(spots[0].coordinate)
    let read = hosted.needed([OfflinePlaceGeometry.box(around: spots[0], metres: 15_000)], [.settlement, .wide], []).sorted()
    #expect(read.count >= 3)
    try FileManager.default.removeItem(at: hosted.folder.appending(path: read[0]))
    var changed = try Data(contentsOf: hosted.folder.appending(path: read[1]))
    changed[changed.startIndex] ^= 0x80
    try changed.write(to: hosted.folder.appending(path: read[1]))
    try Data(contentsOf: hosted.folder.appending(path: read[2])).dropLast(3).write(to: hosted.folder.appending(path: read[2]))
    let namesChunk = try #require(hosted.kept().first { $0.hasPrefix("names.en.blk.") })
    try FileManager.default.removeItem(at: hosted.folder.appending(path: namesChunk))
    #expect(try !hosted.keptIsTrue())

    // With the host out of reach the name is missing, not none, however often it is asked; the chunk
    // that did not check is gone.
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .cannotConnectToHost }
    for _ in 0..<3 { #expect(Self.unavailable { _ = try store.placeName(at: spot) } == .missing) }
    #expect(Self.unavailable { _ = try store.reader().landmarks(in: Packs.e7(9, 19, 11, 21), minRank: 15, squares: true) } == .missing)
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]) == false)
    #expect(Self.unavailable { _ = try store.placeName(at: spot) } == .missing && !hosted.kept().contains { $0.hasPrefix(".") })

    // With the host back, only what was damaged is fetched again, and the answers are the store's.
    hosted.host.forget()
    hosted.host.answering(nil)
    client.forgetFailure()
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    #expect(Set(hosted.chunksAsked) == [read[0], read[1], read[2], namesChunk] && !hosted.host.requests.contains { $0.range == nil })
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: spots) > spots.count)
    #expect(try hosted.keptIsTrue())
  }

  /// A disk that takes nothing more (here a folder that cannot be written): what was fetched cannot be
  /// kept, so the questions are missing and never "none", and once there is room the same asks are
  /// fetched and answered as the store does.
  @Test(.enabled(if: getuid() != 0, "root writes through 0o500 folders"))
  func whenNothingCanBeKeptTheAnswersAreMissingAndComeOnceThereIsRoom() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let spots = Array(Self.spots.prefix(6)), boxes = Self.boxes(spots)
    let spot = try #require(spots[0].coordinate)
    // The place the chunks are kept in exists and cannot be written.
    try FileManager.default.createDirectory(at: hosted.folder, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: hosted.folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hosted.folder.path) }
    let client = hosted.client()
    #expect((try? await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"])) != true)
    #expect(hosted.kept().isEmpty && !hosted.host.requests.isEmpty)
    if let store = client.store(languages: ["ko", "en"]) {
      #expect(Self.unavailable { _ = try store.placeName(at: spot) } == .missing)
      #expect(Self.unavailable { _ = try store.reader().landmarks(in: boxes[0], minRank: 15, squares: true) } == .missing)
    }
    // Asked again at once, the host is left alone: nothing came of asking it.
    hosted.host.forget()
    #expect((try? await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"])) != true)
    #expect(hosted.host.requests.isEmpty)

    // Room again.
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hosted.folder.path)
    client.forgetFailure()
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    let store = try #require(client.store(languages: ["ko", "en"]))
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: spots) > spots.count)
    #expect(try hosted.keptIsTrue())
  }

  @Test func theKeptChunksStayUnderTheirCapAndWhatWentIsFetchedAgain() async throws {
    #expect(HostedPlacePackClient.capBytes == 128 * 1024 * 1024)
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let spots = Array(Self.spots.prefix(8)), boxes = Self.boxes(spots)
    let client = hosted.client()
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    let before = hosted.kept()
    func keptBytes() throws -> Int {
      try hosted.kept().filter { $0 != HostedPlacePack.directoryName }.reduce(0) { $0 + (try Data(contentsOf: hosted.folder.appending(path: $1)).count) }
    }
    let all = try keptBytes()
    // Under the cap nothing goes.
    client.prune()
    #expect(hosted.kept() == before)
    // Over a cap, the chunks read longest ago go until what is left fits; the directory stays.
    let cap = all / 3
    #expect(client.cache.prune(to: cap) >= all - cap)
    #expect(try keptBytes() <= cap && keptBytes() > 0 && hosted.kept().contains(HostedPlacePack.directoryName))
    #expect(try hosted.keptIsTrue())
    // What went is missing to a reader, and the next calculation fetches it again.
    let store = try #require(client.store(languages: ["ko", "en"]))
    #expect(Self.unavailable { try Self.expectSameAnswers(hosted.built.store, store, at: spots) } == .missing)
    hosted.host.forget()
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    // (A names directory that went is not asked for again while this client has it in hand.)
    let namesDirectories: Set = ["names.en.dir.0", "names.ko.dir.0"]
    #expect(Set(hosted.chunksAsked).count == hosted.chunksAsked.count && Set(hosted.kept()).union(namesDirectories) == Set(before))
    #expect(!hosted.chunksAsked.isEmpty && hosted.chunksAsked.allSatisfy { !namesDirectories.contains($0) })
    #expect(try Self.expectSameAnswers(hosted.built.store, store, at: spots) > spots.count)

    // Everything gone but the directory, names directories too: another launch fetches them again.
    #expect(client.cache.prune(to: 0) > cap && hosted.kept() == [HostedPlacePack.directoryName])
    let later = hosted.client()
    #expect(later.store(languages: []) != nil && later.store(languages: ["ko"]) == nil)
    hosted.host.forget()
    #expect(try await later.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    #expect(!hosted.host.requests.contains { $0.range == nil } && Set(hosted.host.ranges.prefix(2).map(\.name)) == ["names.en.dir", "names.ko.dir"])
    #expect(try Self.expectSameAnswers(hosted.built.store, try #require(later.store(languages: ["ko", "en"])), at: spots) > spots.count)
    #expect(try hosted.keptIsTrue() && hosted.kept() == before)
  }

  @Test func openingAPackOfOneKindRemovesOnlyOtherPacksOfThatKind() async throws {
    let roads = try HostedRoadPackClientTests.hosted()
    let places = try Self.hosted(Packs.world(perCorner: 40)); defer { places.built.clean() }
    // One Caches folder with a root for each kind, as the app has, each holding a pack no longer used.
    let caches = places.built.folder.appending(path: "caches"), files = FileManager.default
    let roadRoot = caches.appending(path: HostedRoadPackCache.folderName(standIn: false)), placeRoot = caches.appending(path: HostedPlacePackHost.folderName(standIn: false))
    let staleRoads = roadRoot.appending(path: String(repeating: "c", count: 64)), stalePlaces = placeRoot.appending(path: String(repeating: "d", count: 64))
    for (stale, name) in [(staleRoads, "roads.idx.0"), (stalePlaces, "places.blk.000.0")] {
      try files.createDirectory(at: stale, withIntermediateDirectories: true)
      try Data([1]).write(to: stale.appending(path: name))
    }
    // And what is not named as a pack is, which a root that is somebody's own folder could hold.
    let others = ["Notes", String(repeating: "e", count: 63), String(repeating: "F", count: 64), String(repeating: "g", count: 64)]
    for root in [roadRoot, placeRoot] {
      for name in others {
        try files.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        try Data([2]).write(to: root.appending(path: name).appending(path: "kept.txt"))
      }
      try Data([3]).write(to: root.appending(path: "a file"))
    }

    // The road pack opened: the other road pack goes, the place packs' folder is untouched.
    let road = roads.client(root: roadRoot)
    #expect(await road.open())
    #expect(!files.fileExists(atPath: staleRoads.path) && files.fileExists(atPath: stalePlaces.appending(path: "places.blk.000.0").path))
    try await road.prepare([HostedRoadPackClientTests.areas[0]])
    let keptRoads = try files.contentsOfDirectory(atPath: road.cache.folder.path).sorted()
    #expect(keptRoads.count > 3)

    // The place pack opened and filled: the other place pack goes, and every kept road chunk stays.
    let place = places.client(root: placeRoot)
    #expect(try await place.prepare(boxes: [Packs.e7(9, 19, 11, 21)], groups: Self.naming, languages: ["ko"]))
    #expect(!files.fileExists(atPath: stalePlaces.path))
    #expect(try files.contentsOfDirectory(atPath: road.cache.folder.path).sorted() == keptRoads)
    #expect(try Set(files.contentsOfDirectory(atPath: placeRoot.path)) == Set(others + ["a file", places.built.pack.packID]))
    #expect(try Set(files.contentsOfDirectory(atPath: roadRoot.path)) == Set(others + ["a file", roads.built.pack.packID]))
    for root in [roadRoot, placeRoot] { for name in others { #expect(files.fileExists(atPath: root.appending(path: name).appending(path: "kept.txt").path)) } }
    // And a road pack opened again leaves the place pack's chunks.
    let keptPlaces = try files.contentsOfDirectory(atPath: place.cache.folder.path).sorted()
    #expect(await roads.client(root: roadRoot).open())
    #expect(try files.contentsOfDirectory(atPath: place.cache.folder.path).sorted() == keptPlaces && keptPlaces.count > 3)
    // Each prunes its own folder and keeps its own directory.
    #expect(place.cache.prune(to: 0) > 0 && road.cache.prune(to: 0) > 0)
    #expect(try files.contentsOfDirectory(atPath: place.cache.folder.path) == [HostedPlacePack.directoryName])
    #expect(try files.contentsOfDirectory(atPath: road.cache.folder.path) == [HostedRoadPack.directoryName])
  }

  // MARK: 5. Stopping, and a host that is down

  @Test func aCalculationStoppedWhileItsChunksAreOnTheirWayLeavesNothingBad() async throws {
    let hosted = try Self.hosted(); defer { hosted.built.clean() }
    let client = hosted.client(mostBytesAtOnce: 2 * Self.chunk)
    let boxes = Self.boxes(Self.spots)
    #expect(await client.open())
    hosted.host.answering { _, range, _, answer in if range != nil { answer.delay = 0.2 } }
    let stopped = Task { try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]) }
    try await Task.sleep(for: .milliseconds(50))
    stopped.cancel()
    await #expect(throws: CancellationError.self) { try await stopped.value }
    #expect(!client.isBackedOff)
    try await Task.sleep(for: .milliseconds(400))
    let asked = hosted.host.ranges.count
    #expect(try hosted.keptIsTrue() && !hosted.kept().contains { $0.hasPrefix(".") })
    // Nothing more is asked once it is stopped, and the next calculation takes what is still missing.
    try await Task.sleep(for: .milliseconds(300))
    #expect(hosted.host.ranges.count == asked)
    hosted.host.answering(nil)
    #expect(try await client.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    #expect(try Self.expectSameAnswers(hosted.built.store, try #require(client.store(languages: ["ko", "en"])), at: Self.spots) > Self.spots.count)

    // Several calculations wanting the same chunks share one download of each.
    let other = hosted.client(root: hosted.root.appending(path: "shared"))
    hosted.host.forget()
    hosted.host.answering { _, range, _, answer in if range != nil { answer.delay = 0.01 } }
    let results = try await withThrowingTaskGroup(of: Bool.self) { group in
      for _ in 0..<6 { group.addTask { try await other.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]) } }
      var all: [Bool] = []
      for try await result in group { all.append(result) }
      return all
    }
    #expect(results == Array(repeating: true, count: 6))
    #expect(Set(hosted.chunksAsked).count == hosted.chunksAsked.count && hosted.host.requests.filter { $0.range == nil }.count == 1)
  }

  @Test func aHostThatFailedForOnePackIsLeftAloneByTheOtherForAWhile() async throws {
    let hosted = try Self.hosted(Packs.world(perCorner: 40)); defer { hosted.built.clean() }
    let boxes = [Packs.e7(9, 19, 11, 21)]
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RoadPackHostStub.self]
    let host = hosted.host
    func roadClient(shares: Bool) -> HostedRoadPackClient {
      // A road pack the host does not have: its directory is a 404.
      HostedRoadPackClient(baseURL: "https://\(host.name)/roads", packID: String(repeating: "0a", count: 32), cacheRoot: hosted.root.appending(path: "roads-\(UUID())"),
                           configuration: configuration, sharesFailures: shares, sleep: { host.noteWait($0) })!
    }

    // The app's own clients of one host share the host's quiet time: the host gives the road pack no
    // answer, and the place pack asks nothing, for its directory or for anything else.
    let roads = roadClient(shares: true), places = hosted.client(sharesFailures: true)
    #expect(roads.fetcher.failures === places.fetcher.failures)
    hosted.host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    #expect(await roads.open() == false && roads.isBackedOff)
    hosted.host.answering(nil)
    #expect(hosted.host.requests.count == 1 && places.isBackedOff)
    #expect(await places.open() == false)
    #expect(try await places.prepare(boxes: boxes, groups: Self.naming, languages: ["ko"]) == false)
    #expect(hosted.host.requests.count == 1 && hosted.host.waits.isEmpty)

    // Once the wait is over (here: forgotten), the place pack is fetched; and when its host then fails,
    // the road pack asks nothing either.
    places.forgetFailure()
    #expect(!roads.isBackedOff)
    #expect(try await places.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    hosted.host.forget()
    hosted.host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    #expect(try await places.prepare(boxes: [Packs.e7(-1, -1, 1, 1)], groups: Self.naming, languages: ["ko", "en"]) == false)
    let asked = hosted.host.requests.count
    #expect(asked > 0 && places.isBackedOff && roads.isBackedOff)
    #expect(await roads.open() == false)
    #expect(hosted.host.requests.count == asked)
    // What was kept before still answers while the host is left alone.
    let kept = try #require(places.store(languages: ["ko", "en"]))
    #expect(try kept.landmarks(in: boxes[0], minRank: 15, squares: true) == hosted.built.store.landmarks(in: boxes[0], minRank: 15, squares: true))
    #expect(try !kept.landmarks(in: boxes[0], minRank: 15, squares: true).isEmpty)

    // The quiet time is the host's: the same for any path on it, another for another host, port or scheme.
    func shared(_ address: String) throws -> HostedPackHostFailures { HostedPackHostFailures.shared(for: try #require(URL(string: address))) }
    #expect(try shared("https://\(host.name)/roads") === roads.fetcher.failures && shared("https://\(host.name.uppercased())/other/path") === roads.fetcher.failures)
    #expect(try shared("https://\(host.name):443/x") === roads.fetcher.failures)
    #expect(try shared("https://\(host.name):8443/roads") !== roads.fetcher.failures && shared("http://\(host.name)/roads") !== roads.fetcher.failures)
    #expect(try shared("https://other-\(host.name)/roads") !== roads.fetcher.failures)
    // Clients made for a test alone each keep their own, so one test's failure is no other's.
    let alone = roadClient(shares: false), aloneToo = hosted.client(root: hosted.root.appending(path: "alone"))
    #expect(alone.fetcher.failures !== aloneToo.fetcher.failures && alone.fetcher.failures !== roads.fetcher.failures)
    hosted.host.answering(nil)
    #expect(await alone.open() == false && alone.isBackedOff && !aloneToo.isBackedOff)
    #expect(await aloneToo.open())
  }

  /// A fault that is one pack's own (its files are not on the host, or a chunk of it does not check) says
  /// nothing of the host: the other pack on that host is still fetched. Only a host that gives no answer,
  /// or says it is busy or broken, is left alone by both.
  @Test func aPackThatFailsOfItsOwnDoesNotQuietTheOtherPackOfItsHost() async throws {
    let hosted = try Self.hosted(Packs.world(perCorner: 40)); defer { hosted.built.clean() }
    let boxes = [Packs.e7(9, 19, 11, 21)]
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RoadPackHostStub.self]
    let host = hosted.host
    // A road pack the host does not have: its directory is a 404.
    let roads = HostedRoadPackClient(baseURL: "https://\(host.name)/roads", packID: String(repeating: "0b", count: 32),
      cacheRoot: hosted.root.appending(path: "roads"), configuration: configuration, sharesFailures: true, sleep: { host.noteWait($0) })!
    let places = hosted.client(sharesFailures: true)
    defer { places.forgetFailure() }
    #expect(await roads.open() == false && roads.isBackedOff)
    // The road pack asks no more for a while; the place pack is fetched as if nothing had happened.
    #expect(!places.isBackedOff)
    #expect(try await places.prepare(boxes: boxes, groups: Self.naming, languages: ["ko", "en"]))
    let asked = host.requests.count
    #expect(await roads.open() == false && host.requests.count == asked)

    // The other way round: the place pack's chunks come with other bytes, and the road pack is not quieted.
    roads.forgetFailure()
    host.answering { name, range, _, answer in
      if range != nil, name.hasPrefix("places.blk") { answer.body = Data(repeating: 7, count: answer.body.count) }
    }
    #expect(try await places.prepare(boxes: [Packs.e7(-1, -1, 1, 1)], groups: Self.naming, languages: ["ko", "en"]) == false)
    #expect(places.isBackedOff && !roads.isBackedOff)
    // A busy or broken host is the host's: both leave it alone.
    places.forgetFailure()
    host.answering { _, _, _, answer in answer.status = 500; answer.body = Data() }
    #expect(try await places.prepare(boxes: [Packs.e7(-18, 179, -16, 180)], groups: Self.naming, languages: ["ko", "en"]) == false)
    #expect(places.isBackedOff && roads.isBackedOff)
  }

  // MARK: 6. What the pack says of its files

  @Test func thePacksFilesAreNumberedTheSameWhicheverLanguagesAreOpened() throws {
    let built = try Packs.built(samples: 2); defer { built.clean() }
    let both = built.pack, korean = try HostedPlacePack.open(built.out, languages: ["ko"]), bare = try HostedPlacePack.open(built.out, languages: [])
    let parts = both.partSizes.count
    #expect(parts > 1 && both.listedLanguages == ["en", "ko"])
    for pack in [both, korean, bare] {
      #expect((0..<(parts + 4)).map(pack.fileName) == (0..<parts).map(HostedPlacePack.partName) + ["names.en.blk", "names.ko.blk", "names.en.dir", "names.ko.dir"])
      #expect(pack.fileName(parts + 4).isEmpty && pack.fileSize(parts + 4) == 0)
      #expect(pack.namesDirectoryChunk("ko") == HostedRoadPackChunk(file: parts + 3, index: 0) && pack.namesDirectoryChunk("fr") == nil)
    }
    func size(_ name: String) throws -> Int { try Data(contentsOf: built.out.appending(path: name)).count }
    // A part is chunks of the pack's size, the last one short.
    let last = try size("places.blk.000") / Self.chunk * Self.chunk
    #expect(try bare.fileSize(0) == size("places.blk.000") && bare.chunk(named: "places.blk.000", at: Self.chunk) == HostedRoadPackChunk(file: 0, index: 1))
    #expect(try bare.range(of: HostedRoadPackChunk(file: 0, index: last / Self.chunk)) == last..<size("places.blk.000"))
    #expect(bare.chunk(named: "places.blk.000", at: Self.chunk + 1) == nil && bare.chunk(named: "places.blk.999", at: 0) == nil && bare.chunk(named: "places.dir", at: 0) == nil)
    #expect(try bare.chunk(named: "places.blk.000", at: size("places.blk.000") + Self.chunk) == nil && bare.chunk(named: "places.blk.0", at: 0) == nil)
    let first = try Data(contentsOf: built.out.appending(path: "places.blk.000")).prefix(Self.chunk)
    #expect(bare.lists(first, as: HostedRoadPackChunk(file: 0, index: 0)) && !bare.lists(first, as: HostedRoadPackChunk(file: 0, index: 1)) && !bare.lists(first.dropLast(), as: HostedRoadPackChunk(file: 0, index: 0)))
    #expect(!bare.lists(first, as: HostedRoadPackChunk(file: 0, index: -1)) && !bare.lists(first, as: HostedRoadPackChunk(file: 0, index: 1 << 40)))
    // A names file has chunks only in a pack opened with its language.
    let names = try Data(contentsOf: built.out.appending(path: "names.ko.blk"))
    let koreanChunk = HostedRoadPackChunk(file: parts + 1, index: 0)
    #expect(korean.fileSize(parts + 1) == names.count && korean.chunk(named: "names.ko.blk", at: 0) == koreanChunk && korean.lists(names.prefix(Self.chunk), as: koreanChunk))
    #expect(korean.fileSize(parts) == 0 && korean.chunk(named: "names.en.blk", at: 0) == nil && bare.chunk(named: "names.ko.blk", at: 0) == nil)
    #expect(!bare.lists(names.prefix(Self.chunk), as: koreanChunk) && both.lists(names.prefix(Self.chunk), as: koreanChunk))
    // A names directory is one chunk, the whole file, with the hash the pack's directory lists.
    let directory = try Data(contentsOf: built.out.appending(path: "names.ko.dir"))
    let whole = try #require(bare.namesDirectoryChunk("ko"))
    #expect(bare.chunk(named: "names.ko.dir", at: 0) == whole && bare.range(of: whole) == 0..<directory.count && bare.chunk(named: "names.ko.dir", at: Self.chunk) == nil)
    var changed = directory
    changed[changed.startIndex + 30] ^= 0x01
    #expect(bare.lists(directory, as: whole) && !bare.lists(changed, as: whole) && !bare.lists(directory.dropLast(), as: whole))
    #expect(try !bare.lists(Data(contentsOf: built.out.appending(path: "names.en.dir")), as: whole))

    // The wide rows are fetched with any group of places, and nothing for groups that read none.
    let box = [Packs.e7(9, 19, 11, 21)]
    #expect(both.chunks(box, groups: []).isEmpty)
    #expect(both.chunks(box, groups: [.airport]).isSubset(of: both.chunks(box, groups: [.airport, .settlement])))
    #expect(both.chunks(box, groups: [.settlement]) == both.chunks(box, groups: [.settlement, .wide]) && !both.chunks(box, groups: [.wide]).isEmpty)
    #expect(bare.chunks(box, groups: [.settlement]).isSubset(of: both.chunks(box, groups: [.settlement])) && bare.chunks(box, groups: [.settlement]).allSatisfy { $0.file < parts })
    #expect(both.chunks(box, groups: [.settlement]).contains { $0.file >= parts })
  }
}
