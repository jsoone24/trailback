import Foundation
import Testing

@testable import JourneyCore

/// Airports from the place store joined to the bundled catalog: synthetic airports and a tiny store
/// built from GeoJSON text in the test; no osmium, no planet, no owner data.
struct OfflineAirportSetTests {
  /// (latitude, longitude) at 10 + a/1000 °N, 20 + b/1000 °E.
  static func coordinate(_ a: Double, _ b: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: 10 + a / 1000, longitude: 20 + b / 1000) }
  static func e7(_ a: Double, _ b: Double) -> E7Point { E7Point(latitude: 10 + a / 1000, longitude: 20 + b / 1000) }
  /// A closed square ring, its south-west corner at (a, b) thousandths and `size` thousandths across.
  static func square(_ a: Double, _ b: Double, _ size: Double) -> [E7Part] {
    [E7Part(points: [e7(a, b), e7(a, b + size), e7(a + size, b + size), e7(a + size, b), e7(a, b)])]
  }
  static func place(_ id: String, iata: String?, _ a: Double, _ b: Double, footprint: [E7Part]? = nil) -> AirportPlace {
    var place = AirportPlace(id: id, iata: iata, name: "Bundled \(id)", coordinate: coordinate(a, b), country: "XX", type: "large_airport", scheduledService: true)
    place.footprint = footprint
    return place
  }
  static func bundled(_ places: [AirportPlace]) throws -> AirportCatalog {
    try AirportCatalog(data: JSONEncoder().encode(places))
  }
  static func extra(_ osm: Int64, iata: String?, icao: String?, _ a: Double, _ b: Double, footprint: [E7Part]?, area: Int = 4_000_000,
                    kind: String? = nil, ko: String? = nil) -> OfflineAirportSet.Airport {
    OfflineAirportSet.Airport(osmID: osm, iata: iata, icao: icao, names: OfflineNames(name: "Local \(osm)", ko: ko, en: "Store \(osm)"),
      latitude: 10 + a / 1000, longitude: 20 + b / 1000, kind: kind, areaSquareMetres: area,
      footprint: footprint.map { Data(try! OfflinePlaceGeometry.encode($0)) })
  }

  @Test func aPositionInsideAFootprintIsThatAirportEvenWithAnotherNearer() throws {
    // A's reference point is 3.3 km from the position, which lies inside A's footprint; B's point is 700 m off.
    let a = Self.place("A", iata: "AAA", 0, 0, footprint: Self.square(-5, -5, 40))
    let b = Self.place("B", iata: "BBB", 30, 36.4)
    let position = Self.coordinate(30, 30)
    let catalog = AirportCatalog(airports: [a, b], sourceDigest: "x")
    let near = try catalog.nearby(position, radius: 4_000, limit: 2)
    #expect(near.map(\.airport.id) == ["A", "B"] && near[0].withinFootprint && near[0].distanceMeters == 0)
    #expect(AirportCatalog.unambiguous(near)?.airport.id == "A")
    // Without the footprint the two are within a kilometre of each other's distance: nothing is chosen.
    let points = AirportCatalog(airports: [Self.place("A", iata: "AAA", 30, 29.5), b], sourceDigest: "x")
    #expect(AirportCatalog.unambiguous(try points.nearby(position, radius: 4_000, limit: 2)) == nil)
    // An airport with a footprint is near only within 300 m of it, not within the point radius.
    let outside = Self.coordinate(-30, 15)  // 2.8 km south of A's point, 2.8 km outside its footprint
    #expect(try catalog.nearby(outside, radius: 4_000).isEmpty)
    #expect(try catalog.nearby(Self.coordinate(-7, 10), radius: 4_000).first?.withinFootprint == true)
  }

  @Test func theBundledRecordWinsAndTakesTheStoresFootprintAndNames() throws {
    let catalog = try Self.bundled([Self.place("XTST", iata: "TST", 0, 0), Self.place("XOTH", iata: "OTH", 500, 500)])
    let set = OfflineAirportSet(tripID: UUID(), storeBuildID: "build", airports: [
      Self.extra(1, iata: "TST", icao: "XTST", 1, 1, footprint: Self.square(-5, -5, 20), ko: "테스트공항"),
      // Matched by ICAO alone (the bundled id).
      Self.extra(2, iata: nil, icao: "XOTH", 501, 501, footprint: Self.square(495, 495, 15)),
      // Within 3 km of a bundled airport whose point it does not hold: nothing at all.
      Self.extra(3, iata: "NEA", icao: "XNEA", 20, 0, footprint: Self.square(15, -3, 6)),
      // Far from both: an airport the bundled catalog lacks joins it.
      Self.extra(4, iata: "NEW", icao: "XNEW", 1000, 1000, footprint: Self.square(995, 995, 10)),
      // A small coded field without IATA, a military one and a point stay out.
      Self.extra(5, iata: nil, icao: "XSML", 1500, 1500, footprint: Self.square(1499, 1499, 2), area: 50_000),
      Self.extra(6, iata: "MIL", icao: "XMIL", 2000, 2000, footprint: Self.square(1990, 1990, 20), kind: "military"),
      // One the military shares with the public is an airport like any other.
      Self.extra(8, iata: "MPB", icao: "XMPB", 3000, 3000, footprint: Self.square(2990, 2990, 20), kind: "military/public"),
      // An aerodrome mapped only as a point, even with an IATA code, stays out.
      Self.extra(7, iata: "PNT", icao: nil, 2500, 2500, footprint: nil, area: 0),
    ])
    let merged = catalog.merging(set)
    let byID = Dictionary(uniqueKeysWithValues: merged.airports.map { ($0.id, $0) })
    #expect(Set(byID.keys) == ["XTST", "XOTH", "XNEW", "XMPB"])
    let tst = try #require(byID["XTST"])
    #expect(tst.name == "Bundled XTST" && tst.country == "XX" && tst.coordinate == Self.coordinate(0, 0))
    #expect(tst.footprint != nil && tst.displayName == "테스트공항")
    // No Korean name in the store: its own (local) name, not its English one nor the catalog's.
    #expect(byID["XOTH"]?.footprint != nil && byID["XOTH"]?.displayName == "Local 2")
    #expect(byID["XNEW"]?.iata == "NEW" && byID["XNEW"]?.name == "Store 4" && merged.iataCodes.contains("NEW"))
    #expect(try merged.search("테스트").first?.id == "XTST")
    // The digest names the set; with no set or an empty one the bundled catalog is unchanged.
    #expect(merged.sourceDigest == catalog.sourceDigest + ":" + set.digest)
    #expect(catalog.merging(nil).sourceDigest == catalog.sourceDigest)
    #expect(catalog.merging(OfflineAirportSet(tripID: UUID(), storeBuildID: "b", airports: [])).sourceDigest == catalog.sourceDigest)
  }

  @Test func aFlightEndIsTheOneCodedAirportWhoseFootprintIsNear() throws {
    let a = Self.place("A", iata: "AAA", 0, 0, footprint: Self.square(-5, -5, 10))
    let b = Self.place("B", iata: "BBB", 60, 0, footprint: Self.square(55, -5, 10))
    let noCode = Self.place("C", iata: nil, 300, 300, footprint: Self.square(295, 295, 10))
    let pointOnly = Self.place("D", iata: "DDD", 600, 600)
    let large = Self.place("E", iata: "EEE", 900, 900, footprint: Self.square(885, 885, 30))  // about 11 km²
    let catalog = AirportCatalog(airports: [a, b, noCode, pointOnly, large], sourceDigest: "x")
    #expect(catalog.flightEnd(Self.coordinate(0, 0))?.id == "A")          // inside A, B 6 km off
    #expect(catalog.flightEnd(Self.coordinate(30, 0)) == nil)             // between the two
    #expect(catalog.flightEnd(Self.coordinate(-30, 0)) == nil)            // 2.8 km from A, a small airport
    #expect(catalog.flightEnd(Self.coordinate(860, 900))?.id == "E")       // 2.8 km from a large one
    #expect(catalog.flightEnd(Self.coordinate(300, 300)) == nil)          // no IATA code
    #expect(catalog.flightEnd(Self.coordinate(600, 600)) == nil)          // a reference point alone
  }

  @Test func aLargeFootprintIsFoundFarFromItsReferencePoint() throws {
    // A 12 km wide airport whose reference point is at its west end; a terminal at its east end.
    let wide = Self.place("W", iata: "WWW", 5, 0, footprint: Self.square(0, -2, 110))
    let catalog = AirportCatalog(airports: [wide], sourceDigest: "x")
    let terminal = Self.coordinate(5, 105)
    #expect(try catalog.nearby(terminal, radius: 4_000).first?.airport.id == "W")
    #expect(catalog.flightEnd(terminal)?.id == "W")
  }

  // MARK: Through the store and the library

  static func places() -> [String] {
    [OfflinePlaceStoreTests.feature("way", 58, ["aeroway": "aerodrome", "iata": "TST", "icao": "XTST", "name": "Test Airport",
       "name:ko": "테스트 공항", "aerodrome:type": "international"], rings: [OfflinePlaceStoreTests.square(50, 50, 20)]),
     // An uncoded strip is not kept.
     OfflinePlaceStoreTests.feature("way", 61, ["aeroway": "aerodrome", "name": "Farm Strip"], rings: [OfflinePlaceStoreTests.square(80, 80, 2)])]
  }

  static func library(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID) {
    let library = try LibrarySession.create(at: fixture.library, title: "Airports")
    let gpx = fixture.root.appendingPathComponent("airport.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='10.06' lon='20.06'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='10.061' lon='20.061'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let track = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Airport", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [track.id])
    return (library, saved.trip.id)
  }

  @Test func theSetIsKeptInTheLibraryAndStaysWhenTheStoreIsGone() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(), in: folder)
    let (library, trip) = try await Self.library(fixture)
    #expect(try await library.offlineAirportSet(tripID: trip) == nil)
    #expect(try await library.collectOfflineAirports(tripID: trip, places: nil) == nil)

    let set = try #require(try await library.collectOfflineAirports(tripID: trip, places: store))
    #expect(set.storeBuildID == store.buildID && set.airports.map(\.iata) == ["TST"] && set.airports[0].footprint != nil)
    #expect(try await library.offlineAirportSet(tripID: trip) == set)
    // The same store again changes nothing; no store or a store that is gone keeps the set; nothing throws.
    #expect(try await library.collectOfflineAirports(tripID: trip, places: store) == set)
    #expect(try await library.collectOfflineAirports(tripID: trip, places: nil) == set)
    try FileManager.default.removeItem(at: store.url)
    #expect(try await library.collectOfflineAirports(tripID: trip, places: store) == set)

    // Viewing needs only the library: the bundled catalog (here without TST) gains the airport and its footprint.
    let bundled = try Self.bundled([Self.place("XFAR", iata: "FAR", 3000, 3000)])
    let merged = bundled.merging(try await library.offlineAirportSet(tripID: trip))
    let tst = try #require(merged.airports.first { $0.iata == "TST" })
    #expect(tst.id == "XTST" && tst.displayName == "테스트 공항" && tst.footprint != nil)
    #expect(merged.flightEnd(try GeoCoordinate(latitude: 10.06, longitude: 20.06))?.iata == "TST")
    #expect(merged.sourceDigest != bundled.sourceDigest)
  }

  /// A reader whose language changed: the next calculation keeps the same airports under their names in
  /// it, and the set's digest, which only the build and the airports make, stays.
  @Test func theSameAirportsReadInAnotherLanguageAreKeptAgainUnderTheSameDigest() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    var places = Self.places()
    places[0] = OfflinePlaceStoreTests.feature("way", 58, ["aeroway": "aerodrome", "iata": "TST", "icao": "XTST", "name": "Test Airport",
      "name:ko": "테스트 공항", "name:ja": "テスト空港"], rings: [OfflinePlaceStoreTests.square(50, 50, 20)])
    let (korean, _) = try OfflinePlaceStoreTests.build(places: places, in: folder)
    let (library, trip) = try await Self.library(fixture)
    let first = try #require(try await library.collectOfflineAirports(tripID: trip, places: korean))
    #expect(first.airports.map(\.names.other) == [nil])
    let japanese = try OfflinePlaceStore.open(korean.url, languages: ["ja", "local"])
    let again = try #require(try await library.collectOfflineAirports(tripID: trip, places: japanese))
    #expect(again.digest == first.digest && again.id != first.id && again.airports.map(\.names.other) == [["ja": "テスト空港"]])
    #expect(try await library.offlineAirportSet(tripID: trip) == again)
    #expect(try await library.collectOfflineAirports(tripID: trip, places: japanese) == again)
  }

  @Test func aStoreBuiltForAnotherAreaKeepsTheSet() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let first = try OfflinePlaceStoreTests.folder(), second = try OfflinePlaceStoreTests.folder()
    defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(), in: first)
    // A regional store a long way from the trip (here 40–41° N): it knows nothing of the trip's area.
    let (regional, _) = try OfflinePlaceStoreTests.build(places: [], in: second,
      meta: ["coverage": "400000000,200000000,410000000,210000000", "osm_base": "2026-12-01T00:00:00Z"])
    let (library, trip) = try await Self.library(fixture)
    let set = try #require(try await library.collectOfflineAirports(tripID: trip, places: store))
    #expect(!regional.covers(try GeoCoordinate(latitude: 10.06, longitude: 20.06)))
    #expect(try await library.collectOfflineAirports(tripID: trip, places: regional) == set)
    #expect(try await library.offlineAirportSet(tripID: trip)?.airports.map(\.iata) == ["TST"])
  }

  @Test func aNewerStoreChangesTheDigestOnlyWhenTheTripIsCalculatedAgain() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let first = try OfflinePlaceStoreTests.folder(), second = try OfflinePlaceStoreTests.folder()
    defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
    let (old, _) = try OfflinePlaceStoreTests.build(places: Self.places(), in: first)
    let (newer, _) = try OfflinePlaceStoreTests.build(places: Self.places(), in: second, meta: ["osm_base": "2026-12-01T00:00:00Z"])
    #expect(old.buildID != newer.buildID)
    let (library, trip) = try await Self.library(fixture)
    let bundled = try Self.bundled([Self.place("XFAR", iata: "FAR", 3000, 3000)])
    let before = try #require(try await library.collectOfflineAirports(tripID: trip, places: old))
    let shown = bundled.merging(try await library.offlineAirportSet(tripID: trip)).sourceDigest
    // The newer store exists, but until a calculation the library holds the old set and the same digest.
    #expect(bundled.merging(try await library.offlineAirportSet(tripID: trip)).sourceDigest == shown)
    let after = try #require(try await library.collectOfflineAirports(tripID: trip, places: newer))
    #expect(after.digest != before.digest && after.storeBuildID == newer.buildID)
    #expect(bundled.merging(try await library.offlineAirportSet(tripID: trip)).sourceDigest != shown)
  }

  /// Many store aerodromes, some coded, some not, each with a jagged footprint of its own.
  static func found(_ count: Int) -> [OfflineAirport] {
    (0..<count).map { i in
      let a = Double(i % 40) * 50, b = Double(i / 40) * 50, size = 5 + Double(i % 7)
      let ring = (0...80).map { k -> E7Point in
        let angle = Double(k % 80) / 80 * 2 * .pi, r = size * (k % 2 == 0 ? 1 : 0.8)
        return e7(a + r * sin(angle), b + r * cos(angle))
      }
      return OfflineAirport(id: Int64(i), point: e7(a, b), iata: i % 3 == 0 ? "A\(i)" : nil, icao: i % 5 == 0 ? nil : "X\(i)",
        names: OfflineNames(name: "Field \(i)", ko: nil, en: nil), kind: i % 4 == 0 ? "military" : nil,
        areaSquareMetres: 1_000_000 + (i % 9) * 500_000, footprint: i % 6 == 0 ? nil : [E7Part(points: ring)])
    }
  }

  @Test func airportsSimplifiedSideBySideAreThoseSimplifiedInTurn() {
    for count in [3, 300] {
      let found = Self.found(count)
      let plain = OfflineAirportSet.airports(found, width: 1)
      #expect(OfflineAirportSet.airports(found, width: 4) == plain)
      #expect(plain.count == found.filter { $0.iata != nil || $0.icao != nil }.count)
    }
  }

  @Test func aMergeWorkedOutSideBySideIsTheMergeWorkedOutInTurn() throws {
    // Bundled airports on a coarse grid, some with a footprint; store aerodromes on a finer one, so some
    // share a code, some lie within 3 km of a bundled airport or of each other, and the rest join.
    let places = (0..<30).map { i -> AirportPlace in
      let a = Double(i % 6) * 300, b = Double(i / 6) * 300
      return Self.place("XB\(i)", iata: i % 2 == 0 ? "B\(i)" : nil, a, b, footprint: i % 3 == 0 ? Self.square(a - 5, b - 5, 10) : nil)
    }
    let catalog = try Self.bundled(places)
    for count in [10, 250] {
      let extras = (0..<count).map { i -> OfflineAirportSet.Airport in
        let a = Double(i % 25) * 70, b = Double(i / 25) * 70
        return Self.extra(Int64(i), iata: i % 7 == 0 ? "B\(i % 30)" : (i % 4 == 0 ? "N\(i)" : nil), icao: i % 11 == 0 ? "XB\(i % 30)" : (i % 3 == 0 ? nil : "XN\(i % 90)"),
          a, b, footprint: i % 5 == 0 ? nil : Self.square(a - 4, b - 4, 8), area: 1_000_000 + (i % 6) * 1_000_000, kind: i % 9 == 0 ? "military" : nil)
      }
      let set = OfflineAirportSet(tripID: UUID(), storeBuildID: "build", airports: extras)
      let plain = catalog.merging(set, width: 1), together = catalog.merging(set, width: 4)
      #expect(together.airports == plain.airports && together.sourceDigest == plain.sourceDigest)
      #expect(plain.airports.count > places.count)
    }
  }

  @Test func theBoxesCoverEachCellTouchedWithFiftyKilometresAround() {
    let boxes = OfflineAirportSet.boxes(around: [Self.coordinate(0, 0), Self.coordinate(1, 1), Self.coordinate(2000, 0)])
    #expect(boxes.count == 2)
    let box = boxes[0]
    // The cell 10.0–10.5 °N, 20.0–20.5 °E, padded by about 0.45°.
    #expect(box.south < 99_600_000 && box.south > 95_000_000 && box.north > 105_400_000 && box.west < 199_600_000)
  }
}
