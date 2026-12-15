import CSQLite
import CryptoKit
import Foundation
import Testing

@testable import JourneyCore

/// The hosted place pack: a synthetic place store (built as in `OfflinePlaceStoreTests`) laid out as pack
/// files with small parts and small chunks, and asked the same questions as the store. No network, no
/// real map: every name and position here is made up.
@Suite(.serialized)
struct HostedPlacePackTests {
  typealias Places = OfflinePlaceStoreTests
  typealias Seeded = HostedRoadPackTests.Seeded

  // MARK: Synthetic places

  static func ring(_ s: Double, _ w: Double, _ n: Double, _ e: Double) -> [(Double, Double)] { [(s, w), (s, e), (n, e), (n, w), (s, w)] }
  /// A longitude past the last meridian, brought back onto the globe.
  static func wrapped(_ longitude: Double) -> Double { longitude > 180 ? longitude - 360 : longitude < -180 ? longitude + 360 : longitude }

  /// The corners the made-up places lie around, each where four cells meet: in the north-east, at 0°, 0°,
  /// and on the last meridian.
  static let corners: [(Double, Double)] = [(10, 20), (0, 0), (-17, 180)]

  /// Names in the three ways a row keeps them, by turn: local only; local and another Korean name; a
  /// Korean name that is the local name and another English one; an English name that is the local
  /// name; and no local name at all.
  static func names(_ index: Int, _ word: String) -> [String: String] {
    let local = "\(word) \(index) alpha"
    switch index % 5 {
    case 0: return ["name": local]
    case 1: return ["name": local, "name:ko": "장소 \(index) \(word)"]
    case 2: return ["name": local, "name:ko": local, "name:en": "\(word) \(index) beta"]
    case 3: return ["name": local, "name:en": local]
    default: return ["name:en": "\(word) \(index) gamma"]
    }
  }

  /// Several hundred places and airports of every kind around each corner, and the odd ones a pack must
  /// file with care: rows wider than a cell's margin, one across the last meridian, rows on a cell's
  /// very edge and at the ends of the grid, and a cell that holds only little-known sights.
  static func world(perCorner: Int = 300) -> [String] {
    var random = Seeded(state: 20_261_214)
    var features: [String] = []
    var id: Int64 = 0
    func next() -> Int64 { id += 1; return id }
    let settlements = ["city", "town", "village", "hamlet", "suburb", "quarter", "neighbourhood", "locality", "borough"]
    for corner in corners {
      for index in 0..<perCorner {
        let lat = corner.0 + Double.random(in: -0.06...0.06, using: &random), lon = wrapped(corner.1 + Double.random(in: -0.06...0.06, using: &random))
        func tags(_ word: String, _ more: [String: String]) -> [String: String] { names(index, word).merging(more) { $1 } }
        func area(_ size: Double) -> [[(Double, Double)]] { [ring(lat, lon, lat + size, wrapped(lon + size))] }
        // A shape is kept clear of the last meridian here; the one that lies across it is added below.
        let clear = abs(lon) < 179.9
        switch index % 10 {
        case 0, 1:
          var more = ["place": settlements[(index / 10) % settlements.count]]
          if index % 20 == 0 { more["population"] = String(1_000 + index * 37) }
          features.append(Places.feature("node", next(), tags("Area", more), point: (lat, lon)))
        case 2:
          let more = ["tourism": "museum", "wikidata": "Q\(1_000 + index)"]
          features.append(clear ? Places.feature("way", next(), tags("Museum", more), rings: area(0.0006))
                                : Places.feature("node", next(), tags("Museum", more), point: (lat, lon)))
        case 3: features.append(Places.feature("node", next(), tags("Sight", ["tourism": "attraction"]), point: (lat, lon)))
        case 4: features.append(Places.feature("node", next(), tags("Stone", ["historic": "memorial"]), point: (lat, lon)))
        case 5: features.append(Places.feature("node", next(), tags("Peak", ["natural": "peak"]), point: (lat, lon)))
        case 6:
          let size = 0.0008 + Double(index % 7) * 0.0005
          features.append(clear ? Places.feature("way", next(), tags("Park", ["leisure": "park"]), rings: area(size))
                                : Places.feature("node", next(), tags("Park", ["leisure": "park"]), point: (lat, lon)))
        case 7:
          if index % 20 == 7 { features.append(Places.feature("node", next(), tags("Square", ["place": "square"]), point: (lat, lon))) }
          else if clear { features.append(Places.feature("way", next(), tags("Garden", ["leisure": "garden"]), rings: area(0.0004))) }
          else { features.append(Places.feature("node", next(), tags("Garden", ["leisure": "garden"]), point: (lat, lon))) }
        case 8:
          // An id that is not "Q" and a number is kept as it is written.
          let wikidata = index % 30 == 8 ? "Q\(index);Q7" : index % 30 == 18 ? "Q00\(index)" : "Q\(5_000 + index)"
          if index % 20 == 8 { features.append(Places.feature("node", next(), tags("Isle", ["place": "island"]), point: (lat, lon))) }
          else { features.append(Places.feature("node", next(), tags("View", ["tourism": "viewpoint", "wikidata": wikidata]), point: (lat, lon))) }
        default:
          if index % 30 == 9 {
            var more = ["aeroway": "aerodrome", "icao": "Z\(String(format: "%03d", index % 1000))"]
            if index % 60 == 9 { more["iata"] = "A\(String(format: "%02d", index % 100))"; more["aerodrome:type"] = "international" }
            features.append(clear ? Places.feature("way", next(), tags("Airfield", more), rings: area(0.01))
                                  : Places.feature("node", next(), tags("Airfield", more), point: (lat, lon)))
          } else {
            features.append(Places.feature("node", next(), tags("Chapel", ["building": "church", "wikidata": "Q\(9_000 + index)"]), point: (lat, lon)))
          }
        }
      }
    }
    // Wider or taller than a cell's margin: a park, a city mapped as its outline, an old region over
    // several cells, a tall narrow garden, and an airfield.
    features.append(Places.feature("way", next(), ["leisure": "park", "name": "Wide Park", "name:ko": "넓은 공원"], rings: [ring(9.96, 19.955, 10.04, 20.045)]))
    features.append(Places.feature("relation", next(), ["place": "city", "name": "Outline City", "name:en": "Outline City"], rings: [ring(9.97, 19.93, 10.03, 20.0)]))
    features.append(Places.feature("relation", next(), ["historic": "yes", "name": "Old Region", "wikidata": "Q77"], rings: [ring(9.8, 19.7, 10.1, 20.1)]))
    features.append(Places.feature("way", next(), ["leisure": "garden", "name": "Tall Garden"], rings: [ring(-0.03, 0.001, 0.03, 0.002)]))
    features.append(Places.feature("way", next(), ["aeroway": "aerodrome", "iata": "AAB", "name": "Wide Airfield", "name:ko": "넓은 비행장"], rings: [ring(9.99, 19.96, 10.02, 20.03)]))
    features.append(Places.feature("node", next(), ["aeroway": "aerodrome", "icao": "ZZZZ"], point: (0.01, -0.01)))
    // Across the last meridian: its box is as wide as the world.
    features.append(Places.feature("way", next(), ["place": "island", "name": "Meridian Isle", "name:en": "Meridian Isle", "wikidata": "Q88"],
      rings: [[(-17.01, 179.99), (-17.01, -179.99), (-16.99, -179.99), (-16.99, 179.99), (-17.01, 179.99)]]))
    // On the very edge of a cell, a hair south-west of 0°, 0°, and at the ends of the grid.
    features.append(Places.feature("node", next(), ["place": "town", "name": "Corner Town"], point: (10, 20)))
    features.append(Places.feature("node", next(), ["place": "town", "name": "Zero Town"], point: (0, 0)))
    features.append(Places.feature("node", next(), ["place": "village", "name": "Hair Village"], point: (-0.0000001, -0.0000001)))
    features.append(Places.feature("node", next(), ["place": "hamlet", "name": "Last Hamlet"], point: (-17, 180)))
    features.append(Places.feature("node", next(), ["place": "hamlet", "name": "First Hamlet"], point: (-17, -180)))
    features.append(Places.feature("node", next(), ["place": "locality", "name": "Top Corner"], point: (90, 180)))
    features.append(Places.feature("node", next(), ["place": "locality", "name": "Bottom Corner"], point: (-90, -180)))
    // A cell with nothing but little-known sights, far from the rest.
    for index in 0..<12 {
      features.append(Places.feature("node", next(), ["natural": "peak", "name": "Far Peak \(index)"], point: (-30.5 + Double(index) * 0.01, -40.5)))
    }
    return features
  }

  /// Outlines of the area stage in each of the three widths an area is filed by: a reserve within a
  /// cell's margin, a county and a protected area a few tenths of a degree across, and a state over
  /// several cells; most of them where no settlement reaches, so they name the spots there.
  static func worldAreas() -> [String] {
    [
      Places.feature("way", 90_001, ["leisure": "nature_reserve", "name": "Corner Reserve", "name:ko": "모퉁이 보호구역"], rings: [ring(9.99, 19.99, 10.0, 20.0)]),
      Places.feature("relation", 90_002, ["boundary": "administrative", "admin_level": "6", "name": "Corner County"], rings: [ring(9.9, 19.9, 10.1, 20.1)]),
      Places.feature("relation", 90_003, ["boundary": "administrative", "admin_level": "4", "name": "Corner State", "name:en": "Corner State"], rings: [ring(9, 19, 11, 21)]),
      Places.feature("relation", 90_004, ["place": "island", "name": "Zero Isle"], rings: [ring(0.01, 0.01, 0.02, 0.02)]),
      Places.feature("relation", 90_005, ["boundary": "administrative", "admin_level": "5", "name": "Far County", "name:ko": "먼 군"], rings: [ring(-31, -41, -30, -40)]),
      Places.feature("relation", 90_006, ["boundary": "national_park", "name": "Far Park", "wikidata": "Q90"], rings: [ring(-30.5, -40.6, -30.4, -40.4)]),
      Places.feature("relation", 90_007, ["boundary": "administrative", "admin_level": "8", "name": "Far Town Line"], rings: [ring(-30.5, -40.52, -30.48, -40.5)]),
    ]
  }

  // MARK: A store and its pack

  struct Built {
    let folder: URL
    let store: OfflinePlaceStore
    let out: URL
    let pack: HostedPlacePack
    let report: HostedPlacePack.ExportReport
    func clean() { try? FileManager.default.removeItem(at: folder) }
    /// The pack as a place store.
    var hosted: OfflinePlaceStore { OfflinePlaceStore(pack: pack, at: out) }
  }

  static let chunkLog2 = 8

  /// The places as a store and as a pack with parts of 16 KiB and chunks of 256 bytes.
  static func built(_ features: [String] = world(), areas: [String] = worldAreas(), transit: String = "", samples: Int = 40) throws -> Built {
    let folder = try Places.folder()
    let (store, _) = try Places.build(transit: transit, places: features, areas: areas, in: folder)
    var options = HostedPlacePack.ExportOptions()
    options.partBytes = 16 << 10; options.chunkLog2 = chunkLog2; options.samples = samples
    let out = folder.appending(path: "pack")
    let report = try HostedPlacePack.export(store: store.url, to: out, options: options)
    return Built(folder: folder, store: store, out: out, pack: try HostedPlacePack.open(out), report: report)
  }

  static func e7(_ south: Double, _ west: Double, _ north: Double, _ east: Double) -> E7Box { HostedRoadPackTests.e7(south, west, north, east) }

  /// A byte source that reads a pack's folder, notes every read, and does not have the chunks `missing`
  /// names: what a Mac that kept only some chunks of a pack has.
  final class Kept: HostedRoadPackSource, @unchecked Sendable {
    let folder: HostedRoadPackFolder
    private let lock = NSLock()
    private var missing: (String, Range<Int>) -> Bool
    private var noted: [(name: String, range: Range<Int>)] = []
    init(_ folder: URL, missing: @escaping (String, Range<Int>) -> Bool = { _, _ in false }) { self.folder = HostedRoadPackFolder(folder); self.missing = missing }
    var reads: [(name: String, range: Range<Int>)] { lock.withLock { noted } }
    func read(_ name: String, _ range: Range<Int>) throws -> Data {
      let gone = lock.withLock { noted.append((name, range)); return missing(name, range) }
      if gone { throw OfflineRoadStore.Unavailable.missing }
      return try folder.read(name, range)
    }
  }

  /// The error a place question threw, when it was the place store's own.
  static func unavailable(_ body: () throws -> Void) -> OfflinePlaceStore.Unavailable? {
    do { try body(); return nil } catch let error as OfflinePlaceStore.Unavailable { return error } catch { return nil }
  }

  // MARK: The same answers

  /// Every question the app asks of places and airports, asked of both at `count` spots around each
  /// corner and at the corners themselves: the answers are the same values. Search and sign candidates
  /// come in the order their rows were read, which a store file does not promise, so those two are
  /// compared as sets.
  static func expectSameAnswers(_ store: OfflinePlaceStore, _ hosted: OfflinePlaceStore, count: Int = 60, seed: UInt64 = 99) throws {
    let fromStore = try store.reader(), fromPack = try hosted.reader()
    var random = Seeded(state: seed)
    var points: [E7Point] = []
    for corner in corners + [(-30.45, -40.5)] {
      points.append(E7Point(latitude: corner.0, longitude: corner.1))
      points.append(E7Point(latitude: corner.0, longitude: -corner.1))
      for _ in 0..<count {
        points.append(E7Point(latitude: corner.0 + Double.random(in: -0.08...0.08, using: &random),
                              longitude: wrapped(corner.1 + Double.random(in: -0.08...0.08, using: &random))))
      }
    }
    points += [E7Point(latitude: 90, longitude: 180), E7Point(latitude: -90, longitude: -180), E7Point(latitude: 45, longitude: 90)]
    let words = ["alpha", "Museum", "장소", "Park 1", "Wide", "AAB", "gamma", "Zero", "nothing at all"]
    func sorted(_ candidates: [PlaceSearchCandidate]) -> [PlaceSearchCandidate] { candidates.sorted { $0.id < $1.id } }
    func sorted(_ candidates: [SignPlaceCandidate]) -> [SignPlaceCandidate] {
      candidates.filter { $0.kind != .station }.sorted { $0.key != $1.key ? $0.key < $1.key : $0.kind.rawValue < $1.kind.rawValue }
    }
    var named = 0, byArea = 0, landmarks = 0, airports = 0, matches = 0, keys = 0
    for (index, point) in points.enumerated() {
      let coordinate = try #require(point.coordinate)
      let name = try fromStore.placeName(at: coordinate)
      #expect(try fromPack.placeName(at: coordinate) == name, "name at \(point)")
      if name != nil { named += 1 }
      if let name, name.placeClass.isBoundedArea || [.island, .islet].contains(name.placeClass) { byArea += 1 }
      let metres = [150.0, 1_000, 6_000, 30_000][index % 4]
      let box = OfflinePlaceGeometry.box(around: point, metres: metres)
      for (rank, squares) in [(15, true), (15, false), (0, false), (30, true), (60, false)] {
        let found = try fromStore.landmarks(in: box, minRank: rank, squares: squares)
        #expect(try fromPack.landmarks(in: box, minRank: rank, squares: squares) == found, "landmarks \(rank) \(squares) in \(box)")
        if rank == 15, squares {
          landmarks += found.count
          let kept = found.map(RecallLandmarkCandidate.init)
          let at = Dictionary(kept.map { ($0.key, $0.point) }, uniquingKeysWith: { first, _ in first })
          #expect(try fromPack.names(of: kept.map(\.key), at: at) == fromStore.names(of: kept.map(\.key)), "names by key in \(box)")
          keys += kept.count
        }
      }
      let wide = OfflinePlaceGeometry.box(around: point, metres: 50_000)
      let fields = try fromStore.airports(in: wide)
      #expect(try fromPack.airports(in: wide) == fields, "airports in \(wide)")
      airports += fields.count
      let word = words[index % words.count]
      let found = try fromStore.places(named: word, near: coordinate, radius: metres * 2, limit: 12)
      #expect(try fromPack.places(named: word, near: coordinate, radius: metres * 2, limit: 12) == found, "\(word) near \(point)")
      matches += found.count
      let query = PlaceSearchText.Folded(word)
      #expect(sorted(try fromPack.searchCandidates(in: box, matching: query)) == sorted(try fromStore.searchCandidates(in: box, matching: query)), "search \(word) in \(box)")
      #expect(sorted(try fromPack.signCandidates(in: box)) == sorted(try fromStore.signCandidates(in: box)), "signs in \(box)")
    }
    // Boxes over a great many cells, and one given the wrong way round, are asked of every entry.
    for box in [E7Box.world, e7(-20, -180, 12, 180), e7(9, 19, 11, 21), e7(10.02, 20.02, 9.98, 19.98)] {
      #expect(try fromPack.landmarks(in: box, minRank: 0, squares: true) == fromStore.landmarks(in: box, minRank: 0, squares: true))
      #expect(try fromPack.airports(in: box) == fromStore.airports(in: box))
      #expect(sorted(try fromPack.signCandidates(in: box)) == sorted(try fromStore.signCandidates(in: box)))
    }
    // The comparison is of something: every kind of answer was found many times.
    #expect(named > points.count / 2 && byArea > 10 && landmarks > 100 && airports > 100 && matches > 50 && keys > 100)
  }

  @Test func thePackAnswersEveryPlaceQuestionAsItsStoreDoes() throws {
    let built = try Self.built(); defer { built.clean() }
    #expect(built.report.packID == built.pack.packID && built.report.parts > 1)
    #expect(built.report.spotsCompared == 40 && built.report.answersCompared >= 40 * 2 * 6)
    #expect(built.report.rowsCompared == built.report.groups.reduce(0) { $0 + $1.rows })
    let hosted = built.hosted
    #expect(hosted.buildID == built.store.buildID && hosted.osmBase == built.store.osmBase && hosted.coverage == built.store.coverage)
    #expect(!hosted.holdsTransit && built.store.holdsTransit)
    try Self.expectSameAnswers(built.store, hosted)
    // One reader for every question, and readers asked from many threads, answer alike.
    let reader = try hosted.reader()
    var points: [GeoCoordinate] = []
    for index in 0..<400 { points.append(try GeoCoordinate(latitude: 9.95 + Double(index % 20) * 0.005, longitude: 19.95 + Double(index / 20) * 0.005)) }
    let inTurn = try points.map { try reader.placeName(at: $0) }
    #expect(try ParallelWork.orderedMap(points, width: 8, observesTask: false) { try hosted.reader().placeName(at: $0) } == inTurn)
    #expect(try OfflinePlaceStoreInUse.askEach(points, of: hosted, covering: { _ in [] }) { reader, point in try reader.placeName(at: point) } == inTurn.map { Optional($0) })
  }

  @Test func chunksAndPartsOfAnySizeGiveTheSameAnswers() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Places.build(places: Self.world(perCorner: 120), areas: Self.worldAreas(), in: folder)
    var ids = Set<String>()
    for (log2, partBytes) in [(4, 1 << 12), (10, 1 << 30), (16, Int(Int32.max))] {
      var options = HostedPlacePack.ExportOptions()
      options.chunkLog2 = log2; options.partBytes = partBytes; options.samples = 8
      let out = folder.appending(path: "pack-\(log2)")
      let report = try HostedPlacePack.export(store: store.url, to: out, options: options)
      ids.insert(report.packID)
      try Self.expectSameAnswers(store, try OfflinePlaceStore.open(pack: out, expecting: report.packID), count: 12, seed: UInt64(log2))
    }
    // A pack names its own chunk size, so each layout is a pack of its own.
    #expect(ids.count == 3)
  }

  @Test func theSameStoreGivesTheSamePackByteForByte() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Places.build(places: Self.world(perCorner: 80), in: folder)
    var options = HostedPlacePack.ExportOptions()
    options.partBytes = 8 << 10; options.chunkLog2 = Self.chunkLog2; options.samples = 4
    let first = folder.appending(path: "first"), second = folder.appending(path: "second")
    let a = try HostedPlacePack.export(store: store.url, to: first, options: options)
    // Other samples compared, and a folder left by a run that stopped: the files are the same.
    options.samples = 9
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: second.path + ".part"), withIntermediateDirectories: true)
    try Data("left".utf8).write(to: URL(fileURLWithPath: second.path + ".part").appending(path: "places.blk.003"))
    let b = try HostedPlacePack.export(store: store.url, to: second, options: options)
    #expect(a.packID == b.packID && a.packID.count == 64)
    let names = try FileManager.default.contentsOfDirectory(atPath: first.path).sorted()
    #expect(names == (try FileManager.default.contentsOfDirectory(atPath: second.path).sorted()))
    #expect(names.contains("places.dir") && names.contains("names.ko.dir") && names.contains("names.en.blk") && names.contains("places.blk.001"))
    for name in names { #expect(try Data(contentsOf: first.appending(path: name)) == Data(contentsOf: second.appending(path: name)), "\(name)") }
    #expect(a.packID == FileDigest.sha256(try Data(contentsOf: first.appending(path: "places.dir"))))
    #expect(!FileManager.default.fileExists(atPath: second.path + ".part"))
  }

  // MARK: Layout

  @Test func rowsAreFiledByKindRankAndWidthAndTheRestComesLast() throws {
    let built = try Self.built(); defer { built.clean() }
    let pack = built.pack, entries = pack.entries
    // Every group but the rest by cell and then group, and after them all the rest by cell; offsets run on.
    let firstRest = try #require(entries.firstIndex { $0.group == .rest })
    #expect(entries[firstRest...].allSatisfy { $0.group == .rest } && entries[..<firstRest].allSatisfy { $0.group != .rest })
    for part in [entries[..<firstRest], entries[firstRest...]] {
      let keys = part.map { (HostedRoadPack.cellOrder(lat: $0.lat, lon: $0.lon), $0.group.rawValue) }
      #expect(zip(keys, keys.dropFirst()).allSatisfy { $0 < $1 })
    }
    var next = 0
    for entry in entries { #expect(entry.offset == next); next += entry.length }
    #expect(next == pack.partSizes.reduce(0, +) && pack.partSizes.allSatisfy { $0 <= 16 << 10 })
    #expect(Set(entries.map(\.group)) == Set(HostedPlacePack.Group.allCases))

    // Each row is under the cell of the middle of its box, in the group its class, rank and width give,
    // and inside its entry's box; rows of one block are in key order.
    let rows = HostedPlacePack.Rows(pack)
    var wide: [String] = [], seen = 0
    for (index, entry) in entries.enumerated() where entry.group != .airport {
      let read = try rows.loadPlaces(index)
      #expect(zip(read, read.dropFirst()).allSatisfy { $0.key <= $1.key })
      for row in read {
        let box = OfflineRoadBounds(minLat: Int32(row.box.south), maxLat: Int32(row.box.north), minLon: Int32(row.box.west), maxLon: Int32(row.box.east))
        #expect(HostedRoadPack.cell(of: box) == (entry.lat, entry.lon))
        #expect(HostedPlacePack.group(placeClass: row.placeClass, rank: row.rank, box: box) == entry.group)
        #expect(entry.box.minLat <= box.minLat && entry.box.maxLat >= box.maxLat && entry.box.minLon <= box.minLon && entry.box.maxLon >= box.maxLon)
        if entry.group == .wide { wide.append(row.names.name ?? "") } else if !HostedPlacePack.Group.areas.contains(entry.group) { #expect(!box.exceeds(500_000)) }
        if entry.group == .landmark { #expect([10, 40, 41].contains(row.placeClass) || (row.placeClass >= 20 && row.rank >= 15)) }
        if entry.group == .settlement { #expect((1...9).contains(row.placeClass)) }
        if HostedPlacePack.Group.areas.contains(entry.group) { #expect((11...19).contains(row.placeClass)) }
        if entry.group == .area { #expect(!box.exceeds(500_000)) }
        if entry.group == .areaWide { #expect(box.exceeds(500_000) && !box.exceeds(5_000_000)) }
        if entry.group == .areaVast { #expect(box.exceeds(5_000_000)) }
        seen += 1
      }
    }
    #expect(wide.sorted() == ["Old Region", "Outline City", "Tall Garden", "Wide Park"])
    #expect(seen == Int(Places.query(built.store.url, "SELECT count(*) FROM place")[0][0]))
    // The island across the last meridian is filed once, under the cell of the middle of its box.
    let isle = try #require(entries.first { $0.group == .areaVast && $0.box.minLon < -1_799_000_000 && $0.box.maxLon > 1_799_000_000 })
    #expect(isle.lon == -1 || isle.lon == 0)
    // No block of the other groups reaches more than half the margin past its cell.
    for entry in entries where entry.group == .settlement || entry.group == .landmark || entry.group == .rest {
      let south = Int64(entry.lat) * 10_000_000, west = Int64(entry.lon) * 10_000_000
      #expect(Int64(entry.box.minLat) >= south - 250_000 && Int64(entry.box.maxLat) <= south + 10_250_000)
      #expect(Int64(entry.box.minLon) >= west - 250_000 && Int64(entry.box.maxLon) <= west + 10_250_000)
    }

    // The header, read by hand, and the first chunk's hash.
    let directory = try Data(contentsOf: built.out.appending(path: "places.dir"))
    #expect(Array(directory.prefix(8)) == Array("JRNYPPK1".utf8) && HostedRoadPackTests.le(directory, 8, as: UInt32.self) == 2)
    let idLength = Int(HostedRoadPackTests.le(directory, 12, as: UInt16.self))
    #expect(String(decoding: directory[14..<(14 + idLength)], as: UTF8.self) == built.store.buildID)
    let firstChunk = try Data(contentsOf: built.out.appending(path: "places.blk.000")).prefix(1 << Self.chunkLog2)
    #expect(Array(SHA256.hash(data: firstChunk).prefix(16)) == Array(pack.hashes.prefix(16)))
    #expect(directory.count == pack.directoryBytes && directory.suffix(pack.hashes.count) == Data(pack.hashes))

    // Names: only the rows that have one in the language, and a name that is the local name as a mark.
    let stored = Places.query(built.store.url, "SELECT (SELECT count(*) FROM place WHERE name_ko IS NOT NULL) + (SELECT count(*) FROM airport WHERE name_ko IS NOT NULL), (SELECT count(*) FROM place WHERE name_ko = name) + (SELECT count(*) FROM airport WHERE name_ko = name), (SELECT count(*) FROM place WHERE name_en IS NOT NULL) + (SELECT count(*) FROM airport WHERE name_en IS NOT NULL), (SELECT count(*) FROM place WHERE name_en = name) + (SELECT count(*) FROM airport WHERE name_en = name)")[0].compactMap(Int.init)
    let ko = try #require(built.report.languages.first { $0.code == "ko" }), en = try #require(built.report.languages.first { $0.code == "en" })
    #expect([ko.names, ko.same, en.names, en.same] == stored && ko.same > 50 && en.same > 50 && ko.names > ko.same && en.names > en.same)
    #expect(pack.listedLanguages == ["en", "ko"] && pack.languages == ["en", "ko"])
  }

  /// A question's kinds, the condition the store file is asked with, and the groups a pack reads for
  /// them say the same thing for every class and rank.
  @Test func everyKindAQuestionTakesIsInAGroupItReadsAndInTheStoresCondition() throws {
    var db: OpaquePointer?
    #expect(sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
    defer { sqlite3_close(db) }
    #expect(sqlite3_exec(db, "CREATE TABLE b(class INTEGER, rank INTEGER); WITH RECURSIVE c(x) AS (SELECT -1 UNION ALL SELECT x + 1 FROM c WHERE x < 99), r(y) AS (SELECT 0 UNION ALL SELECT y + 1 FROM r WHERE y < 100) INSERT INTO b SELECT x, y FROM c, r", nil, nil, nil) == SQLITE_OK)
    func selected(_ condition: String?) -> Set<[Int]> {
      var statement: OpaquePointer?
      sqlite3_prepare_v2(db, "SELECT class, rank FROM b\(condition.map { " WHERE \($0)" } ?? "")", -1, &statement, nil)
      defer { sqlite3_finalize(statement) }
      var rows = Set<[Int]>()
      while sqlite3_step(statement) == SQLITE_ROW { rows.insert([Int(sqlite3_column_int64(statement, 0)), Int(sqlite3_column_int64(statement, 1))]) }
      return rows
    }
    let narrow = OfflineRoadBounds(lat: 0, lon: 0)
    var all: [OfflinePlaceKinds] = [.all, .settlements, OfflinePlaceKinds(), OfflinePlaceKinds(squares: 0, open: 0, landmarks: 30),
                                    OfflinePlaceKinds(settlements: true, islands: true, open: 0, landmarks: 0), OfflinePlaceKinds(islands: true),
                                    OfflinePlaceKinds(areas: true), OfflinePlaceKinds(islands: true, areas: true),
                                    OfflinePlaceKinds(squares: 20), OfflinePlaceKinds(open: 5), OfflinePlaceKinds(landmarks: 14), OfflinePlaceKinds(open: 40, landmarks: 15)]
    for rank in [0, 1, 14, 15, 16, 30, 100] { for squares in [true, false] { all.append(.landmarks(minRank: rank, squares: squares)) } }
    for kinds in all {
      var taken = Set<[Int]>()
      let groups = HostedPlacePack.groups(for: kinds)
      for placeClass in -1..<100 {
        for rank in 0...100 where kinds.takes(placeClass: placeClass, rank: rank) {
          taken.insert([placeClass, rank])
          #expect(groups.contains(HostedPlacePack.group(placeClass: placeClass, rank: rank, box: narrow)), "\(kinds) \(placeClass) \(rank)")
        }
      }
      #expect(selected(kinds.sql) == taken, "\(kinds)")
      #expect(groups.contains(.wide))
    }
    // What names a spot and what finds landmarks to visit never read the rest.
    #expect(!HostedPlacePack.groups(for: OfflinePlaceKinds(squares: 0, open: 0, landmarks: 30)).contains(.rest))
    #expect(!HostedPlacePack.groups(for: .settlements).contains(.rest) && !HostedPlacePack.groups(for: .landmarks(minRank: 15, squares: true)).contains(.rest))
    #expect(HostedPlacePack.groups(for: .landmarks(minRank: 14, squares: false)).contains(.rest) && HostedPlacePack.groups(for: .all).count == 7)
    // Naming a spot reads the areas, never the rest; a question for every place never reads the bounded areas' classes.
    #expect(HostedPlacePack.groups(for: OfflinePlaceStore.Reader.areaKinds).isSuperset(of: HostedPlacePack.Group.areas))
    #expect(!HostedPlacePack.groups(for: OfflinePlaceStore.Reader.areaKinds).contains(.rest))
    #expect(!OfflinePlaceKinds.all.takes(placeClass: OfflinePlaceClass.adminArea.rawValue, rank: 50))
    // An area is filed by how far its box reaches, whatever its width.
    #expect(HostedPlacePack.group(placeClass: 15, rank: 0, box: OfflineRoadBounds(minLat: 0, maxLat: 500_001, minLon: 0, maxLon: 1)) == .areaWide)
    #expect(HostedPlacePack.group(placeClass: 13, rank: 0, box: OfflineRoadBounds(minLat: 0, maxLat: 5_000_001, minLon: 0, maxLon: 1)) == .areaVast)
    // A wide box is the wide group whatever the row is.
    #expect(HostedPlacePack.group(placeClass: 1, rank: 0, box: OfflineRoadBounds(minLat: 0, maxLat: 500_001, minLon: 0, maxLon: 1)) == .wide)
    #expect(HostedPlacePack.group(placeClass: 1, rank: 0, box: OfflineRoadBounds(minLat: 0, maxLat: 500_000, minLon: 0, maxLon: 500_000)) == .settlement)
  }

  @Test func aNameThatIsTheLocalNameIsStillThatLanguagesName() throws {
    let features = [
      Places.feature("node", 1, ["place": "town", "name": "Sametown", "name:ko": "Sametown", "name:en": "Othertown"], point: (10.001, 20.001)),
      Places.feature("node", 2, ["place": "suburb", "name": "Northside", "name:en": "Northside"], point: (10.002, 20.001)),
      Places.feature("node", 3, ["place": "suburb", "name:ko": "남쪽"], point: (9.98, 20.001)),
    ]
    let built = try Self.built(features, samples: 3); defer { built.clean() }
    let spot = try GeoCoordinate(latitude: 10.002, longitude: 20.0012)
    let name = try #require(try built.store.placeName(at: spot))
    // Korean first: the town's Korean name is its local name, not its English one.
    #expect(name.settlementNames == OfflineNames(name: "Sametown", ko: "Sametown", en: "Othertown") && name.settlement == "Sametown")
    #expect(name.names == OfflineNames(name: "Northside", ko: nil, en: "Northside"))
    #expect(try built.hosted.placeName(at: spot) == name)
    let south = try GeoCoordinate(latitude: 9.9801, longitude: 20.001)
    #expect(try built.hosted.placeName(at: south)?.names == OfflineNames(name: nil, ko: "남쪽", en: nil))
    #expect(try built.hosted.placeName(at: south) == built.store.placeName(at: south))
    // Opened with one language, the pack gives that one and reads nothing of the other.
    let source = Kept(built.out)
    let english = OfflinePlaceStore(pack: try HostedPlacePack.open(built.out, languages: ["en"]).reading(from: source), at: built.out)
    #expect(try english.placeName(at: spot)?.settlementNames == OfflineNames(name: "Sametown", ko: nil, en: "Othertown"))
    #expect(try english.placeName(at: spot)?.settlement == "Othertown")
    #expect(source.reads.allSatisfy { $0.name != "names.ko.blk" } && source.reads.contains { $0.name == "names.en.blk" })
    // A language the pack does not have is none; its own stay listed.
    let none = try HostedPlacePack.open(built.out, languages: ["fr"])
    #expect(none.languages.isEmpty && none.listedLanguages == ["en", "ko"])
    #expect(try OfflinePlaceStore(pack: none, at: built.out).placeName(at: spot)?.names == OfflineNames(name: "Northside"))
  }

  @Test func ofTwoTownsEquallyNearTheOneWithTheLowerKeyIsTheSettlement() throws {
    // The two towns lie the same distance east and west of the spot, in two cells, so neither source
    // reads them in key order both times: which is read first does not matter.
    for (east, west) in [(Int64(5), Int64(9)), (9, 5)] {
      let features = [
        Places.feature("node", east, ["place": "town", "name": "Town \(east)"], point: (0, 0.01)),
        Places.feature("node", west, ["place": "town", "name": "Town \(west)"], point: (0, -0.01)),
      ]
      let built = try Self.built(features, samples: 2); defer { built.clean() }
      let spot = try GeoCoordinate(latitude: 0, longitude: 0)
      let name = try #require(try built.store.placeName(at: spot))
      #expect(name.settlement == "Town 5" && name.name == "Town 5")
      #expect(try built.hosted.placeName(at: spot) == name)
    }
  }

  // MARK: Stops and lines

  @Test func aPackHoldsNoStopsOrLinesAndSaysSoWithoutAnsweringNone() throws {
    let built = try Self.built(Self.world(perCorner: 60), transit: Places.subway, samples: 4); defer { built.clean() }
    let hosted = built.hosted, reader = try hosted.reader(), fromStore = try built.store.reader()
    let spot = Places.coordinate(0, 10)
    #expect(try !reader.holdsTransit && fromStore.holdsTransit && !fromStore.stops(near: spot, radius: 500, modes: .all).isEmpty)
    #expect(throws: OfflinePlaceStore.Lookup.notHeld) { try reader.stops(near: spot, radius: 500, modes: .all) }
    #expect(throws: OfflinePlaceStore.Lookup.notHeld) { try reader.line(100) }
    #expect(throws: OfflinePlaceStore.Lookup.notHeld) { try reader.lines(onWays: [10], modes: .rail) }
    #expect(throws: OfflinePlaceStore.Lookup.notHeld) { try reader.stop(1) }
    #expect(throws: OfflinePlaceStore.Lookup.notHeld) { try reader.searchCandidate(PlaceSearchIndex.ref(.place, 1)) }
    // Not an answer, and the pack stays in use for what it does hold.
    let inUse = OfflinePlaceStoreInUse(hosted)
    #expect(try inUse.ask { try $0.stops(near: spot, radius: 500, modes: .all) } == nil && inUse.current != nil)
    #expect(try inUse.ask { try $0.placeName(at: spot) } == built.store.placeName(at: spot))
    // Search and sign candidates are the store's without its stations.
    let box = OfflinePlaceGeometry.box(around: Places.point(0, 10), metres: 8_000), query = PlaceSearchText.Folded("b")
    let stations = try fromStore.searchCandidates(in: box, matching: query).filter { $0.kind == .station }
    #expect(!stations.isEmpty)
    #expect(try reader.searchCandidates(in: box, matching: query).sorted { $0.id < $1.id }
      == fromStore.searchCandidates(in: box, matching: query).filter { $0.kind != .station }.sorted { $0.id < $1.id })
    #expect(try fromStore.signCandidates(in: box).contains { $0.kind == .station } && !(try reader.signCandidates(in: box)).contains { $0.kind == .station })
    // A key given without its point cannot be looked for in a pack; the store file needs none.
    let landmark = try #require(try fromStore.landmarks(in: box, minRank: 15, squares: true).first)
    #expect(throws: OfflinePlaceStore.Lookup.notHeld) { try reader.names(of: [landmark.key]) }
    #expect(try reader.names(of: [landmark.key], at: [landmark.key: landmark.point]) == [landmark.key: landmark.names])
    #expect(try fromStore.names(of: [landmark.key], at: [:]) == [landmark.key: landmark.names])
    // A key that is not at its point is left out, as a key the store does not have.
    #expect(try reader.names(of: [landmark.key, 3], at: [landmark.key: landmark.point, 3: landmark.point]) == [landmark.key: landmark.names])
  }

  // MARK: Chunks that are not here

  @Test func aChunkThatIsNotKeptThrowsAndIsNeverReadAsNothingThere() throws {
    let built = try Self.built(); defer { built.clean() }
    let spot = try GeoCoordinate(latitude: 10.01, longitude: 20.01), far = try GeoCoordinate(latitude: 45, longitude: 90)
    let near = OfflinePlaceGeometry.box(around: E7Point(latitude: 10.01, longitude: 20.01), metres: 2_000)
    #expect(try built.store.placeName(at: spot) != nil && !(try built.store.landmarks(in: near, minRank: 15)).isEmpty)

    // Nothing kept: every question that needs a block throws `missing`; only where the directory has
    // no entry is there truly nothing.
    let empty = Kept(built.out) { _, _ in true }
    let bare = OfflinePlaceStore(pack: built.pack.reading(from: empty), at: built.out)
    #expect(Self.unavailable { _ = try bare.placeName(at: spot) } == .missing)
    #expect(Self.unavailable { _ = try bare.landmarks(in: near, minRank: 15) } == .missing)
    #expect(Self.unavailable { _ = try bare.airports(in: near) } == .missing)
    #expect(Self.unavailable { _ = try bare.places(named: "alpha", near: spot, radius: 2_000) } == .missing)
    #expect(Self.unavailable { _ = try bare.reader().signCandidates(in: near) } == .missing)
    #expect(Self.unavailable { _ = try bare.reader().searchCandidates(in: near, matching: PlaceSearchText.Folded("alpha")) } == .missing)
    let reads = empty.reads.count
    #expect(try bare.placeName(at: far) == nil && (try bare.landmarks(in: OfflinePlaceGeometry.box(around: E7Point(latitude: 45, longitude: 90), metres: 5_000), minRank: 0)).isEmpty)
    #expect(empty.reads.count == reads)
    // A calculation takes it as not asked: no answer, the rest of its chunks not answered either.
    let inUse = OfflinePlaceStoreInUse(bare)
    #expect(try inUse.ask { try $0.placeName(at: spot) } == nil && inUse.current == nil)
    let asked = try OfflinePlaceStoreInUse.askInOrder([[far], [spot], [far]], of: bare) { reader, chunk in try chunk.map { try reader.placeName(at: $0) } }
    #expect(asked.answers == [[nil]] && !asked.complete)

    // Everything kept but the rest: a spot's name and its landmarks are answered as from the store and
    // never read the rest; a question that needs it throws, and never answers with the rest left out.
    let restStart = try #require(built.pack.entries.first { $0.group == .rest }).offset
    func inRest(_ name: String, _ range: Range<Int>) -> Bool {
      guard let part = (0..<built.pack.partSizes.count).first(where: { HostedPlacePack.partName($0) == name }) else { return false }
      return built.pack.partStarts[part] + range.upperBound > restStart
    }
    let withoutRest = Kept(built.out, missing: inRest)
    let hosted = OfflinePlaceStore(pack: built.pack.reading(from: withoutRest), at: built.out)
    let reader = try hosted.reader(), fromStore = try built.store.reader()
    var named = 0
    for index in 0..<200 {
      let point = try GeoCoordinate(latitude: 9.95 + Double(index % 20) * 0.005, longitude: 19.95 + Double(index / 20) * 0.01)
      let name = try fromStore.placeName(at: point)
      #expect(try reader.placeName(at: point) == name)
      if name != nil { named += 1 }
      let box = OfflinePlaceGeometry.box(around: E7Point(latitude: point.latitude, longitude: point.longitude), metres: 800)
      #expect(try reader.landmarks(in: box, minRank: 15, squares: true) == fromStore.landmarks(in: box, minRank: 15, squares: true))
      #expect(try reader.airports(in: box) == fromStore.airports(in: box))
    }
    #expect(named > 100 && !withoutRest.reads.contains { inRest($0.name, $0.range) })
    #expect(try !fromStore.landmarks(in: near, minRank: 0).isEmpty)
    #expect(Self.unavailable { _ = try reader.landmarks(in: near, minRank: 0) } == .missing)
    #expect(Self.unavailable { _ = try reader.places(named: "alpha", near: spot, radius: 2_000) } == .missing)

    // Every read is of whole chunks of a file the directory lists.
    let all = Kept(built.out)
    try Self.expectSameAnswers(built.store, OfflinePlaceStore(pack: built.pack.reading(from: all), at: built.out), count: 10)
    var sizes: [String: Int] = ["names.ko.blk": 0, "names.en.blk": 0]
    for name in sizes.keys { sizes[name] = try #require(try FileManager.default.attributesOfItem(atPath: built.out.appending(path: name).path)[.size] as? Int) }
    for (index, size) in built.pack.partSizes.enumerated() { sizes[HostedPlacePack.partName(index)] = size }
    #expect(!all.reads.isEmpty)
    for read in all.reads {
      let size = try #require(sizes[read.name])
      #expect(read.range.lowerBound % (1 << Self.chunkLog2) == 0 && read.range.upperBound == min(size, read.range.lowerBound + (1 << Self.chunkLog2)), "\(read)")
    }

    // A part that is gone from the folder is `missing` too; one cut short is damaged.
    try FileManager.default.removeItem(at: built.out.appending(path: HostedPlacePack.partName(built.pack.partSizes.count - 1)))
    #expect(Self.unavailable { _ = try built.hosted.landmarks(in: .world, minRank: 0) } == .missing)
    #expect(Self.unavailable { _ = try HostedPlacePack.open(built.folder.appending(path: "no pack here")) } == .missing)
  }

  @Test func aTripsNamesStayWhenAChunkIsNotKeptAndAreFilledWhenItIs() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await OfflinePlaceNameTests.library(fixture)
    let built = try Self.built(OfflinePlaceNameTests.places(around: spot), samples: 2); defer { built.clean() }
    let bare = OfflinePlaceStore(pack: built.pack.reading(from: Kept(built.out) { _, _ in true }), at: built.out)
    // Nothing kept and no name yet: nothing is saved, so the spot is asked again next time.
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: bare) == nil)
    let set = try #require(try await library.nameOfflinePlaces(tripID: trip, places: built.hosted))
    let key = OfflinePlaceNameSet.key(spot)
    #expect(set.names == [key: .init(name: "시험 공원", settlement: "시험시", storeBuildID: built.store.buildID,
      names: OfflineNames(name: "Test Park", ko: "시험 공원"), settlementNames: OfflineNames(name: "Testville", ko: "시험시"))])
    // The store file answers the same, and a pack with nothing kept leaves the names as they are.
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: built.store) == set)
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: bare) == set)
    #expect(try await library.offlinePlaceNames(tripID: trip) == set)
  }

  // MARK: Damage

  /// The hashes of the parts as written now, put where the directory keeps them.
  static func rehash(_ folder: URL, _ pack: HostedPlacePack) throws {
    var hashes = Data()
    for index in pack.partSizes.indices {
      let part = try Data(contentsOf: folder.appending(path: HostedPlacePack.partName(index)))
      var start = 0
      while start < part.count {
        let end = min(part.count, start + (1 << pack.chunkLog2))
        hashes.append(contentsOf: SHA256.hash(data: part[start..<end]).prefix(16)); start = end
      }
    }
    var directory = try Data(contentsOf: folder.appending(path: "places.dir"))
    directory.replaceSubrange((directory.count - hashes.count)..., with: hashes)
    try directory.write(to: folder.appending(path: "places.dir"))
  }

  @Test func aDirectoryCutShortChangedOrNotAPackDoesNotOpen() throws {
    let built = try Self.built(Self.world(perCorner: 60), samples: 4); defer { built.clean() }
    let directory = try Data(contentsOf: built.out.appending(path: "places.dir")), source = HostedRoadPackFolder(built.out)
    let names = ["ko": try Data(contentsOf: built.out.appending(path: "names.ko.dir")), "en": try Data(contentsOf: built.out.appending(path: "names.en.dir"))]
    func opening(_ bytes: Data, names given: [String: Data] = names, expecting: String? = nil) -> OfflinePlaceStore.Unavailable? {
      Self.unavailable { _ = try HostedPlacePack(directory: bytes, names: given, source: source, expecting: expecting) }
    }
    #expect(opening(directory, expecting: built.report.packID) == nil)
    #expect(opening(Data()) == .notAStore && opening(Data("JRNYRPK1".utf8) + directory.dropFirst(8)) == .notAStore)
    var other = directory; other[8] = 3
    #expect(opening(other) == .notAStore)
    // A pack of format 1, from before the areas' groups, still opens: it simply has none of them.
    var older = directory; older[8] = 1
    #expect(opening(older) == nil)
    // Cut anywhere, or with a byte left over: never a pack with fewer entries.
    for length in stride(from: 12, to: directory.count, by: max(1, directory.count / 97)) { #expect(opening(directory.prefix(length)) == .io, "\(length)") }
    #expect(opening(directory + Data([0])) == .io)
    // Any changed byte with the id known is refused before it is used.
    for at in stride(from: 0, to: directory.count, by: max(1, directory.count / 61)) {
      var changed = directory; changed[at] ^= 0x40
      #expect(opening(changed, expecting: built.report.packID) != nil, "\(at)")
    }
    // Two entries changed round are not the order a pack is written in.
    let entriesAt = directory.count - built.pack.hashes.count - built.pack.entries.count * 32
    var swapped = directory
    swapped.replaceSubrange(entriesAt..<(entriesAt + 32), with: directory[(entriesAt + 32)..<(entriesAt + 64)])
    swapped.replaceSubrange((entriesAt + 32)..<(entriesAt + 64), with: directory[entriesAt..<(entriesAt + 32)])
    #expect(opening(swapped) == .io)
    // A language's directory must be the one the pack lists: changed, cut, another language's, or one it does not list.
    var changed = names
    changed["ko"]?[20] ^= 1
    #expect(opening(directory, names: changed) == .io)
    #expect(opening(directory, names: ["ko": names["ko"]!.dropLast()]) == .io && opening(directory, names: ["ko": names["en"]!]) == .io)
    #expect(opening(directory, names: ["fr": names["en"]!]) == .io)
    #expect(opening(directory, names: [:]) == nil && opening(directory, names: ["en": names["en"]!]) == nil)
    // A folder that lists a language and lacks its directory does not open with it.
    try FileManager.default.removeItem(at: built.out.appending(path: "names.ko.dir"))
    #expect(Self.unavailable { _ = try HostedPlacePack.open(built.out) } == .missing)
    #expect(try HostedPlacePack.open(built.out, languages: ["en"]).languages == ["en"])
  }

  @Test func aDamagedChunkOrBlockThrowsAndNeverGivesPartOfAnAnswer() throws {
    let built = try Self.built(Self.world(perCorner: 60), samples: 4); defer { built.clean() }
    let pack = built.pack
    let entry = try #require(pack.entries.first { $0.group == .settlement && $0.lat == 10 && $0.lon == 20 })
    let place = pack.place(of: entry), partURL = built.out.appending(path: HostedPlacePack.partName(place.part))
    let spot = try GeoCoordinate(latitude: 10.01, longitude: 20.01)
    let whole = try Data(contentsOf: partURL)
    #expect(try built.hosted.placeName(at: spot) != nil)

    // One bit of the block changed: its chunk no longer has the hash the directory lists.
    var flipped = whole; flipped[place.range.lowerBound + 3] ^= 0x10
    try flipped.write(to: partURL)
    #expect(Self.unavailable { _ = try built.hosted.placeName(at: spot) } == .io)
    #expect(Self.unavailable { _ = try built.hosted.reader().signCandidates(in: .world) } == .io)
    // The same damage with the hashes made to match: the block does not unpack, or its rows do not read.
    try Self.rehash(built.out, pack)
    #expect(Self.unavailable { _ = try OfflinePlaceStore.open(pack: built.out).placeName(at: spot) } == .io)
    var garbage = whole
    garbage.replaceSubrange(place.range, with: Data(repeating: 0xFF, count: place.range.count))
    try garbage.write(to: partURL); try Self.rehash(built.out, pack)
    #expect(Self.unavailable { _ = try OfflinePlaceStore.open(pack: built.out).placeName(at: spot) } == .io)
    // A part cut short: the chunk that is short is refused.
    try whole.write(to: partURL); try Self.rehash(built.out, pack)
    #expect(try OfflinePlaceStore.open(pack: built.out).placeName(at: spot) == built.store.placeName(at: spot))
    try whole.prefix(place.range.upperBound - 1).write(to: partURL)
    #expect(Self.unavailable { _ = try OfflinePlaceStore.open(pack: built.out).placeName(at: spot) } == .io)
    try whole.write(to: partURL)

    // A names block changed: the rows are not answered without their names.
    let namesURL = built.out.appending(path: "names.en.blk")
    var names = try Data(contentsOf: namesURL)
    for index in names.indices { names[index] ^= 0x01 }
    try names.write(to: namesURL)
    #expect(Self.unavailable { _ = try OfflinePlaceStore.open(pack: built.out).landmarks(in: .world, minRank: 0) } == .io)
    #expect(Self.unavailable { _ = try OfflinePlaceStore.open(pack: built.out).airports(in: .world) } == .io)
    // Opened without that language, the pack does not read the file at all.
    #expect(try !OfflinePlaceStore.open(pack: built.out, languages: ["ko"]).landmarks(in: .world, minRank: 0).isEmpty)
  }

  @Test func blocksThatDoNotReadAsRowsAreRefused() throws {
    let entry = HostedPlacePack.Entry(lat: 10, lon: 20, group: .landmark, offset: 0, length: 1, rawSize: 1, box: OfflineRoadBounds(lat: 0, lon: 0))
    let row = OfflinePlaceRow(key: 41, placeClass: 21, rank: 45, point: E7Point(lat: 100_010_000, lon: 200_020_000), areaSquareMetres: 1_234,
      names: OfflineNames(name: "Museum"), box: E7Box(south: 100_000_000, west: 200_000_000, north: 100_020_000, east: 200_040_000),
      population: 12, wikidata: "Q00x", flags: 3, footprint: [1, 2, 3])
    let numbered = OfflinePlaceRow(key: -7, placeClass: 1, rank: 0, point: E7Point(lat: 99_999_999, lon: 199_999_999), areaSquareMetres: 0,
      names: OfflineNames(), box: E7Box(south: 99_999_999, west: 199_999_999, north: 99_999_999, east: 199_999_999), wikidata: "Q42")
    let raw = HostedPlacePack.encodePlaces([numbered, row], lat: 10, lon: 20)
    #expect(try HostedPlacePack.decodePlaces(raw, entry) == [numbered, row])
    // Cut anywhere, or with a byte left over, a block is damaged: never fewer rows.
    for length in 0..<raw.count { #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedPlacePack.decodePlaces(Array(raw.prefix(length)), entry) } }
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedPlacePack.decodePlaces(raw + [0], entry) }
    let airport = OfflineAirportRow(id: 9, point: E7Point(lat: 100_010_000, lon: 200_020_000), iata: "AAB", icao: nil, names: OfflineNames(name: "Field"),
      kind: "regional", areaSquareMetres: 5, box: E7Box(south: 100_000_000, west: 200_000_000, north: 100_020_000, east: 200_040_000), footprint: nil)
    let fields = HostedPlacePack.encodeAirports([airport], lat: 10, lon: 20)
    #expect(try HostedPlacePack.decodeAirports(fields, entry) == [airport])
    for length in 0..<fields.count { #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedPlacePack.decodeAirports(Array(fields.prefix(length)), entry) } }
    // Names: the mark for the local name, a name of its own, and rows with none left out.
    let names = [OfflineNames(name: "A", ko: "A"), OfflineNames(name: "B"), OfflineNames(name: "C", ko: "씨"), OfflineNames(ko: "디")]
    let block = try #require(HostedPlacePack.encodeNames(names, language: "ko"))
    #expect(block.named == 3 && block.same == 1 && HostedPlacePack.encodeNames(names, language: "en") == nil)
    let read = try HostedPlacePack.decodeNames(block.raw)
    #expect(read.map(\.row) == [0, 2, 3] && read.map(\.name) == [nil, "씨", "디"])
    for length in 0..<block.raw.count { #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedPlacePack.decodeNames(Array(block.raw.prefix(length))) } }
    // The mark for a row that has no local name is not a name.
    var nameless = OfflineNames()
    #expect(throws: OfflineRoadStore.Unavailable.io) { try HostedPlacePack.set(nil, "ko", &nameless) }
  }

  // MARK: Refusals

  @Test func anExportThatCannotBeRightWritesNoPack() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Places.build(places: Self.world(perCorner: 40), in: folder)
    let files = FileManager.default
    func refusal(to out: URL, _ change: (inout HostedPlacePack.ExportOptions) -> Void = { _ in }) -> Bool {
      var options = HostedPlacePack.ExportOptions()
      options.chunkLog2 = Self.chunkLog2; options.samples = 4
      change(&options)
      do { try HostedPlacePack.export(store: store.url, to: out, options: options); return false }
      catch HostedPlacePack.ExportError.refused { return true } catch { return false }
    }
    let out = folder.appending(path: "pack"), part = URL(fileURLWithPath: out.path + ".part")
    #expect(refusal(to: out) { $0.chunkLog2 = 3 } && refusal(to: out) { $0.chunkLog2 = 31 } && refusal(to: out) { $0.partBytes = 0 })
    #expect(refusal(to: out) { $0.samples = 0 })
    #expect(!files.fileExists(atPath: out.path) && !files.fileExists(atPath: part.path))
    // A part too small for a block: refused, and nothing is left of what was written.
    #expect(refusal(to: out) { $0.partBytes = 64 })
    #expect(!files.fileExists(atPath: out.path) && !files.fileExists(atPath: part.path))
    // A destination that is taken, and a folder left over with something that is not a pack's in it.
    try files.createDirectory(at: out, withIntermediateDirectories: true)
    #expect(refusal(to: out))
    try files.removeItem(at: out)
    try files.createDirectory(at: part, withIntermediateDirectories: true)
    try Data("mine".utf8).write(to: part.appending(path: "notes.txt"))
    #expect(refusal(to: out) && files.fileExists(atPath: part.appending(path: "notes.txt").path))
    try files.removeItem(at: part.appending(path: "notes.txt"))
    try Data("old".utf8).write(to: part.appending(path: "names.zz.blk"))
    #expect(!refusal(to: out) && files.fileExists(atPath: out.appending(path: "places.dir").path) && !files.fileExists(atPath: out.appending(path: "names.zz.blk").path))
    // Not a place store.
    #expect(throws: OfflinePlaceStore.Unavailable.self) { try HostedPlacePack.export(store: out.appending(path: "places.dir"), to: folder.appending(path: "other")) }
    #expect(!files.fileExists(atPath: folder.appending(path: "other").path) && !files.fileExists(atPath: folder.appending(path: "other.part").path))
  }

  @Test func aStoreWithNoPlacesIsAPackWithNoBlocks() throws {
    let built = try Self.built([], areas: [], samples: 5); defer { built.clean() }
    #expect(built.pack.entries.isEmpty && built.pack.partSizes.isEmpty && built.report.spotsCompared == 0 && built.report.rowsCompared == 0)
    #expect(try built.hosted.placeName(at: GeoCoordinate(latitude: 10, longitude: 20)) == nil)
    #expect(try built.hosted.landmarks(in: .world, minRank: 0).isEmpty && built.hosted.airports(in: .world).isEmpty)
    #expect(built.pack.costs().allSatisfy { $0.areas == 0 })
  }

  @Test func whatATripTakesIsCountedFromTheDirectory() throws {
    let built = try Self.built(); defer { built.clean() }
    let costs = built.report.costs
    #expect(costs.map(\.cells) == [1, 1, 2, 2] && costs.map(\.rest) == [false, true, false, true])
    for cost in costs {
      // Whole chunks are never fewer bytes than the blocks in them, and unpacked blocks no smaller than stored ones here.
      #expect(cost.fetched.max >= cost.stored.max && cost.fetched.p50 >= cost.stored.p50 && cost.stored.max > 0 && cost.raw.max >= cost.stored.max)
      #expect(cost.p50Ordered)
    }
    // With the rest a cell takes at least as much; a block of four cells at least as much as one.
    #expect(costs[1].stored.max >= costs[0].stored.max && costs[2].stored.max >= costs[0].stored.max && costs[3].stored.max >= costs[1].stored.max)
    // The busiest block of four cells, counted by hand: everything but the rest that is filed in the
    // four cells round the north-east corner, and the wide blocks from elsewhere that reach in.
    let pack = built.pack
    var stored = 0
    for (index, entry) in pack.entries.enumerated() where entry.group != .rest {
      let inside = (9...10).contains(Int(entry.lat)) && (19...20).contains(Int(entry.lon))
      let reaches = entry.group == .wide && HostedRoadPack.meets(entry.box, Self.e7(9, 19, 10.9999999, 20.9999999))
      guard inside || reaches else { continue }
      stored += entry.length + pack.names.reduce(0) { $0 + ($1.blocks[index]?.length ?? 0) }
    }
    #expect(costs[2].stored.max == stored)
  }
}

extension HostedPlacePack.Cost {
  /// Each spread runs upward.
  var p50Ordered: Bool { [raw, stored, fetched].allSatisfy { $0.p50 <= $0.p95 && $0.p95 <= $0.max } }
}
