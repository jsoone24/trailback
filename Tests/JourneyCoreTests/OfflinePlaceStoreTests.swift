import CSQLite
import Foundation
import Testing

@testable import JourneyCore

/// The offline place store, built from small synthetic OPL and GeoJSON written here; no osmium, no planet file.
struct OfflinePlaceStoreTests {
  // MARK: Synthetic data

  static func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "place-store-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// A point `a` thousandths of a degree north of 10° and `b` east of 20°, as OPL "x… y…".
  static func xy(_ a: Int, _ b: Int) -> String { "x\(degrees(20_000 + b))y\(degrees(10_000 + a))" }
  /// The same as a node's two fields.
  static func node(_ a: Int, _ b: Int) -> String { "x\(degrees(20_000 + b)) y\(degrees(10_000 + a))" }
  static func degrees(_ thousandths: Int) -> String {
    let sign = thousandths < 0 ? "-" : ""
    let value = abs(thousandths)
    return "\(sign)\(value / 1000).\(String(format: "%03d", value % 1000))"
  }
  static func point(_ a: Int, _ b: Int) -> E7Point { E7Point(lat: Int32(100_000_000 + a * 10_000), lon: Int32(200_000_000 + b * 10_000)) }
  static func coordinate(_ a: Int, _ b: Int) -> GeoCoordinate { try! GeoCoordinate(latitude: 10 + Double(a) / 1000, longitude: 20 + Double(b) / 1000) }

  /// One `osmium export` GeoJSON line.
  static func feature(_ type: String, _ id: Int64, _ tags: [String: String], point: (Double, Double)? = nil, rings: [[(Double, Double)]]? = nil) -> String {
    var properties: [String: Any] = ["@type": type, "@id": id]
    for (key, value) in tags { properties[key] = value }
    let geometry: [String: Any]
    if let point { geometry = ["type": "Point", "coordinates": [point.1, point.0]] }
    else { geometry = ["type": "MultiPolygon", "coordinates": [rings!.map { ring in ring.map { [$0.1, $0.0] } }]] }
    let data = try! JSONSerialization.data(withJSONObject: ["type": "Feature", "geometry": geometry, "properties": properties], options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }
  /// A closed square ring `size` thousandths of a degree across, its south-west corner at (a, b) thousandths.
  static func square(_ a: Double, _ b: Double, _ size: Double) -> [(Double, Double)] {
    let s = 10 + a / 1000, w = 20 + b / 1000, n = s + size / 1000, e = w + size / 1000
    return [(s, w), (s, e), (n, e), (n, w), (s, w)]
  }

  static func build(transit: String = "", places: [String] = [], areas: [String] = [], in folder: URL, meta: [String: String] = [:],
                    width: Int = RoutingTuning.workers, batchSize: Int = 4096) throws -> (OfflinePlaceStore, OfflinePlaceStoreBuilder.Counts) {
    let url = folder.appending(path: OfflinePlaceStore.fileName)
    let builder = try OfflinePlaceStoreBuilder(store: url, temporaryFolder: folder.appending(path: "work"))
    // Fed in small pieces, so lines arrive split across chunks.
    let bytes = Array(transit.utf8)
    var start = 0
    while start < bytes.count {
      let end = min(bytes.count, start + 7)
      try builder.feedTransit(Data(bytes[start..<end])); start = end
    }
    try builder.finishTransit(width: width, batchSize: batchSize)
    try builder.feedPlaces(Data(places.joined(separator: "\n").utf8))
    if !areas.isEmpty { try builder.feedAreas(Data(areas.joined(separator: "\n").utf8)) }
    let counts = try builder.finish(meta: ["coverage": "-900000000,-1800000000,900000000,1800000000", "osm_base": "2000-01-01T00:00:00Z"].merging(meta) { $1 })
    return (try OfflinePlaceStore.open(url), counts)
  }

  static func query(_ url: URL, _ sql: String) -> [[String]] {
    var db: OpaquePointer?
    sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    sqlite3_prepare_v2(db, sql, -1, &statement, nil)
    defer { sqlite3_finalize(statement) }
    var rows: [[String]] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      rows.append((0..<sqlite3_column_count(statement)).map { sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? "NULL" })
    }
    return rows
  }

  /// A subway line 7 with four stops A–D along 1–4 east, in a stop area named "Central" around B.
  static let subway = """
    n1 Tpublic_transport=stop_position,name=A \(node(0, 0))
    n2 Tpublic_transport=stop_position,name=B \(node(0, 10))
    n3 Tpublic_transport=stop_position,name=C,name:ko=%c528% \(node(0, 20))
    n4 Tpublic_transport=stop_position,name=D \(node(0, 30))
    n5 Trailway=station,name=B%20%Station \(node(1, 10))
    w10 Trailway=subway Nn1\(xy(0, 0)),n11\(xy(0, 5)),n2\(xy(0, 10))
    w11 Trailway=subway Nn3\(xy(0, 20)),n12\(xy(0, 15)),n2\(xy(0, 10))
    w12 Trailway=subway Nn3\(xy(0, 20)),n4\(xy(0, 30))
    r100 Ttype=route,route=subway,ref=7,name=Line%20%7:%20%A%20%=>%20%D,from=A,to=D Mn1@stop,w10@,n2@stop_entry_only,w11@,n3@stop,w12@,n4@stop
    r200 Ttype=public_transport,public_transport=stop_area Mn2@stop,n5@
    r300 Ttype=route_master,route_master=subway,name=Metro%20%7,name:ko=7%d638%%c120%,colour=%23%ff0000,network=City Mr100@
    """

  // MARK: OPL

  @Test func relationMembersReadEscapedRoles() {
    let text = Array("Mn1@stop%5f%entry_only,w2@platform%20%x,w3@backward,r4@,n5@hail%2c%ride".utf8)
    let members = text.withUnsafeBufferPointer { OfflinePlaceStoreBuilder.members($0, 1, $0.count) }
    #expect(members.map(\.id) == [1, 2, 3, 4, 5])
    #expect(members.map(\.type) == [0, 1, 1, 2, 0])
    #expect(members.map(\.role) == [.stop, .platform, .backward, .none, .other])
  }

  @Test func routeMasterAfterItsRouteStillGivesNamesAndColour() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, counts) = try Self.build(transit: Self.subway, in: folder)
    #expect(counts.linesByMode["subway"] == 1)
    let line = try store.line(100)
    #expect(line.master == 300)
    #expect(line.masterNames == OfflineNames(name: "Metro 7", ko: "7호선", en: nil))
    #expect(line.colour == "#ff0000")
    #expect(line.network == "City")
    #expect(line.names.ko == "7호선")
    #expect(line.ref == "7" && line.from == "A" && line.to == "D")
  }

  @Test func lineJoinsReversedWaysAndMeasuresStopsAlongIt() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Self.build(transit: Self.subway, in: folder)
    let line = try store.line(100)
    let geometry = try #require(line.geometry)
    #expect(geometry.count == 1)
    #expect(geometry[0].first == Self.point(0, 0) && geometry[0].last == Self.point(0, 30))
    #expect(line.stops.map { $0.stop.names.name } == ["A", "B", "C", "D"])
    let along = line.stops.compactMap(\.along)
    // 0.01° of longitude at 10°N is about 1096 m.
    #expect(along.count == 4)
    #expect(abs(along[1] - 1096) < 5 && abs(along[2] - 2193) < 8 && abs(along[3] - 3289) < 10)
    #expect(abs(Double(line.lengthMetres ?? 0) - 3289) < 10)
  }

  @Test func aGapStartsANewPartAndPartsAreNeverBridged() {
    let a = (points: [Self.point(0, 0), Self.point(0, 10)], direction: OfflinePlaceGeometry.Direction.either)
    let b = (points: [Self.point(0, 20), Self.point(0, 10)], direction: OfflinePlaceGeometry.Direction.either)
    let gap = (points: [Self.point(5, 40), Self.point(5, 50)], direction: OfflinePlaceGeometry.Direction.backward)
    let parts = OfflinePlaceGeometry.assemble([a, b, gap])
    #expect(parts == [[Self.point(0, 0), Self.point(0, 10), Self.point(0, 20)], [Self.point(5, 50), Self.point(5, 40)]])
    // The first way is turned when the second meets its start.
    let turned = OfflinePlaceGeometry.assemble([(points: [Self.point(0, 10), Self.point(0, 0)], direction: .either), b])
    #expect(turned == [[Self.point(0, 0), Self.point(0, 10), Self.point(0, 20)]])
    let along = OfflinePlaceGeometry.project(Self.point(5, 45), onto: parts)
    #expect(along?.part == 1)
    // Between two distances on the first part, in travel order from the first to the second.
    let slice = OfflinePlaceGeometry.slice(parts, from: 2000, to: 500)
    #expect(slice.count == 1 && slice[0].count == 3 && slice[0][1] == Self.point(0, 10))
    #expect(slice[0].first!.lon > slice[0].last!.lon)
  }

  @Test func stopAreaNamesTheStationOfItsStops() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, counts) = try Self.build(transit: Self.subway, in: folder)
    #expect(counts.stopAreas == 1)
    let b = try #require(store.line(100).stops.first { $0.stop.names.name == "B" })
    #expect(b.stop.station == Int64(200 * 4 + 2))
    let near = try store.stops(near: Self.coordinate(0, 10), radius: 300, modes: .subway)
    let area = try #require(near.first { $0.kind == .stopArea })
    // The area has no name, so it takes its station's.
    #expect(area.names.name == "B Station")
    #expect(near.first?.names.name == "B")
  }

  @Test func busLinesKeepWaysAndStopsButNoGeometry() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let transit = Self.subway + """

      n20 Thighway=bus_stop,name=Gate \(Self.node(2, 0))
      n21 Thighway=bus_stop,name=Market \(Self.node(2, 30))
      r400 Ttype=route,route=bus,ref=42 Mn20@platform,w900@,w901@,n21@platform_exit_only
      r400 Ttype=route,route=bus,ref=42
      """
    let (store, counts) = try Self.build(transit: transit, in: folder)
    // Read twice (also as a member another relation pulled in), it is one line.
    #expect(counts.linesByMode["bus"] == 1)
    let bus = try store.line(400)
    #expect(bus.geometry == nil)
    #expect(bus.stops.map { $0.stop.names.name } == ["Gate", "Market"])
    #expect(bus.stops.allSatisfy { $0.isPlatform && $0.along == nil })
    #expect(try store.lines(onWays: [900, 901, 10], modes: .bus) == [400: [900, 901]])
    #expect(try store.lines(onWays: [10], modes: .rail) == [100: [10]])
    #expect(try store.lines(servingStopsNear: Self.coordinate(2, 0), Self.coordinate(2, 30), radius: 300, modes: .bus).map(\.id) == [400])
    #expect(try store.lines(servingStopsNear: Self.coordinate(0, 0), Self.coordinate(0, 20), radius: 300, modes: .rail).map(\.id) == [100])
    #expect(try store.stops(near: Self.coordinate(2, 0), radius: 100, modes: .bus).first?.modes.contains(.bus) == true)
  }

  @Test func aLineAcrossTheAntimeridianHasTwoBoxes() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let transit = """
      n1 Tamenity=ferry_terminal,name=West x179.9 y-17
      n2 Tamenity=ferry_terminal,name=East x-179.9 y-17
      w5 Troute=ferry Nn1x179.9y-17,n2x-179.9y-17
      r6 Ttype=route,route=ferry Mn1@stop,w5@,n2@stop
      """
    let (store, _) = try Self.build(transit: transit, in: folder)
    let boxes = Self.query(store.url, "SELECT id, min_lon, max_lon FROM line_box ORDER BY id")
    #expect(boxes == [["\(-(6 << 12))", "-1800000000", "-1799000000"], ["\(6 << 12)", "1799000000", "1800000000"]])
    let line = try store.line(6)
    #expect(line.stops.count == 2)
    #expect((line.lengthMetres ?? 0) < 30_000)
  }

  @Test func linesWorkedOutSideBySideWriteTheSameRowsAsOneAtATime() throws {
    // A ring line, a platform no node tag names shared by lines in different batches, a stop and a way
    // that are missing, a bus line and a line across the antimeridian.
    let transit = Self.subway + """

      n13 Tpublic_transport=stop_position,name=E \(Self.node(5, 10))
      w13 Trailway=subway Nn3\(Self.xy(0, 20)),n13\(Self.xy(5, 10)),n1\(Self.xy(0, 0))
      r500 Ttype=route,route=subway,ref=R Mn1@stop,w10@,n2@stop,w11@,n3@stop,w13@,n13@stop,n1@stop
      n20 Thighway=bus_stop,name=Gate \(Self.node(2, 0))
      n30 \(Self.node(2, 15))
      r400 Ttype=route,route=bus,ref=42 Mn20@platform,n30@platform,w900@,n999@platform
      r401 Ttype=route,route=tram Mn30@platform,n20@platform,w10@,w998@forward
      n41 Tamenity=ferry_terminal,name=West x179.9 y-17
      n42 Tamenity=ferry_terminal,name=East x-179.9 y-17
      w45 Troute=ferry Nn41x179.9y-17,n42x-179.9y-17
      r46 Ttype=route,route=ferry Mn41@stop,w45@,n42@stop
      r47 Ttype=route,route=ferry Mw999@
      r48 Ttype=route,route=subway Mn999@stop
      """
    func rows(width: Int, batchSize: Int) throws -> ([[[String]]], OfflinePlaceStoreBuilder.Counts) {
      let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
      let (store, counts) = try Self.build(transit: transit, in: folder, width: width, batchSize: batchSize)
      let tables = ["SELECT * FROM line ORDER BY id", "SELECT * FROM line_stop ORDER BY line, seq", "SELECT * FROM line_way ORDER BY way, line",
                    "SELECT * FROM line_box ORDER BY id", "SELECT * FROM stop ORDER BY id"]
      return (tables.map { Self.query(store.url, $0) }, counts)
    }
    let (plain, plainCounts) = try rows(width: 1, batchSize: 4096)
    #expect(plainCounts.linesIn == 7 && plainCounts.missingStops == 2 && plainCounts.missingWays == 2 && plainCounts.linesDropped == 1)
    #expect(plain[1].contains { $0[0] == "500" && $0[1] == "4" })
    for (width, batchSize) in [(4, 2), (4, 4096), (1, 2)] {
      let (found, counts) = try rows(width: width, batchSize: batchSize)
      #expect(found == plain, "width \(width), batch \(batchSize)")
      #expect(counts == plainCounts)
    }
  }

  // MARK: Places

  static var places: [String] {
    [
      // A park with a pond, and a museum inside it.
      feature("relation", 50, ["leisure": "park", "name": "Big Park", "name:en": "Big Park", "wikidata": "Q2"],
              rings: [square(0, 0, 10), square(6, 6, 2)]),
      feature("way", 51, ["tourism": "museum", "name": "Art Museum", "name:ko": "미술관", "wikidata": "Q3", "wikipedia": "en:Art"],
              rings: [square(1, 1, 2)]),
      feature("node", 52, ["tourism": "artwork", "name": "Statue"], point: (10.004, 20.004)),
      feature("node", 53, ["historic": "memorial", "memorial": "plaque", "name": "Plaque"], point: (10.004, 20.005)),
      feature("node", 54, ["tourism": "attraction"], point: (10.004, 20.006)),
      feature("node", 55, ["historic": "monument", "name": "Old Monument", "name:de": "Denkmal", "name:fr": "Monument"], point: (10.005, 20.005)),
      feature("node", 56, ["place": "city", "name": "Testville", "name:ko": "테스트시", "population": "120 000"], point: (10.02, 20.02)),
      feature("node", 57, ["place": "neighbourhood", "name": "Old Quarter"], point: (10.03, 20.03)),
      feature("way", 58, ["aeroway": "aerodrome", "iata": "TST", "icao": "XTST", "name": "Test Airport", "aerodrome:type": "international"],
              rings: [square(50, 50, 20)]),
      // 0.05° square: about 30 km², a region.
      feature("relation", 59, ["leisure": "park", "name": "Huge Park"], rings: [square(-100, -100, 50)]),
      feature("way", 60, ["building": "yes"], rings: [square(3, 3, 1)]),
    ]
  }

  /// Outlines of the area stage, around 0.3°–0.7° north-east of the places above (beyond the city's reach).
  static var areas: [String] {
    [
      feature("relation", 70, ["boundary": "administrative", "admin_level": "6", "name": "Testshire", "name:ko": "테스트 군"], rings: [square(300, 300, 300)]),
      feature("relation", 71, ["boundary": "administrative", "admin_level": "4", "name": "Big State"], rings: [square(200, 200, 500)]),
      // A whole country, and a boundary with no level: not kept.
      feature("relation", 72, ["boundary": "administrative", "admin_level": "2", "name": "Testland"], rings: [square(-500, -500, 1500)]),
      feature("relation", 73, ["boundary": "administrative", "name": "Levelless"], rings: [square(300, 300, 100)]),
      feature("relation", 74, ["boundary": "national_park", "name": "Test Wilds", "wikidata": "Q9", "name:en": "Test Wilds", "name:de": "Testwildnis"],
              rings: [square(380, 380, 40)]),
      feature("way", 75, ["leisure": "nature_reserve", "name": "Small Reserve"], rings: [square(390, 390, 5)]),
      feature("relation", 76, ["place": "island", "name": "Test Isle"], rings: [square(500, 500, 30)]),
      // A boundary that also says it is a town is an administrative area here, never a settlement.
      feature("relation", 77, ["boundary": "administrative", "admin_level": "8", "place": "town", "name": "Boundtown"], rings: [square(600, 600, 20)]),
      // An archipelago mapped as a point names nothing; an unnamed reserve is not kept.
      feature("node", 78, ["place": "archipelago", "name": "Test Isles"], point: (10.5, 20.5)),
      feature("way", 80, ["boundary": "protected_area"], rings: [square(450, 450, 5)]),
      // The place stage kept this islet already.
      feature("way", 79, ["place": "islet", "name": "Rock"], rings: [square(700, 700, 1)]),
    ]
  }

  @Test func theAreaStageKeepsOnlyNamedOutlinesAsAreasAndNeverTwice() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let rock = Self.feature("way", 79, ["place": "islet", "name": "Rock"], rings: [Self.square(700, 700, 1)])
    let (store, counts) = try Self.build(places: Self.places + [rock], areas: Self.areas, in: folder)
    #expect(counts.featuresAccounted == counts.featuresIn)
    #expect(counts.areas == 6 && counts.droppedDuplicate == 1)
    let rows = Self.query(store.url, "SELECT osm, class FROM place WHERE class BETWEEN 11 AND 15 ORDER BY osm").map { $0.joined(separator: ":") }
    let island = OfflinePlaceClass.island.rawValue, islet = OfflinePlaceClass.islet.rawValue
    let admin = OfflinePlaceClass.adminArea.rawValue, protected = OfflinePlaceClass.protectedArea.rawValue
    #expect(rows == ["\(70 * 4 + 2):\(admin)", "\(71 * 4 + 2):\(admin)", "\(74 * 4 + 2):\(protected)", "\(75 * 4 + 1):\(protected)",
                     "\(76 * 4 + 2):\(island)", "\(77 * 4 + 2):\(admin)", "\(79 * 4 + 1):\(islet)"])
    // Every one keeps its outline.
    #expect(Self.query(store.url, "SELECT count(*) FROM place WHERE class BETWEEN 13 AND 15 AND footprint IS NULL") == [["0"]])
    #expect(Self.query(store.url, "SELECT value FROM meta WHERE key = 'areas'") == [["6"]])
  }

  /// Where no settlement reaches, a spot is named by what holds it: an airport, else the best known
  /// protected area or island, else the smallest administrative area; a settlement's name is never replaced.
  @Test func aSpotNoSettlementReachesIsNamedByTheAreaThatHoldsIt() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let field = Self.feature("way", 81, ["aeroway": "aerodrome", "iata": "FFD", "name": "Far Field", "name:ko": "먼 비행장"], rings: [Self.square(550, 550, 10)])
    // An administrative area over the city and the museum.
    let ward = Self.feature("relation", 82, ["boundary": "administrative", "admin_level": "9", "name": "Inner Ward"], rings: [Self.square(-5, -5, 100)])
    let (store, _) = try Self.build(places: Self.places + [field], areas: Self.areas + [ward], in: folder)
    // Settlements and landmarks name what they named before.
    #expect(try store.placeName(at: Self.coordinate(2, 2))?.name == "미술관")
    #expect(try store.placeName(at: Self.coordinate(40, 40))?.name == "테스트시")
    // The smallest administrative area: the county, not the state around it.
    let county = try #require(try store.placeName(at: Self.coordinate(350, 350)))
    #expect(county.name == "테스트 군" && county.placeClass == .adminArea && county.settlement == nil && county.names.name == "Testshire")
    #expect(try store.placeName(at: Self.coordinate(650, 650))?.name == "Big State")
    // A boundary that is also tagged a town is a smaller administrative area, never a settlement.
    #expect(try store.placeName(at: Self.coordinate(610, 610)).map { [$0.name, "\($0.placeClass)"] } == ["Boundtown", "adminArea"])
    // A protected area or island before the administrative area; of two protected areas the better known.
    #expect(try store.placeName(at: Self.coordinate(392, 392)).map { [$0.name, "\($0.placeClass)"] } == ["Test Wilds", "protectedArea"])
    #expect(try store.placeName(at: Self.coordinate(410, 410))?.name == "Test Wilds")
    #expect(try store.placeName(at: Self.coordinate(510, 510))?.name == "Test Isle")
    // An airport before every area; its key is the airport's.
    let airport = try #require(try store.placeName(at: Self.coordinate(555, 555)))
    #expect(airport.name == "먼 비행장" && airport.placeClass == .aerodrome && airport.key == 81 * 4 + 1)
    // Outside every outline, and in a dropped country: nothing.
    #expect(try store.placeName(at: Self.coordinate(800, 800)) == nil)
    #expect(try store.placeName(at: Self.coordinate(-400, -400)) == nil)
  }

  /// A spot in a hole of an outline is outside it; an outline in two parts either side of the 180°
  /// line holds only what its parts hold, never the rest of the world at its latitudes.
  @Test func anAreasHolesAndPartsAcrossTheDateLineHoldOnlyWhatTheyCover() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let holed = Self.feature("relation", 90, ["boundary": "protected_area", "name": "Holed Reserve"],
                             rings: [Self.square(1_000, 1_000, 200), Self.square(1_080, 1_080, 40)])
    func ring(_ s: Double, _ w: Double, _ n: Double, _ e: Double) -> [[Double]] { [[w, s], [e, s], [e, n], [w, n], [w, s]] }
    let geometry: [String: Any] = ["type": "MultiPolygon", "coordinates": [[ring(-30, 179.9, -29.9, 180)], [ring(-30, -180, -29.9, -179.9)]]]
    let properties: [String: Any] = ["@type": "relation", "@id": 91, "boundary": "administrative", "admin_level": "4", "name": "Dateline Isles"]
    let data = try JSONSerialization.data(withJSONObject: ["type": "Feature", "geometry": geometry, "properties": properties], options: [.sortedKeys])
    let (store, _) = try Self.build(areas: [holed, String(decoding: data, as: UTF8.self)], in: folder)
    #expect(try store.placeName(at: Self.coordinate(1_010, 1_010))?.names.name == "Holed Reserve")
    #expect(try store.placeName(at: Self.coordinate(1_100, 1_100)) == nil)
    #expect(try store.placeName(at: try GeoCoordinate(latitude: -29.95, longitude: 179.95))?.names.name == "Dateline Isles")
    #expect(try store.placeName(at: try GeoCoordinate(latitude: -29.95, longitude: -179.95))?.names.name == "Dateline Isles")
    for longitude in [-120.0, 0, 20, 179.85] {
      #expect(try store.placeName(at: try GeoCoordinate(latitude: -29.95, longitude: longitude)) == nil, "\(longitude)")
    }
  }

  /// An island holds the spot more closely than the archipelago it belongs to, however better known
  /// the archipelago is.
  @Test func aSpotOnAnIslandIsNamedByTheIslandNotItsArchipelago() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let group = Self.feature("relation", 92, ["place": "archipelago", "name": "Far Isles", "wikidata": "Q7", "wikipedia": "en:Far Isles",
                                              "name:en": "Far Isles", "name:de": "Ferninseln", "name:fr": "Îles Lointaines"],
                             rings: [Self.square(2_000, 2_000, 300)])
    let isle = Self.feature("way", 93, ["place": "island", "name": "Little Isle"], rings: [Self.square(2_100, 2_100, 20)])
    let (store, _) = try Self.build(areas: [group, isle], in: folder)
    #expect(try store.placeName(at: Self.coordinate(2_110, 2_110))?.names.name == "Little Isle")
    #expect(try store.placeName(at: Self.coordinate(2_010, 2_010))?.names.name == "Far Isles")
  }

  @Test func anAreaOutlineIsKeptFinerThanAPlacesFootprint() {
    // A jagged ring of 1,500 points about 20 km across, each a kilometre in or out: more than a place
    // keeps, fewer than an area may.
    let ring = (0...1_500).map { index -> E7Point in
      let angle = Double(index % 1_500) / 1_500 * 2 * .pi, radius = index % 2 == 0 ? 0.09 : 0.08
      return E7Point(latitude: 10 + radius * sin(angle), longitude: 20 + radius * cos(angle))
    }
    let parts = [E7Part(points: ring, inner: false)]
    let area = OfflinePlaceGeometry.area(parts)
    let place = OfflinePlaceGeometry.simplifyFootprint(parts, area: area, maximum: OfflinePlaceStoreBuilder.footprintVertices)
    let outline = OfflinePlaceGeometry.simplifyFootprint(parts, area: area, maximum: OfflinePlaceStoreBuilder.areaFootprintVertices)
    let placeCount = place?.reduce(0) { $0 + $1.points.count } ?? 0, outlineCount = outline?.reduce(0) { $0 + $1.points.count } ?? 0
    #expect(placeCount <= 512 && outlineCount > 1_000)
  }

  @Test func onlyAnOutlineOfAnAreaKindIsAnAreaAndAnAdminAreaNeedsALevelOfThreeOrMore() {
    func area(_ tags: [String: String]) -> OfflinePlaceClass? { OfflinePlaceClass.area { tags[$0] } }
    #expect(area(["boundary": "administrative", "admin_level": "3"]) == .adminArea)
    #expect(area(["boundary": "administrative", "admin_level": "10"]) == .adminArea)
    #expect(area(["boundary": "administrative", "admin_level": "2"]) == nil)
    #expect(area(["boundary": "administrative"]) == nil)
    #expect(area(["boundary": "protected_area"]) == .protectedArea && area(["leisure": "nature_reserve"]) == .protectedArea)
    #expect(area(["place": "archipelago", "boundary": "national_park"]) == .archipelago)
    #expect(area(["leisure": "park"]) == nil && area(["place": "town"]) == nil)
    // None of them is a settlement, so Wikidata never gives one a town's labels.
    for placeClass in [OfflinePlaceClass.protectedArea, .archipelago, .adminArea, .aerodrome] {
      #expect(!placeClass.isSettlement && !placeClass.isLandmark && OfflinePlaceWikidataNames.side(of: placeClass) == nil)
    }
  }

  @Test func aWikidataLineGivesTheReadableLabelsOfAWantedItem() {
    let line = #"{"type":"item","id":"Q2","labels":{"ko":{"language":"ko","value":"큰 공원"},"en":{"language":"en","value":"Big Park"}}},"#
    let named = OfflinePlaceWikidataNames.names(line: Array(line.utf8), wanted: [2])
    #expect(named?.0 == 2 && named?.1 == .init(ko: "큰 공원", en: "Big Park"))
    // Not wanted, or a Korean label that is not Korean: nothing, or only what reads.
    #expect(OfflinePlaceWikidataNames.names(line: Array(line.utf8), wanted: [20]) == nil)
    let copied = #"{"type":"item","id":"Q20","labels":{"ko":{"language":"ko","value":"Big Park"}}},"#
    #expect(OfflinePlaceWikidataNames.names(line: Array(copied.utf8), wanted: [20]) == nil)
    #expect(OfflinePlaceWikidataNames.names(line: Array("[".utf8), wanted: [2]) == nil)
    #expect(OfflinePlaceWikidataNames.item("Q42;Q7") == 42 && OfflinePlaceWikidataNames.item("42") == nil)
  }

  @Test func wikidataNamesFillOnlyTheMissingNamesUnderANewBuild() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Self.build(places: Self.places, in: folder)
    // Big Park (Q2) has no Korean name; Art Museum (Q3) has one and no English name.
    #expect(try OfflinePlaceWikidataNames.wanted(in: store.url) == [2, 3])
    let filled = try OfflinePlaceWikidataNames.fill(store.url, with: [2: .init(ko: "큰 공원", en: "Other Park"), 3: .init(ko: "다른 이름", en: "Art Museum")],
                                                    source: "test-dump", temporaryFolder: folder.appending(path: "work"))
    #expect(filled == .init(ko: 1, en: 1))
    let rows = Self.query(store.url, "SELECT name, name_ko, name_en FROM place WHERE wikidata IN ('Q2','Q3') ORDER BY wikidata")
    #expect(rows == [["Big Park", "큰 공원", "Big Park"], ["Art Museum", "미술관", "Art Museum"]])
    let reopened = try OfflinePlaceStore.open(store.url)
    #expect(reopened.buildID != store.buildID && reopened.buildID.count == 64)
    #expect(!FileManager.default.fileExists(atPath: store.url.path + ".part"))
    #expect(try OfflinePlaceWikidataNames.wanted(in: store.url).isEmpty)
  }

  @Test func aPlaceWithoutAWikidataTagTakesTheNamesOfTheItemOfItsNameNearIt() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Self.build(places: Self.places, in: folder)
    let unlinked = try OfflinePlaceWikidataNames.unlinked(in: store.url)
    func item(_ id: Int, ko: String, latitude: Double, label: String = "Old Quarter") -> [UInt8] {
      Array(#"{"type":"item","id":"Q\#(id)","labels":{"en":{"language":"en","value":"\#(label)"},"ko":{"language":"ko","value":"\#(ko)"}},"claims":{"P625":[{"mainsnak":{"datavalue":{"value":{"latitude":\#(latitude),"longitude":20.03}}}}]}},"#.utf8)
    }
    // Old Quarter (10.03, 20.03) has neither tag nor Korean name: an item of its name 110 m off matches,
    // one 50 km off or of another name does not.
    let near = OfflinePlaceWikidataNames.matches(line: item(9, ko: "옛 구역", latitude: 10.031), unlinked: unlinked)
    #expect(near.count == 1 && near.first?.names == .init(ko: "옛 구역", en: "Old Quarter"))
    #expect(OfflinePlaceWikidataNames.matches(line: item(10, ko: "먼 구역", latitude: 10.5), unlinked: unlinked).isEmpty)
    #expect(OfflinePlaceWikidataNames.matches(line: item(11, ko: "다른 곳", latitude: 10.03, label: "New Quarter"), unlinked: unlinked).isEmpty)
    // Two items that disagree give no Korean name; one gives it to the store under the same name only.
    let twice = near + OfflinePlaceWikidataNames.matches(line: item(12, ko: "다른 구역", latitude: 10.0301), unlinked: unlinked)
    #expect(OfflinePlaceWikidataNames.resolve(twice).isEmpty)
    let filled = try OfflinePlaceWikidataNames.fill(store.url, byName: OfflinePlaceWikidataNames.resolve(near), source: "test",
                                                    temporaryFolder: folder.appending(path: "work"))
    #expect(filled == .init(ko: 1, en: 0))
    #expect(Self.query(store.url, "SELECT name_ko, name_en IS NULL FROM place WHERE name = 'Old Quarter'") == [["옛 구역", "1"]])
    #expect(try OfflinePlaceStore.open(store.url).buildID != store.buildID)
    // The names are marked as not OpenStreetMap's own, and a match is kept in a file as it was found.
    #expect(Self.query(store.url, "SELECT CAST(flags & 60 AS TEXT) FROM place WHERE name = 'Old Quarter'") == [["16"]])
    #expect(Self.query(store.url, "SELECT count(*) FROM place WHERE flags & 60 != 0") == [["1"]])
    // A second fill by name replaces the first: with no match the name it gave is gone, OSM's stay.
    try OfflinePlaceWikidataNames.fill(store.url, byName: [], source: "test", temporaryFolder: folder.appending(path: "work"))
    #expect(Self.query(store.url, "SELECT count(*) FROM place WHERE flags & 48 != 0") == [["0"]])
    #expect(Self.query(store.url, "SELECT name_ko IS NULL, name_en IS NULL FROM place WHERE name = 'Old Quarter'") == [["1", "1"]])
    let kept = try #require(near.first)
    #expect(kept.english == "Old Quarter" && OfflinePlaceWikidataNames.NameMatch(line: Substring(kept.line)) == kept)
  }

  @Test func aNameIsTakenOnlyFromAnItemThatIsThePlace() {
    typealias Names = OfflinePlaceWikidataNames
    func match(_ place: Int32, _ item: Int64, _ label: String, ko: String?, english: String?, kinds: [Int64] = [1]) -> Names.NameMatch {
      .init(place: place, item: item, label: label, names: .init(ko: ko, en: english), english: english, kinds: kinds)
    }
    #expect(Names.standing(of: "Old Quarter", to: "Old Quarter") == .same)
    #expect(Names.standing(of: "old-quarter", to: "Old Quarter") == .same)
    #expect(Names.standing(of: "Old Quarter, Test Region", to: "Old Quarter") == .qualified)
    #expect(Names.standing(of: "Old Quarter (Test City)", to: "Old Quarter") == .qualified)
    #expect(Names.standing(of: "Old Quarter railway station", to: "Old Quarter") == .longer)
    #expect(Names.standing(of: "Quarter", to: "Old Quarter") == .shorter)
    #expect(Names.standing(of: "Vieux Carré", to: "Old Quarter") == .other)
    #expect(Names.standing(of: nil, to: "Old Quarter") == .unlabelled)
    // Five items of kind 77 are named "<place> Halt"; a sixth of that kind has the bare name as its label.
    var matches = (1...5).map { match(Int32($0), Int64(100 + $0), "Place \($0)", ko: "곳 \($0) 정거장", english: "Place \($0) Halt", kinds: [77]) }
    matches.append(match(6, 106, "Place 6", ko: "곳 6 정거장", english: "Place 6", kinds: [77, 1]))
    // The place itself, one told apart by its region, one under another name with a region, one without English.
    matches.append(match(7, 107, "Place 7", ko: "곳 7", english: "Place 7"))
    matches.append(match(8, 108, "Place 8", ko: "곳 8", english: "Place 8 (Test Region)"))
    matches.append(match(9, 109, "곳 9", ko: nil, english: "Place Nine, Test Region"))
    matches.append(match(10, 110, "Place 10", ko: "곳 10", english: nil))
    // Something named after a part of the place's name.
    matches.append(match(11, 111, "Upper Place 11", ko: "곳 11", english: "Place 11"))
    #expect(Names.kindsNamedAfterPlaces(matches) == [77])
    let taken = Names.resolve(matches)
    // Only the Korean name is taken; the place matched by "곳 9" has none, so it takes nothing.
    #expect(taken.map(\.place) == [7, 8, 10])
    #expect(taken.map(\.names) == [.init(ko: "곳 7", en: nil), .init(ko: "곳 8", en: nil), .init(ko: "곳 10", en: nil)])
    // A name in Latin letters takes nothing from an item labelled otherwise in English.
    #expect(Names.resolve([match(12, 112, "Nova Place", ko: "새 곳", english: "Glassworks of Elsewhere")]).isEmpty)
    #expect(Names.resolve([match(13, 113, "새 마을", ko: "새 마을", english: "New Village")]).map(\.names) == [.init(ko: "새 마을", en: nil)])
    #expect(Names.resolve([match(14, 114, "Lone", ko: "론 (마을)", english: "Lone")]).map(\.names) == [.init(ko: "론", en: nil)])
  }

  @Test func aTownTakesNoNameFromALandmarkOfItsNameNorALandmarkFromATown() {
    typealias Names = OfflinePlaceWikidataNames
    func match(_ place: Int32, kind: Int64) -> Names.NameMatch {
      .init(place: place, item: 1000 + Int64(place), label: "Name \(place)", names: .init(ko: "이름 \(place)", en: "Name \(place)"),
            english: "Name \(place)", kinds: [kind])
    }
    // Fifty towns matched to items of kind 5 and fifty parks to items of kind 6 teach which kind is which side.
    var matches: [Names.NameMatch] = [], classes: [Int32: OfflinePlaceClass] = [:]
    for n in 1...50 { matches.append(match(Int32(n), kind: 5)); classes[Int32(n)] = .village }
    for n in 51...100 { matches.append(match(Int32(n), kind: 6)); classes[Int32(n)] = .park }
    // A park matched to a town's item, a village matched to a park's item, an island to a town's item.
    matches += [match(101, kind: 5), match(102, kind: 6), match(103, kind: 5)]
    classes[101] = .park; classes[102] = .village; classes[103] = .island
    let sides = Names.kindSides(matches, classes: classes)
    #expect(sides.settlement == [5] && sides.other == [6])
    let taken = Set(Names.resolve(matches, classes: classes).map(\.place))
    #expect(taken == Set(1...100).union([103]))
    // Without classes nothing is judged by side.
    #expect(Set(Names.resolve(matches).map(\.place)) == Set(1...103))
  }

  @Test func featuresAreKeptRankedOrDroppedAsCounted() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, counts) = try Self.build(places: Self.places, in: folder)
    #expect(counts.featuresIn == 11)
    #expect(counts.featuresAccounted == counts.featuresIn)
    #expect(counts.airports == 1 && counts.droppedMinor == 2 && counts.droppedUnnamed == 1 && counts.droppedUnclassified == 1)
    #expect(counts.places == 6 && counts.regions == 1)
    let landmarks = try store.landmarks(in: E7Box(south: 99_000_000, west: 199_000_000, north: 101_000_000, east: 201_000_000), minRank: 0)
    let expected: [Int64] = [205, 202, 220, 238]
    #expect(landmarks.map(\.key) == expected)
    let museum = try #require(landmarks.first)
    #expect(museum.placeClass == .museum && museum.rank >= 60 && museum.names.ko == "미술관")
    #expect(museum.footprint?.count == 1)
    let park = try #require(landmarks.first { $0.key == 50 * 4 + 2 })
    #expect(park.footprint?.map(\.inner) == [false, true])
    #expect(abs(Double(park.areaSquareMetres) - (1_207_000 - 48_300)) < 20_000)
    #expect(landmarks.first { $0.key == 59 * 4 + 2 }?.isRegion == true)
    #expect(landmarks.first { $0.key == 55 * 4 }?.footprint == nil)
  }

  @Test func theMostSpecificFootprintNamesAPointBeforeANearerSettlement() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Self.build(places: Self.places, in: folder)
    // Inside the museum inside the park.
    let inMuseum = try #require(try store.placeName(at: Self.coordinate(2, 2)))
    #expect(inMuseum.name == "미술관" && inMuseum.placeClass == .museum && inMuseum.settlement == "테스트시")
    #expect(try store.placeName(at: Self.coordinate(2, 2), languages: ["en"])?.name == "Art Museum")
    // In the park, but in its pond: the hole is not the park, so the city names it.
    #expect(try store.placeName(at: Self.coordinate(7, 7))?.name == "테스트시")
    #expect(try store.placeName(at: Self.coordinate(5, 8))?.name == "Big Park")
    // The neighbourhood reaches 600 m; beyond it the city.
    #expect(try store.placeName(at: Self.coordinate(31, 31))?.name == "Old Quarter")
    #expect(try store.placeName(at: Self.coordinate(40, 40))?.name == "테스트시")
    // Beyond the city's 15 km nothing names it.
    #expect(try store.placeName(at: Self.coordinate(400, 400)) == nil)
  }

  /// A town whose own outline stops short of a spot that another town's outline holds never names
  /// the spot, nor a village outside the outline of the town that holds it; a town whose outline holds
  /// the spot comes before a nearer one whose outline only comes within the slack, and so does a city
  /// whose outline holds the spot though its point is beyond its reach; water past a town's
  /// edge that only the state around both holds stays the town's, and so does a park; a spot inside an
  /// airport is the airport's, with the town that reaches it.
  @Test func aTownAcrossABoundaryFromTheSpotDoesNotNameIt() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    func rect(_ south: Double, _ west: Double, _ north: Double, _ east: Double) -> [(Double, Double)] {
      [(south, west), (south, east), (north, east), (north, west), (south, west)]
    }
    func boundary(_ id: Int64, _ name: String, _ level: String, _ wikidata: String?, _ ring: [(Double, Double)]) -> String {
      var tags = ["boundary": "administrative", "admin_level": level, "name": name]
      tags["wikidata"] = wikidata
      return Self.feature("relation", id, tags, rings: [ring])
    }
    func settlement(_ id: Int64, _ place: String, _ name: String, _ wikidata: String?, _ lat: Double, _ lon: Double) -> String {
      var tags = ["place": place, "name": name]
      tags["wikidata"] = wikidata
      return Self.feature("node", id, tags, point: (lat, lon))
    }
    // 0.01° is about 1.1 km. Two towns side by side with a strip of open water between their outlines,
    // a park on the shore of that water, a village with an outline in the east town, a village with
    // none on the water, and a state around everything.
    let places = [
      settlement(1, "town", "Westerby", "Q9101", 10.000, 20.000), settlement(2, "town", "Easterby", "Q9102", 10.000, 20.080),
      // No Wikidata id on either side: the village's outline is told by its name and by holding its point.
      settlement(3, "village", "Inner Mill", nil, 10.005, 20.070), settlement(4, "village", "Outer Mill", nil, 10.005, 20.021),
      Self.feature("way", 5, ["aeroway": "aerodrome", "iata": "WBF", "name": "Westerby Field"], rings: [rect(9.99, 19.99, 9.995, 20.0)]),
      Self.feature("way", 6, ["aeroway": "aerodrome", "iata": "WBS", "name": "Westerby Strip"], rings: [rect(9.97, 19.99, 9.975, 20.0)]),
      settlement(7, "village", "Gapton", nil, 10.015, 20.019),
      settlement(8, "town", "Northby", "Q9103", 10.300, 20.300), settlement(9, "town", "Southby", "Q9104", 10.300, 20.370),
      settlement(10, "suburb", "Northby Quay", "Q9105", 10.300, 20.317),
      settlement(11, "city", "Bigport", "Q9106", 9.600, 19.600), settlement(12, "town", "Littleton", "Q9107", 9.600, 19.860),
      // A neighbourhood with no Wikidata id named like the state: the state's outline is never its own,
      // or it would name every spot in the state.
      settlement(13, "neighbourhood", "Test State", nil, 10.060, 20.000),
    ]
    let areas = [
      boundary(10, "Westerby", "8", "Q9101", rect(9.98, 19.98, 10.02, 20.01)),
      boundary(11, "Easterby", "8", "Q9102", rect(9.98, 20.03, 10.02, 20.11)),
      boundary(12, "Inner Mill", "10", nil, rect(10.003, 20.068, 10.007, 20.072)),
      boundary(13, "Test State", "4", "Q9100", rect(9.5, 19.5, 10.5, 20.5)),
      boundary(15, "Northby", "8", "Q9103", rect(10.28, 20.28, 10.32, 20.32)),
      boundary(16, "Southby", "8", "Q9104", rect(10.28, 20.322, 10.32, 20.40)),
      boundary(17, "Northby Quay", "10", "Q9105", rect(10.29, 20.315, 10.31, 20.32)),
      boundary(18, "Bigport", "8", "Q9106", rect(9.52, 19.52, 9.68, 19.85)),
      boundary(19, "Littleton", "8", "Q9107", rect(9.58, 19.855, 9.62, 19.90)),
      Self.feature("relation", 14, ["boundary": "protected_area", "name": "Shore Park"], rings: [rect(9.983, 20.0105, 9.987, 20.02)]),
    ]
    let (store, _) = try Self.build(places: places, areas: areas, in: folder)
    // Inside the east town's outline, 3.8 km from the west town's point and 5.3 km from its own: the
    // east town, never its nearer neighbour.
    let east = try #require(try store.placeName(at: try GeoCoordinate(latitude: 9.990, longitude: 20.033)))
    #expect(east.name == "Easterby" && east.settlement == "Easterby")
    // The village inside the east town's outline names what it reaches, with that town around it.
    let mill = try #require(try store.placeName(at: try GeoCoordinate(latitude: 10.005, longitude: 20.069)))
    #expect(mill.name == "Inner Mill" && mill.settlement == "Easterby")
    // On the water between the outlines only the state holds the spot: the village there and the
    // nearer town stay, as does the town alone farther out.
    let water = try #require(try store.placeName(at: try GeoCoordinate(latitude: 10.000, longitude: 20.015)))
    #expect(water.name == "Outer Mill" && water.settlement == "Westerby")
    #expect(try store.placeName(at: try GeoCoordinate(latitude: 9.975, longitude: 20.015))?.name == "Westerby")
    // In the shore park, within the slack of the west town's outline or farther in: the west town,
    // which reaches it. A park around a spot never takes the town out of its name or its day.
    #expect(try store.placeName(at: try GeoCoordinate(latitude: 9.985, longitude: 20.012))?.name == "Westerby")
    let park = try #require(try store.placeName(at: try GeoCoordinate(latitude: 9.985, longitude: 20.017)))
    #expect(park.name == "Westerby" && park.settlement == "Westerby")
    // Inside the airport in the west town: the airport, with the town around it; and the same inside
    // the airport outside the town's outline, which the town still reaches.
    let field = try #require(try store.placeName(at: try GeoCoordinate(latitude: 9.9925, longitude: 19.995)))
    #expect(field.name == "Westerby Field" && field.placeClass == .aerodrome && field.settlement == "Westerby")
    let strip = try #require(try store.placeName(at: try GeoCoordinate(latitude: 9.9725, longitude: 19.995)))
    #expect(strip.name == "Westerby Strip" && strip.placeClass == .aerodrome && strip.settlement == "Westerby")
    // Inside the west town's outline, 1.5 km from a village with no outline whose point is 1 km past
    // that outline, and which would reach the spot: the town, never the village across its line.
    let inside = try #require(try store.placeName(at: try GeoCoordinate(latitude: 10.015, longitude: 20.005)))
    #expect(inside.name == "Westerby" && inside.settlement == "Westerby")
    // Two towns whose outlines leave a gap narrower than the slack: a spot just inside the south-east
    // town is that town's, though the north-west town's point is half as far, and the suburb on the
    // north-west town's edge nearer still, both with their outlines within the slack.
    let line = try #require(try store.placeName(at: try GeoCoordinate(latitude: 10.300, longitude: 20.3225)))
    #expect(line.name == "Southby" && line.settlement == "Southby")
    // Inside a city's outline 25 km from its point, farther than a city's reach, and 3.3 km from the
    // point of a town whose outline stops 2.7 km short: the city, by its outline, never the town.
    let edge = try #require(try store.placeName(at: try GeoCoordinate(latitude: 9.600, longitude: 19.830)))
    #expect(edge.name == "Bigport" && edge.settlement == "Bigport")
    // Inside that city's outline where no settlement reaches: the city, and the city for the day too.
    let outskirts = try #require(try store.placeName(at: try GeoCoordinate(latitude: 9.600, longitude: 19.780)))
    #expect(outskirts.name == "Bigport" && outskirts.placeClass == .city && outskirts.settlement == "Bigport")
  }

  @Test func airportsKeepCodesAndFootprints() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Self.build(places: Self.places, in: folder)
    let airports = try store.airports(in: OfflinePlaceGeometry.box(around: Self.point(60, 60), metres: 500))
    #expect(airports.map(\.iata) == ["TST"])
    #expect(airports.first?.icao == "XTST" && airports.first?.kind == "international")
    #expect(airports.first.map { OfflinePlaceGeometry.contains($0.footprint!, Self.point(55, 55)) } == true)
    #expect(try store.airports(in: OfflinePlaceGeometry.box(around: Self.point(0, 0), metres: 500)).isEmpty)
  }

  // MARK: Geometry

  @Test func footprintsSimplifyWithinTheirLimitAndKeepAPointInside() throws {
    // A thin crescent whose centroid lies outside it.
    var ring: [E7Point] = []
    for step in 0...180 { let angle = Double(step) * .pi / 180; ring.append(E7Point(latitude: 10 + 0.01 * sin(angle), longitude: 20 + 0.01 * cos(angle))) }
    for step in (0...180).reversed() { let angle = Double(step) * .pi / 180; ring.append(E7Point(latitude: 10 + 0.009 * sin(angle), longitude: 20 + 0.009 * cos(angle))) }
    ring.append(ring[0])
    let parts = [E7Part(points: ring)]
    let inside = try #require(OfflinePlaceGeometry.representativePoint(parts))
    #expect(OfflinePlaceGeometry.contains(parts, inside))
    let simplified = try #require(OfflinePlaceGeometry.simplifyFootprint(parts, area: OfflinePlaceGeometry.area(parts), maximum: 40))
    #expect(simplified[0].points.count <= 40 && simplified[0].points.first == simplified[0].points.last)
    let decoded = try OfflinePlaceGeometry.decode(OfflinePlaceGeometry.encode(simplified))
    #expect(decoded == simplified)
    #expect(OfflinePlaceGeometry.distance(from: E7Point(latitude: 10, longitude: 20), to: parts) > 900)
  }

  // MARK: Opening

  @Test func completeIsWrittenLastAndOnlyAFinishedStoreOpens() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    #expect(throws: OfflinePlaceStore.Unavailable.missing) { try OfflinePlaceStore.open(folder.appending(path: "absent.sqlite")) }
    let url = folder.appending(path: OfflinePlaceStore.fileName)
    let builder = try OfflinePlaceStoreBuilder(store: url, temporaryFolder: folder.appending(path: "work"))
    try builder.finishTransit()
    // Before it finishes there is only the unfinished file, with no description.
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(throws: OfflinePlaceStore.Unavailable.notAStore) { try OfflinePlaceStore.open(builder.partURL) }
    try builder.finish(meta: ["coverage": "-900000000,-1800000000,900000000,1800000000"])
    #expect(Self.query(url, "SELECT value FROM meta WHERE key = 'complete'") == [["1"]])
    #expect(!FileManager.default.fileExists(atPath: builder.partURL.path))
    #expect(try OfflinePlaceStore.open(url).buildID.count == 64)
    // Without `complete`, it is unfinished.
    var db: OpaquePointer?
    sqlite3_open(url.path, &db); sqlite3_exec(db, "DELETE FROM meta WHERE key = 'complete'", nil, nil, nil); sqlite3_close(db)
    #expect(throws: OfflinePlaceStore.Unavailable.incomplete) { try OfflinePlaceStore.open(url) }
    // A road store, or anything else, is not a place store.
    let other = folder.appending(path: "other.sqlite")
    sqlite3_open(other.path, &db); sqlite3_exec(db, "CREATE TABLE meta(key TEXT, value TEXT); INSERT INTO meta VALUES('format','1'),('complete','1')", nil, nil, nil); sqlite3_close(db)
    #expect(throws: OfflinePlaceStore.Unavailable.notAStore) { try OfflinePlaceStore.open(other) }
  }

  @Test func registryListsEachStoreOnceAndResolvesTheChosenOne() throws {
    let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Self.build(places: Self.places, in: folder)
    let suite = "place-store-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
    OfflinePlaceStore.register(store.url, in: defaults); OfflinePlaceStore.register(store.url, in: defaults)
    OfflinePlaceStore.register(folder.appending(path: "gone.sqlite"), in: defaults)
    #expect(OfflinePlaceStore.knownLocations(defaults).count == 2)
    defaults.set(folder.appending(path: "gone.sqlite").path, forKey: OfflinePlaceStore.locationKey)
    #expect(OfflinePlaceStore.resolve(defaults)?.url == store.url)
    let inUse = OfflinePlaceStoreInUse(OfflinePlaceStore.resolve(defaults))
    #expect(try inUse.ask { try $0.placeName(at: Self.coordinate(2, 2))?.name } == "미술관")
    // A line the store does not hold is no answer, and the store stays in use.
    #expect(try inUse.ask { try $0.line(999_999) } == nil)
    #expect(inUse.current != nil)
    // A cancelled calculation stops.
    #expect(throws: CancellationError.self) { _ = try inUse.ask { _ -> Int in throw CancellationError() } }
    try FileManager.default.removeItem(at: store.url)
    #expect(try inUse.ask { try $0.placeName(at: Self.coordinate(2, 2)) } == nil)
    #expect(inUse.current == nil)
  }
}
