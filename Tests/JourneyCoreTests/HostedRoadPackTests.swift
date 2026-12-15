import CryptoKit
import Foundation
import Testing

@testable import JourneyCore

/// The hosted road pack: a synthetic store (built as in `OfflineRoadStoreTests`) laid out as pack files
/// with small parts and small chunks, and read back from the folder. No network, no real map.
@Suite(.serialized)
struct HostedRoadPackTests {
  typealias Roads = OfflineRoadStoreTests
  typealias Box = OpenStreetMapAreas.Box

  // MARK: Synthetic map

  /// A way through points given in 1e-7 degrees (latitude, longitude).
  static func add(_ map: inout Roads.Map, _ id: Int64, _ tags: [(String, String)], _ points: [(Int32, Int32)], firstNode: Int64) {
    var ids: [Int64] = []
    for (index, point) in points.enumerated() {
      let node = firstNode + Int64(index)
      map.nodes[node] = Roads.Node(id: node, lat: point.0, lon: point.1)
      ids.append(node)
    }
    map.ways.append(Roads.Way(id: id, tags: tags, nodes: ids))
  }

  /// The sample map of the store's tests, a grid of named streets around it (several blocks, each longer
  /// than a small chunk), and ways where the cells change sign, wrap or end.
  static func wide() -> Roads.Map {
    var map = Roads.sample()
    for index in 0..<600 {
      let a = (index / 30) * 4, b = (index % 30) * 3
      map.way(Int64(1_000 + index), [("highway", "residential"), ("name", "Street \(index * 7919 % 1000) of \(index)")],
              [(a, b), (a + 1, b + 1)], firstNode: Int64(10_000 + index * 2))
    }
    // Streets spread thinly over more than a degree, across the edges of four cells: many small blocks.
    for index in 0..<400 {
      let lat = Int32(105_000_000 + (index / 20) * 300_000), lon = Int32(205_000_000 + (index % 20) * 300_000)
      add(&map, Int64(6_000 + index), [("highway", "service"), ("name", "Lane \(index)")], [(lat, lon), (lat + 20_000, lon + 30_000)],
          firstNode: Int64(60_000 + index * 2))
    }
    // Around 0°, 0°: across the equator and the prime meridian, along the equator, and just south-west.
    add(&map, 2_001, [("highway", "residential")], [(-20_000, -30_000), (40_000, 10_000)], firstNode: 20_000)
    add(&map, 2_002, [("highway", "residential")], [(0, 0), (0, 50_000)], firstNode: 20_010)
    add(&map, 2_003, [("highway", "residential")], [(-50_000, -50_000), (-10_000, -20_000)], firstNode: 20_020)
    add(&map, 2_004, [("highway", "primary")], [(-3_000_000, -2_000_000), (2_000_000, 3_000_000)], firstNode: 20_030)
    add(&map, 2_005, [("highway", "residential")], [(-10_000_000, -10_000_000), (-9_999_000, -10_000_000)], firstNode: 20_040)
    add(&map, 2_006, [("route", "ferry")], [(-100_000, 100_000), (300_000, -200_000)], firstNode: 20_050)
    // Around -30°, -40°.
    for index in 0..<60 {
      let lat = Int32(-300_000_000 + (index / 10) * 30_000), lon = Int32(-400_000_000 + (index % 10) * 20_000)
      add(&map, Int64(3_000 + index), [("highway", "residential"), ("name", "South \(index)")], [(lat, lon), (lat + 10_000, lon + 10_000)],
          firstNode: Int64(30_000 + index * 2))
    }
    add(&map, 3_100, [("highway", "motorway")], [(-300_500_000, -400_500_000), (-299_000_000, -399_000_000)], firstNode: 31_000)
    add(&map, 3_101, [("route", "ferry")], [(-301_000_000, -401_000_000), (-300_000_000, -400_000_000)], firstNode: 31_010)
    // Across the antimeridian: a ferry and a main road, each a block of its own with two boxes.
    add(&map, 4_001, [("route", "ferry")], [(-170_000_000, 1_799_000_000), (-171_000_000, -1_799_000_000)], firstNode: 40_000)
    add(&map, 4_002, [("highway", "primary")], [(-175_000_000, 1_799_500_000), (-175_000_000, -1_799_500_000)], firstNode: 40_010)
    // On the last meridian and at the poles: the cell is kept on the grid.
    add(&map, 5_001, [("highway", "residential")], [(899_900_000, 1_800_000_000), (900_000_000, 1_800_000_000)], firstNode: 50_000)
    add(&map, 5_002, [("highway", "residential")], [(900_000_000, 100_000_000), (900_000_000, 100_100_000)], firstNode: 50_010)
    add(&map, 5_003, [("highway", "residential")], [(-900_000_000, -1_800_000_000), (-899_900_000, -1_800_000_000)], firstNode: 50_020)
    return map
  }

  // MARK: A store and its pack

  struct Built {
    let folder: Roads.Folder
    let store: OfflineRoadStore
    let out: URL
    let pack: HostedRoadPack
    let report: HostedRoadPack.ExportReport
    /// The store's blocks as stored, in id order, and where each starts among them put end to end.
    let blobs: [Data]
    let ids: [Int64]
    let offsets: [Int64: Int]

    /// The offsets of the blocks the store's own R*Trees give for the boxes.
    func treeOffsets(_ boxes: [E7Box], _ groups: [OfflineRoadGroup]) throws -> [Int] {
      let connection = try OfflineRoadStore.Connection(store.url)
      var ids = Set<Int64>()
      for group in groups { for box in boxes { ids.formUnion(try connection.blocks(in: group.tree, box)) } }
      return try ids.map { id in
        guard let offset = offsets[id] else { throw OfflineRoadStore.Unavailable.io }
        return offset
      }.sorted()
    }
    func packOffsets(_ boxes: [E7Box], _ groups: [OfflineRoadGroup]) throws -> [Int] { try pack.plan(boxes, groups: groups).map(\.offset) }

    /// The store's block that starts at an offset.
    func blob(at offset: Int) -> Data? { offsets.first { $0.value == offset }.flatMap { id in blobs.indices.first { ids[$0] == id.key }.map { blobs[$0] } } }

    /// A copy of the pack's folder, to damage.
    func copy(_ name: String) throws -> URL {
      let url = folder.root.appending(path: name)
      try FileManager.default.copyItem(at: out, to: url)
      return url
    }
  }

  static let chunkLog2 = 8

  /// The wide map as a store and as a pack with parts of about 4 KiB and chunks of 256 bytes.
  static func built(_ map: Roads.Map = wide(), meta: [String: String] = [:], samples: Int = 24) throws -> Built {
    let folder = Roads.Folder()
    let (store, _) = try Roads.build(map.oplText, in: folder, chunk: 4096, meta: meta)
    let blobs = try Roads.blobs(store.url), ids = try Roads.query(store.url, "SELECT id FROM block ORDER BY id")
    var offsets: [Int64: Int] = [:], total = 0
    for (id, blob) in zip(ids, blobs) { offsets[Int64(id)] = total; total += blob.count }
    var options = HostedRoadPack.ExportOptions()
    // No block is larger than a part, and the parts are still several.
    options.partBytes = max(4096, blobs.map(\.count).max() ?? 0)
    options.indexChunkLog2 = chunkLog2; options.blockChunkLog2 = chunkLog2; options.samples = samples
    let out = folder.root.appending(path: "pack")
    let report = try HostedRoadPack.export(store: store.url, to: out, options: options)
    return Built(folder: folder, store: store, out: out, pack: try HostedRoadPack.open(out), report: report, blobs: blobs, ids: ids.map(Int64.init), offsets: offsets)
  }

  static func e7(_ south: Double, _ west: Double, _ north: Double, _ east: Double) -> E7Box {
    E7Box(south: Int64((south * 1e7).rounded()), west: Int64((west * 1e7).rounded()), north: Int64((north * 1e7).rounded()), east: Int64((east * 1e7).rounded()))
  }

  /// The same numbers every run.
  struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      var value = state
      value ^= value >> 33; value = value &* 0xff51_afd7_ed55_8ccd; value ^= value >> 33
      return value
    }
  }

  static let groupSets: [[OfflineRoadGroup]] = [[.street], [.main], [.ferry], [.street, .main, .ferry], [.main, .ferry]]

  // MARK: The layout by hand

  /// A little-endian number at a place in a file, read byte by byte: none of the pack's own code.
  static func le<T: FixedWidthInteger>(_ data: Data, _ at: Int, as type: T.Type = T.self) -> T {
    var value: T = 0
    for index in (0..<MemoryLayout<T>.size).reversed() { value = value << 8 | T(truncatingIfNeeded: data[data.startIndex + at + index]) }
    return value
  }

  /// Where the part sizes start in `roads.dir` when the time of the data is the 20 characters the
  /// test stores have: magic 8, format 4, build id 32, length 2, the 20, coverage 16, idx_bytes 8, the
  /// two chunk sizes 1 each, max_length 4, max_raw_size 4, part_count 2.
  static let partSizesAt = 102

  /// The chunk hashes as the layout says them, from the files in a folder: for `roads.idx` and then each
  /// part in order, the first 16 bytes of the SHA-256 of each chunk, the chunks counted from the start
  /// of each file so that the last of a file is short.
  static func handHashes(_ folder: URL) throws -> Data {
    let directory = try Data(contentsOf: folder.appending(path: "roads.dir"))
    var files = [("roads.idx", Int(directory[90]))]
    for part in 0..<Int(le(directory, 100, as: UInt16.self)) { files.append((String(format: "roads.blk.%03d", part), Int(directory[91]))) }
    var table = Data()
    for (name, log2) in files {
      let file = try Data(contentsOf: folder.appending(path: name))
      for start in stride(from: 0, to: file.count, by: 1 << log2) {
        table.append(contentsOf: SHA256.hash(data: file[start..<min(file.count, start + (1 << log2))]).prefix(16))
      }
    }
    return table
  }

  /// Writes the hashes of the files as they now are into the folder's `roads.dir`, so that bytes
  /// changed by a test still check.
  static func rehash(_ folder: URL) throws {
    let url = folder.appending(path: HostedRoadPack.directoryName)
    let directory = try Data(contentsOf: url), table = try handHashes(folder)
    try (directory.prefix(directory.count - table.count) + table).write(to: url)
  }

  /// Which of its own errors an export ends with, if any.
  enum Failure: Equatable { case refused, store, io, mismatch }
  static func failure(store: URL, to out: URL, _ options: HostedRoadPack.ExportOptions) throws -> Failure? {
    do { try HostedRoadPack.export(store: store, to: out, options: options) } catch let error as HostedRoadPack.ExportError {
      switch error {
      case .refused: return .refused
      case .store: return .store
      case .io: return .io
      case .mismatch: return .mismatch
      }
    }
    return nil
  }

  // MARK: 1. Export

  @Test func aStoreIsWrittenAsPartsAnIndexAndADirectoryThatCheck() throws {
    let built = try Self.built()
    let files = FileManager.default
    let limit = max(4096, built.blobs.map(\.count).max() ?? 0)
    // Several parts, and blocks that lie across chunks.
    #expect(built.report.parts > 2 && built.blobs.contains { $0.count > 1 << Self.chunkLog2 })
    var joined = Data()
    for part in 0..<built.report.parts {
      let data = try Data(contentsOf: built.out.appending(path: HostedRoadPack.partName(part)))
      #expect(!data.isEmpty && data.count <= limit)
      joined.append(data)
    }
    #expect(joined == built.blobs.reduce(Data(), +) && built.report.blockBytes == joined.count)
    #expect(try files.contentsOfDirectory(atPath: built.out.path).count == built.report.parts + 2)
    #expect(!files.fileExists(atPath: built.out.path + ".part"))
    // The id is the directory's SHA-256, and the header is the store's.
    let directory = try Data(contentsOf: built.out.appending(path: HostedRoadPack.directoryName))
    #expect(built.pack.packID == FileDigest.sha256(directory) && built.report.packID == built.pack.packID && built.report.directoryBytes == directory.count)
    #expect(built.pack.buildID == built.store.buildID && built.pack.buildID.count == 64)
    #expect(built.pack.osmBase == "2026-11-16T00:00:00Z" && built.pack.coverage == built.store.coverage)
    // One index entry for each row of the trees; the two blocks across the antimeridian have two.
    let rows = try OfflineRoadGroup.allCases.map { try Roads.query(built.store.url, "SELECT count(*) FROM \($0.tree)")[0] }
    #expect(built.report.groups.map(\.entries) == rows && built.report.groups.map(\.name) == OfflineRoadGroup.allCases.map(\.tree))
    #expect(built.report.groups.map(\.blocks).reduce(0, +) == built.blobs.count && rows.reduce(0, +) == built.blobs.count + 2)
    #expect(try Data(contentsOf: built.out.appending(path: HostedRoadPack.indexName)).count == rows.reduce(0, +) * 32)
    #expect(built.report.indexBytes == rows.reduce(0, +) * 32 && built.report.cells == built.pack.cells.count)
    // What the export compared with the store before it gave the pack its name.
    #expect(built.report.blocksCompared == built.blobs.count && built.report.boxesCompared > 40 && built.report.documentsCompared > 20)
    // The same store gives the same files.
    let again = built.folder.root.appending(path: "again")
    var options = HostedRoadPack.ExportOptions()
    options.partBytes = limit; options.indexChunkLog2 = Self.chunkLog2; options.blockChunkLog2 = Self.chunkLog2; options.samples = 2
    #expect(try HostedRoadPack.export(store: built.store.url, to: again, options: options).packID == built.pack.packID)
  }

  /// The bytes of the three files against the layout as it was agreed, decoded here by place and
  /// compared with the store's own tables: a pack on a host must stay readable by a later build.
  @Test func theFilesAreTheAgreedLayoutByteForByte() throws {
    let built = try Self.built(meta: ["coverage": "-800000000,-1700000000,850000000,1750000000"], samples: 2)
    let directory = try Data(contentsOf: built.out.appending(path: "roads.dir")), index = try Data(contentsOf: built.out.appending(path: "roads.idx"))
    let parts = try (0..<built.report.parts).map { try Data(contentsOf: built.out.appending(path: String(format: "roads.blk.%03d", $0))) }
    let rawSizes = try Roads.query(built.store.url, "SELECT raw_size FROM block ORDER BY id")

    // The header, field by field.
    #expect(Array(directory.prefix(8)) == Array("JRNYRPK1".utf8) && Self.le(directory, 8, as: UInt32.self) == 1)
    #expect(directory[12..<44].map { String(format: "%02x", $0) }.joined() == built.store.buildID)
    #expect(Self.le(directory, 44, as: UInt16.self) == 20 && String(decoding: directory[46..<66], as: UTF8.self) == "2026-11-16T00:00:00Z")
    // South, west, north, east.
    #expect((0..<4).map { Self.le(directory, 66 + $0 * 4, as: Int32.self) } == [-800_000_000, -1_700_000_000, 850_000_000, 1_750_000_000])
    #expect(Self.le(directory, 82, as: UInt64.self) == index.count && directory[90] == Self.chunkLog2 && directory[91] == Self.chunkLog2)
    #expect(Self.le(directory, 92, as: UInt32.self) == built.blobs.map(\.count).max() ?? 0 && Self.le(directory, 96, as: UInt32.self) == rawSizes.max() ?? 0)
    #expect(Self.le(directory, 100, as: UInt16.self) == parts.count && parts.count > 2)
    #expect(parts.indices.map { Int(Self.le(directory, Self.partSizesAt + $0 * 8, as: UInt64.self)) } == parts.map(\.count))
    let entriesAt = Self.partSizesAt + parts.count * 8 + 4
    let runs = Int(Self.le(directory, entriesAt - 4, as: UInt32.self))
    #expect(runs == built.pack.cells.count && runs > 12)

    // The store's rows: group, min_lon, max_lon, min_lat, max_lat, then where the block lies, its length and raw size.
    var expected: [[Int]] = []
    for group in OfflineRoadGroup.allCases {
      let columns = try ["id", "min_lon", "max_lon", "min_lat", "max_lat"].map { try Roads.query(built.store.url, "SELECT \($0) FROM \(group.tree) ORDER BY id") }
      for row in columns[0].indices {
        let block = try #require(built.ids.firstIndex(of: Int64(abs(columns[0][row]))))
        let offset = try #require(built.offsets[built.ids[block]])
        expected.append([Int(group.rawValue)] + columns[1...].map { $0[row] } + [offset, built.blobs[block].count, rawSizes[block]])
      }
    }
    // The directory's runs and, under each, its index entries: 32 bytes each, read by place.
    var found: [[Int]] = [], next = 0
    for run in 0..<runs {
      let at = entriesAt + run * 32
      let cellLat = Int(Self.le(directory, at, as: Int16.self)), cellLon = Int(Self.le(directory, at + 2, as: Int16.self)), group = Int(directory[at + 4])
      let first = Int(Self.le(directory, at + 8, as: UInt32.self)), count = Int(Self.le(directory, at + 12, as: UInt32.self))
      #expect(directory[(at + 5)..<(at + 8)].allSatisfy { $0 == 0 } && first == next && count > 0)
      next = first + count
      var union: [Int] = [], offsets: [Int] = []
      for entry in first..<(first + count) {
        let from = entry * 32
        let box = (0..<4).map { Int(Self.le(index, from + $0 * 4, as: Int32.self)) }
        let offset = Int(Self.le(index, from + 16, as: UInt64.self))
        found.append([group] + box + [offset, Int(Self.le(index, from + 24, as: UInt32.self)), Int(Self.le(index, from + 28, as: UInt32.self))])
        union = union.isEmpty ? box : [min(union[0], box[0]), max(union[1], box[1]), min(union[2], box[2]), max(union[3], box[3])]
        offsets.append(offset)
        // The 1-degree cell of the middle of the entry's own box, rounded down and kept on the grid.
        let lat = min(89, max(-90, Int((Double(box[2] + box[3]) / 2e7).rounded(.down)))), lon = min(179, max(-180, Int((Double(box[0] + box[1]) / 2e7).rounded(.down))))
        #expect(lat == cellLat && lon == cellLon, "entry \(entry) of run \(run)")
      }
      #expect((0..<4).map { Int(Self.le(directory, at + 16 + $0 * 4, as: Int32.self)) } == union, "run \(run)")
      #expect(offsets == offsets.sorted())
    }
    #expect(next * 32 == index.count)
    func inOrder(_ rows: [[Int]]) -> [[Int]] { rows.sorted { $0.lexicographicallyPrecedes($1) } }
    #expect(inOrder(found) == inOrder(expected))
    // Rows that tell the four numbers of a box apart, and the two entries of a block across the antimeridian.
    #expect(found.filter { Set($0[1...4]).count == 4 && $0[1] > 150_000_000 && $0[3] < 150_000_000 }.count > 100)
    #expect(Dictionary(grouping: found, by: { $0[5] }).values.filter { $0.count == 2 }.count == 2)

    // The hashes: after the runs and to the end, the index's chunks and then each part's, each file's
    // chunks counted from its own start.
    let table = directory.suffix(from: entriesAt + runs * 32)
    let chunk = 1 << Self.chunkLog2
    let indexChunks = (index.count + chunk - 1) / chunk, firstPartChunks = (parts[0].count + chunk - 1) / chunk
    #expect(index.count > chunk && parts[0].count % chunk != 0 && parts[1].count > chunk)
    #expect(table.count == (indexChunks + parts.map { ($0.count + chunk - 1) / chunk }.reduce(0, +)) * 16)
    func hash(_ position: Int) -> [UInt8] { Array(table.dropFirst(position * 16).prefix(16)) }
    #expect(hash(0) == Array(SHA256.hash(data: index.prefix(chunk)).prefix(16)))
    #expect(hash(indexChunks) == Array(SHA256.hash(data: parts[0].prefix(chunk)).prefix(16)))
    #expect(hash(indexChunks + firstPartChunks - 1) == Array(SHA256.hash(data: parts[0].suffix(parts[0].count % chunk)).prefix(16)))
    #expect(hash(indexChunks + firstPartChunks) == Array(SHA256.hash(data: parts[1].prefix(chunk)).prefix(16)))
    #expect(try Data(table) == Self.handHashes(built.out))
    // And the id is the SHA-256 of the directory, in lowercase hex.
    #expect(built.pack.packID == SHA256.hash(data: directory).map { String(format: "%02x", $0) }.joined())
  }

  @Test func anExportThatCannotBeRightWritesNoPack() throws {
    let folder = Roads.Folder()
    let (store, _) = try Roads.build(Roads.sample().oplText, in: folder)
    let files = FileManager.default
    var options = HostedRoadPack.ExportOptions()
    options.indexChunkLog2 = 6; options.blockChunkLog2 = 6; options.samples = 4
    func exists(_ url: URL) -> Bool { (try? files.attributesOfItem(atPath: url.path)) != nil }
    // A destination that exists is left alone.
    let taken = folder.root.appending(path: "taken")
    try files.createDirectory(at: taken, withIntermediateDirectories: true)
    #expect(try Self.failure(store: store.url, to: taken, options) == .refused)
    #expect(try files.contentsOfDirectory(atPath: taken.path).isEmpty && !exists(URL(fileURLWithPath: taken.path + ".part")))
    let out = folder.root.appending(path: "pack")
    let left = URL(fileURLWithPath: out.path + ".part", isDirectory: true)
    // Options no export takes: a comparison of no box, or of more boxes than an export may be asked for
    // (a count no 32-bit number holds, which used to end the process), and sizes no pack can have. Each
    // is refused before anything is written.
    let changes: [(inout HostedRoadPack.ExportOptions) -> Void] = [{ $0.samples = 0 }, { $0.samples = -1 }, { $0.samples = 3_000_000_000 }, { $0.partBytes = 0 },
                                                                   { $0.indexChunkLog2 = 3 }, { $0.blockChunkLog2 = 31 }]
    for change in changes {
      var changed = options
      change(&changed)
      #expect(try Self.failure(store: store.url, to: out, changed) == .refused)
      #expect(!exists(out) && !exists(left))
    }
    // A block larger than a part: what was written of the pack is removed.
    var small = options
    small.partBytes = 16
    #expect(try Self.failure(store: store.url, to: out, small) == .refused)
    #expect(!exists(out) && !exists(left))

    // The folder a stopped run left is used again, unless something else is in it: then nothing in it is touched.
    // Something else is any other name, a name that only starts as a part's does, a folder, or a link.
    try files.createDirectory(at: left, withIntermediateDirectories: true)
    try Data("stale".utf8).write(to: left.appending(path: HostedRoadPack.indexName))
    try Data("stale".utf8).write(to: left.appending(path: HostedRoadPack.partName(7)))
    let mine = Data("mine".utf8), elsewhere = folder.root.appending(path: "elsewhere.txt")
    try mine.write(to: elsewhere)
    let others: [(name: String, make: (URL) throws -> Void, kept: URL)] = [
      ("notes.txt", { try mine.write(to: $0) }, left.appending(path: "notes.txt")),
      ("roads.blk.backup.txt", { try mine.write(to: $0) }, left.appending(path: "roads.blk.backup.txt")),
      ("roads.blk.7", { try mine.write(to: $0) }, left.appending(path: "roads.blk.7")),
      ("roads.blk.mine", { try files.createDirectory(at: $0, withIntermediateDirectories: true); try mine.write(to: $0.appending(path: "notes.txt")) },
       left.appending(path: "roads.blk.mine/notes.txt")),
      (HostedRoadPack.partName(0), { try files.createDirectory(at: $0, withIntermediateDirectories: true); try mine.write(to: $0.appending(path: "notes.txt")) },
       left.appending(path: HostedRoadPack.partName(0) + "/notes.txt")),
      (HostedRoadPack.directoryName, { try files.createSymbolicLink(at: $0, withDestinationURL: elsewhere) }, elsewhere)
    ]
    for other in others {
      let url = left.appending(path: other.name)
      try other.make(url)
      #expect(try Self.failure(store: store.url, to: out, options) == .refused, "\(other.name)")
      #expect(try Data(contentsOf: other.kept) == mine && exists(url), "\(other.name)")
      #expect(try Data(contentsOf: left.appending(path: HostedRoadPack.indexName)) == Data("stale".utf8) && exists(left.appending(path: HostedRoadPack.partName(7))))
      #expect(!exists(out))
      try files.removeItem(at: url)
    }
    #expect(try Data(contentsOf: elsewhere) == mine)
    // With only a pack's files left in it, they are replaced.
    let report = try HostedRoadPack.export(store: store.url, to: out, options: options)
    #expect(try HostedRoadPack.open(out).document(for: Roads.streets(Roads.streetBox)) == store.osmXML(for: Roads.streets(Roads.streetBox)))
    #expect(exists(out.appending(path: HostedRoadPack.directoryName)) && !exists(left))
    #expect(try files.contentsOfDirectory(atPath: out.path).count == report.parts + 2 && report.parts < 7)

    // A store that is not as the builder writes it: a block with no row in its tree, and a row in a tree
    // of another group. Each is found as the trees are read, and the parts written before that are removed.
    let (missing, _) = try Roads.build(Roads.sample().oplText, in: folder, name: "missing")
    Roads.execute(missing.url, "DELETE FROM street_box WHERE id = (SELECT min(id) FROM street_box)")
    let (crossed, _) = try Roads.build(Roads.sample().oplText, in: folder, name: "crossed")
    Roads.execute(crossed.url, "INSERT INTO ferry_box SELECT -id, min_lon, max_lon, min_lat, max_lat FROM street_box LIMIT 1")
    for (store, name) in [(missing, "missing-pack"), (crossed, "crossed-pack")] {
      let out = folder.root.appending(path: name)
      #expect(try Self.failure(store: store.url, to: out, options) == .store, "\(name)")
      #expect(!exists(out) && !exists(URL(fileURLWithPath: out.path + ".part")), "\(name)")
    }

    // A store one of whose blocks does not unpack: the blocks are copied as they are, and the pack fails
    // as the store does, but an answer that fails is not an answer compared. Here every row is sampled,
    // so that block is among them (with fewer samples it is found only if one falls on it): the pack is
    // not given its name, and stays as `.part` for a look.
    let (broken, _) = try Roads.build(Roads.sample().oplText, in: folder, name: "broken")
    Roads.execute(broken.url, "UPDATE block SET data = zeroblob(length(data)) WHERE id = (SELECT max(id) FROM block)")
    let brokenOut = folder.root.appending(path: "broken-pack")
    var every = options
    every.samples = 1_000
    #expect(try Self.failure(store: broken.url, to: brokenOut, every) == .mismatch)
    #expect(!exists(brokenOut) && exists(URL(fileURLWithPath: brokenOut.path + ".part").appending(path: HostedRoadPack.directoryName)))
  }

  @Test func theExportComparesEveryBoxItIsAskedForOrEveryRow() throws {
    let folder = Roads.Folder()
    let (store, _) = try Roads.build(Roads.sample().oplText, in: folder)
    let rows = try OfflineRoadGroup.allCases.map { try Roads.query(store.url, "SELECT count(*) FROM \($0.tree)")[0] }
    #expect(rows.allSatisfy { $0 > 0 })
    var options = HostedRoadPack.ExportOptions()
    options.indexChunkLog2 = 6; options.blockChunkLog2 = 6
    // More boxes asked for than a tree has rows: every row is compared, each as a box and as an area around it.
    options.samples = 1_000_000
    let all = try HostedRoadPack.export(store: store.url, to: folder.root.appending(path: "all"), options: options)
    #expect(all.boxesCompared == rows.reduce(0, +) * 2 && all.documentsCompared == rows.reduce(0, +))
    // One box of each tree.
    options.samples = 1
    let one = try HostedRoadPack.export(store: store.url, to: folder.root.appending(path: "one"), options: options)
    #expect(one.boxesCompared == 6 && one.documentsCompared == 3 && one.packID == all.packID)
    // The boxes themselves: as many as asked, every row when there are fewer, and none for a count
    // below one. A count no 32-bit number holds is a count, not a crash.
    let connection = try OfflineRoadStore.Connection(store.url)
    let tree = OfflineRoadGroup.street.tree
    #expect(try connection.randomBoxes(tree, count: 3_000_000_000).count == rows[0] && connection.randomBoxes(tree, count: Int.max).count == rows[0])
    #expect(try connection.randomBoxes(tree, count: 1).count == 1 && connection.randomBoxes(tree, count: 0).isEmpty && connection.randomBoxes(tree, count: -1).isEmpty)
  }

  /// The parts a list of blocks goes into when each part takes blocks until the next would not fit.
  static func partSizes(_ blobs: [Data], limit: Int) -> [Int] {
    var sizes: [Int] = []
    for blob in blobs {
      if let last = sizes.last, last + blob.count <= limit { sizes[sizes.count - 1] = last + blob.count } else { sizes.append(blob.count) }
    }
    return sizes
  }

  @Test func chunksAndPartsOfAnySizeHoldTheSameBlocksAndGiveTheSameDocuments() throws {
    let folder = Roads.Folder()
    let (store, _) = try Roads.build(Self.wide().oplText, in: folder, chunk: 4096)
    let blobs = try Roads.blobs(store.url)
    let largest = try #require(blobs.map(\.count).max())
    var sums: [Int] = []
    for blob in blobs { sums.append((sums.last ?? 0) + blob.count) }
    // A part filled to the last byte, and one that is also a whole number of 16-byte chunks.
    let full = try #require(sums.first { $0 >= largest }), whole = try #require(sums.first { $0 >= largest && $0 % 16 == 0 })
    let areas = [Self.areas[0], Self.areas[1], Self.areas[3], Self.areas[16]]
    // Index chunks of 16 bytes (every entry lies across two) and of 32 (one each: the file ends on a
    // chunk, as it does for every size up to an entry); blocks across many chunks or all in one; one part.
    let layouts: [(index: Int, block: Int, part: Int)] = [(4, 4, full), (5, 5, full + 1), (4, 6, full - 1), (5, 4, whole), (6, 5, largest), (11, 8, 4 * largest + 1),
                                                          (20, 20, Int(Int32.max))]
    // One byte short of full is a layout only when the largest block still fits.
    #expect(full > largest && whole > full)
    for (number, layout) in layouts.enumerated() {
      var options = HostedRoadPack.ExportOptions()
      options.indexChunkLog2 = layout.index; options.blockChunkLog2 = layout.block; options.partBytes = layout.part; options.samples = 3
      let out = folder.root.appending(path: "pack-\(number)")
      let report = try HostedRoadPack.export(store: store.url, to: out, options: options)
      let sizes = try (0..<report.parts).map { try Data(contentsOf: out.appending(path: HostedRoadPack.partName($0))).count }
      #expect(sizes == Self.partSizes(blobs, limit: layout.part) && sizes.allSatisfy { $0 <= layout.part }, "\(layout)")
      if layout.part == full || layout.part == full + 1 { #expect(sizes[0] == full && sizes.count > 1, "\(layout)") }
      if layout.part == whole { #expect(sizes[0] == whole && sizes[0] % (1 << layout.block) == 0 && sizes.count > 1, "\(layout)") }
      if layout.part == Int(Int32.max) { #expect(sizes == [sums[sums.count - 1]], "\(layout)") }
      // The hashes are the files', chunk by chunk, with no chunk for the nothing after a file that ends on one.
      let directory = try Data(contentsOf: out.appending(path: HostedRoadPack.directoryName)), table = try Self.handHashes(out)
      let chunks = (report.indexBytes + (1 << layout.index) - 1) >> layout.index + sizes.map { ($0 + (1 << layout.block) - 1) >> layout.block }.reduce(0, +)
      #expect(table.count == chunks * 16 && directory.suffix(table.count) == table, "\(layout)")
      if layout.index <= 5 { #expect(report.indexBytes % (1 << layout.index) == 0 && report.indexBytes > 0) }
      // Every block read back through the chunks, and whole documents.
      let pack = try HostedRoadPack.open(out, expecting: report.packID)
      let session = HostedRoadPack.Session(pack)
      for (index, blob) in blobs.enumerated() {
        #expect(try session.blob(HostedRoadPack.Block(offset: index == 0 ? 0 : sums[index - 1], length: blob.count, rawSize: 1)) == blob, "block \(index) of \(layout)")
      }
      for area in areas { #expect(try pack.document(for: area) == store.osmXML(for: area), "\(area) of \(layout)") }
      #expect(try Roads.ids(pack.document(for: areas[0])).count > 300)
    }
  }

  @Test func aStoreWithNoRoadsIsAPackWithNoBlocks() throws {
    var map = Roads.Map()
    map.way(1, [("building", "yes")], [(1, 1), (2, 2), (3, 1)], firstNode: 10)
    let folder = Roads.Folder()
    let (store, _) = try Roads.build(map.oplText, in: folder)
    #expect(try Roads.blobs(store.url).isEmpty)
    var options = HostedRoadPack.ExportOptions()
    options.indexChunkLog2 = 4; options.blockChunkLog2 = 4; options.samples = 5
    let out = folder.root.appending(path: "pack")
    let report = try HostedRoadPack.export(store: store.url, to: out, options: options)
    #expect(report.parts == 0 && report.cells == 0 && report.blockBytes == 0 && report.indexBytes == 0 && report.blocksCompared == 0 && report.boxesCompared == 0)
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == [HostedRoadPack.directoryName, HostedRoadPack.indexName])
    #expect(try Data(contentsOf: out.appending(path: HostedRoadPack.indexName)).isEmpty)
    // The directory is its header and nothing after: no part, no run, no hash.
    #expect(try Data(contentsOf: out.appending(path: HostedRoadPack.directoryName)).count == Self.partSizesAt + 4)
    let pack = try HostedRoadPack.open(out, expecting: report.packID)
    let area = Roads.streets(Roads.streetBox)
    #expect(pack.covers(area) && pack.coverage == store.coverage)
    #expect(try pack.document(for: area) == store.osmXML(for: area) && !OpenStreetMapAreas.hasWays(pack.document(for: area)))
    #expect(try pack.plan([E7Box.world], groups: OfflineRoadGroup.allCases).isEmpty)
  }

  // MARK: 2. The same blocks as the R*Trees

  @Test func theIndexGivesTheBlocksTheTreesGive() throws {
    let built = try Self.built()
    var generator = Seeded(state: 20_261_213)
    var nonEmpty = 0, compared = 0
    func same(_ boxes: [E7Box], _ groups: [OfflineRoadGroup]) throws {
      let fromPack = try built.packOffsets(boxes, groups), fromTrees = try built.treeOffsets(boxes, groups)
      #expect(fromPack == fromTrees, "\(boxes) \(groups)")
      compared += 1
      if !fromTrees.isEmpty { nonEmpty += 1 }
    }
    // Random boxes around each place the map has ways: by the grid, at 0°/0° (so some lie either side of
    // zero and some wholly below it), over the thin streets and the corner where four of their cells meet, in the south-west, either side of the antimeridian, and at the corners.
    let centres: [(Int64, Int64)] = [(100_300_000, 200_450_000), (108_000_000, 208_000_000), (110_000_000, 210_000_000), (0, 0), (-300_000_000, -400_000_000), (-170_500_000, 1_799_500_000),
                                     (-170_500_000, -1_799_500_000), (899_950_000, 1_799_950_000), (-899_950_000, -1_799_950_000)]
    for centre in centres {
      for round in 0..<60 {
        let reach: Int64 = round % 3 == 0 ? 100_000 : 6_000_000
        let south = centre.0 + Int64.random(in: -reach...reach, using: &generator), west = centre.1 + Int64.random(in: -reach...reach, using: &generator)
        let box = E7Box(south: south, west: west, north: south + Int64.random(in: 0...reach, using: &generator), east: west + Int64.random(in: 0...reach, using: &generator))
        try same([box], Self.groupSets[round % Self.groupSets.count])
      }
    }
    // Boxes at and below zero by name: a point at 0°/0°, a box ending there, and one wholly negative.
    for box in [Self.e7(0, 0, 0, 0), Self.e7(-0.01, -0.01, 0, 0), Self.e7(-0.006, -0.006, -0.0005, -0.0015), Self.e7(-1, -1, -0.9999, -0.9999), Self.e7(-30.01, -40.01, -29.98, -39.98)] {
      for groups in Self.groupSets { try same([box], groups) }
      #expect(try !built.packOffsets([box], [.street, .main, .ferry]).isEmpty)
    }
    // A ferry batch: its members only, not the ground between them.
    let members = [Self.e7(10.06, 20.06, 10.1, 20.1), Self.e7(-17.2, 179.95, -16.9, 180), Self.e7(-30.1, -40.1, -30, -40)]
    try same(members, [.ferry])
    #expect(try built.packOffsets(members, [.ferry]).count == 3)
    // Edges: every row's own box, each box that just touches one of its edges from outside, and each one
    // step short of touching. The row's block is found exactly when the store's tree finds it.
    let connection = try OfflineRoadStore.Connection(built.store.url)
    for group in OfflineRoadGroup.allCases {
      var rows: [(Int64, OfflineRoadBounds)] = []
      try connection.eachBox(of: group.tree) { rows.append(($0, $1)) }
      for (id, row) in rows {
        let offset = try #require(built.offsets[abs(id)])
        let south = Int64(row.minLat), north = Int64(row.maxLat), west = Int64(row.minLon), east = Int64(row.maxLon)
        try same([E7Box(south: south, west: west, north: north, east: east)], [group])
        let touching = [E7Box(south: south, west: west - 500, north: north, east: west), E7Box(south: south, west: east, north: north, east: east + 500),
                        E7Box(south: south - 500, west: west, north: south, east: east), E7Box(south: north, west: west, north: north + 500, east: east)]
        let short = [E7Box(south: south, west: west - 500, north: north, east: west - 1), E7Box(south: south, west: east + 1, north: north, east: east + 500),
                     E7Box(south: south - 500, west: west, north: south - 1, east: east), E7Box(south: north + 1, west: west, north: north + 500, east: east)]
        for box in touching {
          try same([box], [group])
          #expect(try built.packOffsets([box], [group]).contains(offset))
        }
        for box in short { try same([box], [group]) }
      }
    }
    #expect(compared > 2_000 && nonEmpty > 1_000)
  }

  @Test func aBlockAcrossTheAntimeridianHasTwoEntriesAndIsReadOnce() throws {
    let built = try Self.built()
    // The blocks with a second row in the store, by where they start.
    let connection = try OfflineRoadStore.Connection(built.store.url)
    var twice: [Int] = []
    for group in OfflineRoadGroup.allCases {
      try connection.eachBox(of: group.tree) { id, _ in if id < 0, let offset = built.offsets[-id] { twice.append(offset) } }
    }
    #expect(twice.count == 2)
    // The index names exactly those twice, under a cell at each end of the grid.
    let session = HostedRoadPack.Session(built.pack)
    var entries: [Int: [Int16]] = [:]
    for cell in built.pack.cells {
      for entry in try session.entries(of: cell) { entries[entry.block.offset, default: []].append(cell.lon) }
    }
    #expect(entries.count == built.blobs.count)
    #expect(entries.filter { $0.value.count == 2 }.keys.sorted() == twice.sorted() && entries.allSatisfy { $0.value.count <= 2 })
    for offset in twice { #expect(entries[offset]?.sorted() == [-180, 179]) }
    // Either side finds the block, a box over both sides finds it once, and the middle of the globe does not.
    let east = Self.e7(-17.2, 179.95, -16.9, 180), west = Self.e7(-17.2, -180, -16.9, -179.95)
    for boxes in [[east], [west], [east, west]] {
      #expect(try built.packOffsets(boxes, [.ferry]) == built.treeOffsets(boxes, [.ferry]))
      #expect(try built.packOffsets(boxes, [.ferry]).count == 1)
    }
    #expect(try built.packOffsets([Self.e7(-17.2, 0, -16.9, 1)], [.ferry, .main]).isEmpty)
    #expect(try built.packOffsets([Self.e7(-18, -180, -16, 180)], [.main, .ferry]) == built.treeOffsets([Self.e7(-18, -180, -16, 180)], [.main, .ferry]))
  }

  // MARK: 3. Cells

  @Test func cellsRoundDownAndStayOnTheGrid() throws {
    func cell(_ minLat: Int32, _ maxLat: Int32, _ minLon: Int32, _ maxLon: Int32) -> [Int16] {
      let cell = HostedRoadPack.cell(of: OfflineRoadBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon))
      return [cell.lat, cell.lon]
    }
    #expect(cell(0, 0, 0, 0) == [0, 0] && cell(-1, -1, -1, -1) == [-1, -1] && cell(-1, 1, -2, 2) == [0, 0] && cell(-2, 1, -3, 2) == [-1, -1])
    #expect(cell(9_999_999, 9_999_999, 10_000_000, 10_000_000) == [0, 1] && cell(-10_000_000, -10_000_000, -10_000_001, -10_000_001) == [-1, -2])
    #expect(cell(100_000_000, 100_500_000, 200_000_000, 219_999_999) == [10, 20] && cell(-300_000_001, -300_000_000, -400_000_000, -399_999_999) == [-31, -40])
    // The centre of a box at the last meridian or a pole is in the last cell, not one past it.
    #expect(cell(900_000_000, 900_000_000, 1_800_000_000, 1_800_000_000) == [89, 179] && cell(-900_000_000, -900_000_000, -1_800_000_000, -1_800_000_000) == [-90, -180])
    #expect(cell(899_999_999, 900_000_000, 1_799_999_999, 1_800_000_000) == [89, 179] && cell(-900_000_000, 900_000_000, -1_800_000_000, 1_800_000_000) == [0, 0])
    // Every cell has its own place in the order.
    var orders = Set<UInt32>()
    for lat in Int16(-90)...89 { for lon in Int16(-180)...179 { orders.insert(HostedRoadPack.cellOrder(lat: lat, lon: lon)) } }
    #expect(orders.count == 360 * 180)

    let built = try Self.built()
    let cells = built.pack.cells
    func has(_ lat: Int16, _ lon: Int16, _ group: OfflineRoadGroup) -> Bool { cells.contains { $0.lat == lat && $0.lon == lon && $0.group == group } }
    // The ways on the last meridian and at the poles, the ones around zero, and the grid.
    #expect(has(89, 179, .street) && has(89, 10, .street) && has(-90, -180, .street))
    #expect(has(0, -1, .street) && has(0, 0, .street) && has(-1, -1, .street) && has(-1, 0, .main) && has(0, -1, .ferry))
    #expect(has(10, 20, .street) && has(10, 20, .main) && has(10, 20, .ferry) && has(-30, -40, .street) && has(-31, -41, .ferry))
    #expect(has(10, 21, .street) && has(11, 20, .street) && has(11, 21, .street))
    // The directory is in cell order, then group, each cell and group once; a run's entries are its cell's,
    // inside its box, in offset order; and the runs follow one another through the whole index.
    let keys = cells.map { [UInt64(HostedRoadPack.cellOrder(lat: $0.lat, lon: $0.lon)), UInt64($0.group.rawValue)] }
    #expect(zip(keys, keys.dropFirst()).allSatisfy { $0.lexicographicallyPrecedes($1) })
    let session = HostedRoadPack.Session(built.pack)
    var next = 0
    for cell in cells {
      #expect(cell.first == next)
      next += cell.count
      let entries = try session.entries(of: cell)
      #expect(entries.count == cell.count && zip(entries, entries.dropFirst()).allSatisfy { $0.block.offset < $1.block.offset })
      for entry in entries {
        let own = HostedRoadPack.cell(of: entry.box)
        #expect(own.lat == cell.lat && own.lon == cell.lon)
        #expect(cell.box.minLat <= entry.box.minLat && cell.box.maxLat >= entry.box.maxLat && cell.box.minLon <= entry.box.minLon && cell.box.maxLon >= entry.box.maxLon)
      }
    }
    #expect(next * 32 == built.pack.indexBytes)
  }

  // MARK: 4. The same document as the store

  static let areas: [OpenStreetMapAreas.Area] = [
    Roads.streets(Roads.streetBox), Roads.main(Box(south: 9.9, west: 19.9, north: 10.4, east: 20.4)),
    Roads.ferries([Box(south: 10.06, west: 20.06, north: 10.1, east: 20.1), Box(south: 10.19, west: 20.19, north: 10.23, east: 20.23)]),
    Roads.ferries([Box(south: -17.2, west: 179.95, north: -16.9, east: 180), Box(south: -30.1, west: -40.1, north: -30, east: -40), Box(south: -0.01, west: -0.02, north: 0.03, east: 0.01)]),
    Roads.ferries([Box(south: -17.2, west: -180, north: -16.9, east: -179.95)]),
    Roads.streets(Box(south: -0.01, west: -0.01, north: 0.01, east: 0.01)), Roads.streets(Box(south: -0.006, west: -0.006, north: -0.0005, east: -0.0015)),
    Roads.main(Box(south: -0.5, west: -0.5, north: 0.5, east: 0.5)), Roads.streets(Box(south: -1.0001, west: -1.0001, north: -0.9998, east: -0.9998)),
    Roads.streets(Box(south: -30.01, west: -40.01, north: -29.98, east: -39.98)), Roads.main(Box(south: -30.2, west: -40.2, north: -29.8, east: -39.8)),
    Roads.main(Box(south: -17.6, west: -180, north: -17.4, east: -179.9)), Roads.main(Box(south: -17.6, west: 179.9, north: -17.4, east: 180)),
    Roads.streets(Box(south: 89.9, west: 179.9, north: 90, east: 180)), Roads.streets(Box(south: 89.99, west: 10, north: 90, east: 10.02)),
    Roads.streets(Box(south: -90, west: -180, north: -89.95, east: -179.95)),
    // Over the corner where four cells of the thin streets meet.
    Roads.streets(Box(south: 10.9, west: 20.9, north: 11.1, east: 21.1))
  ]

  @Test func anAreaIsTheStoresDocumentByteForByte() throws {
    let built = try Self.built()
    for area in Self.areas {
      let fromStore = try built.store.osmXML(for: area)
      #expect(try built.pack.document(for: area) == fromStore, "\(area)")
      #expect(OpenStreetMapAreas.hasWays(fromStore), "\(area)")
      #expect(built.pack.covers(area) && built.store.covers(area))
    }
    // Nothing mapped is the store's document with no way, not an error.
    let empty = Roads.streets(Box(south: 40, west: 40, north: 40.1, east: 40.1))
    #expect(try built.pack.document(for: empty) == built.store.osmXML(for: empty))
    #expect(try !OpenStreetMapAreas.hasWays(built.pack.document(for: empty)))
    // The ways of the grid, so the comparison is of a document with something in it.
    #expect(try Roads.ids(built.pack.document(for: Self.areas[0])).count > 300)
  }

  @Test func anAnswerTooLargeForOneDocumentIsTooLargeAsFromTheStore() throws {
    let built = try Self.built()
    let streets = Self.areas[0]
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try built.pack.document(for: streets, limits: .init(maxWays: 2)) }
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try built.pack.document(for: streets, limits: .init(maxNodes: 3)) }
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try built.pack.document(for: streets, limits: .init(maxBytes: 500)) }
    // Whatever the limit, the pack and the store agree: the same bytes, or too large from both.
    var tooLarge = 0, whole = 0
    var limits = [1, 3, 30, 300, 301, 5_000].map { OfflineRoadStore.Limits(maxWays: $0) }
    limits += [2, 60, 700, 5_000].map { OfflineRoadStore.Limits(maxNodes: $0) }
    limits += [200, 5_000, 60_000, 150_000, 10_000_000].map { OfflineRoadStore.Limits(maxBytes: $0) }
    for area in Self.areas.prefix(8) {
      for limit in limits {
        let fromStore = Result { try built.store.osmXML(for: area, limits: limit) }, fromPack = Result { try built.pack.document(for: area, limits: limit) }
        switch (fromStore, fromPack) {
        case let (.success(a), .success(b)):
          #expect(a == b)
          whole += 1
        case let (.failure(a), .failure(b)):
          #expect(a is OpenStreetMapAreas.TooLarge && b is OpenStreetMapAreas.TooLarge)
          tooLarge += 1
        default: Issue.record("\(area) \(limit): the pack and the store differ")
        }
      }
    }
    #expect(tooLarge > 10 && whole > 10)
  }

  @Test func thePackCoversWhatItsStoreCovers() throws {
    let built = try Self.built(Roads.sample(), meta: ["coverage": "50000000,150000000,150000000,250000000"], samples: 6)
    #expect(built.pack.coverage == E7Box(south: 50_000_000, west: 150_000_000, north: 150_000_000, east: 250_000_000) && built.pack.coverage == built.store.coverage)
    let inside = Roads.streets(Roads.streetBox), outside = Roads.streets(Box(south: 40, west: 40, north: 40.1, east: 40.1))
    let across = Roads.main(Box(south: 14.9, west: 20, north: 15.1, east: 20.1))
    let batch = Roads.ferries([Box(south: 10.06, west: 20.06, north: 10.1, east: 20.1), Box(south: 14.99, west: 24.99, north: 15.01, east: 25.01)])
    for area in [inside, outside, across, batch] { #expect(built.pack.covers(area) == built.store.covers(area)) }
    #expect(built.pack.covers(inside) && !built.pack.covers(outside) && !built.pack.covers(across) && !built.pack.covers(batch))
    // A store whose coverage is wider than the directory's four 32-bit numbers hold: each is kept at the
    // nearest one they do hold, which is still wider than the globe, so the pack covers what the store does.
    let beyond = try Self.built(Roads.sample(), meta: ["coverage": "-3000000000,-5000000000,3000000000,5000000000"], samples: 2)
    #expect(beyond.store.coverage == E7Box(south: -3_000_000_000, west: -5_000_000_000, north: 3_000_000_000, east: 5_000_000_000))
    #expect(beyond.pack.coverage == E7Box(south: -2_147_483_648, west: -2_147_483_648, north: 2_147_483_647, east: 2_147_483_647))
    let directory = try Data(contentsOf: beyond.out.appending(path: HostedRoadPack.directoryName))
    #expect((0..<4).map { Self.le(directory, 66 + $0 * 4, as: Int32.self) } == [Int32.min, Int32.min, Int32.max, Int32.max])
    let poles = Roads.streets(Box(south: -90, west: -180, north: 90, east: 180))
    for area in [inside, outside, across, batch, poles] { #expect(beyond.pack.covers(area) && beyond.store.covers(area)) }
  }

  // MARK: 5. Damage

  @Test func aDirectoryCutShortOrNotAPackDoesNotOpen() throws {
    let built = try Self.built(Roads.sample(), samples: 2)
    let source = HostedRoadPackFolder(built.out)
    let whole = try Data(contentsOf: built.out.appending(path: HostedRoadPack.directoryName))
    #expect(try HostedRoadPack(directory: whole, source: source).packID == built.pack.packID)
    // The header is 8 + 4 + 32 + 2 + 20 + 16 + 8 + 2 + 8 + 2 bytes before the part sizes.
    let header = 102 + built.report.parts * 8 + 4
    let cuts = [0, 4, 8, 11, 12, 30, 44, 60, 80, 101, header - 1, header, header + 31, header + 32, whole.count / 2, whole.count - 17, whole.count - 16, whole.count - 1]
    for cut in cuts where cut < whole.count {
      #expect(throws: OfflineRoadStore.Unavailable.self, "cut at \(cut)") { try HostedRoadPack(directory: whole.prefix(cut), source: source) }
    }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: whole + Data([0]), source: source) }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: whole + Data(count: 16), source: source) }
    // Another file, and a later format.
    var other = whole
    other[0] = UInt8(ascii: "X")
    #expect(throws: OfflineRoadStore.Unavailable.notAStore) { try HostedRoadPack(directory: other, source: source) }
    var later = whole
    later[8] = 2
    #expect(throws: OfflineRoadStore.Unavailable.notAStore) { try HostedRoadPack(directory: later, source: source) }
    // On disk: no directory, and one cut short.
    #expect(throws: OfflineRoadStore.Unavailable.missing) { try HostedRoadPack.open(built.folder.root.appending(path: "nowhere")) }
    let cut = try built.copy("cut")
    try whole.prefix(whole.count - 5).write(to: cut.appending(path: HostedRoadPack.directoryName))
    #expect(throws: OfflineRoadStore.Unavailable.self) { try HostedRoadPack.open(cut) }
    // Sizes that do not add up: one index entry fewer than the runs name, and a chunk size no pack has.
    var fewer = whole
    let indexBytes = UInt64(built.pack.indexBytes - 32)
    withUnsafeBytes(of: indexBytes.littleEndian) { fewer.replaceSubrange(82..<90, with: $0) }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: fewer, source: source) }
    var shifted = whole
    shifted[90] = 63
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: shifted, source: source) }
  }

  @Test func aDirectoryOpenedWithTheIdOfItsPackIsThatPackOrAnError() throws {
    let built = try Self.built()
    let area = Self.areas[0]
    let boxes = try OfflineRoadStore.boxes(area)
    let source = HostedRoadPackFolder(built.out)
    let whole = try Data(contentsOf: built.out.appending(path: HostedRoadPack.directoryName))
    let id = built.pack.packID
    #expect(try HostedRoadPack(directory: whole, source: source, expecting: id).document(for: area) == built.store.osmXML(for: area))
    #expect(try HostedRoadPack.open(built.out, expecting: id).packID == id)
    // One number of the directory changed: the south edge of the box of a run of streets the area reads,
    // moved to its north edge. Every size still adds up, and none of the chunk hashes is of the directory.
    let run = try #require(built.pack.cells.firstIndex { cell in cell.group == .street && cell.count > 1 && boxes.contains { HostedRoadPack.meets(cell.box, $0) } })
    let at = Self.partSizesAt + built.report.parts * 8 + 4 + run * 32 + 24
    #expect(Self.le(whole, at, as: Int32.self) == built.pack.cells[run].box.minLat && built.pack.cells[run].box.minLat < built.pack.cells[run].box.maxLat)
    var changed = whole
    changed.replaceSubrange(at..<(at + 4), with: whole[(at + 4)..<(at + 8)])
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: changed, source: source, expecting: id) }
    let copy = try built.copy("changed")
    try changed.write(to: copy.appending(path: HostedRoadPack.directoryName))
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(copy, expecting: id) }
    // Any one byte, anywhere in it.
    for place in stride(from: 0, to: whole.count, by: 7) {
      var other = whole
      other[place] ^= 0x10
      #expect(throws: OfflineRoadStore.Unavailable.self, "byte \(place)") { try HostedRoadPack(directory: other, source: source, expecting: id) }
    }
    // An id in another spelling, or another pack's, is not this pack's.
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: whole, source: source, expecting: id.uppercased()) }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack(directory: whole, source: source, expecting: String(repeating: "0", count: 64)) }
    // Opened with no id, the changed directory is taken as it is: a pack with another id, which is all that tells them apart.
    #expect(try HostedRoadPack(directory: changed, source: source).packID != id)
  }

  @Test func damagedIndexOrBlocksThrowAndNeverGiveAPartialDocument() throws {
    let built = try Self.built()
    let area = Self.areas[0]
    let boxes = try OfflineRoadStore.boxes(area), groups = OfflineRoadStore.groups(area)
    let expected = try built.store.osmXML(for: area)
    let blocks = try built.pack.plan(boxes, groups: groups)
    #expect(blocks.count > 3)

    // A slice of the index the area reads, zeroed: its chunks no longer have their hashes.
    let zeroed = try built.copy("zeroed")
    #expect(try HostedRoadPack.open(zeroed).document(for: area) == expected)
    let cell = try #require(built.pack.cells.first { cell in cell.group == .street && boxes.contains { HostedRoadPack.meets(cell.box, $0) } })
    var index = try Data(contentsOf: zeroed.appending(path: HostedRoadPack.indexName))
    let slice = (cell.first * 32)..<((cell.first + cell.count) * 32)
    #expect(index[slice].contains { $0 != 0 })
    index.resetBytes(in: slice)
    try index.write(to: zeroed.appending(path: HostedRoadPack.indexName))
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(zeroed).document(for: area) }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(zeroed).plan(boxes, groups: groups) }

    // The boxes of that run moved away (the high byte of each entry's two longitudes), the file as long
    // as before and every offset, length and raw size as it was: each entry still reads as an entry, so
    // only the chunk hashes tell, and without them the area would come back without those blocks.
    let moved = try built.copy("moved")
    var movedIndex = try Data(contentsOf: built.out.appending(path: HostedRoadPack.indexName))
    for entry in cell.first..<(cell.first + cell.count) { movedIndex[entry * 32 + 3] = 0x60; movedIndex[entry * 32 + 7] = 0x60 }
    try movedIndex.write(to: moved.appending(path: HostedRoadPack.indexName))
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(moved).document(for: area) }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(moved).plan(boxes, groups: groups) }
    // With the hashes of the moved index written into the directory it is a pack, and one that does not
    // find those blocks: the damage is one nothing but the hashes can see.
    try Self.rehash(moved)
    #expect(try HostedRoadPack.open(moved).plan(boxes, groups: groups).count < blocks.count)

    // The part holding the area's last block, cut in the middle of that block: the blocks before it
    // still read, and the answer is an error, not what they hold.
    let last = try #require(blocks.last)
    let part = try #require(built.pack.partStarts.lastIndex { $0 <= last.offset })
    let partFile = HostedRoadPack.partName(part)
    let shortened = try built.copy("shortened")
    let bytes = try Data(contentsOf: shortened.appending(path: partFile))
    let within = last.offset - built.pack.partStarts[part]
    #expect(within + last.length <= bytes.count)
    try bytes.prefix(within + last.length / 2).write(to: shortened.appending(path: partFile))
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(shortened).document(for: area) }
    let cutChunk = ((within + last.length / 2) >> Self.chunkLog2) << Self.chunkLog2
    #expect(blocks[0].offset + blocks[0].length <= built.pack.partStarts[part] + cutChunk)
    #expect(try HostedRoadPack.Session(HostedRoadPack.open(shortened)).blob(blocks[0]) == built.blob(at: blocks[0].offset))

    // One byte of a block changed, the file as long as before.
    let flipped = try built.copy("flipped")
    var changed = bytes
    changed[within + last.length / 2] ^= 0x40
    try changed.write(to: flipped.appending(path: partFile))
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedRoadPack.open(flipped).document(for: area) }
    // A part that is not there at all.
    try FileManager.default.removeItem(at: flipped.appending(path: partFile))
    #expect(throws: OfflineRoadStore.Unavailable.missing) { try HostedRoadPack.open(flipped).document(for: area) }

    // A directory that allows less than the index names: a raw size or a length above the header's is refused.
    let whole = try Data(contentsOf: built.out.appending(path: HostedRoadPack.directoryName))
    for field in [92, 96] {
      var lowered = whole
      withUnsafeBytes(of: UInt32(1).littleEndian) { lowered.replaceSubrange(field..<(field + 4), with: $0) }
      let pack = try HostedRoadPack(directory: lowered, source: HostedRoadPackFolder(built.out))
      #expect(field == 92 ? pack.maximumLength == 1 : pack.maximumRawSize == 1)
      #expect(throws: OfflineRoadStore.Unavailable.io) { try pack.document(for: area) }
    }
  }

  @Test func aBlockThatChecksButDoesNotUnpackThrows() throws {
    let built = try Self.built()
    let area = Self.areas[0]
    let boxes = try OfflineRoadStore.boxes(area), groups = OfflineRoadStore.groups(area)
    let blocks = try built.pack.plan(boxes, groups: groups)
    #expect(blocks.count > 3)
    // The first, a middle and the last block the area reads, each in turn overwritten in a copy of the
    // pack whose directory is then given the hashes of the files as they are: every chunk checks, the
    // block is read as it now is, and it is not a block.
    for block in [blocks[0], blocks[blocks.count / 2], blocks[blocks.count - 1]] {
      let copy = try built.copy("garbled-\(block.offset)")
      let part = try #require(built.pack.partStarts.lastIndex { $0 <= block.offset })
      let url = copy.appending(path: HostedRoadPack.partName(part))
      var bytes = try Data(contentsOf: url)
      let within = block.offset - built.pack.partStarts[part]
      let garbage = Data(repeating: 0xFF, count: block.length)
      bytes.replaceSubrange(within..<(within + block.length), with: garbage)
      try bytes.write(to: url)
      try Self.rehash(copy)
      let pack = try HostedRoadPack.open(copy)
      #expect(pack.packID != built.pack.packID)
      #expect(try pack.plan(boxes, groups: groups) == blocks)
      #expect(try HostedRoadPack.Session(pack).blob(block) == garbage)
      // The blocks before it are read and unpacked first, and are not given as the answer.
      #expect(throws: OfflineRoadStore.Unavailable.io) { try pack.document(for: area) }
    }
  }

  /// A source that gives what a folder gives, less whatever `damage` takes away, and notes what it was asked for.
  final class Recording: HostedRoadPackSource, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [(String, Range<Int>)] = []
    let folder: HostedRoadPackFolder
    let damage: @Sendable (String, Data) -> Data
    init(_ folder: URL, damage: @escaping @Sendable (String, Data) -> Data = { $1 }) { self.folder = HostedRoadPackFolder(folder); self.damage = damage }
    var reads: [(String, Range<Int>)] { lock.withLock { asked } }
    func read(_ name: String, _ range: Range<Int>) throws -> Data {
      lock.withLock { asked.append((name, range)) }
      return damage(name, try folder.read(name, range))
    }
  }

  @Test func everyReadIsOfWholeChunksAndIsCheckedWhateverTheSource() throws {
    let built = try Self.built()
    let area = Self.areas[0]
    let directory = try Data(contentsOf: built.out.appending(path: HostedRoadPack.directoryName))
    let expected = try built.store.osmXML(for: area)
    // Through another source the answer is the same, and each read is one whole chunk of a file.
    let recording = Recording(built.out)
    #expect(try HostedRoadPack(directory: directory, source: recording).document(for: area) == expected)
    let reads = recording.reads, chunk = 1 << Self.chunkLog2
    #expect(reads.count > 8 && reads.contains { $0.0 == HostedRoadPack.indexName } && reads.contains { $0.0.hasPrefix("roads.blk.") })
    for (name, range) in reads {
      let size = try #require(try FileManager.default.attributesOfItem(atPath: built.out.appending(path: name).path)[.size] as? Int)
      #expect(range.lowerBound % chunk == 0 && range.upperBound == min(size, range.lowerBound + chunk), "\(name) \(range)")
    }
    // No chunk is fetched twice in one answer while it is the one in hand.
    #expect(zip(reads, reads.dropFirst()).allSatisfy { $0.0 != $1.0 || $0.1 != $1.1 })
    // A source that gives a byte too few, a byte too many, or other bytes of the right length.
    let damages: [@Sendable (String, Data) -> Data] = [
      { name, data in name.hasPrefix("roads.blk.") ? data.dropLast() : data },
      { name, data in name == HostedRoadPack.indexName ? data + Data([0]) : data },
      { name, data in name.hasPrefix("roads.blk.") ? Data(data.reversed()) : data },
      // One bit of a box in each chunk of the index: the same length, and every entry still an entry.
      { name, data in
        guard name == HostedRoadPack.indexName, data.count > 3 else { return data }
        var changed = data
        changed[changed.startIndex + 3] ^= 0x40
        return changed
      },
      { _, _ in Data() }
    ]
    for damage in damages {
      let pack = try HostedRoadPack(directory: directory, source: Recording(built.out, damage: damage))
      #expect(throws: OfflineRoadStore.Unavailable.io) { try pack.document(for: area) }
    }
  }
}
