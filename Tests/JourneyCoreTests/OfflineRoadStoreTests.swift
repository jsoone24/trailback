import CSQLite
import Foundation
import Testing

@testable import JourneyCore

/// The offline road store, built from small synthetic OPL written here; no osmium, no planet file.
/// One test at a time: each builds a store on disk, and many at once slow the timing-sensitive suites.
@Suite(.serialized)
struct OfflineRoadStoreTests {
  // MARK: Synthetic map

  struct Node { let id: Int64; let lat: Int32; let lon: Int32; var tags: [(String, String)] = [] }
  struct Way { let id: Int64; let tags: [(String, String)]; let nodes: [Int64] }

  struct Map {
    var nodes: [Int64: Node] = [:]
    var ways: [Way] = []
    /// A point `a` thousandths of a degree north of 10° and `b` east of 20°.
    static func e7(_ a: Int, _ b: Int) -> (Int32, Int32) { (Int32(100_000_000 + a * 10_000), Int32(200_000_000 + b * 10_000)) }
    mutating func node(_ id: Int64, _ a: Int, _ b: Int, _ tags: [(String, String)] = []) {
      let (lat, lon) = Self.e7(a, b)
      nodes[id] = Node(id: id, lat: lat, lon: lon, tags: tags)
    }
    mutating func way(_ id: Int64, _ tags: [(String, String)], _ points: [(Int, Int)], firstNode: Int64) {
      var ids: [Int64] = []
      for (index, point) in points.enumerated() {
        let node = firstNode + Int64(index)
        if nodes[node] == nil { self.node(node, point.0, point.1) }
        ids.append(node)
      }
      ways.append(Way(id: id, tags: tags, nodes: ids))
    }

    static func degrees(_ value: Int32) -> String {
      var text = String(format: "%.7f", Double(value) / 1e7)
      while text.hasSuffix("0") { text.removeLast() }
      if text.hasSuffix(".") { text.removeLast() }
      return text
    }
    static func opl(_ text: String) -> String {
      var out = ""
      for scalar in text.unicodeScalars {
        let safe = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_.:;/()".unicodeScalars.contains(scalar))
        out += safe ? String(scalar) : "%" + String(scalar.value, radix: 16) + "%"
      }
      return out
    }
    static func oplTags(_ tags: [(String, String)]) -> String { tags.map { opl($0.0) + "=" + opl($0.1) }.joined(separator: ",") }

    /// The lines `osmium add-locations-to-ways -f opl,add_metadata=false,locations_on_ways=true` writes:
    /// tagged nodes, then ways with their node locations.
    var oplText: String {
      var lines: [String] = []
      for node in nodes.values.sorted(by: { $0.id < $1.id }) where !node.tags.isEmpty {
        lines.append("n\(node.id) T\(Self.oplTags(node.tags)) x\(Self.degrees(node.lon)) y\(Self.degrees(node.lat))")
      }
      for way in ways.sorted(by: { $0.id < $1.id }) {
        let refs = way.nodes.map { id -> String in
          guard let node = nodes[id] else { return "n\(id)xy" }
          return "n\(id)x\(Self.degrees(node.lon))y\(Self.degrees(node.lat))"
        }
        lines.append("w\(way.id) T\(Self.oplTags(way.tags)) N\(refs.joined(separator: ","))")
      }
      lines.append("r1 Ttype=route Mw1@")
      return lines.joined(separator: "\n") + "\n"
    }

    /// The lines `osmium cat -f opl,add_metadata=false` writes: every node with its location, then ways with node ids only.
    var plainText: String {
      var lines: [String] = []
      for node in nodes.values.sorted(by: { $0.id < $1.id }) {
        lines.append("n\(node.id) T\(Self.oplTags(node.tags)) x\(Self.degrees(node.lon)) y\(Self.degrees(node.lat))")
      }
      for way in ways.sorted(by: { $0.id < $1.id }) {
        lines.append("w\(way.id) T\(Self.oplTags(way.tags)) N" + way.nodes.map { "n\($0)" }.joined(separator: ","))
      }
      return lines.joined(separator: "\n") + "\n"
    }

    // The public server, written independently of the store: its tag rules and a plain bounding-box test.
    static let mainRoads = Set(OpenStreetMapAreas.mainRoads.split(separator: "|").map(String.init))
    static let railways = Set(OpenStreetMapAreas.railways.split(separator: "|").map(String.init))
    static func asked(_ tags: [(String, String)], _ area: OpenStreetMapAreas.Area) -> Bool {
      let tag = Dictionary(tags, uniquingKeysWith: { a, _ in a })
      let ferry = tag["route"] == "ferry"
      if area.ferries { return ferry }
      let rail = tag["railway"].map(railways.contains) ?? false
      let roads = area.allStreets ? tag["highway"] != nil : tag["highway"].map(mainRoads.contains) ?? false
      return ferry || rail || roads
    }
    static func meets(_ a: (Double, Double), _ b: (Double, Double), _ box: OpenStreetMapAreas.Box) -> Bool {
      func inside(_ p: (Double, Double)) -> Bool { (box.south...box.north).contains(p.0) && (box.west...box.east).contains(p.1) }
      if inside(a) || inside(b) { return true }
      func cross(_ p: (Double, Double), _ q: (Double, Double), _ r: (Double, Double)) -> Double { (q.1 - p.1) * (r.0 - p.0) - (q.0 - p.0) * (r.1 - p.1) }
      func intersects(_ p: (Double, Double), _ q: (Double, Double), _ r: (Double, Double), _ s: (Double, Double)) -> Bool {
        let d1 = cross(r, s, p), d2 = cross(r, s, q), d3 = cross(p, q, r), d4 = cross(p, q, s)
        return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0))
      }
      let corners = [(box.south, box.west), (box.south, box.east), (box.north, box.east), (box.north, box.west)]
      return (0..<4).contains { intersects(a, b, corners[$0], corners[($0 + 1) % 4]) }
    }
    /// What the public server answers for the area, laid out its own way: nodes last id first, tags as written.
    func overpass(_ area: OpenStreetMapAreas.Area) -> String {
      // The server reads the box from the query text, five decimals.
      let boxes = (area.ferries && !area.parts.isEmpty ? area.parts : [area.box]).map { box in
        let v = box.overpass.split(separator: ",").map { Double($0)! }
        return OpenStreetMapAreas.Box(south: v[0], west: v[1], north: v[2], east: v[3])
      }
      let found = ways.filter { way in
        guard Self.asked(way.tags, area), way.nodes.count > 1, way.nodes.allSatisfy({ nodes[$0] != nil }) else { return false }
        let points = way.nodes.map { (Double(nodes[$0]!.lat) / 1e7, Double(nodes[$0]!.lon) / 1e7) }
        return boxes.contains { box in zip(points, points.dropFirst()).contains { Self.meets($0, $1, box) } }
      }
      func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
          .replacingOccurrences(of: "\t", with: "&#9;").replacingOccurrences(of: "\n", with: "&#10;")
      }
      var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<osm version=\"0.6\" generator=\"Overpass API\">\n<meta osm_base=\"2026-11-16T00:00:00Z\"/>\n"
      for id in Set(found.flatMap(\.nodes)).sorted(by: >) {
        let node = nodes[id]!
        xml += "  <node id='\(id)' lat='\(Self.degrees(node.lat))' lon='\(Self.degrees(node.lon))'"
        xml += node.tags.isEmpty ? "/>\n" : ">" + node.tags.map { "<tag k=\"\(escape($0.0))\" v=\"\(escape($0.1))\"/>" }.joined() + "</node>\n"
      }
      for way in found.reversed() {
        xml += "  <way id='\(way.id)'>" + way.nodes.map { "<nd ref='\($0)'/>" }.joined()
          + way.tags.map { "<tag k=\"\(escape($0.0))\" v=\"\(escape($0.1))\"/>" }.joined() + "</way>\n"
      }
      return xml + "</osm>\n"
    }
  }

  static let streetBox = OpenStreetMapAreas.Box(south: 10, west: 20, north: 10.1, east: 20.1)

  /// About twenty-five ways in and around `streetBox`, each a case the public server's query decides.
  static func sample() -> Map {
    var map = Map()
    map.node(1, 15, 15, [("barrier", "gate"), ("access", "private")])
    map.node(2, 15, 10)
    map.node(3, 15, 20)
    map.ways.append(Way(id: 101, tags: [("name", "Gate Street"), ("highway", "residential")], nodes: [2, 1, 3]))
    map.way(102, [("highway", "pedestrian"), ("area", "yes"), ("place", "square"), ("name", "Plaza")], [(30, 30), (30, 40), (40, 40), (40, 30)], firstNode: 20)
    map.ways[map.ways.count - 1] = Way(id: 102, tags: map.ways.last!.tags, nodes: [20, 21, 22, 23, 20])
    map.way(103, [("railway", "tram"), ("highway", "residential")], [(50, 50), (60, 50)], firstNode: 30)
    map.way(104, [("route", "ferry"), ("highway", "primary"), ("name", "Ferry A")], [(70, 70), (90, 95)], firstNode: 40)
    map.way(105, [("highway", "motorway_link"), ("oneway", "yes")], [(20, 60), (25, 70)], firstNode: 50)
    map.way(106, [("highway", "construction"), ("construction", "secondary")], [(80, 10), (85, 12)], firstNode: 60)
    map.way(107, [("highway", "platform"), ("public_transport", "platform")], [(81, 20), (82, 25)], firstNode: 70)
    map.way(108, [("highway", "footway"), ("layer", "1"), ("bridge", "yes")], [(5, 5), (6, 8), (7, 9)], firstNode: 80)
    map.way(109, [("railway", "abandoned")], [(55, 55), (56, 60)], firstNode: 90)
    map.way(110, [("railway", "rail"), ("usage", "main")], [(60, 1), (65, 99)], firstNode: 100)
    // Across the box with no node inside.
    map.way(111, [("highway", "secondary"), ("maxspeed", "50")], [(50, -10), (50, 110)], firstNode: 110)
    // Its box overlaps the box, but it runs outside the south and west edges.
    map.way(112, [("highway", "tertiary")], [(-5, 50), (-5, -5), (50, -5)], firstNode: 120)
    // A node exactly on the north edge.
    map.way(113, [("highway", "service"), ("service", "driveway")], [(100, 50), (150, 50)], firstNode: 130)
    map.way(114, [("highway", "residential")], [(500, 500), (510, 510)], firstNode: 140)
    map.way(115, [("highway", "trunk"), ("junction", "roundabout")], [(-50, -50), (-40, -60), (-30, -40)], firstNode: 150)
    map.way(116, [("building", "yes")], [(31, 31), (32, 32), (33, 31)], firstNode: 160)
    map.way(117, [("route", "ferry"), ("name", "Ferry B")], [(200, 200), (220, 220)], firstNode: 170)
    map.way(118, [("highway", "steps"), ("step_count", "20")], [(12, 12), (13, 13)], firstNode: 180)
    map.way(119, [("highway", "path"), ("tunnel", "yes"), ("name", "A & B <\"tab\there\"> 'q'\nline")], [(14, 40), (16, 44)], firstNode: 190)
    map.way(120, [("highway", "primary"), ("name", "Main Road 中")], [(-200, 30), (40, 30)], firstNode: 200)
    map.way(121, [("railway", "subway"), ("tunnel", "yes")], [(300, 300), (350, 350)], firstNode: 210)
    map.way(122, [("highway", "unclassified"), ("oneway", "-1")], [(90, 90), (95, 95), (99, 99)], firstNode: 220)
    map.way(123, [("highway", "living_street")], [(110, 110), (120, 120)], firstNode: 230)
    map.way(124, [("highway", "track"), ("railway", "abandoned")], [(70, 5), (75, 5)], firstNode: 240)
    // A second gate on a shared node, and a crossing.
    map.node(250, 45, 45, [("highway", "crossing"), ("crossing", "zebra")])
    map.ways.append(Way(id: 125, tags: [("highway", "footway"), ("footway", "crossing")], nodes: [250, 22]))
    return map
  }

  final class Folder {
    let root = FileManager.default.temporaryDirectory.appending(path: "JourneyRoadStore-\(UUID())")
    init() { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }
  }

  /// Builds a store from OPL text, fed in pieces of `chunk` bytes so lines are split between reads.
  static func build(_ text: String, in folder: Folder, name: String = "roads", chunk: Int = 7, checkpointEvery: Int = 5_000_000,
                    meta: [String: String] = [:], workers: Int? = nil) throws -> (OfflineRoadStore, OfflineRoadStoreBuilder.Counts) {
    let builder = OfflineRoadStoreBuilder(workFolder: folder.root.appending(path: "\(name)-work"),
                                          indexFolder: folder.root.appending(path: "\(name)-index"), checkpointEvery: checkpointEvery)
    if let workers { builder.workers = workers }
    try builder.prepare(resume: false)
    let bytes = Array(text.utf8)
    for start in stride(from: 0, to: bytes.count, by: chunk) {
      try bytes[start..<min(bytes.count, start + chunk)].withUnsafeBytes { try builder.feed($0) }
    }
    try builder.finishIngest()
    let url = folder.root.appending(path: "\(name).sqlite")
    var all = ["osm_base": "2026-11-16T00:00:00Z", "source_md5": "synthetic"]
    all.merge(meta) { _, new in new }
    let counts = try builder.pack(into: url, meta: all)
    builder.removeIndexFiles(); builder.removeStaging()
    return (try OfflineRoadStore.open(url), counts)
  }

  static func streets(_ box: OpenStreetMapAreas.Box) -> OpenStreetMapAreas.Area { .init(box: box, allStreets: true) }
  static func main(_ box: OpenStreetMapAreas.Box) -> OpenStreetMapAreas.Area { .init(box: box, allStreets: false) }
  static func ferries(_ parts: [OpenStreetMapAreas.Box]) -> OpenStreetMapAreas.Area {
    var area = OpenStreetMapAreas.Area(box: parts.dropFirst().reduce(parts[0]) { $0.union($1) }, allStreets: false)
    area.ferries = true; area.parts = parts.count > 1 ? parts : []
    return area
  }

  static func ids(_ data: Data) throws -> [Int64] {
    try OSMNetworkParser.parse(data, includeTransportWays: true).ways.map(\.id).sorted()
  }

  static func expectSameNetwork(_ store: Data, _ expected: String, transport: Bool) throws {
    let a = try OSMNetworkParser.parse(store, includeTransportWays: transport)
    let b = try OSMNetworkParser.parse(Data(expected.utf8), includeTransportWays: transport)
    #expect(a.nodes == b.nodes)
    #expect(a.ways.sorted { $0.id < $1.id } == b.ways.sorted { $0.id < $1.id })
    #expect(a.namedPlaceAreas?.sorted { $0.id < $1.id } == b.namedPlaceAreas?.sorted { $0.id < $1.id })
    #expect(a.indoorReferenceWays?.sorted { $0.id < $1.id } == b.indoorReferenceWays?.sorted { $0.id < $1.id })
    #expect(a.restrictions == b.restrictions)
  }

  // MARK: 1. Reading OPL

  @Test func oplLinesAreReadByteByByteAndBadWaysAreCounted() throws {
    func e7(_ text: String, limit: Int64 = 1_800_000_000) -> Int32? {
      Array(text.utf8).withUnsafeBufferPointer { OfflineRoadStoreBuilder.e7($0, 0, $0.count, limit: limit) }
    }
    #expect(e7("-20.12757") == -201_275_700 && e7("90") == 900_000_000 && e7("-180") == -1_800_000_000)
    #expect(e7("23.3888599") == 233_888_599 && e7("1.5") == 15_000_000 && e7("-0.0000001") == -1)
    #expect(e7("") == nil && e7("1.23456789") == nil && e7("181") == nil && e7("90.1", limit: 900_000_000) == nil && e7("1a") == nil)
    let folder = Folder()
    let text = """
      n1 Tbarrier=gate,name=a%20%b%2c%c%3d%d%7279% x-20.12757 y10.5
      n2 T x0 y0
      w10 Thighway=residential,name=x%20%y Nn1x-20.12757y10.5,n3x-20.1y10.51
      w11 Thighway=residential Nn1x-20.12757y10.5,n4xy
      w12 Thighway=residential Nn1x-20.12757y10.5
      w13 Tbuilding=yes Nn5x0y0,n6x0.001y0
      w14 Thighway=bad%zz% Nn5x0y0,n6x0.001y0
      r7 Ttype=multipolygon Mw13@outer
      """
    let (store, counts) = try Self.build(text, in: folder, chunk: 5)
    #expect(counts.waysIn == 5 && counts.waysStored == 1 && counts.droppedMissingLocation == 1 && counts.droppedShort == 1
      && counts.droppedUnclassified == 1 && counts.droppedInvalid == 1 && counts.taggedNodes == 1)
    #expect(counts.waysAccounted == counts.waysIn)
    let data = try store.osmXML(for: Self.streets(.init(south: 10.4, west: -20.2, north: 10.6, east: -20.0)))
    let network = try OSMNetworkParser.parse(data, includeTransportWays: true)
    #expect(network.ways.map(\.id) == [10])
    #expect(network.ways[0].tags == ["highway": "residential", "name": "x y"])
    #expect(network.nodes[1]?.tags == ["barrier": "gate", "name": "a b,c=d\u{7279}"])
    #expect(network.nodes[1]?.coordinate.longitude == -20.12757 && network.nodes[3]?.coordinate.latitude == 10.51)
  }

  // MARK: 2. Same network as the public server

  @Test func eachKindOfAreaGivesTheNetworkThePublicServerGives() throws {
    let folder = Folder(), map = Self.sample()
    let (store, counts) = try Self.build(map.oplText, in: folder)
    #expect(counts.droppedUnclassified == 2) // the abandoned railway and the building
    let streets = Self.streets(Self.streetBox)
    let main = Self.main(.init(south: 9.9, west: 19.9, north: 10.4, east: 20.4))
    let ferries = Self.ferries([.init(south: 10.06, west: 20.06, north: 10.1, east: 20.1), .init(south: 10.19, west: 20.19, north: 10.23, east: 20.23)])
    for area in [streets, main, ferries] {
      let data = try store.osmXML(for: area)
      for transport in [true, false] { try Self.expectSameNetwork(data, map.overpass(area), transport: transport) }
    }
    // The cases themselves, so the reference cannot drift with the store.
    let street = try Self.ids(store.osmXML(for: streets))
    #expect(street.contains(111) && street.contains(113) && street.contains(103) && street.contains(104) && street.contains(124))
    #expect(!street.contains(112) && !street.contains(109) && !street.contains(114) && !street.contains(116) && !street.contains(117))
    let mainIDs = try Self.ids(store.osmXML(for: main))
    #expect(mainIDs == [103, 104, 105, 110, 111, 112, 115, 117, 120, 121])
    #expect(try Self.ids(store.osmXML(for: ferries)) == [104, 117])
    // A closed named pedestrian area is kept as a place.
    let places = try OSMNetworkParser.parse(store.osmXML(for: streets), includeTransportWays: true).namedPlaceAreas
    #expect(places?.map(\.id) == [102])
  }

  @Test func theBoxIsTheOneTheQueryTextNames() throws {
    // A way whose only node in the area lies between the area's raw south edge and that edge at five
    // decimals: the server reads the five decimals, so it is in; one just past that edge is out.
    var map = Map()
    map.nodes[1] = Node(id: 1, lat: 100_000_020, lon: 200_100_000); map.nodes[2] = Node(id: 2, lat: 99_000_000, lon: 200_100_000)
    map.nodes[3] = Node(id: 3, lat: 99_999_990, lon: 200_200_000); map.nodes[4] = Node(id: 4, lat: 99_000_000, lon: 200_200_000)
    map.ways.append(Way(id: 1, tags: [("highway", "residential")], nodes: [1, 2]))
    map.ways.append(Way(id: 2, tags: [("highway", "residential")], nodes: [3, 4]))
    let folder = Folder()
    let (store, _) = try Self.build(map.oplText, in: folder)
    let area = Self.streets(.init(south: 10.0000049, west: 20.0000049, north: 10.1000049, east: 20.1000049))
    #expect(area.box.overpass == "10.00000,20.00000,10.10000,20.10000")
    let data = try store.osmXML(for: area)
    #expect(try Self.ids(data) == [1])
    try Self.expectSameNetwork(data, map.overpass(area), transport: true)
  }

  @Test func aCancelledAnswerStops() async throws {
    let folder = Folder()
    let (store, _) = try Self.build(Self.sample().oplText, in: folder)
    let task = Task { () throws -> Data in
      while !Task.isCancelled { await Task.yield() }
      return try store.osmXML(for: Self.streets(Self.streetBox))
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  // MARK: 3. Coordinates

  @Test func printedDegreesReadBackAsTheStoredIntegers() throws {
    var generator = SystemRandomNumberGenerator()
    let values: [Int32] = [0, 1, -1, 900_000_000, -900_000_000, 1_800_000_000, -1_800_000_000, -201_275_700, 233_888_599]
      + (0..<2_000).map { _ in Int32.random(in: -1_800_000_000...1_800_000_000, using: &generator) }
    for value in values {
      var out: [UInt8] = []
      OfflineRoadXML.degrees(value, &out)
      let text = String(decoding: out, as: UTF8.self)
      #expect(Double(text) == Double(value) / 1e7, "\(value) → \(text)")
      #expect(text.split(separator: ".").last?.count == 7)
    }
    let box = OpenStreetMapAreas.Box(south: -10.8688123, west: 21.2092999, north: -10.8, east: 21.3)
    #expect(E7Box(box) == E7Box(south: -108_688_100, west: 212_093_000, north: -108_000_000, east: 213_000_000))
    #expect(E7Box(OpenStreetMapAreas.Box(south: -20.12757, west: -180, north: 90, east: 180)) == E7Box(south: -201_275_700, west: -1_800_000_000, north: 900_000_000, east: 1_800_000_000))
  }

  // MARK: 4. Determinism and escaping

  @Test func answersAreTheSameBytesEachTimeAndAwkwardTextSurvives() throws {
    let folder = Folder(), map = Self.sample()
    let (store, _) = try Self.build(map.oplText, in: folder)
    let area = Self.streets(Self.streetBox)
    #expect(try store.osmXML(for: area) == store.osmXML(for: area))
    let network = try OSMNetworkParser.parse(store.osmXML(for: area), includeTransportWays: true)
    #expect(network.ways.first { $0.id == 119 }?.tags["name"] == "A & B <\"tab\there\"> 'q'\nline")
    #expect(network.ways.first { $0.id == 120 }?.tags["name"] == "Main Road 中")
    // A control character XML cannot carry becomes the replacement character.
    var odd = Map()
    odd.way(1, [("highway", "residential"), ("name", "bell\u{1}here")], [(1, 1), (2, 2)], firstNode: 1)
    let (other, _) = try Self.build(odd.oplText, in: folder, name: "odd")
    let parsed = try OSMNetworkParser.parse(other.osmXML(for: area), includeTransportWays: true)
    #expect(parsed.ways.first?.tags["name"] == "bell\u{FFFD}here")
    // An area with nothing mapped is a document with no way: kept as "nothing mapped".
    let empty = try other.osmXML(for: Self.streets(.init(south: 40, west: 40, north: 40.1, east: 40.1)))
    #expect(!OpenStreetMapAreas.hasWays(empty) && String(decoding: empty, as: UTF8.self).hasSuffix("</osm>\n"))
  }

  @Test func aDocumentWrittenInRunsSideBySideIsTheSameAsOneAtATime() throws {
    func collector(_ maxBytes: Int) -> OfflineRoadStore.Collector {
      var collector = OfflineRoadStore.Collector(boxes: [], limits: .init(maxBytes: maxBytes))
      let tag = (ArraySlice(Array("highway".utf8)), ArraySlice(Array("a & <b>".utf8)))
      for id in Int64(1)...6_000 {
        collector.nodes[id * 7 % 6_001] = .init(lat: Int32(id * 1_000), lon: Int32(-id * 999), tags: id % 5 == 0 ? [tag] : [])
      }
      for id in Int64(1)...3_000 { collector.ways[id * 11 % 3_001] = .init(tags: [tag], nodes: [id, id + 1, id + 2]) }
      return collector
    }
    let whole = try collector(.max).document(osmBase: "base", width: 1)
    #expect(try collector(.max).document(osmBase: "base", width: 4) == whole)
    for limit in [whole.count - 1, whole.count, whole.count / 2, 300, 600_000] {
      let one = Result { try collector(limit).document(osmBase: "base", width: 1) }
      let four = Result { try collector(limit).document(osmBase: "base", width: 4) }
      switch (one, four) {
      case let (.success(a), .success(b)): #expect(a == b)
      case let (.failure(a), .failure(b)): #expect(a is OpenStreetMapAreas.TooLarge && b is OpenStreetMapAreas.TooLarge)
      default: Issue.record("limit \(limit): one at a time and side by side differ")
      }
    }
  }

  // MARK: 5. Packing

  @Test func blocksStayBoundedAndWideOrAntimeridianWaysAreStillFound() throws {
    var map = Map()
    // 600 short streets in a grid: several blocks of at most 256 ways.
    for index in 0..<600 {
      let a = (index / 30) * 4, b = (index % 30) * 3
      map.way(Int64(1_000 + index), [("highway", "residential")], [(a, b), (a + 1, b + 1)], firstNode: Int64(10_000 + index * 2))
    }
    // A street far longer than a street block may spread, and a motorway longer than a main block.
    map.way(5, [("highway", "residential")], [(0, 0), (90, 90)], firstNode: 50)
    map.way(6, [("highway", "motorway")], [(0, 0), (900, 900)], firstNode: 60)
    // A ferry across the antimeridian, written in 1e-7 degrees directly.
    map.nodes[70] = Node(id: 70, lat: -170_000_000, lon: 1_799_000_000)
    map.nodes[71] = Node(id: 71, lat: -171_000_000, lon: -1_799_000_000)
    map.ways.append(Way(id: 7, tags: [("route", "ferry")], nodes: [70, 71]))
    let folder = Folder()
    let (store, counts) = try Self.build(map.oplText, in: folder, chunk: 4096)
    #expect(counts.waysStored == 603)
    let blocks = try Self.query(store.url, "SELECT ways FROM block")
    #expect(blocks.count >= 4 && blocks.allSatisfy { $0 <= 256 } && blocks.reduce(0, +) == 603)
    #expect(try Self.query(store.url, "SELECT count(*) FROM ferry_box") == [2])
    #expect(try Self.ids(store.osmXML(for: Self.streets(.init(south: 10.08, west: 20.08, north: 10.09, east: 20.09)))).contains(5))
    #expect(try Self.ids(store.osmXML(for: Self.main(.init(south: 10.7, west: 20.7, north: 10.8, east: 20.8)))) == [6])
    let east = Self.ferries([.init(south: -17.2, west: 179.95, north: -16.9, east: 180)])
    let west = Self.ferries([.init(south: -17.2, west: -180, north: -16.9, east: -179.95)])
    #expect(try Self.ids(store.osmXML(for: east)) == [7] && Self.ids(store.osmXML(for: west)) == [7])
    // Nowhere near either end of the crossing, across the rest of the globe it would have spanned.
    #expect(try !OpenStreetMapAreas.hasWays(store.osmXML(for: Self.ferries([.init(south: -17.2, west: 0, north: -16.9, east: 1)]))))
    // The same input gives the same blocks.
    let (again, _) = try Self.build(map.oplText, in: folder, name: "again", chunk: 333)
    #expect(try Self.blobs(store.url) == Self.blobs(again.url))
  }

  static func query(_ url: URL, _ sql: String) throws -> [Int] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw OfflineRoadStore.Unavailable.io }
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    sqlite3_prepare_v2(db, sql, -1, &statement, nil)
    defer { sqlite3_finalize(statement) }
    var values: [Int] = []
    while sqlite3_step(statement) == SQLITE_ROW { values.append(Int(sqlite3_column_int64(statement, 0))) }
    return values
  }

  static func blobs(_ url: URL) throws -> [Data] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw OfflineRoadStore.Unavailable.io }
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    sqlite3_prepare_v2(db, "SELECT data FROM block ORDER BY id", -1, &statement, nil)
    defer { sqlite3_finalize(statement) }
    var values: [Data] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      values.append(Data(bytes: sqlite3_column_blob(statement, 0), count: Int(sqlite3_column_bytes(statement, 0))))
    }
    return values
  }

  static func execute(_ url: URL, _ sql: String) {
    var db: OpaquePointer?
    sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
    sqlite3_exec(db, sql, nil, nil, nil)
    sqlite3_close(db)
  }

  @Test func aLargeBucketIsPackedInPartsWithTheSameAnswers() throws {
    let map = Self.sample(), folder = Folder()
    let (whole, _) = try Self.build(map.oplText, in: folder)
    let builder = OfflineRoadStoreBuilder(workFolder: folder.root.appending(path: "split-work"), indexFolder: folder.root.appending(path: "split-index"))
    builder.splitBytes = 64
    try builder.prepare(resume: false)
    try builder.feed(Data(map.oplText.utf8))
    try builder.finishIngest()
    let url = folder.root.appending(path: "split.sqlite")
    try builder.pack(into: url, meta: ["osm_base": "2026-11-16T00:00:00Z"])
    let split = try OfflineRoadStore.open(url)
    for area in [Self.streets(Self.streetBox), Self.main(.init(south: 9.9, west: 19.9, north: 10.4, east: 20.4))] {
      #expect(try split.osmXML(for: area) == whole.osmXML(for: area))
    }
  }

  @Test func locationsJoinedOnDiskGiveTheSameStoreAsLocationsOnWays() throws {
    var map = Self.sample()
    // A way whose node is missing from the input is left out, as with locations on ways.
    map.ways.append(Way(id: 999, tags: [("highway", "residential")], nodes: [2, 9_999]))
    let folder = Folder()
    let (direct, directCounts) = try Self.build(map.oplText, in: folder, name: "direct")
    let builder = OfflineRoadStoreBuilder(workFolder: folder.root.appending(path: "join-work"), indexFolder: folder.root.appending(path: "join-index"),
                                          joinsLocations: true)
    // Small partitions, so references and locations cross several of each.
    builder.partitionSize = 5
    try builder.prepare(resume: false)
    let bytes = Array(map.plainText.utf8)
    for start in stride(from: 0, to: bytes.count, by: 11) { try bytes[start..<min(bytes.count, start + 11)].withUnsafeBytes { try builder.feed($0) } }
    let counts = try builder.finishIngest()
    #expect(counts.with(blocks: 0) == directCounts.with(blocks: 0))
    #expect(counts.droppedMissingLocation == 1 && counts.waysAccounted == counts.waysIn)
    let url = folder.root.appending(path: "join.sqlite")
    try builder.pack(into: url, meta: ["osm_base": "2026-11-16T00:00:00Z", "source_md5": "synthetic"])
    builder.removeIndexFiles(); builder.removeStaging()
    #expect(try Self.blobs(url) == Self.blobs(direct.url))
    let joined = try OfflineRoadStore.open(url)
    #expect(try joined.osmXML(for: Self.streets(Self.streetBox)) == direct.osmXML(for: Self.streets(Self.streetBox)))
    // Only the staging folder's own files were written in the work folder, and the join's are gone.
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.root.appending(path: "join-work").path)
    #expect(left.allSatisfy { !$0.hasPrefix("join-") })
  }

  /// The sample with a few more ways many degrees apart, so the staged ways fall in several buckets.
  static func spread() -> Map {
    var map = sample()
    for copy in 1...6 {
      let north = copy * 10_000, east = copy * 15_000
      map.way(Int64(1_000 + copy), [("highway", "residential")], [(north, east), (north + 5, east + 5), (north + 9, east + 2)], firstNode: Int64(10_000 + copy * 10))
      map.way(Int64(1_100 + copy), [("highway", "primary"), ("name", "Copy \(copy)")], [(north + 20, east), (north + 30, east + 40)], firstNode: Int64(10_005 + copy * 10))
    }
    return map
  }

  /// Reads, joins and packs `map` with `workers` side by side, fed `chunk` bytes at a time, in small partitions
  /// and with buckets split early. Also gives the located files as the join wrote them, and how many buckets were staged.
  static func joinedBuild(_ map: Map, in folder: Folder, workers: Int, chunk: Int = 11) throws -> (located: [String: Data], buckets: Int, store: Data) {
    let name = "workers-\(workers)-\(chunk)"
    let work = folder.root.appending(path: "\(name)-work")
    let builder = OfflineRoadStoreBuilder(workFolder: work, indexFolder: folder.root.appending(path: "\(name)-index"), joinsLocations: true)
    builder.partitionSize = 5; builder.splitBytes = 256; builder.workers = workers
    var located: [String: Data] = [:]
    // The first way gathered: every located file is still there.
    builder.joinProgress = { step, _, _ in
      guard step == "선 모으는 중", located.isEmpty else { return }
      for name in (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] where name.hasPrefix("join-located-") {
        located[name] = try? Data(contentsOf: work.appending(path: name))
      }
    }
    try builder.prepare(resume: false)
    let bytes = Array(map.plainText.utf8)
    for start in stride(from: 0, to: bytes.count, by: chunk) { try bytes[start..<min(bytes.count, start + chunk)].withUnsafeBytes { try builder.feed($0) } }
    try builder.finishIngest()
    let buckets = try FileManager.default.contentsOfDirectory(atPath: builder.bucketsFolder.path).count
    let url = folder.root.appending(path: "\(name).sqlite")
    try builder.pack(into: url, meta: ["osm_base": "2026-11-16T00:00:00Z", "source_md5": "synthetic", "built_at": "2026-11-16T00:00:00Z"])
    return (located, buckets, try Data(contentsOf: url))
  }

  @Test func joiningAndPackingSideBySideWriteTheSameFilesAsOneAtATime() throws {
    let map = Self.spread(), folder = Folder()
    let one = try Self.joinedBuild(map, in: folder, workers: 1)
    // Lines read side by side as well: chunks of many lines, each cut into runs.
    for four in [try Self.joinedBuild(map, in: folder, workers: 4), try Self.joinedBuild(map, in: folder, workers: 4, chunk: 900)] {
      #expect(one.buckets > 2 && one.buckets == four.buckets)
      #expect(one.located.count > 1 && one.located == four.located)
      #expect(one.store == four.store)
    }
  }

  @Test func linesWithLocationsReadSideBySideStageTheSameWays() throws {
    let text = Self.spread().oplText, folder = Folder()
    let (one, oneCounts) = try Self.build(text, in: folder, name: "one", workers: 1)
    let (four, fourCounts) = try Self.build(text, in: folder, name: "four", chunk: 700, workers: 4)
    #expect(oneCounts == fourCounts && oneCounts.waysStored > 0)
    #expect(try Self.blobs(one.url) == Self.blobs(four.url))
  }

  // MARK: 6. Resume

  @Test func aBuildCutShortAfterACheckpointResumesToTheSameStore() throws {
    let map = Self.sample(), folder = Folder()
    let (whole, wholeCounts) = try Self.build(map.oplText, in: folder, name: "whole")
    let work = folder.root.appending(path: "cut-work"), index = folder.root.appending(path: "cut-index")
    let lines = map.oplText.split(separator: "\n", omittingEmptySubsequences: false)
    // Stopped after the eighth way, past the checkpoint at the sixth: what came after it is lost.
    let firstWay = lines.firstIndex { $0.hasPrefix("w") }!
    do {
      let builder = OfflineRoadStoreBuilder(workFolder: work, indexFolder: index, checkpointEvery: 3)
      try builder.prepare(resume: false)
      try builder.feed(Data((lines[..<(firstWay + 8)].joined(separator: "\n") + "\n").utf8))
    }
    let resumed = OfflineRoadStoreBuilder(workFolder: work, indexFolder: index, checkpointEvery: 3)
    try resumed.prepare(resume: true)
    #expect(resumed.resumeAfterWayID == map.ways.map(\.id).sorted()[5])
    try resumed.feed(Data(map.oplText.utf8))
    let counts = try resumed.finishIngest()
    #expect(counts == wholeCounts.with(blocks: 0))
    let url = folder.root.appending(path: "cut.sqlite")
    try resumed.pack(into: url, meta: ["osm_base": "2026-11-16T00:00:00Z", "source_md5": "synthetic"])
    let store = try OfflineRoadStore.open(url)
    for area in [Self.streets(Self.streetBox), Self.main(.init(south: 9.9, west: 19.9, north: 10.4, east: 20.4))] {
      #expect(try store.osmXML(for: area) == whole.osmXML(for: area))
    }
    #expect(try Self.blobs(store.url) == Self.blobs(whole.url))
  }

  // MARK: 7. Limits

  @Test func anAnswerLargerThanTheLimitsAsksForQuarters() throws {
    let folder = Folder()
    let (store, _) = try Self.build(Self.sample().oplText, in: folder)
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try store.osmXML(for: Self.streets(Self.streetBox), limits: .init(maxWays: 2)) }
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try store.osmXML(for: Self.streets(Self.streetBox), limits: .init(maxNodes: 3)) }
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try store.osmXML(for: Self.streets(Self.streetBox), limits: .init(maxBytes: 500)) }
  }

  // MARK: 8–11. In the library

  /// Records each area the stand-in public server is asked for, and answers with `answer`.
  final class Server: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [OpenStreetMapAreas.Area] = []
    let answer: @Sendable (OpenStreetMapAreas.Area) -> String
    init(_ answer: @escaping @Sendable (OpenStreetMapAreas.Area) -> String = { _ in "<osm version='0.6'></osm>" }) { self.answer = answer }
    var areas: [OpenStreetMapAreas.Area] { lock.withLock { asked } }
    func source(_ store: OfflineRoadStore?, allows: Bool, limits: OfflineRoadStore.Limits = .standard) -> OpenStreetMapAreaSource {
      var source = OpenStreetMapAreaSource(store: store, allowsPublicServer: allows) { area in
        self.lock.withLock { self.asked.append(area) }
        return Data(self.answer(area).utf8)
      }
      source.limits = limits
      return source
    }
  }

  @Test func aTripTakesItsAreasFromTheStoreAndAsksNothingTheSecondTime() async throws {
    // A drive east along the equator with a street under it, in a store that covers the world.
    let trip = try await RouteFirstWiringTests.trip(RouteFirstWiringTests.drive())
    defer { trip.fixture.clean() }
    var roads = Map()
    roads.nodes[1] = Node(id: 1, lat: 1_000, lon: 9_900_000); roads.nodes[2] = Node(id: 2, lat: 1_000, lon: 10_600_000)
    roads.ways.append(Way(id: 1, tags: [("highway", "primary")], nodes: [1, 2]))
    let folder = Folder()
    let (store, _) = try Self.build(roads.oplText, in: folder)
    let server = Server()
    let first = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: server.source(store, allows: true))
    #expect(server.areas.isEmpty)
    let requests = try await trip.session.openStreetMapAreaRequests()
    #expect(first.failed == 0 && first.local == requests.count && first.local > 0 && first.added > 0)
    let datasets = try await trip.session.networkDatasets().filter { $0.title.hasPrefix("OSM 자동") }
    #expect(!datasets.isEmpty)
    for dataset in datasets {
      #expect(dataset.title.hasSuffix(".osm") && OpenStreetMapAreas.Box(fileTitle: dataset.title) != nil)
      #expect(dataset.attribution == "© OpenStreetMap contributors · ODbL" && dataset.licenseURL == "https://www.openstreetmap.org/copyright")
      #expect(dataset.includesTransportWays == true)
    }
    #expect(Set(requests.compactMap(\.datasetID)).isSubset(of: Set(datasets.map(\.id))))
    // Nothing is left to ask for.
    let second = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: server.source(store, allows: true))
    #expect(second.added == 0 && second.failed == 0 && second.local == 0 && server.areas.isEmpty)
    #expect(try await trip.session.openStreetMapFetchEstimate(tripID: trip.tripID, source: server.source(store, allows: true))?.areas == 0)
  }

  @Test func aDrawnLegTakesItsAreasFromTheStoreOnceAndAsksNoServer() async throws {
    let (fixture, session) = try Self.session()
    defer { fixture.clean() }
    var roads = Map()
    roads.nodes[1] = Node(id: 1, lat: 1_000, lon: 9_900_000); roads.nodes[2] = Node(id: 2, lat: 1_000, lon: 10_600_000)
    roads.ways.append(Way(id: 1, tags: [("highway", "primary")], nodes: [1, 2]))
    let folder = Folder()
    let (store, _) = try Self.build(roads.oplText, in: folder)
    let server = Server()
    // A walk drawn along the road, longer than one street area: streets near it and main roads along it.
    let leg = (from: try GeoCoordinate(latitude: 0.0001, longitude: 0.99), to: try GeoCoordinate(latitude: 0.0001, longitude: 1.06), mode: TravelMode.walking)
    let first = try await session.fetchOpenStreetMapAreas(alongDrawnLegs: [leg], source: server.source(store, allows: false))
    #expect(first.added > 0 && first.local == first.added && first.failed == 0 && server.areas.isEmpty)
    let areas = try await session.ownerRouteAreas()
    #expect(areas.contains { $0.includesTransportWays && $0.extent.contains(leg.from, marginMeters: 200) && $0.extent.contains(leg.to, marginMeters: 200) })
    // Asked again: nothing is left to take.
    let second = try await session.fetchOpenStreetMapAreas(alongDrawnLegs: [leg], source: server.source(store, allows: false))
    #expect(second.added == 0 && server.areas.isEmpty)
  }

  static func session() throws -> (ArchiveFixture, LibrarySession) {
    let fixture = try ArchiveFixture()
    return (fixture, try LibrarySession.create(at: fixture.library, title: "Roads"))
  }

  @Test func storeAreasAreKeptAsThePublicServersWouldBe() async throws {
    let (fixture, session) = try Self.session()
    defer { fixture.clean() }
    let folder = Folder(), map = Self.sample()
    let (store, _) = try Self.build(map.oplText, in: folder)
    let server = Server()
    let near = [OpenStreetMapAreas.Box(south: 10.06, west: 20.06, north: 10.1, east: 20.1), OpenStreetMapAreas.Box(south: 10.19, west: 20.19, north: 10.23, east: 20.23)]
    let ferryAreas = near.map { box -> OpenStreetMapAreas.Area in var area = OpenStreetMapAreas.Area(box: box, allStreets: false); area.ferries = true; return area }
    let nothing = Self.streets(.init(south: 40, west: 40, north: 40.1, east: 40.1))
    let fetched = try await session.fetchOpenStreetMapAreas([Self.streets(Self.streetBox), nothing] + ferryAreas, source: server.source(store, allows: true))
    #expect(fetched == .init(added: 3, failed: 0, local: 4) && server.areas.isEmpty)
    let datasets = try await session.networkDatasets()
    #expect(Set(datasets.map(\.title)) == ["OSM 자동 · 거리 · 10.00000,20.00000,10.10000,20.10000.osm",
                                           "OSM 자동 · 페리 · 10.06000,20.06000,10.23000,20.23000.osm"])
    let requests = try await session.openStreetMapAreaRequests()
    #expect(requests.count == 4)
    #expect(requests.first { $0.box == nothing.box }?.datasetID == nil)
    let ferryRows = requests.filter { $0.ferries == true }
    #expect(ferryRows.count == 2 && Set(ferryRows.compactMap(\.datasetID)).count == 1)
    // The same rectangle from the same store is the same bytes: the dataset already kept is reused.
    let again = try await session.fetchOpenStreetMapAreas([Self.streets(Self.streetBox)], source: server.source(store, allows: false))
    #expect(again.added == 1 && again.local == 1)
    #expect(try await session.networkDatasets().count == 2)
  }

  @Test func anAreaTooLargeForOneAnswerIsTakenInQuarters() async throws {
    let (fixture, session) = try Self.session()
    defer { fixture.clean() }
    let folder = Folder()
    let (store, _) = try Self.build(Self.sample().oplText, in: folder)
    let server = Server()
    let fetched = try await session.fetchOpenStreetMapAreas([Self.streets(Self.streetBox)], source: server.source(store, allows: false, limits: .init(maxWays: 10)))
    #expect(fetched.failed == 0 && server.areas.isEmpty)
    let titles = try await session.networkDatasets().map(\.title)
    #expect(!titles.contains { $0.contains("10.00000,20.00000,10.10000,20.10000") })
    #expect(titles.contains("OSM 자동 · 거리 · 10.00000,20.00000,10.05000,20.05000.osm"))
  }

  @Test func withoutAUsableStoreTheServerIsAskedOnlyWhenAllowed() async throws {
    let folder = Folder(), map = Self.sample()
    let (store, _) = try Self.build(map.oplText, in: folder)
    // A store that never finished, one of another format, and one not there.
    let unfinished = folder.root.appending(path: "unfinished.sqlite"), other = folder.root.appending(path: "other.sqlite")
    try FileManager.default.copyItem(at: store.url, to: unfinished); try FileManager.default.copyItem(at: store.url, to: other)
    Self.execute(unfinished, "DELETE FROM meta WHERE key = 'complete'")
    Self.execute(other, "UPDATE meta SET value = '2' WHERE key = 'format'")
    #expect(throws: OfflineRoadStore.Unavailable.incomplete) { try OfflineRoadStore.open(unfinished) }
    #expect(throws: OfflineRoadStore.Unavailable.notAStore) { try OfflineRoadStore.open(other) }
    #expect(throws: OfflineRoadStore.Unavailable.missing) { try OfflineRoadStore.open(folder.root.appending(path: "none/roads.sqlite")) }
    let notAStore = folder.root.appending(path: "text.sqlite")
    try Data("not a database".utf8).write(to: notAStore)
    #expect(throws: OfflineRoadStore.Unavailable.notAStore) { try OfflineRoadStore.open(notAStore) }

    let (fixture, session) = try Self.session()
    defer { fixture.clean() }
    let area = Self.streets(Self.streetBox)
    let answer = map.overpass(area)
    // Public server off: nothing is asked or remembered, and the area waits, passed over rather than failed.
    let quiet = Server { _ in answer }
    let off = try await session.fetchOpenStreetMapAreas([area], source: quiet.source(nil, allows: false))
    #expect(off == .init(added: 0, failed: 0, local: 0, skipped: 1) && quiet.areas.isEmpty)
    #expect(try await session.openStreetMapAreaRequests().isEmpty)
    // Public server on: asked.
    let open = Server { _ in answer }
    let on = try await session.fetchOpenStreetMapAreas([area], source: open.source(nil, allows: true))
    #expect(on == .init(added: 1, failed: 0, local: 0) && open.areas == [area])
    // A store that stops answering mid-run is passed over for the server.
    let gone = folder.root.appending(path: "gone.sqlite")
    try FileManager.default.copyItem(at: store.url, to: gone)
    let opened = try OfflineRoadStore.open(gone)
    try FileManager.default.removeItem(at: gone)
    let fallback = Server { _ in answer }
    let main = Self.main(.init(south: 9.9, west: 19.9, north: 10.4, east: 20.4))
    let passed = try await session.fetchOpenStreetMapAreas([main], source: fallback.source(opened, allows: true))
    #expect(passed.local == 0 && fallback.areas == [main])
    // With the server off, an area the vanished store cannot give is passed over, not failed.
    let held = Server { _ in answer }
    let unplugged = try await session.fetchOpenStreetMapAreas([Self.main(.init(south: 9.8, west: 19.8, north: 10.3, east: 20.3))],
                                                              source: held.source(opened, allows: false))
    #expect(unplugged == .init(skipped: 1) && held.areas.isEmpty)
    // An area outside what the store holds goes to the server.
    let (small, _) = try Self.build(map.oplText, in: folder, name: "small", meta: ["coverage": "99000000,199000000,101000000,201000000"])
    let outside = Self.streets(.init(south: 10.2, west: 20.2, north: 10.3, east: 20.3))
    #expect(small.covers(area) && !small.covers(outside))
    let edge = Server { _ in "<osm version='0.6'></osm>" }
    let mixed = try await session.fetchOpenStreetMapAreas([outside], source: edge.source(small, allows: true))
    #expect(mixed.local == 0 && edge.areas == [outside])
  }

  @Test func aLaterRunWithTheStoreFillsWhatWasLeft() async throws {
    let (fixture, session) = try Self.session()
    defer { fixture.clean() }
    let folder = Folder()
    let area = Self.streets(Self.streetBox)
    let server = Server()
    #expect(try await session.fetchOpenStreetMapAreas([area], source: server.source(nil, allows: false)) == .init(skipped: 1))
    let (store, _) = try Self.build(Self.sample().oplText, in: folder)
    #expect(try await session.fetchOpenStreetMapAreas([area], source: server.source(store, allows: false)) == .init(added: 1, failed: 0, local: 1))
    #expect(try await session.openStreetMapAreaRequests().count == 1 && server.areas.isEmpty)
  }

  @Test func anAreaAlreadyKeptFromTheServerStaysAsItWas() async throws {
    let trip = try await RouteFirstWiringTests.trip(RouteFirstWiringTests.drive())
    defer { trip.fixture.clean() }
    let folder = Folder()
    var roads = Map()
    roads.nodes[1] = Node(id: 1, lat: 1_000, lon: 9_900_000); roads.nodes[2] = Node(id: 2, lat: 1_000, lon: 10_600_000)
    roads.ways.append(Way(id: 1, tags: [("highway", "primary")], nodes: [1, 2]))
    let (store, _) = try Self.build(roads.oplText, in: folder)
    // Every area first answered by the public server.
    let server = Server { _ in "<osm version='0.6'><node id='1' lat='0.0001' lon='0.99'/><node id='2' lat='0.0001' lon='1.06'/><way id='1'><nd ref='1'/><nd ref='2'/><tag k='highway' v='primary'/></way></osm>" }
    _ = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: server.source(nil, allows: true))
    let before = try await trip.session.networkDatasets().map { [$0.id.uuidString, $0.contentDigest, $0.title] }
    #expect(!before.isEmpty)
    let after = try await trip.session.fetchOpenStreetMapAreas(tripID: trip.tripID, source: server.source(store, allows: true))
    #expect(after == .init())
    #expect(try await trip.session.networkDatasets().map { [$0.id.uuidString, $0.contentDigest, $0.title] } == before)
  }

  @Test func aDayAsksOnlyForTheAreasAroundItsMoves() async throws {
    let trip = try await RouteFirstWiringTests.trip(RouteFirstWiringTests.drive())
    defer { trip.fixture.clean() }
    let movements = try #require(try await trip.session.tripWorkspace(tripID: trip.tripID).analysis?.movements)
    let start = try #require(movements.map(\.start).min()), end = try #require(movements.map(\.end).max())
    let whole = try #require(try await trip.session.openStreetMapAreasToFetch(tripID: trip.tripID))
    #expect(!whole.isEmpty)
    let day = TripRecallDay(id: "day", number: 1, interval: DateInterval(start: start, end: end.addingTimeInterval(1)))
    #expect(try await trip.session.openStreetMapAreasToFetch(tripID: trip.tripID, restrictingTo: day) == whole)
    let other = TripRecallDay(id: "other", number: 2, interval: DateInterval(start: start.addingTimeInterval(-3 * 86_400), duration: 3_600))
    #expect(try await trip.session.openStreetMapAreasToFetch(tripID: trip.tripID, restrictingTo: other) == [])
  }

  @Test func theEstimateCountsOnlyWhatTheServerMustSend() async throws {
    let (fixture, session) = try Self.session()
    defer { fixture.clean() }
    let folder = Folder()
    let (small, _) = try Self.build(Self.sample().oplText, in: folder, meta: ["coverage": "99000000,199000000,101000000,201000000"])
    let inside = Self.streets(Self.streetBox), outside = Self.main(.init(south: 30, west: 30, north: 30.5, east: 30.5))
    let all = try await session.openStreetMapFetchEstimate([inside, outside], source: .publicOnly)
    let mixed = try await session.openStreetMapFetchEstimate([inside, outside], source: .init(store: small, allowsPublicServer: true))
    #expect(all.areas == 2 && all.local == 0 && all.networkAreas == 2)
    #expect(mixed.areas == 2 && mixed.local == 1 && mixed.networkAreas == 1 && mixed.streets == 0 && mixed.main == 1)
    #expect(mixed.bytes < all.bytes && mixed.seconds <= all.seconds)
    let local = try await session.openStreetMapFetchEstimate([inside], source: .init(store: small, allowsPublicServer: true))
    #expect(local.networkAreas == 0 && local.local == 1 && local.bytes == 0 && local.seconds == 0)
  }
}

extension OfflineRoadStoreBuilder.Counts {
  func with(blocks: Int) -> Self { var copy = self; copy.blocks = blocks; return copy }
}
