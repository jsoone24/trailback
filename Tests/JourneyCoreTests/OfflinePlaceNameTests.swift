import Foundation
import Testing
@testable import JourneyCore

/// Names of a trip's photo spots from the offline place store, kept in the library at 다시 계산.
/// The store is built from GeoJSON text in the test; no osmium, no planet, no owner data.
struct OfflinePlaceNameTests {
  static let start = Date(timeIntervalSince1970: 1_781_395_200)

  @Test func aDayIsNamedByTheTownHoldingMostOfItsPhotoTime() {
    func at(_ minutes: Double) -> Date { Self.start.addingTimeInterval(minutes * 60) }
    // Two hours in one town, a burst of ten photos passing through another: the town.
    let burst = (0..<10).map { (time: at(130 + Double($0) * 0.1), settlement: Optional("지나간 곳")) }
    let day = [(time: at(0), settlement: Optional("아든베일")), (at(60), "아든베일"), (at(120), "아든베일")] + burst
    #expect(OfflinePlaceNameSet.dayName(day) == "아든베일")
    // Split evenly between two towns: no name.
    #expect(OfflinePlaceNameSet.dayName([(at(0), "가"), (at(60), "가"), (at(120), "나"), (at(180), "나")]) == nil)
    // Photos the store could not place count against the name.
    #expect(OfflinePlaceNameSet.dayName([(at(0), "가"), (at(60), nil), (at(120), nil)]) == nil)
    #expect(OfflinePlaceNameSet.dayName([(at(0), "가"), (at(60), "가"), (at(120), "가"), (at(180), nil)]) == "가")
    #expect(OfflinePlaceNameSet.dayName([]) == nil)
  }

  @Test func theKeyIsTheHundredMetreSpot() throws {
    #expect(OfflinePlaceNameSet.key(try GeoCoordinate(latitude: -10.50021, longitude: 20.20038)) == "-10.500,20.200")
    #expect(OfflinePlaceNameSet.key(try GeoCoordinate(latitude: 10.43251, longitude: 20.61849)) == "10.433,20.618")
  }

  @Test func aLocalityNamesOnlyWhatIsCloseAndNoSettlementTakesIn() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    func node(_ id: Int64, _ place: String, _ name: String, _ lat: Double, _ lon: Double) -> String {
      OfflinePlaceStoreTests.feature("node", id, ["place": place, "name": name], point: (lat, lon))
    }
    // 0.001° of latitude is about 111 m.
    let (store, _) = try OfflinePlaceStoreTests.build(places: [
      node(1, "locality", "Pub Corner", 10.000, 20.000), node(2, "suburb", "Northside", 10.013, 20.000),
      node(3, "locality", "Lone Crossroads", 10.500, 20.000), node(4, "town", "Market Town", 10.527, 20.000),
      // A former township's 2 km² outline is not a place to name a spot by.
      OfflinePlaceStoreTests.feature("way", 5, ["historic": "district", "name": "Old Township", "wikidata": "Q1"],
        rings: [[(10.49, 19.99), (10.49, 20.01), (10.5, 20.01), (10.5, 19.99), (10.49, 19.99)]]),
    ], in: folder)
    // 200 m from the corner, 1.2 km from the suburb's node: the suburb.
    #expect(try store.placeName(at: GeoCoordinate(latitude: 10.002, longitude: 20.0))?.name == "Northside")
    // Out in the country: the crossroads 200 m away comes before the town 2.8 km away, not 500 m away.
    #expect(try store.placeName(at: GeoCoordinate(latitude: 10.498, longitude: 20.0))?.name == "Lone Crossroads")
    #expect(try store.placeName(at: GeoCoordinate(latitude: 10.4955, longitude: 20.0))?.name == "Market Town")
    // The township is a landmark the store keeps, ranked high enough to name a spot were it smaller.
    let township = try #require(try store.landmarks(in: .world, minRank: 0).first { $0.names.preferred(["en"]) == "Old Township" })
    #expect(township.rank >= 30 && township.areaSquareMetres > 1_000_000 && !township.isRegion)
  }

  /// A park around (lat, lon), and a city 1.5 km away.
  static func places(around point: GeoCoordinate) -> [String] {
    let s = point.latitude - 0.002, w = point.longitude - 0.002, n = point.latitude + 0.002, e = point.longitude + 0.002
    return [
      OfflinePlaceStoreTests.feature("way", 7, ["leisure": "park", "name": "Test Park", "name:ko": "시험 공원"],
        rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
      OfflinePlaceStoreTests.feature("node", 9, ["place": "city", "name": "Testville", "name:ko": "시험시"],
        point: (point.latitude + 0.01, point.longitude + 0.01)),
    ]
  }

  static func library(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID, GeoCoordinate) {
    _ = try fixture.photo("Spot.jpg")
    let session = try LibrarySession.create(at: fixture.library, title: "Places")
    _ = try await session.reference(folder: fixture.source, minimumAge: 0)
    let photo = try #require(try await session.snapshot().photos.first)
    let trip = try await session.saveTrip(title: "Places", start: Self.start, end: Self.start.addingTimeInterval(86400),
      timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [])
    let moment = try #require(try await session.tripWorkspace(tripID: trip.trip.id).photos.first)
    return (session, trip.trip.id, try #require(moment.coordinate))
  }

  @Test func photoSpotsAreNamedAtRecalculationAndKeptWhenTheStoreIsGone() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let folder = try OfflinePlaceStoreTests.folder(), later = try OfflinePlaceStoreTests.folder()
    defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: later) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: spot), in: folder)
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: nil) == nil)

    // A spot 25 km away that only the app's estimate holds: nothing near it in this store.
    let far = try GeoCoordinate(latitude: spot.latitude - 0.22, longitude: spot.longitude)
    let set = try #require(try await library.nameOfflinePlaces(tripID: trip, places: store, extra: [far]))
    let key = OfflinePlaceNameSet.key(spot)
    #expect(set.names == [key: .init(name: "시험 공원", settlement: "시험시", storeBuildID: store.buildID,
      names: OfflineNames(name: "Test Park", ko: "시험 공원"), settlementNames: OfflineNames(name: "Testville", ko: "시험시"))])
    #expect(try await library.offlinePlaceNames(tripID: trip) == set)
    #expect(try await library.offlinePlaceNames()[key]?.name == "시험 공원")

    // The same store again, no store, or a store unplugged: the names stay, and nothing throws.
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: store, extra: [far]) == set)
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: nil) == set)
    try FileManager.default.removeItem(at: store.url)
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: store) == set)

    // A newer store built only for the area around the far spot names it and is never asked about the
    // photo spot, which keeps its name.
    let town = OfflinePlaceStoreTests.feature("node", 11, ["place": "town", "name": "Fartown"], point: (far.latitude, far.longitude + 0.01))
    func e7(_ degrees: Double) -> String { String(Int64((degrees * 1e7).rounded())) }
    let around = [far.latitude - 0.05, far.longitude - 0.05, far.latitude + 0.05, far.longitude + 0.05].map(e7).joined(separator: ",")
    let (newer, _) = try OfflinePlaceStoreTests.build(places: [town], in: later, meta: ["osm_base": "2026-12-01T00:00:00Z", "coverage": around])
    #expect(newer.covers(far) && !newer.covers(spot))
    let after = try #require(try await library.nameOfflinePlaces(tripID: trip, places: newer, extra: [far]))
    #expect(after.names[key]?.name == "시험 공원" && after.names[OfflinePlaceNameSet.key(far)]?.name == "Fartown")
    #expect(after.storeBuildID == newer.buildID)
  }

  /// A reader keeps the footprints it unpacked for the spots before: asking every spot of a grid on one reader answers
  /// each as a reader of its own does (the whole answer, not only the name).
  @Test func aReaderKeepingFootprintsAnswersAsAFreshOneDoes() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let centre = try GeoCoordinate(latitude: 10, longitude: 20)
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: centre), in: folder)
    let spots = try (0..<30).flatMap { row in
      try (0..<60).map { try GeoCoordinate(latitude: 10 + Double(row) * 0.001, longitude: 20 + Double($0) * 0.0004) }
    }
    let shared = try store.reader()
    for spot in spots {
      let kept = try shared.placeName(at: spot)
      #expect(kept == (try store.placeName(at: spot)))
    }
    #expect(try spots.contains { try shared.placeName(at: $0) != nil })
  }

  /// Chunks asked on connections of their own come back as asking them in turn did, stopping at the
  /// same chunk when one is not answered.
  @Test func chunksAskedTogetherAnswerAsChunksAskedInTurn() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let centre = try GeoCoordinate(latitude: 10, longitude: 20)
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: centre), in: folder)
    let chunks = try (0..<6).map { chunk in
      try (0..<40).map { try GeoCoordinate(latitude: 10 + Double(chunk) * 0.003, longitude: 20 + Double($0) * 0.0007) }
    }
    func names(_ reader: OfflinePlaceStore.Reader, _ chunk: [GeoCoordinate]) throws -> [String?] {
      try chunk.map { try reader.placeName(at: $0)?.name }
    }
    let plain = try OfflinePlaceStoreInUse.askInTurn(chunks, of: store, names)
    let together = try OfflinePlaceStoreInUse.askInOrder(chunks, of: store, width: 4, names)
    #expect(plain.complete && together.complete && together.answers == plain.answers && together.answers.count == 6)
    #expect(together.answers.joined().contains("시험 공원") && together.answers.joined().contains("시험시"))

    // A chunk the store fails on: the chunks before it, and none after, as in turn.
    struct Odd: Error {}
    func failing(_ reader: OfflinePlaceStore.Reader, _ chunk: [GeoCoordinate]) throws -> [String?] {
      if chunk == chunks[2] { throw Odd() }
      return try names(reader, chunk)
    }
    let plainFailed = try OfflinePlaceStoreInUse.askInTurn(chunks, of: store, failing)
    let togetherFailed = try OfflinePlaceStoreInUse.askInOrder(chunks, of: store, width: 4, failing)
    #expect(!plainFailed.complete && !togetherFailed.complete && togetherFailed.answers == plainFailed.answers)
    #expect(togetherFailed.answers == Array(plain.answers.prefix(2)))
    // A cancellation met only past that chunk is not reached, as in turn.
    func cancelledLater(_ reader: OfflinePlaceStore.Reader, _ chunk: [GeoCoordinate]) throws -> [String?] {
      if chunk == chunks[4] { throw CancellationError() }
      return try failing(reader, chunk)
    }
    #expect(try OfflinePlaceStoreInUse.askInOrder(chunks, of: store, width: 4, cancelledLater).answers == togetherFailed.answers)
    #expect(throws: CancellationError.self) {
      try OfflinePlaceStoreInUse.askInOrder(chunks, of: store, width: 4) { reader, chunk in
        if chunk == chunks[1] { throw CancellationError() }
        return try names(reader, chunk)
      }
    }

    // A store unplugged: nothing answered either way.
    try FileManager.default.removeItem(at: store.url)
    let gone = try OfflinePlaceStoreInUse.askInOrder(chunks, of: store, width: 4, names)
    #expect(!gone.complete && gone.answers.isEmpty)
  }

  /// Items asked on connections of their own come back as one store in use answered them in turn:
  /// an item outside the store's area or one the question failed on gets nothing and the asking goes
  /// on, and once the store is unreadable every later item gets nothing.
  @Test func itemsAskedTogetherAnswerAsItemsAskedInTurn() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let centre = try GeoCoordinate(latitude: 10, longitude: 20)
    let around = ["99000000", "199000000", "101000000", "201000000"].joined(separator: ",")
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: centre), in: folder, meta: ["coverage": around])
    let items = try (0..<24).map { try GeoCoordinate(latitude: 10 + Double($0 / 6) * 0.003, longitude: 20 + Double($0 % 6) * 0.0007) }
    let outside = try GeoCoordinate(latitude: -40, longitude: 120)
    #expect(store.covers(items[0]) && !store.covers(outside))
    let asked = items.enumerated().map { $0.offset == 5 ? outside : $0.element }
    func ends(_ item: GeoCoordinate) -> [E7Point] { [E7Point(latitude: item.latitude, longitude: item.longitude)] }
    struct Odd: Error {}
    func names(_ reader: OfflinePlaceStore.Reader, _ item: GeoCoordinate) throws -> String {
      if item == asked[9] { throw Odd() }
      return try reader.placeName(at: item)?.name ?? ""
    }
    let plain = try OfflinePlaceStoreInUse.askEachInTurn(asked, of: store, covering: ends, names)
    let together = try OfflinePlaceStoreInUse.askEach(asked, of: store, width: 4, covering: ends, names)
    let serial = try OfflinePlaceStoreInUse.askEach(asked, of: store, width: 1, covering: ends, names)
    #expect(!plain.dropped && together == plain.answers && serial == plain.answers && together.count == 24)
    #expect(together[5] == nil && together[9] == nil && together.compactMap { $0 }.count >= 20)

    // The store unreadable at one item: nothing for it or any after it, as in turn, and a cancellation
    // met only past that point is not reached.
    func unplugged(_ reader: OfflinePlaceStore.Reader, _ item: GeoCoordinate) throws -> String {
      if item == asked[20] { throw CancellationError() }
      if item == asked[12] { throw OfflinePlaceStore.Unavailable.missing }
      return try names(reader, item)
    }
    let plainGone = try OfflinePlaceStoreInUse.askEachInTurn(asked, of: store, covering: ends, unplugged)
    let togetherGone = try OfflinePlaceStoreInUse.askEach(asked, of: store, width: 4, covering: ends, unplugged)
    #expect(plainGone.dropped && togetherGone == plainGone.answers)
    #expect(Array(togetherGone.prefix(12)) == Array(together.prefix(12)) && togetherGone.dropFirst(12).allSatisfy { $0 == nil })
    #expect(throws: CancellationError.self) {
      try OfflinePlaceStoreInUse.askEach(asked, of: store, width: 4, covering: ends) { reader, item in
        if item == asked[3] { throw CancellationError() }
        return try names(reader, item)
      }
    }

    // No store, or a store that is gone: nothing answered either way.
    #expect(try OfflinePlaceStoreInUse.askEach(asked, of: nil, width: 4, covering: ends, names).allSatisfy { $0 == nil })
    try FileManager.default.removeItem(at: store.url)
    #expect(try OfflinePlaceStoreInUse.askEach(asked, of: store, width: 4, covering: ends, names).allSatisfy { $0 == nil })
  }

  /// A caller whose loop asked without looking at the task's cancellation (the rail rides) gets every
  /// answer from a cancelled task at any width, as it did; the default still stops at the cancellation.
  @Test func itemsAskedWithoutObservingTheTaskAnswerInACancelledTask() async throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let centre = try GeoCoordinate(latitude: 10, longitude: 20)
    let around = ["99000000", "199000000", "101000000", "201000000"].joined(separator: ",")
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: centre), in: folder, meta: ["coverage": around])
    let asked = try (0..<16).map { try GeoCoordinate(latitude: 10 + Double($0 / 4) * 0.003, longitude: 20 + Double($0 % 4) * 0.0007) }
    @Sendable func ends(_ item: GeoCoordinate) -> [E7Point] { [E7Point(latitude: item.latitude, longitude: item.longitude)] }
    @Sendable func names(_ reader: OfflinePlaceStore.Reader, _ item: GeoCoordinate) throws -> String {
      try reader.placeName(at: item)?.name ?? ""
    }
    let expected = try OfflinePlaceStoreInUse.askEachInTurn(asked, of: store, covering: ends, names).answers
    #expect(expected.compactMap { $0 }.count == 16)
    let task = Task.detached { () throws -> [[String?]] in
      while !Task.isCancelled { await Task.yield() }
      var found: [[String?]] = []
      for width in [1, 4] {
        found.append(try OfflinePlaceStoreInUse.askEach(asked, of: store, width: width, observesTask: false, covering: ends, names))
        found.append(try OfflinePlaceStoreInUse.askEach(asked, of: nil, width: width, observesTask: false, covering: ends, names))
        for observed in [true, false] {
          do { _ = try OfflinePlaceStoreInUse.askEach(asked, of: observed ? store : nil, width: width, covering: ends, names); found.append(["ran"]) }
          catch is CancellationError { found.append(["stopped"]) }
        }
      }
      return found
    }
    task.cancel()
    let found = try await task.value
    let none = [String?](repeating: nil, count: 16)
    #expect(found == [expected, none, ["stopped"], ["stopped"], expected, none, ["stopped"], ["stopped"]])
  }

  /// More spots than one chunk holds: every spot is named as the store names it alone.
  @Test func manySpotsAreNamedAsTheStoreNamesEachOne() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: spot), in: folder)
    // 15 × 30 spots 0.002° apart, about 220 m: three chunks of 200 and more.
    let extra = try (0..<15).flatMap { row in
      try (0..<30).map { try GeoCoordinate(latitude: spot.latitude - 0.015 + Double(row) * 0.002, longitude: spot.longitude - 0.03 + Double($0) * 0.002) }
    }
    final class Reported: @unchecked Sendable {
      let lock = NSLock(); var values: [Int] = []
      func add(_ value: Int) { lock.withLock { values.append(value) } }
    }
    let reported = Reported()
    let set = try #require(try await library.nameOfflinePlaces(tripID: trip, places: store, extra: extra) { done, _ in reported.add(done) })
    // Each spot's first position, asked alone.
    var expected: [String: OfflinePlaceNameSet.Entry] = [:], seen = Set<String>()
    for coordinate in [spot] + extra where seen.insert(OfflinePlaceNameSet.key(coordinate)).inserted && store.covers(coordinate) {
      guard let name = try store.placeName(at: coordinate) else { continue }
      expected[OfflinePlaceNameSet.key(coordinate)] = .init(name: name.name, settlement: name.settlement, storeBuildID: store.buildID,
        names: name.names, settlementNames: name.settlementNames)
    }
    #expect(seen.count > 400)
    #expect(set.names == expected && Set(expected.values.map(\.name)).count > 1)
    #expect(reported.lock.withLock { reported.values } == [0, 200, 400, seen.count])
  }

  /// A spot an older build of the store named nothing at is asked again once the store is another
  /// build, and takes the name the area holding it gives now; the trip is then marked with that build.
  @Test func aSpotAnOlderStoreLeftUnnamedTakesTheNameOfTheAreaHoldingItNow() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (s, w, n, e) = (spot.latitude - 0.05, spot.longitude - 0.05, spot.latitude + 0.05, spot.longitude + 0.05)
    let county = OfflinePlaceStoreTests.feature("relation", 5, ["boundary": "administrative", "admin_level": "6", "name": "Testshire", "name:ko": "시험 군"],
                                                rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]])
    let (store, _) = try OfflinePlaceStoreTests.build(areas: [county], in: folder)
    // Kept from another build, which named nothing here.
    try await library.insertPlaceNamesForTesting(OfflinePlaceNameSet(tripID: trip, storeBuildID: "old", names: [:]))
    #expect(try await library.tripsWithUnlocalizedPlaceNames(buildID: store.buildID) == [trip])
    #expect(try await library.localizeOfflinePlaceNames(tripID: trip, places: store) == 1)
    let after = try #require(try await library.offlinePlaceNames(tripID: trip))
    let entry = try #require(after.names[OfflinePlaceNameSet.key(spot)])
    #expect(entry.name == "시험 군" && entry.settlement == nil && entry.names == OfflineNames(name: "Testshire", ko: "시험 군") && entry.storeBuildID == store.buildID)
    #expect(after.storeBuildID == store.buildID)
    // Asked once: the same build does not ask again.
    #expect(try await library.tripsWithUnlocalizedPlaceNames(buildID: store.buildID).isEmpty)
    #expect(try await library.localizeOfflinePlaceNames(tripID: trip, places: store) == 0)
  }

  /// Names kept before every language was recorded take the store's other names; the kept name never
  /// changes, and a spot the store now names differently is left as it was.
  @Test func namesKeptInOneLanguageTakeTheStoresOtherNames() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: spot), in: folder)
    let key = OfflinePlaceNameSet.key(spot)
    let other = try GeoCoordinate(latitude: spot.latitude + 0.0011, longitude: spot.longitude)
    let otherKey = OfflinePlaceNameSet.key(other)
    #expect(otherKey != key)
    let old = OfflinePlaceNameSet(tripID: trip, storeBuildID: "old", names: [
      key: .init(name: "시험 공원", settlement: "시험시", storeBuildID: "old"),
      otherKey: .init(name: "다른 이름", settlement: nil, storeBuildID: "old"),
    ])
    try await library.insertPlaceNamesForTesting(old)
    #expect(try await library.tripsWithUnlocalizedPlaceNames() == [trip])

    #expect(try await library.localizeOfflinePlaceNames(tripID: trip, places: store) == 1)
    let after = try #require(try await library.offlinePlaceNames(tripID: trip))
    #expect(after.names[key] == .init(name: "시험 공원", settlement: "시험시", storeBuildID: store.buildID,
      names: OfflineNames(name: "Test Park", ko: "시험 공원"), settlementNames: OfflineNames(name: "Testville", ko: "시험시")))
    // A spot the store names differently keeps its name, marked as asked of this build.
    #expect(after.names[otherKey]?.name == "다른 이름" && after.names[otherKey]?.names == nil)
    #expect(after.names[otherKey]?.storeBuildID == store.buildID && after.storeBuildID == store.buildID)
    // Changed in place: the same row, so trips' sets keep the order they are merged in.
    #expect(after.id == old.id)
    // Korean reads as before; English takes the English tag, else the local name.
    #expect(after.names[key]?.shownName == "시험 공원" && after.names[key]?.shownSettlement == "시험시")
    #expect(after.names[key]?.names?.preferred(["en", "local", "ko"]) == "Test Park")
    #expect(OfflineNames(name: "東京", ko: "도쿄").preferred(["en", "local", "ko"]) == "東京")
    #expect(OfflineNames(ko: "도쿄").preferred(["en", "local", "ko"]) == "도쿄")
    // A name kept in English before the store had the Korean one: the store answers in Korean now, and it
    // is still the same place.
    try await library.insertPlaceNamesForTesting(OfflinePlaceNameSet(tripID: trip, storeBuildID: "old", names: [
      key: .init(name: "Test Park", settlement: "Testville", storeBuildID: "old"),
    ]))
    #expect(try await library.localizeOfflinePlaceNames(tripID: trip, places: store) == 1)
    let english = try #require(try await library.offlinePlaceNames(tripID: trip)?.names[key])
    #expect(english.name == "Test Park" && english.shownName == "시험 공원" && english.shownSettlement == "시험시")
    // Nothing left that the store answers the same way: nothing is written again.
    #expect(try await library.localizeOfflinePlaceNames(tripID: trip, places: store) == 0)
  }

  /// A name kept before every language was recorded reads as it was kept.
  @Test func aNameKeptInOneLanguageDecodesAndReadsAsKept() throws {
    let json = #"{"name":"시험 공원","settlement":"시험시","storeBuildID":"old"}"#
    let entry = try JSONDecoder().decode(OfflinePlaceNameSet.Entry.self, from: Data(json.utf8))
    #expect(entry.names == nil && entry.shownName == "시험 공원" && entry.shownSettlement == "시험시")
  }

  /// An area is named by the place data alone: the store's name in the app's language (Korean, then
  /// the local name, for a Korean reader), else nothing.
  @Test func anAreaIsNamedByThePlaceDataAlone() {
    #expect(AppLanguage.reads("시험 마을", english: false) && !AppLanguage.reads("Test Hollow", english: false))
    #expect(AppLanguage.reads("Test Hollow", english: true) && AppLanguage.reads("Pré-Vert 2", english: true)
      && AppLanguage.reads("Testʻia", english: true) && !AppLanguage.reads("Тест", english: true))
    #expect(!AppLanguage.reads("시험 마을", english: true) && !AppLanguage.reads("試験橋", english: true) && !AppLanguage.reads("12", english: true))
    // Tests read in Korean.
    let korean = OfflinePlaceNameSet.Entry(name: "시험 공원", settlement: nil, storeBuildID: "b",
                                           names: OfflineNames(name: "Test Park", ko: "시험 공원", en: "Test Park E"))
    let english = OfflinePlaceNameSet.Entry(name: "Зорвамик", settlement: nil, storeBuildID: "b",
                                            names: OfflineNames(name: "Зорвамик", en: "Zorvamik Hollow"))
    let local = OfflinePlaceNameSet.Entry(name: "Зорвамик", settlement: nil, storeBuildID: "b", names: OfflineNames(name: "Зорвамик"))
    let old = OfflinePlaceNameSet.Entry(name: "Test Hollow", settlement: nil, storeBuildID: "b")
    #expect(OfflinePlaceNameSet.areaName(korean) == "시험 공원")
    // No Korean name: the local name, not the English one.
    #expect(OfflinePlaceNameSet.areaName(english) == "Зорвамик")
    // No name in a language the reader reads: the local name, as it is, never a translation.
    #expect(OfflinePlaceNameSet.areaName(local) == "Зорвамик" && OfflinePlaceNameSet.areaOriginal(local) == nil)
    #expect(OfflinePlaceNameSet.areaName(old) == "Test Hollow")
    // A spot the place data has not named has no area name.
    #expect(OfflinePlaceNameSet.areaName(nil) == nil && OfflinePlaceNameSet.areaOriginal(nil) == nil)
    #expect(OfflinePlaceNameSet.areaName(.init(name: "", settlement: nil, storeBuildID: "b")) == nil)
  }

  /// A place's own (local) name is read beside the name shown only when the two really differ.
  @Test func theLocalNameIsReadBesideTheShownNameOnlyWhenTheyDiffer() {
    // The same name, or one that differs only in case, spaces, punctuation, width or accents: one name.
    #expect(OfflineNames(name: "토르미에 광장", ko: "토르미에 광장").original(beside: "토르미에 광장") == nil)
    #expect(OfflineNames(name: "plaza  tormie", en: "Plaza Tormié").original(beside: "Plaza Tormié") == nil)
    #expect(OfflineNames(name: "Plaza-Tormié!", en: "Plaza Tormie").original(beside: "Plaza Tormie") == nil)
    #expect(OfflineNames(name: "ＰｌａｚａTormie", en: "Plaza Tormie").original(beside: "Plaza Tormie") == nil)
    // A Korean name with a Latin local name, and an English name with a Hangul local name.
    #expect(OfflineNames(name: " Plaza Tormié ", ko: "토르미에 광장").original(beside: "토르미에 광장") == "Plaza Tormié")
    #expect(OfflineNames(name: "누벨란 다리", en: "Nuvelan Bridge").original(beside: "Nuvelan Bridge") == "누벨란 다리")
    // No Korean name: the English name shown still has the local name, in whatever script, beside it.
    #expect(OfflineNames(name: "Зорвамик", en: "Zorvamik").original(beside: "Zorvamik") == "Зорвамик")
    #expect(OfflineNames(name: "トルミエ広場", en: "Tormie Square").original(beside: "Tormie Square") == "トルミエ広場")
    // The local name itself shown, no local name, or an empty one: one name.
    #expect(OfflineNames(name: "Зорвамик").original(beside: "Зорвамик") == nil)
    #expect(OfflineNames(ko: "토르미에 광장", en: "Plaza Tormie").original(beside: "토르미에 광장") == nil)
    #expect(OfflineNames(name: "  ", ko: "토르미에 광장").original(beside: "토르미에 광장") == nil)
    // A name that is none of the place's own (the owner's, a catalog's) stays alone.
    #expect(OfflineNames(name: "Plaza Tormié", ko: "토르미에 광장").original(beside: "토르미에 큰마당") == nil)
    #expect(OfflineNames(name: "Plaza Tormié", ko: "토르미에 광장").original(beside: "") == nil)
    // The same name said longer or shorter in one language is not read twice.
    #expect(OfflineNames(name: "Nuvelan Bridge Monument", en: "Nuvelan Bridge").original(beside: "Nuvelan Bridge") == nil)
    #expect(OfflineNames(name: "Tormie", en: "Plaza Tormié").original(beside: "Plaza Tormié") == nil)
    #expect(OfflineNames(name: "Brücke Nuvelan", en: "Nuvelan Bridge").original(beside: "Nuvelan Bridge") == "Brücke Nuvelan")
  }

  /// An area's local name is read beside the store's name for it in the reader's language.
  @Test func anAreasLocalNameIsReadBesideTheStoresName() throws {
    let names = OfflineNames(name: "Zorvamik Hollow", ko: "조르바믹 골")
    let korean = OfflinePlaceNameSet.Entry(name: "조르바믹 골", settlement: nil, storeBuildID: "b", names: names)
    // Tests read in Korean: the store's Korean name is shown, and its local name goes beside it.
    #expect(OfflinePlaceNameSet.areaName(korean) == "조르바믹 골")
    #expect(OfflinePlaceNameSet.areaOriginal(korean) == "Zorvamik Hollow")
    // No Korean name: the original name is shown, alone; English never stands in for Korean.
    let latin = OfflinePlaceNameSet.Entry(name: "Zorvamik Hollow", settlement: nil, storeBuildID: "b",
                                          names: OfflineNames(name: "Зорвамик", en: "Zorvamik Hollow"))
    #expect(OfflinePlaceNameSet.areaName(latin) == "Зорвамик" && OfflinePlaceNameSet.areaOriginal(latin) == nil)
    // A name kept before every language was recorded: one name.
    let old = try JSONDecoder().decode(OfflinePlaceNameSet.Entry.self, from: Data(#"{"name":"조르바믹 골","storeBuildID":"old"}"#.utf8))
    #expect(old.names == nil && OfflinePlaceNameSet.areaName(old) == "조르바믹 골" && OfflinePlaceNameSet.areaOriginal(old) == nil)
  }

  /// A place reads by its name in the reader's language, else by its own (local) name: never by a third
  /// language standing in for the reader's.
  @Test func aPlaceWithNoNameInTheReadersLanguageReadsByItsOriginalName() {
    #expect(AppLanguage.placeNameLanguages(english: false) == ["ko", "local"])
    #expect(AppLanguage.placeNameLanguages(english: true) == ["en", "local"])
    let korean = AppLanguage.placeNameLanguages(english: false), english = AppLanguage.placeNameLanguages(english: true)
    let both = OfflineNames(name: "Зорвамик", ko: "조르바믹", en: "Zorvamik")
    #expect(both.preferred(korean) == "조르바믹" && both.preferred(english) == "Zorvamik")
    // No Korean name: the original, not the English one.
    let noKorean = OfflineNames(name: "Зорвамик", en: "Zorvamik")
    #expect(noKorean.preferred(korean) == "Зорвамик" && noKorean.original(beside: "Зорвамик") == nil)
    // No English name: the original, not the Korean one.
    let noEnglish = OfflineNames(name: "東京試験", ko: "도쿄 시험")
    #expect(noEnglish.preferred(english) == "東京試験")
    // A local name already in Hangul reads for a Korean reader as it is.
    #expect(OfflineNames(name: "시험 마을", en: "Test Village").preferred(korean) == "시험 마을")
    // No local name at all: whatever name there is.
    #expect(OfflineNames(en: "Test Village").preferred(korean) == "Test Village")
    #expect(OfflineNames(ko: "시험 마을").preferred(english) == "시험 마을")
  }

  /// An airport's local name is read beside the store's name for it, not beside the catalog's.
  @Test func anAirportsLocalNameIsReadBesideTheStoresName() throws {
    func airport(_ names: OfflineNames?) throws -> AirportPlace {
      var airport = AirportPlace(id: "ZZ-1", iata: "ZVK", name: "Zorvamik Airfield", coordinate: try GeoCoordinate(latitude: 10, longitude: 20),
                                 country: "ZZ", type: "large_airport", scheduledService: true)
      airport.names = names
      return airport
    }
    #expect(try airport(OfflineNames(name: "Аэропорт Зорвамик", ko: "조르바믹 공항")).originalName == "Аэропорт Зорвамик")
    // No Korean name in the store: its own name is shown, alone, not the catalog's English one.
    #expect(try airport(OfflineNames(name: "Аэропорт Зорвамик", en: "Zorvamik Airport")).displayName == "Аэропорт Зорвамик")
    #expect(try airport(OfflineNames(name: "Аэропорт Зорвамик")).originalName == nil)
    #expect(try airport(nil).displayName == "Zorvamik Airfield")
    #expect(try airport(nil).originalName == nil)
  }

  /// A landmark visit's card reads the title of the visit's photo association, and its question the
  /// visit's own title: both are names of the landmark as they stand, so the local name goes beside
  /// either. A landmark with one name, or none, stays alone.
  @Test func aLandmarkVisitsTitlesTakeItsLocalNameBesideThem() {
    func visit(_ names: OfflineNames) -> RecallLandmarkVisit {
      RecallLandmarkVisit(landmarkKey: 1, names: names, placeClass: .monument, latitude: 10, longitude: 20, memberPhotoIDs: [UUID()],
        start: Date(timeIntervalSince1970: 1_781_434_800), end: Date(timeIntervalSince1970: 1_781_436_000), score: 70,
        evidence: .init(dwellSeconds: 1200, photos: 1, insideFraction: 1, headingHits: 0, vision: nil), alternatives: [], isConfirmed: false)
    }
    let tower = visit(OfflineNames(name: "Зорвамик", ko: "조르바믹 탑", en: "Zorvamik Tower"))
    #expect(tower.context.shownTitle == "조르바믹 탑" && tower.shownTitle == "조르바믹 탑")
    #expect(tower.names.original(beside: tower.context.shownTitle) == "Зорвамик")
    #expect(tower.names.original(beside: tower.shownTitle) == "Зорвамик")
    // No Korean tag but a local name in Hangul: that name is the title, alone; English never stands in.
    let bridge = visit(OfflineNames(name: "누벨란 다리", en: "Nuvelan Bridge"))
    #expect(bridge.context.shownTitle == "누벨란 다리" && bridge.shownTitle == "누벨란 다리")
    #expect(bridge.names.original(beside: bridge.context.shownTitle) == nil)
    let foreign = visit(OfflineNames(name: "Зорвамик мост", en: "Zorvamik Bridge"))
    #expect(foreign.context.shownTitle == "Зорвамик мост" && foreign.shownTitle == "Зорвамик мост")
    // Only a local name, or no name at all (the app's own words for it): one name.
    let local = visit(OfflineNames(name: "Plaza Tormié"))
    #expect(local.context.shownTitle == "Plaza Tormié" && local.names.original(beside: local.context.shownTitle) == nil)
    let nameless = visit(OfflineNames())
    #expect(nameless.names.original(beside: nameless.context.shownTitle) == nil)
  }

  @Test func theBookNamesAGroupAsTheItineraryDoes() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let workspace = try await library.tripWorkspace(tripID: trip)
    let days = try TripRecallDay.days(for: workspace.revision.trip)
    let key = OfflinePlaceNameSet.key(spot)
    // No store name: the group's local time.
    let untitled = try #require(try await library.bookJournals(tripID: trip, days: days).revisions.first?.cells?.first?.title)
    #expect(untitled.contains(":"))
    // The store's name, in the app's language where it has one.
    let set = { (name: String, names: OfflineNames?) in OfflinePlaceNameSet(id: UUID(), tripID: trip, storeBuildID: "b",
      names: [key: OfflinePlaceNameSet.Entry(name: name, settlement: nil, storeBuildID: "b", names: names)]) }
    try await library.insertPlaceNamesForTesting(set("Test Hollow", nil))
    #expect(try await library.bookJournals(tripID: trip, days: days).revisions.first?.cells?.first?.title == "Test Hollow")
    try await library.insertPlaceNamesForTesting(set("Test Hollow", OfflineNames(name: "Test Hollow", ko: "시험 골")))
    #expect(try await library.bookJournals(tripID: trip, days: days).revisions.first?.cells?.first?.title == "시험 골")
    // A place the owner typed for the photo wins over the store's name.
    let photo = try #require(try await library.tripWorkspace(tripID: trip).photos.first)
    _ = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: photo.locationRevisionID, placeName: "주인 이름",
                                              coordinate: spot, radiusMeters: nil, reason: "주인")
    #expect(try await library.bookJournals(tripID: trip, days: days).revisions.first?.cells?.first?.title == "주인 이름")
  }

  @Test func aSpotTheStoreNoLongerNamesLosesItsOldName() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let folder = try OfflinePlaceStoreTests.folder(), later = try OfflinePlaceStoreTests.folder()
    defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: later) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: spot), in: folder)
    let key = OfflinePlaceNameSet.key(spot)
    #expect(try await library.nameOfflinePlaces(tripID: trip, places: store)?.names[key]?.name == "시험 공원")
    // Rules or data changed: a store that covers the spot and names nothing there was asked, and its
    // answer is that there is no name.
    let elsewhere = OfflinePlaceStoreTests.feature("node", 12, ["place": "town", "name": "Elsewhere"], point: (spot.latitude + 1, spot.longitude))
    let (newer, _) = try OfflinePlaceStoreTests.build(places: [elsewhere], in: later, meta: ["osm_base": "2026-12-01T00:00:00Z"])
    let after = try #require(try await library.nameOfflinePlaces(tripID: trip, places: newer))
    #expect(after.names[key] == nil && after.storeBuildID == newer.buildID)
  }

  @Test func theBookAndNewJournalGroupsAreTitledByTheSpotsName() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await Self.library(fixture)
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places(around: spot), in: folder)
    let workspace = try await library.tripWorkspace(tripID: trip)
    let days = try TripRecallDay.days(for: workspace.revision.trip)
    let before = try await library.bookJournals(tripID: trip, days: days)
    let untitled = try #require(before.revisions.first?.cells?.first?.title)
    #expect(untitled != "시험 공원")
    _ = try await library.nameOfflinePlaces(tripID: trip, places: store)
    let after = try await library.bookJournals(tripID: trip, days: days)
    #expect(after.revisions.first?.cells?.first?.title == "시험 공원")

    // A journal group of new photos takes the same name; without one it keeps the old words.
    let photos = workspace.photos
    let previous = JournalRevision(id: UUID(), journalID: UUID(), title: "", narrative: "", photoIDs: [], knowledgeIDs: [], visitIDs: [],
      routeIDs: nil, sources: JournalSources(version: "2", tripRevisionID: workspace.revision.id, tripTitle: "Places", photos: [], knowledge: [],
        visits: [], routes: []), sourceSignature: nil, aiReferences: nil, cells: nil, origin: .starter, createdAt: Self.start,
      supersedesID: nil, restoredFromID: nil)
    let fresh = JournalSources(version: "2", tripRevisionID: workspace.revision.id, tripTitle: "Places", photos: photos, knowledge: [],
      visits: [], routes: [])
    let day = JournalDay(id: UUID(), tripID: trip, day: days[0].id, timeZoneID: "UTC", createdAt: Self.start, travelScope: nil)
    let names = try await library.offlinePlaceNames()
    let named = try JournalArrivalGroup.proposals(previous: previous, fresh: fresh, day: day, contexts: []) { names[OfflinePlaceNameSet.key($0)]?.name }
    #expect(named.map(\.title) == ["시험 공원"])
    #expect(try JournalArrivalGroup.proposals(previous: previous, fresh: fresh, day: day, contexts: []).map(\.title) == ["가까운 촬영 지점"])
  }
}

struct PlaceLookupSideBySideTests {
  @Test func aLookupAskedFromManyThreadsAnswersAsOneReaderInTurn() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    var towns: [String] = []
    for index in 0..<12 {
      let kind = index % 3 == 0 ? "town" : "locality"
      let latitude = 10 + Double(index) * 0.004, longitude = 20 + Double(index % 4) * 0.003
      towns.append(OfflinePlaceStoreTests.feature("node", Int64(index + 1), ["place": kind, "name": "Generated place \(index)"], point: (latitude, longitude)))
    }
    let (store, _) = try OfflinePlaceStoreTests.build(places: towns, in: folder)
    var points: [GeoCoordinate] = []
    for index in 0..<1_500 {
      let latitude = 10 + Double(index % 60) * 0.002, longitude = 20 + Double(index / 60) * 0.002
      points.append(try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    let reader = try store.reader()
    let inTurn = points.map { PhotoContext.PlaceLookup.reading(reader, at: $0) }
    #expect(inTurn.contains { $0 != nil } && inTurn.contains { $0 == nil })
    let lookup = try #require(LibrarySession.placeLookup(store))
    #expect(try ParallelWork.orderedMap(points, width: 8, observesTask: false) { lookup($0) } == inTurn)
    #expect(points.map { lookup($0) } == inTurn)
  }
}

extension LibrarySession {
  func insertPlaceNamesForTesting(_ set: OfflinePlaceNameSet) throws { try database.insert(set, id: set.id, kind: "offlinePlaceNames") }
}
