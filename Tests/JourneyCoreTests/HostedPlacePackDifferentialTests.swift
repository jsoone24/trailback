import CSQLite
import Foundation
import Testing

@testable import JourneyCore

/// The hosted place pack against the store file it was made from, on rows the store builder never
/// writes by itself: every class number and rank on either side of a limit, boxes exactly at and one
/// step past the width that files a row with the wide ones, boxes whose middle lies exactly on a cell
/// line, boxes with their point on a corner or that reach past the last meridian, names that are empty,
/// missing or the same in every language, and Wikidata ids of every odd spelling. The rows are written
/// straight into a built store's tables, the same in the place table and its R*Tree, with a fixed seed;
/// then some thousands of questions are put to both and every answer must be the same value in the
/// same order. Every name and position is made up.
@Suite(.serialized)
struct HostedPlacePackDifferentialTests {
  typealias Places = OfflinePlaceStoreTests
  typealias Packs = HostedPlacePackTests
  typealias Seeded = HostedRoadPackTests.Seeded

  // MARK: Rows written by hand

  enum Value { case int(Int64), text(String), blob([UInt8]), null }

  /// A store file open for writing, for rows the builder would not write.
  final class Writer {
    var db: OpaquePointer?
    init(_ url: URL) throws {
      guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw OfflinePlaceStore.Unavailable.io }
      sqlite3_exec(db, "BEGIN", nil, nil, nil)
    }
    func run(_ sql: String, _ values: [Value]) throws {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw OfflinePlaceStore.Unavailable.io }
      defer { sqlite3_finalize(statement) }
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      for (index, value) in values.enumerated() {
        let at = Int32(index + 1)
        switch value {
        case .int(let number): sqlite3_bind_int64(statement, at, number)
        case .text(let text): sqlite3_bind_text(statement, at, text, -1, transient)
        case .blob(let bytes): _ = bytes.withUnsafeBytes { sqlite3_bind_blob(statement, at, $0.baseAddress, Int32(bytes.count), transient) }
        case .null: sqlite3_bind_null(statement, at)
        }
      }
      guard sqlite3_step(statement) == SQLITE_DONE else { throw OfflinePlaceStore.Unavailable.io }
    }
    /// As the builder ends: the rows written, then the tables counted for the planner.
    func close() {
      sqlite3_exec(db, "COMMIT", nil, nil, nil)
      sqlite3_exec(db, "ANALYZE", nil, nil, nil)
      sqlite3_close(db); db = nil
    }
  }

  /// Where the made-up rows lie: corners where four cells meet (north-east, at 0°, 0°, on the last
  /// meridian from either side, in the south-west), and next to each pole.
  static let corners: [(lat: Int64, lon: Int64)] = [
    (100_000_000, 200_000_000), (0, 0), (-170_000_000, 1_800_000_000), (-170_000_000, -1_800_000_000),
    (-340_000_000, -590_000_000), (899_500_000, 50_000_000), (-899_500_000, -1_000_000_000),
  ]

  static let classes: [Int64] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 15, 19, 20, 21, 22, 27, 28, 30, 31, 35, 40, 41, 42, 43, 50, 53, 60, 63, 70, 76, 80, 82, 90, 200, 255]
  static let ranks: [Int64] = [0, 1, 14, 15, 16, 29, 30, 31, 59, 60, 100, 255]
  static let wikidata: [String?] = [nil, nil, "Q123", "Q0", "Q007", "q5", "Q", "", "Q18446744073709551613", "Q18446744073709551612",
                                    "Q18446744073709551615", "Q5;Q7", "Q-1", "Q+5", "Q 5", "Q99999999999999999999999"]

  static func clampLat(_ value: Int64) -> Int64 { min(900_000_000, max(-900_000_000, value)) }
  static func clampLon(_ value: Int64) -> Int64 { min(1_800_000_000, max(-1_800_000_000, value)) }

  /// A rectangle as a footprint, kept on the globe.
  static func footprint(_ box: E7Box) throws -> [UInt8] {
    let s = Int32(clampLat(box.south)), n = Int32(clampLat(box.north)), w = Int32(clampLon(box.west)), e = Int32(clampLon(box.east))
    return try OfflinePlaceGeometry.encode([E7Part(points: [E7Point(lat: s, lon: w), E7Point(lat: s, lon: e), E7Point(lat: n, lon: e), E7Point(lat: n, lon: w), E7Point(lat: s, lon: w)])])
  }

  /// A point and a box for row `index` around a corner: by turn a box that is the point, a small one,
  /// one exactly as wide as the limit and one a step wider (each way), one with its point on its
  /// corner, one whose middle is exactly on a cell line or a step before it, one past the last
  /// meridian, and wide ones over several cells. A row's point is always in its box, as the builder
  /// writes it: a pack finds a place by key at its point (`names(of:at:)`), and the export's own check
  /// refuses a store where that fails.
  static func pointAndBox(_ index: Int, _ corner: (lat: Int64, lon: Int64), _ random: inout Seeded) -> (lat: Int64, lon: Int64, box: E7Box) {
    let limit = HostedPlacePack.wideLimit
    var lat = clampLat(corner.lat + Int64.random(in: -600_000...600_000, using: &random))
    var lon = clampLon(corner.lon + Int64.random(in: -600_000...600_000, using: &random))
    // Some points lie on the grid: on a cell line, or on a quarter of the wide limit.
    if index % 7 == 0 { lat = clampLat(corner.lat + Int64.random(in: -3...3, using: &random) * 125_000) }
    if index % 11 == 0 { lon = clampLon(corner.lon + Int64.random(in: -3...3, using: &random) * 125_000) }
    func box(_ south: Int64, _ west: Int64, _ north: Int64, _ east: Int64) -> E7Box {
      // Kept inside what the store's R*Tree and a pack's row can hold.
      let most = Int64(Int32.max) - 10, least = Int64(Int32.min) + 10
      return E7Box(south: max(least, south), west: max(least, west), north: min(most, north), east: min(most, east))
    }
    switch index % 16 {
    case 0, 1, 2, 3: return (lat, lon, box(lat, lon, lat, lon))
    case 4, 5:
      let a = Int64.random(in: 0...60_000, using: &random), b = Int64.random(in: 0...60_000, using: &random)
      return (lat, lon, box(lat - a, lon - b, lat + a, lon + b))
    case 6: return (lat, lon, box(lat, lon - limit / 2, lat + 1_000, lon + limit / 2))             // exactly the limit wide
    case 7: return (lat, lon, box(lat, lon - limit / 2, lat + 1_000, lon + limit / 2 + 1))         // one step wider
    case 8: return (lat, lon, box(lat - limit, lon, lat, lon + 1_000))                             // exactly the limit tall
    case 9: return (lat, lon, box(lat - limit - 1, lon, lat, lon + 1_000))                         // one step taller
    case 10:                                                                                       // the point on the very corner of its box
      let a = Int64.random(in: 20_000...300_000, using: &random)
      return index % 32 == 10 ? (lat, lon, box(lat, lon, lat + a, lon + a)) : (lat, lon, box(lat - a, lon - a, lat, lon))
    case 11:                                                                                       // the middle exactly on a cell line
      let half = Int64.random(in: 1...100_000, using: &random)
      return (corner.lat, corner.lon, box(corner.lat - half, corner.lon - half, corner.lat + half, corner.lon + half))
    case 12:                                                                                       // the middle half a step before it
      let half = Int64.random(in: 1...100_000, using: &random)
      return (corner.lat, corner.lon, box(corner.lat - half - 1, corner.lon - half - 1, corner.lat + half, corner.lon + half))
    case 13:                                                                                       // past the last meridian or a pole
      return (lat, lon, box(lat - 50_000, lon - 150_000, lat + 50_000, lon + 3_000_000))
    case 14:                                                                                       // wide: some cells
      let a = Int64.random(in: 300_000...25_000_000, using: &random), b = Int64.random(in: 300_000...40_000_000, using: &random)
      return (lat, lon, box(lat - a, lon - b, lat + a, lon + b))
    default:                                                                                       // very wide, now and then the world
      if index % 160 == 15 { return (lat, lon, box(-900_000_000, -1_800_000_000, 900_000_000, 1_800_000_000)) }
      let b = Int64.random(in: 100_000_000...900_000_000, using: &random)
      return (lat, lon, box(lat - 20_000, lon - b, lat + 20_000, lon + b))
    }
  }

  /// The three names of row `index`, each missing, empty, its own, or the same as another.
  static func names(_ index: Int, _ word: String, _ random: inout Seeded) -> (name: String?, ko: String?, en: String?) {
    let local = "\(word) \(index) alpha"
    switch Int.random(in: 0..<12, using: &random) {
    case 0: return (local, nil, nil)
    case 1: return (local, "장소 \(index) \(word)", nil)
    case 2: return (local, local, "\(word) \(index) beta")
    case 3: return (local, nil, local)
    case 4: return (nil, nil, "\(word) \(index) gamma")
    case 5: return (nil, "이름 \(index)", nil)
    case 6: return (nil, nil, nil)
    case 7: return ("", nil, nil)
    case 8: return ("", "", "")
    case 9: return (local, "", "\(word) \(index) beta")
    case 10: return (local, local, local)
    default: return (local, "곳 \(index) \(word)", "\(word) \(index) delta")
    }
  }

  static func text(_ value: String?) -> Value { value.map { .text($0) } ?? .null }

  /// One row as it was written, for the questions put at and around it.
  struct Written { let key: Int64, lat: Int64, lon: Int64, box: E7Box, group: HostedPlacePack.Group }

  /// A small store built as usual, with `count` places and a tenth as many airports written into its
  /// tables by hand around each corner. The row numbers go on from the builder's.
  static func nasty(count: Int, in folder: URL) throws -> (store: OfflinePlaceStore, rows: [Written], twins: [E7Point]) {
    let seed = [Places.feature("node", 1, ["place": "town", "name": "Seed Town"], point: (10.001, 20.001)),
                Places.feature("node", 2, ["aeroway": "aerodrome", "icao": "ZSED", "name": "Seed Field"], point: (10.002, 20.002))]
    let (store, _) = try Places.build(places: seed, in: folder)
    var random = Seeded(state: 20_261_214_777)
    let writer = try Writer(store.url)
    var written: [Written] = []
    var id: Int64 = 1_000
    var keys = Set<Int64>()
    var twins: [E7Point] = []
    for corner in corners {
      // Twins: two rows of one class at one point, with one box, one size and one rank, so that only
      // their keys tell them apart, whichever is read first. Towns, a city, a neighbourhood, a square,
      // a park and sights, some way from the corner.
      for (turn, placeClass) in ([1, 2, 2, 8, 10, 40, 21, 30] as [Int64]).enumerated() {
        let lat = clampLat(corner.lat + Int64(turn - 4) * 90_000 + 31_000), lon = clampLon(corner.lon + Int64(4 - turn) * 70_000 - 17_000)
        let box = placeClass < 10 ? E7Box(south: lat, west: lon, north: lat, east: lon)
          : E7Box(south: lat - 2_000, west: clampLon(lon - 2_000), north: lat + 2_000, east: clampLon(lon + 2_000))
        let shape: Value = placeClass < 10 ? .null : .blob(try footprint(box))
        for twin in 0..<2 {
          id += 1
          var key = Int64.random(in: 1...Int64(1) << 40, using: &random)
          while !keys.insert(key).inserted { key &+= 1 }
          try writer.run("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                         [.int(id), .int(key), .int(placeClass), .int(40), .int(lat), .int(lon), .int(1_600), .null, .null,
                          .text("Twin \(turn) \(twin)"), .null, .null, .int(0), shape])
          try writer.run("INSERT INTO place_box VALUES(?,?,?,?,?,?,?)", [.int(id), .int(box.west), .int(box.east), .int(box.south), .int(box.north), .int(placeClass), .int(40)])
          written.append(Written(key: key, lat: lat, lon: lon, box: box, group: placeClass < 10 ? .settlement : .landmark))
        }
        twins.append(E7Point(lat: Int32(lat), lon: Int32(lon)))
      }
      for index in 0..<count {
        id += 1
        // A key of any size and sign, each once.
        var key = Int64.random(in: Int64.min...Int64.max, using: &random) >> Int64([0, 20, 40, 52].randomElement(using: &random)!)
        while !keys.insert(key).inserted { key &+= 1 }
        let placeClass = classes.randomElement(using: &random)!, rank = ranks.randomElement(using: &random)!
        let (lat, lon, box) = pointAndBox(index, corner, &random)
        let (name, ko, en) = names(index, "Thing", &random)
        // Areas come in a few sizes, so many rows are of one size and the key decides between them.
        let area = [0, 1, 500, 500, 500, 2_000_000, Int64.random(in: 0...50_000_000, using: &random)].randomElement(using: &random)!
        let population: Value = [Value.null, .null, .int(0), .int(1), .int(Int64.random(in: 2...40_000_000, using: &random)), .int(Int64.max / 4 - 1)].randomElement(using: &random)!
        let flags = [0, 0, 0, 1, 2, 3, 4, 1 << 40].randomElement(using: &random)!
        // Most rows with a box of some size are mapped as that rectangle; some as a point only.
        let shape: Value = box.south < box.north && box.west < box.east && index % 5 != 0 ? .blob(try footprint(box)) : .null
        try writer.run("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                       [.int(id), .int(key), .int(placeClass), .int(rank), .int(lat), .int(lon), .int(area), population,
                        text(wikidata.randomElement(using: &random)!), text(name), text(ko), text(en), .int(Int64(flags)), shape])
        try writer.run("INSERT INTO place_box VALUES(?,?,?,?,?,?,?)",
                       [.int(id), .int(box.west), .int(box.east), .int(box.south), .int(box.north), .int(placeClass), .int(rank)])
        let bounds = OfflineRoadBounds(minLat: Int32(box.south), maxLat: Int32(box.north), minLon: Int32(box.west), maxLon: Int32(box.east))
        written.append(Written(key: key, lat: lat, lon: lon, box: box, group: HostedPlacePack.group(placeClass: Int(placeClass), rank: Int(rank), box: bounds)))
        guard index % 10 == 3 else { continue }
        // An airport, now and then with the number of a place, with codes of every spelling.
        id += 1
        let airportID = index % 40 == 3 ? key : id * 4 + 1
        let (aLat, aLon, aBox) = pointAndBox(index / 10 + [0, 4, 6, 7, 10, 13, 14, 15].randomElement(using: &random)!, corner, &random)
        let (aName, aKo, aEn) = names(index, "Field", &random)
        let iata: String? = [nil, nil, "A\(index % 100)", "a\(index % 10)b", ""].randomElement(using: &random)!
        let icao: String? = [nil, "Z\(String(format: "%03d", index % 1000))", "zz\(index % 100)", ""].randomElement(using: &random)!
        let kind: String? = [nil, "international", "public", ""].randomElement(using: &random)!
        let aShape: Value = aBox.south < aBox.north && aBox.west < aBox.east && index % 20 != 3 ? .blob(try footprint(aBox)) : .null
        try writer.run("INSERT INTO airport VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                       [.int(airportID), .int(aLat), .int(aLon), text(iata), text(icao), text(aName), text(aKo), text(aEn), text(kind),
                        .int(Int64.random(in: 0...9_000_000, using: &random)), aShape])
        // One in twelve airports has no box: no question finds it, in the store or in the pack.
        if index % 120 != 3 {
          try writer.run("INSERT INTO airport_box VALUES(?,?,?,?,?)", [.int(airportID), .int(aBox.west), .int(aBox.east), .int(aBox.south), .int(aBox.north)])
          written.append(Written(key: airportID, lat: aLat, lon: aLon, box: aBox, group: .airport))
        }
      }
    }
    writer.close()
    return (try OfflinePlaceStore.open(store.url), written, twins)
  }

  // MARK: The questions

  /// Boxes around row `row` that only just meet its box, and only just miss it: its corners as boxes
  /// of no size, boxes that end on its edge and one step before it, and the same turned the wrong way.
  static func edges(of row: Written) -> [E7Box] {
    let b = row.box
    return [
      E7Box(south: b.south, west: b.west, north: b.south, east: b.west), E7Box(south: b.north, west: b.east, north: b.north, east: b.east),
      E7Box(south: b.north + 1, west: b.west, north: b.north + 1, east: b.east), E7Box(south: b.south, west: b.east + 1, north: b.north, east: b.east + 2),
      E7Box(south: b.south - 5_000, west: b.west - 5_000, north: b.south, east: b.west), E7Box(south: b.south - 5_000, west: b.west - 5_000, north: b.south - 1, east: b.west),
      E7Box(south: b.north, west: b.east, north: b.north + 5_000, east: b.east + 5_000), E7Box(south: b.north, west: b.east + 1, north: b.north + 5_000, east: b.east + 5_000),
      E7Box(south: b.north, west: b.east, north: b.south, east: b.west),
    ]
  }

  /// The store file is asked through conditions made from the kinds a question reads
  /// (`OfflinePlaceKinds.sql`) where it was asked with conditions written out for each question. On
  /// the hand-written rows, each kind's rows are those the written-out condition gave: the store
  /// file's answers did not change with the row source.
  @Test func theStoreFileGivesEachQuestionTheRowsItsWrittenOutConditionGave() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, rows, _) = try Self.nasty(count: 240, in: folder)
    let connection = try OfflinePlaceStore.Connection(store.url)
    let square = OfflinePlaceClass.square.rawValue
    let meets = "b.min_lon <= ?1 AND b.max_lon >= ?2 AND b.min_lat <= ?3 AND b.max_lat >= ?4"
    /// The keys the condition as it was written gives, and of those only the rows `keep` takes.
    func before(_ box: E7Box, _ condition: String, _ more: [Int64] = [], keep: (Int, Int) -> Bool = { _, _ in true }) throws -> [Int64] {
      var keys: [Int64] = []
      try connection.rows("SELECT p.osm, p.class, p.rank FROM place_box b JOIN place p ON p.id = b.id WHERE \(meets) AND \(condition)",
                          [box.east, box.west, box.north, box.south] + more) { row in
        if keep(Int(row.int(1)), Int(row.int(2))) { keys.append(row.int(0)) }
      }
      return keys.sorted()
    }
    func now(_ box: E7Box, _ kinds: OfflinePlaceKinds) throws -> [Int64] {
      var keys: [Int64] = []
      try connection.places(meeting: box, kinds, details: false) { keys.append($0.key) }
      return keys.sorted()
    }
    var random = Seeded(state: 808)
    var compared = 0
    for (index, row) in rows.enumerated() where index % 5 == 0 {
      let point = E7Point(lat: Int32(Self.clampLat(row.lat)), lon: Int32(Self.clampLon(row.lon)))
      let box = index % 10 == 0 ? E7Box(south: row.lat, west: row.lon, north: row.lat, east: row.lon)
        : OfflinePlaceGeometry.box(around: point, metres: [200.0, 1_000, 15_000, 80_000].randomElement(using: &random)!)
      // Landmarks to visit, with and without squares, at every rank asked.
      for rank in [-1, 0, 1, 14, 15, 16, 30, 31, 255, 256] {
        #expect(try now(box, .landmarks(minRank: rank, squares: false)) == before(box, "b.class >= 20 AND b.rank >= ?5", [Int64(rank)]), "landmarks \(rank) in \(box)")
        #expect(try now(box, .landmarks(minRank: rank, squares: true)) == before(box, "(b.class >= 20 OR b.class = \(square)) AND b.rank >= ?5", [Int64(rank)]), "with squares \(rank) in \(box)")
        compared += 2
      }
      // A spot's name: of what was read at the spot, the rows its choice could take.
      #expect(try now(box, OfflinePlaceStore.Reader.spotKinds) == before(box, "(b.class >= 20 OR b.class = \(square))") { placeClass, rank in
        placeClass == square || placeClass == OfflinePlaceClass.park.rawValue || placeClass == OfflinePlaceClass.garden.rawValue || rank >= 30
      }, "at the spot \(box)")
      #expect(try now(box, .settlements) == before(box, "b.class BETWEEN 1 AND 9"), "settlements in \(box)")
      // Sign candidates read everything but squares; a search and places by name read everything.
      // Sign candidates read everything but squares and the bounded areas; a search and places by name
      // read everything but the bounded areas; naming a spot no settlement reaches reads the areas.
      let bounded = OfflinePlaceKinds.boundedClasses
      let notBounded = "b.class NOT BETWEEN \(bounded.lowerBound) AND \(bounded.upperBound)"
      #expect(try now(box, OfflinePlaceKinds(settlements: true, islands: true, open: 0, landmarks: 0)) == before(box, "b.class <> \(square) AND \(notBounded)"), "all but squares in \(box)")
      #expect(try now(box, .all) == before(box, notBounded), "everything in \(box)")
      #expect(try now(box, OfflinePlaceStore.Reader.areaKinds) == before(box, "(b.class < 1 OR (b.class > \(square) AND b.class < 20))"), "areas in \(box)")
      compared += 5
    }
    #expect(compared > 5_000)
  }

  @Test func rowsNoBuilderWritesAreAnsweredAlikeByThePackAndItsStore() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, rows, twins) = try Self.nasty(count: 480, in: folder)
    #expect(rows.count > 3_500)
    // Every kind of filing happens many times.
    // (The areas, a few classes of the many, wide boxes the fewest.)
    for group in HostedPlacePack.Group.allCases {
      #expect(rows.filter { $0.group == group }.count > (HostedPlacePack.Group.areas.contains(group) ? 40 : 200), "\(group)")
    }
    var options = HostedPlacePack.ExportOptions()
    options.partBytes = 64 << 10; options.chunkLog2 = 9; options.samples = 120
    let out = folder.appending(path: "pack")
    // The export reads every row back and compares them field for field, and throws when one differs.
    let report = try HostedPlacePack.export(store: store.url, to: out, options: options)
    #expect(report.rowsCompared == rows.count + 2 && report.spotsCompared == 120)
    #expect(twins.count == Self.corners.count * 8)
    let hosted = try OfflinePlaceStore.open(pack: out)
    let fromStore = try store.reader(), fromPack = try hosted.reader()
    var random = Seeded(state: 4_242)
    let placeRows = Dictionary(rows.filter { $0.group != .airport }.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    func sorted(_ candidates: [PlaceSearchCandidate]) -> [PlaceSearchCandidate] { candidates.sorted { $0.id < $1.id } }
    func sorted(_ candidates: [SignPlaceCandidate]) -> [SignPlaceCandidate] {
      candidates.filter { $0.kind != .station }.sorted { $0.key != $1.key ? $0.key < $1.key : $0.kind.rawValue < $1.kind.rawValue }
    }
    var named = 0, landmarks = 0, airports = 0, matches = 0, keys = 0, questions = 0
    func ask(_ box: E7Box, ranks: [(Int, Bool)]) throws {
      for (rank, squares) in ranks {
        let found = try fromStore.landmarks(in: box, minRank: rank, squares: squares)
        #expect(try fromPack.landmarks(in: box, minRank: rank, squares: squares) == found, "landmarks \(rank) \(squares) in \(box)")
        landmarks += found.count; questions += 1
      }
      let fields = try fromStore.airports(in: box)
      #expect(try fromPack.airports(in: box) == fields, "airports in \(box)")
      airports += fields.count; questions += 1
    }
    func name(_ point: E7Point) throws {
      guard let coordinate = point.coordinate else { return }
      let found = try fromStore.placeName(at: coordinate)
      #expect(try fromPack.placeName(at: coordinate) == found, "name at \(point)")
      let english = try fromStore.placeName(at: coordinate, languages: ["en"])
      #expect(try fromPack.placeName(at: coordinate, languages: ["en"]) == english, "English name at \(point)")
      if found != nil { named += 1 }
      questions += 2
    }
    let everyRank: [(Int, Bool)] = [(0, true), (15, true), (15, false), (30, false)]
    let limits: [(Int, Bool)] = [(-1, true), (1, false), (14, true), (16, false), (29, true), (31, true), (60, false), (255, true), (256, true)]

    // 1. At and just around rows: their own point, the corners and the middle of their box, and boxes
    // that only just meet or miss it.
    for (index, row) in rows.enumerated() where index % 8 == 0 {
      let onGlobe = { (lat: Int64, lon: Int64) in E7Point(lat: Int32(Self.clampLat(lat)), lon: Int32(Self.clampLon(lon))) }
      try name(onGlobe(row.lat, row.lon))
      if index % 16 == 0 {
        try name(onGlobe(row.box.south, row.box.west)); try name(onGlobe(row.box.north, row.box.east))
        try name(onGlobe((row.box.south + row.box.north) / 2, (row.box.west + row.box.east) / 2))
      }
      if index % 24 == 0 { for box in Self.edges(of: row) { try ask(box, ranks: [(index % 2 == 0 ? 0 : 15, true)]) } }
    }
    // The twins, where only the key decides, at their point and a little way off.
    for twin in twins {
      try name(twin)
      try name(E7Point(lat: Int32(Self.clampLat(Int64(twin.lat) + 900)), lon: twin.lon))
      try ask(OfflinePlaceGeometry.box(around: twin, metres: 300), ranks: everyRank)
    }
    // 2. Boxes of every size around the corners, the cell lines through them included.
    for (cornerIndex, corner) in Self.corners.enumerated() {
      for index in 0..<100 {
        let lat = Self.clampLat(corner.lat + (index % 9 == 0 ? 0 : Int64.random(in: -800_000...800_000, using: &random)))
        let lon = Self.clampLon(corner.lon + (index % 13 == 0 ? 0 : Int64.random(in: -800_000...800_000, using: &random)))
        let point = E7Point(lat: Int32(lat), lon: Int32(lon))
        try name(point)
        let metres = [0.5, 120, 1_000, 6_000, 15_000, 50_000, 300_000][index % 7]
        let box = OfflinePlaceGeometry.box(around: point, metres: metres)
        try ask(box, ranks: index % 5 == 0 ? limits : everyRank)
        // The names of the landmarks a visit is looked for at, by key, each at a point in its box.
        if index % 4 == 0 {
          // Every key of a small box; of a large one, some hundreds.
          let found = Array(try fromStore.landmarks(in: box, minRank: 15, squares: true).prefix(metres <= 6_000 ? .max : 150))
          var at: [Int64: E7Point] = [:]
          for place in found {
            // A row's own point when its box holds it, as a kept landmark's does; else a corner of its box.
            let row = placeRows[place.key]
            at[place.key] = row.map { r in
              r.box.south <= r.lat && r.lat <= r.box.north && r.box.west <= r.lon && r.lon <= r.box.east ? place.point
                : E7Point(lat: Int32(Self.clampLat(r.box.south)), lon: Int32(Self.clampLon(r.box.west)))
            } ?? place.point
          }
          let byKey = try fromStore.names(of: found.map(\.key))
          #expect(try fromPack.names(of: found.map(\.key), at: at) == byKey, "names by key in \(box)")
          keys += byKey.count; questions += 1
        }
        if index % 3 == 0, let coordinate = point.coordinate {
          let word = ["alpha", "Thing", "장소", "Field 1", "beta", "gamma", "Z0", "a3b", "nothing at all", "이름"][(index / 3 + cornerIndex) % 10]
          let found = try fromStore.places(named: word, near: coordinate, radius: metres * 3, limit: 15)
          #expect(try fromPack.places(named: word, near: coordinate, radius: metres * 3, limit: 15) == found, "\(word) near \(point)")
          matches += found.count; questions += 1
          let query = PlaceSearchText.Folded(word)
          #expect(sorted(try fromPack.searchCandidates(in: box, matching: query)) == sorted(try fromStore.searchCandidates(in: box, matching: query)), "search \(word) in \(box)")
          #expect(sorted(try fromPack.signCandidates(in: box)) == sorted(try fromStore.signCandidates(in: box)), "signs in \(box)")
          questions += 2
        }
      }
    }
    // 3. Boxes over a great many cells, past the edge of the globe, of no size on a cell line, and
    // turned the wrong way round.
    let odd: [E7Box] = [
      .world, Packs.e7(-20, -180, 12, 180), Packs.e7(-90, 170, 90, 180), Packs.e7(-90, -180, 90, -170), Packs.e7(89, -180, 90, 180),
      Packs.e7(-90, -180, -89, 180), Packs.e7(-40, -70, 20, 30), Packs.e7(9, 19, 11, 21), Packs.e7(10, 20, 10, 20), Packs.e7(0, 0, 0, 0),
      Packs.e7(-17, 180, -17, 180), Packs.e7(-17, -180, -17, -180), Packs.e7(90, 5, 90, 5), Packs.e7(-90, -100, -90, -100),
      Packs.e7(10.02, 20.02, 9.98, 19.98), Packs.e7(11, 21, 9, 19), Packs.e7(1, -1, -1, 1), Packs.e7(-1, 1, 1, -1),
      E7Box(south: -2_000_000_000, west: -2_100_000_000, north: 2_000_000_000, east: 2_100_000_000),
      E7Box(south: -170_500_000, west: 1_799_000_000, north: -169_500_000, east: 1_830_000_000),
      E7Box(south: -170_500_000, west: -1_830_000_000, north: -169_500_000, east: -1_799_000_000),
      E7Box(south: 900_000_001, west: 0, north: 950_000_000, east: 100_000_000),
      E7Box(south: -170_000_000, west: 1_800_000_001, north: -170_000_000, east: 1_800_000_001),
      E7Box(south: Int64(Int32.max) + 5, west: 0, north: Int64(Int32.max) + 9, east: 1), E7Box(south: 0, west: 1 << 40, north: 1, east: 1 << 41),
    ]
    for box in odd {
      try ask(box, ranks: everyRank + [(14, true)])
      #expect(sorted(try fromPack.signCandidates(in: box)) == sorted(try fromStore.signCandidates(in: box)), "signs in \(box)")
      questions += 1
    }
    // The comparison is of something: every kind of answer was found many times.
    #expect(questions > 10_000 && named > 1_500 && landmarks > 300_000 && airports > 20_000 && matches > 1_000 && keys > 10_000,
            "\(questions) questions, \(named) names, \(landmarks) landmarks, \(airports) airports, \(matches) matches, \(keys) keys")
  }
}

/// Bytes that are not a pack's, given where a pack's are expected: a directory, a names block or a
/// place or airport block changed at random with a fixed seed (bits turned, numbers put to their ends,
/// cut short, lengthened). Each is refused with an error or read as some pack; none stops the app. A
/// directory a host sends is used only with the hash the app trusts, so this is what stands behind that.
struct HostedPlacePackDamageTests {
  typealias Packs = HostedPlacePackTests
  typealias Seeded = HostedRoadPackTests.Seeded

  /// `bytes` with a few changes of the kinds above.
  static func changed(_ bytes: [UInt8], _ random: inout Seeded) -> [UInt8] {
    var out = bytes
    for _ in 0..<Int.random(in: 1...4, using: &random) where !out.isEmpty {
      let at = Int.random(in: 0..<out.count, using: &random)
      switch Int.random(in: 0..<7, using: &random) {
      case 0: out[at] ^= UInt8(1 << Int.random(in: 0..<8, using: &random))
      case 1: out[at] = [0, 1, 0x7F, 0x80, 0xFF].randomElement(using: &random)!
      case 2:
        // A number of four or eight bytes put to an end of its range.
        let word: [UInt8] = [[0xFF, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0x7F], [0, 0, 0, 0x80], [0, 0, 0, 0],
                             [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]].randomElement(using: &random)!
        for (offset, byte) in word.enumerated() where at + offset < out.count { out[at + offset] = byte }
      case 3: out.removeSubrange(at...)
      case 4: out.removeSubrange(at..<min(out.count, at + Int.random(in: 1...40, using: &random)))
      case 5: out.insert(contentsOf: (0..<Int.random(in: 1...40, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) }, at: at)
      default: out += [UInt8](repeating: 0xFF, count: Int.random(in: 1...64, using: &random))
      }
    }
    return out
  }

  @Test func bytesChangedAtRandomAreRefusedOrReadAndNeverStopTheApp() throws {
    let built = try Packs.built(Packs.world(perCorner: 60), samples: 2); defer { built.clean() }
    let source = HostedRoadPackFolder(built.out)
    let directory = Array(try Data(contentsOf: built.out.appending(path: HostedPlacePack.directoryName)))
    var random = Seeded(state: 31_337)
    var opened = 0, refused = 0
    // 1. The directory: whatever opens is asked a question over everything it lists.
    for _ in 0..<8_000 {
      let bytes = Self.changed(directory, &random)
      guard let pack = try? HostedPlacePack(directory: Data(bytes), source: source) else { refused += 1; continue }
      opened += 1
      _ = pack.chunks([.world, Packs.e7(9, 19, 11, 21)], groups: Set(HostedPlacePack.Group.allCases))
      let reader = try OfflinePlaceStore(pack: pack, at: built.out).reader()
      _ = try? reader.landmarks(in: Packs.e7(9.9, 19.9, 10.1, 20.1), minRank: 0, squares: true)
      _ = try? reader.airports(in: .world)
      _ = try? reader.placeName(at: try GeoCoordinate(latitude: 10.01, longitude: 20.01))
    }
    #expect(refused > 5_000 && opened > 50, "\(refused) refused, \(opened) opened")

    // 2. Blocks as they are unpacked: places, airports and names.
    let session = HostedPlacePack.Session(built.pack)
    var blocks: [(entry: HostedPlacePack.Entry, raw: [UInt8])] = []
    for entry in built.pack.entries.prefix(60) { blocks.append((entry, try session.block(entry))) }
    var read = 0, thrown = 0
    for turn in 0..<12_000 {
      let block = blocks[turn % blocks.count]
      let bytes = Self.changed(block.raw, &random)
      do {
        if block.entry.group == .airport { _ = try HostedPlacePack.decodeAirports(bytes, block.entry) } else { _ = try HostedPlacePack.decodePlaces(bytes, block.entry) }
        read += 1
      } catch { thrown += 1 }
      _ = try? HostedPlacePack.decodeNames(bytes)
    }
    #expect(thrown > 6_000 && read > 200, "\(thrown) thrown, \(read) read")
    let names = try #require(built.pack.names.first)
    let (index, _) = try #require(names.blocks.min { $0.key < $1.key })
    let stored = try session.names(names, entry: index)
    #expect(!stored.isEmpty)
    var rows: [OfflineNames] = []
    for turn in 0..<40 { rows.append(OfflineNames(name: "Name \(turn)", ko: turn % 3 == 0 ? "이름 \(turn)" : turn % 3 == 1 ? "Name \(turn)" : nil)) }
    let raw = try #require(HostedPlacePack.encodeNames(rows, language: "ko")).raw
    #expect(try HostedPlacePack.decodeNames(raw).count == 27)
    for _ in 0..<4_000 { _ = try? HostedPlacePack.decodeNames(Self.changed(raw, &random)) }
  }
}
