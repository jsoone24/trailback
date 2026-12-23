import Foundation
import Testing

@testable import JourneyCore

/// Finding a place by name, with synthetic places and a synthetic place store; no real store or photos.
struct PlaceSearchTests {
  static func at(_ latitude: Double, _ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: latitude, longitude: longitude) }

  static func place(_ id: String, _ names: [String], kind: PlaceSearchKind = .landmark, at coordinate: GeoCoordinate,
                    importance: Int = 50, photos: [UUID] = [], bounds: PlaceSearchBounds? = nil) -> PlaceSearchCandidate {
    PlaceSearchCandidate(id: id, names: names, title: names[0], kind: kind, coordinate: coordinate, bounds: bounds,
                         importance: importance, photoIDs: photos)
  }

  // MARK: Names

  @Test func namesFoldAcrossCaseAccentsWidthAndLigatures() {
    #expect(PlaceSearchText.fold("Sacré-Vœu") == "sacre voeu")
    #expect(PlaceSearchText.fold("ＡＲＤＥＮ Ｔｏｗｅｒ") == "arden tower")
    #expect(PlaceSearchText.fold("Straße") == "strasse")
    #expect(PlaceSearchText.fold("Ærøvale") == "aerovale")
    #expect(PlaceSearchText.fold("İlvale") == "ilvale")
    #expect(PlaceSearchText.fold("  아르덴궁 (雅丹宮) ") == "아르덴궁 雅丹宮")
    #expect(PlaceSearchText.fold("St. Mara's") == "st mara s")
    let folded = PlaceSearchText.Folded("솔뫼 타워")
    #expect(folded.words == ["솔뫼", "타워"] && folded.compact == "솔뫼타워")
  }

  @Test func matchesAreExactPrefixWordsOrInside() {
    func match(_ query: String, _ name: String) -> PlaceSearchText.Match? { PlaceSearchText.match(PlaceSearchText.Folded(query), name: name) }
    #expect(match("아르덴궁", "아르덴궁") == .exact)
    #expect(match("솔뫼 타워", "솔뫼타워") == .exact)
    #expect(match("아르덴", "아르덴궁") == .prefix)
    #expect(match("sacre voeu", "Sacré-Vœu") == .exact)
    #expect(match("ARDENT", "Tour Ardent") == .words)
    #expect(match("tower ard", "Ardent Tower") == .words)
    #expect(match("타워", "솔뫼중앙타워") == .contains)
    #expect(match("vale", "Musée du Vale") == .words)
    #expect(match("솔섬", "아르덴궁") == nil)
    #expect(PlaceSearchQuery("궁").isSearchable)
    #expect(!PlaceSearchQuery("a").isSearchable)
    #expect(!PlaceSearchQuery(" - ").isSearchable)
    #expect(PlaceSearchQuery("ab").isSearchable)
  }

  // MARK: Ranking

  @Test func aBetterMatchComesFirstWhateverItsLanguage() {
    let center = Self.at(10.07, 20.08)
    let candidates = [
      Self.place("a", ["아르덴궁역", "Ardenvale Station"], kind: .station, at: center, importance: 45),
      Self.place("b", ["아르덴궁", "Ardenvale Palace"], at: center, importance: 90),
      Self.place("c", ["Museum of Ardenvale"], at: center, importance: 20),
    ]
    let korean = PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("아르덴궁", context: .init(viewCenter: center)))
    #expect(korean.map(\.id) == ["b", "a"])
    #expect(korean.first?.match == .exact)
    let latin = PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("ardenvale", context: .init(viewCenter: center)))
    #expect(latin.first?.id == "b")
    // The matched English name is said beside the Korean title.
    #expect(latin.first?.matchedName == "Ardenvale Palace")
    #expect(Set(latin.map(\.id)) == ["a", "b", "c"])
  }

  @Test func ofTwoEqualPlacesTheOneNearerTheViewComesFirst() {
    let northvale = Self.at(14.0, 22.0), southvale = Self.at(11.0, 24.0)
    let candidates = [
      Self.place("southvale", ["Gare Centrale"], kind: .station, at: southvale, importance: 45),
      Self.place("northvale", ["Gare Centrale"], kind: .station, at: Self.at(14.0034, 21.9978), importance: 45),
    ]
    let nearNorth = PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("gare centrale", context: .init(viewCenter: northvale, viewSpanMetres: 8_000)))
    #expect(nearNorth.map(\.id) == ["northvale", "southvale"])
    let nearSouth = PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("gare centrale", context: .init(viewCenter: southvale, viewSpanMetres: 8_000)))
    #expect(nearSouth.map(\.id) == ["southvale", "northvale"])
    // With no view, the trip's spots decide.
    let trip = PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("gare", context: .init(tripPoints: [southvale])))
    #expect(trip.first?.id == "southvale")
    // Equal in everything: the order is still the same every time.
    let twins = [Self.place("y", ["Twin"], at: northvale), Self.place("x", ["Twin"], at: Self.at(-10.0, 40.0))]
    #expect(PlaceSearchRanking.rank(twins, query: PlaceSearchQuery("twin")).map(\.id) == ["x", "y"])
  }

  @Test func theBetterKnownOfTwoEqualMatchesComesFirst() {
    let here = Self.at(12.0, 30.0)
    let candidates = [Self.place("small", ["Kinmere"], at: here, importance: 5), Self.place("famous", ["Kinmere"], at: Self.at(12.001, 30.0), importance: 95)]
    #expect(PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("kinmere", context: .init(viewCenter: here))).first?.id == "famous")
  }

  @Test func oneVisitedPlaceFoundTwiceIsOneResult() {
    let palace = Self.at(10.0796, 20.077)
    let photo = UUID()
    let bounds = PlaceSearchBounds(south: 10.076, west: 20.074, north: 10.084, east: 20.080)
    let candidates = [
      Self.place("place:1", ["아르덴궁", "Ardenvale Palace"], at: palace, importance: 90, bounds: bounds),
      Self.place("visit:1", ["아르덴궁"], kind: .visit, at: Self.at(10.0790, 20.0768), importance: 60, photos: [photo]),
      Self.place("place:2", ["아르덴궁"], at: Self.at(12.1, 22.0), importance: 10),
    ]
    let results = PlaceSearchRanking.rank(candidates, query: PlaceSearchQuery("아르덴궁", context: .init(viewCenter: palace)))
    #expect(results.map(\.id) == ["visit:1", "place:2"])
    #expect(results.first?.place.bounds == bounds && results.first?.place.photoIDs == [photo])
    #expect(results.first?.kindLabel == "다녀간 명소")
  }

  @Test func aPlaceIsNearWithinItsFootprintOrItsReach() {
    let bounds = PlaceSearchBounds(south: 10, west: 20, north: 10.01, east: 20.01)
    let park = Self.place("p", ["Park"], at: Self.at(10.005, 20.005), bounds: bounds)
    #expect(park.isNear(Self.at(10.0, 20.0)))
    #expect(park.isNear(Self.at(10.0105, 20.005)))
    #expect(!park.isNear(Self.at(10.02, 20.005)))
    let station = Self.place("s", ["Station"], kind: .station, at: Self.at(10, 20))
    #expect(station.isNear(Self.at(10.002, 20)) && !station.isNear(Self.at(10.004, 20)))
  }

  // MARK: Sources

  @Test func withTheStoreUnpluggedTheTripsOwnPlacesAreFound() async throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places, in: folder)
    let trip = PlaceSearchListSource([Self.place("visit:9", ["미술관 정원"], kind: .visit, at: Self.at(10.002, 20.002))])
    // The drive goes away after the store was found.
    try FileManager.default.removeItem(at: store.url)
    let gone = PlaceSearch(sources: [OfflinePlaceSearchSource(store: { store }), trip])
    let response = try await gone.results(for: PlaceSearchQuery("미술관", context: .init(viewCenter: Self.at(10.002, 20.002))))
    #expect(response.results.map(\.id) == ["visit:9"])
    #expect(response.notes == [.placeStoreMissing])
    // No store found at all.
    let none = PlaceSearch(sources: [OfflinePlaceSearchSource(store: { nil }), trip])
    #expect(try await none.results(for: PlaceSearchQuery("정원")).results.map(\.id) == ["visit:9"])
  }

  @Test func theStoreFindsPlacesNearTheViewInAnyLanguageAndByCode() async throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(transit: OfflinePlaceStoreTests.subway, places: Self.places, in: folder)
    let source = OfflinePlaceSearchSource(store: { store })
    let view = PlaceSearchContext(viewCenter: Self.at(10.005, 20.005), viewSpanMetres: 20_000)
    func found(_ text: String, _ context: PlaceSearchContext = view) async throws -> [String] {
      PlaceSearchRanking.rank(try await source.candidates(for: PlaceSearchQuery(text, context: context)).candidates,
                              query: PlaceSearchQuery(text, context: context)).map(\.place.title)
    }
    #expect(try await found("아르덴").first == "아르덴궁")
    #expect(try await found("ardenvale palace").first == "아르덴궁")
    #expect(try await found("sacre voeu") == ["Sacré-Vœu"])
    #expect(try await found("hidden") == ["Hidden Corner"])
    #expect(try await found("tst") == ["Test Airport"])
    #expect(try await found("b station").contains("B Station"))
    // Far from the view and the trip, and without the name list: not found.
    #expect(try await found("far museum").isEmpty)
    // Near the trip's spots, though the view is elsewhere.
    #expect(try await found("far museum", PlaceSearchContext(tripPoints: [Self.at(45.0, 100.0)])) == ["Far Museum"])
  }

  /// A place of the store keeps its title (Korean, else its own name) and carries its names by
  /// language beside it, so a list can read the local name after the title; either name finds it.
  @Test func aStorePlaceKeepsItsTitleAndCarriesItsNamesByLanguage() throws {
    let point = E7Point(latitude: 10, longitude: 20)
    let square = OfflineNames(name: "Plaza Tormié", ko: "토르미에 광장", en: "Tormie Square")
    let place = try #require(OfflinePlaceSearchSource.place(osm: 44, placeClass: OfflinePlaceClass.square.rawValue, rank: 40, point: point, names: square, box: nil))
    #expect(place.title == "토르미에 광장" && place.placeNames == square && place.names == ["Plaza Tormié", "토르미에 광장", "Tormie Square"])
    #expect(place.placeNames?.original(beside: place.title) == "Plaza Tormié")
    let halt = OfflineNames(name: "Зорвамик", en: "Zorvamik")
    let stop = try #require(OfflinePlaceSearchSource.stop(id: 7, kind: OfflineStopKind.station.rawValue, point: point, names: halt))
    #expect(stop.title == "Зорвамик" && stop.placeNames == halt && stop.placeNames?.original(beside: stop.title) == nil)
    let field = OfflineNames(name: "누벨란 비행장")
    let airport = try #require(OfflinePlaceSearchSource.airport(id: 9, point: point, iata: "NVL", icao: nil, names: field, kind: nil, box: nil))
    #expect(airport.title == "누벨란 비행장" && airport.placeNames == field && airport.placeNames?.original(beside: airport.title) == nil)
    // An airport the store names only by its code: the code is shown, alone.
    let coded = try #require(OfflinePlaceSearchSource.airport(id: 10, point: point, iata: "NVX", icao: nil, names: OfflineNames(), kind: nil, box: nil))
    #expect(coded.title == "NVX" && coded.placeNames?.original(beside: coded.title) == nil)
    // Typed in either language, the place is found under the same title, its names still with it.
    for text in ["토르미에", "plaza tormie", "tormie square"] {
      let found = PlaceSearchRanking.rank([place, stop, airport], query: PlaceSearchQuery(text))
      #expect(found.map(\.place.title) == ["토르미에 광장"] && found.first?.place.placeNames == square)
    }
    #expect(PlaceSearchRanking.rank([place, stop, airport], query: PlaceSearchQuery("зорвамик")).map(\.place.title) == ["Зорвамик"])
    // Its English name still finds it.
    #expect(PlaceSearchRanking.rank([place, stop, airport], query: PlaceSearchQuery("zorvamik")).map(\.place.title) == ["Зорвамик"])
    // A place made without them (the trip's own, Apple's) has none.
    #expect(Self.place("visit:1", ["토르미에 광장"], at: Self.at(10, 20)).placeNames == nil)
  }

  /// A box of thousands of places and stations: their names compared with the query by four threads
  /// give the same places in the same order as one thread, with the row cap and a stop both kept.
  @Test func rowsComparedSideBySideGiveWhatOneThreadGives() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    typealias T = OfflinePlaceStoreTests
    let names = ["Museum", "Muséum", "MUSEUM of Art", "Twin", "박물관", "Old Mill", "Musée du Vale"]
    var places: [String] = []
    for index in 0..<3_000 {
      let kind = index % 3 == 0 ? "museum" : "attraction"
      let name = names[index % names.count] + " " + String(index % 97)
      let point: (Double, Double) = (10 + Double(index % 60) / 10_000, 20 + Double(index / 60) / 10_000)
      places.append(T.feature("node", 10_000 + Int64(index), ["tourism": kind, "name": name], point: point))
    }
    var lines: [String] = []
    for index in 0..<1_500 {
      let name = (index % 2 == 0 ? "Museum" : "Twin") + "%20%" + String(index % 89)
      lines.append("n" + String(50_000 + index) + " Trailway=station,name=" + name + " " + T.node(index % 40, index / 40))
    }
    let stations = lines.joined(separator: "\n")
    let (store, _) = try T.build(transit: stations, places: places, in: folder)
    let reader = try store.reader()
    let box = OfflinePlaceGeometry.box(around: E7Point(latitude: 10.003, longitude: 20.025), metres: 10_000)
    for text in ["museum", "twin 1", "박물", "mus 4"] {
      let query = PlaceSearchText.Folded(text)
      let one = try reader.searchCandidates(in: box, matching: query, width: 1)
      for width in [4, 8] { #expect(try reader.searchCandidates(in: box, matching: query, width: width) == one) }
      if text == "museum" { #expect(one.count > OfflinePlaceStore.Reader.matchRun && one.contains { $0.kind == PlaceSearchKind.station }) }
      #expect(!one.isEmpty)
      // At most `rows` of each kind are read, whichever thread compares them.
      let capped = try reader.searchCandidates(in: box, matching: query, rows: 2_500, width: 1)
      #expect(capped.count < one.count || one.count <= 2_500)
      #expect(try reader.searchCandidates(in: box, matching: query, rows: 2_500, width: 4) == capped)
    }
    let stop = CancelFlag(); stop.set()
    #expect(throws: CancellationError.self) { try reader.searchCandidates(in: box, matching: PlaceSearchText.Folded("museum"), cancel: stop, width: 4) }
  }

  @Test func theNameListFindsTheBetterKnownPlacesAnywhere() async throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(transit: OfflinePlaceStoreTests.subway, places: Self.places, in: folder)
    let index = PlaceSearchIndex(recheckAfter: .zero)
    let url = index.location(for: store)
    #expect(url == folder.appending(path: "journey-world-places.search.sqlite"))
    let source = OfflinePlaceSearchSource(index: index, store: { store })
    func found(_ text: String) async throws -> [String] {
      let query = PlaceSearchQuery(text)
      return PlaceSearchRanking.rank(try await source.candidates(for: query).candidates, query: query).map(\.place.title)
    }
    // Searching never makes the list: without it, only the view and the trip, and a note says so.
    let before = try await source.candidates(for: PlaceSearchQuery("far mus"))
    #expect(before.candidates.isEmpty && before.notes == [.placeSearchListMissing])
    #expect(!FileManager.default.fileExists(atPath: url.path))

    // The build tool makes it beside the store; the next search finds it.
    let summary = try PlaceSearchIndex.write(store)
    #expect(summary.entries >= 5 && summary.bytes > 0)
    #expect(PlaceSearchIndex.isCurrent(url, buildID: store.buildID))
    #expect(!PlaceSearchIndex.isCurrent(url, buildID: "another build"))
    #expect(await index.readiness(for: store) == .ready(url))
    #expect(try await source.candidates(for: PlaceSearchQuery("far mus")).notes.isEmpty)
    #expect(try await found("far mus") == ["Far Museum"])
    #expect(try await found("아르덴궁") == ["아르덴궁"])
    #expect(try await found("palace arden") == ["아르덴궁"])
    #expect(try await found("테스트") == ["테스트시"])
    #expect(try await found("xtst") == ["Test Airport"])
    #expect(try await found("b station") == ["B Station"])
    // A little-known place is in the list only near the view or the trip.
    #expect(try await found("hidden").isEmpty)
    // The store itself is untouched; the list is its own file.
    #expect(try OfflinePlaceStore.open(store.url).buildID == store.buildID)
    #expect(!FileManager.default.fileExists(atPath: url.path + ".part"))

    // A list that goes away is missed at the next search, with the note, and found again once remade.
    try FileManager.default.removeItem(at: url)
    let gone = try await source.candidates(for: PlaceSearchQuery("far mus"))
    #expect(gone.candidates.isEmpty && gone.notes == [.placeSearchListMissing])
    try PlaceSearchIndex.write(store)
    #expect(try await found("far mus") == ["Far Museum"])
  }

  @Test func aListMadeForAnotherBuildIsNotUsed() async throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(places: Self.places, in: folder)
    let directory = folder.appending(path: "index")
    let index = PlaceSearchIndex(directory: directory, recheckAfter: .zero)
    let url = index.location(for: store)
    try PlaceSearchIndex.write(store, to: url)
    let rebuilt = OfflinePlaceStore(url: store.url, buildID: "rebuilt", osmBase: store.osmBase, coverage: store.coverage,
                                    sizeBytes: store.sizeBytes, counts: store.counts)
    #expect(await index.readiness(for: store) == .ready(url))
    #expect(await index.readiness(for: rebuilt) == .missing)
    try PlaceSearchIndex.write(rebuilt, to: url)
    #expect(await index.readiness(for: rebuilt) == .ready(url))
    #expect(PlaceSearchIndex.isCurrent(url, buildID: "rebuilt"))
  }

  @Test func aCommonWordDoesNotCrowdOutThePlaceTheOtherWordsName() throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    typealias T = OfflinePlaceStoreTests
    // Forty better-known museums, and the one asked for, less known, its common word not first.
    var features = (0..<40).map { T.feature("node", 200 + Int64($0), ["tourism": "museum", "name": "Museum \($0)", "wikidata": "Q\(100 + $0)",
                                                                       "name:de": "M\($0)", "name:fr": "M\($0)", "name:it": "M\($0)"],
                                            point: (40.0 + Double($0) / 100, 60.0)) }
    features.append(T.feature("node", 300, ["building": "yes", "historic": "memorial", "name": "National Museum of Ardenvale", "wikidata": "Q300"], point: (-30, -60)))
    let (store, _) = try T.build(places: features, in: folder)
    let url = folder.appending(path: "list.sqlite")
    try PlaceSearchIndex.write(store, to: url)
    let reader = try store.reader()
    func titles(_ text: String) throws -> [String] {
      try PlaceSearchIndex.search(url, PlaceSearchText.Folded(text), reader: reader, limit: 5).map(\.title)
    }
    #expect(try titles("museum of ardenvale") == ["National Museum of Ardenvale"])
    #expect(try titles("ardenvale museum") == ["National Museum of Ardenvale"])
    // One word alone: the better known of it first.
    #expect(try titles("museum").count == 5)
    #expect(try !titles("museum").contains("National Museum of Ardenvale"))
  }

  // MARK: Asking

  /// Counts how often it is asked; answers after `delay`.
  actor Counting: PlaceSearchSource {
    var asked = 0
    /// How often it got to answer: a search cancelled while this source was still waiting out its delay leaves it at zero.
    var answered = 0
    /// Says each time the source is asked, for a test that must not go on before then.
    nonisolated let asking = AsyncStream<Void>.makeStream()
    let places: [PlaceSearchCandidate]
    let delay: Duration
    init(_ places: [PlaceSearchCandidate], delay: Duration = .zero) { self.places = places; self.delay = delay }
    func candidates(for query: PlaceSearchQuery) async throws -> PlaceSearchBatch {
      asked += 1
      asking.continuation.yield()
      if delay > .zero { try await Task.sleep(for: delay) }
      answered += 1
      return PlaceSearchBatch(candidates: places)
    }
  }

  @Test func theFallbackIsAskedOnlyWhenTheOthersFoundLittle() async throws {
    let here = Self.at(1, 1)
    let many = (0..<6).map { Self.place("local\($0)", ["Plaza \($0)"], at: here) }
    let apple = Counting([Self.place("apple", ["Plaza Apple"], kind: .apple, at: here)])
    let rich = PlaceSearch(sources: [PlaceSearchListSource(many)], fallback: apple)
    #expect(try await rich.results(for: PlaceSearchQuery("plaza")).results.count == 6)
    #expect(await apple.asked == 0)
    let poor = PlaceSearch(sources: [PlaceSearchListSource(Array(many.prefix(2)))], fallback: apple)
    var updates: [PlaceSearchResponse] = []
    for try await update in poor.updates(for: PlaceSearchQuery("plaza")) { updates.append(update) }
    #expect(updates.map(\.isFinal) == [false, true])
    #expect(updates.first?.results.count == 2 && updates.last?.results.count == 3)
    #expect(await apple.asked == 1)
    // Too short to search: nobody is asked.
    #expect(try await poor.results(for: PlaceSearchQuery("p")).results.isEmpty)
    #expect(await apple.asked == 1)
  }

  @Test func aCancelledSearchStopsItsSourcesAtOnce() async throws {
    // The source would answer after an hour and the patience is longer still. No test run lasts that long,
    // so only the cancellation can end this search, whatever the load.
    let slow = Counting([Self.place("slow", ["Slow Place"], at: Self.at(1, 1))], delay: .seconds(3600))
    let apple = Counting([Self.place("apple", ["Slow Apple"], kind: .apple, at: Self.at(1, 1))])
    let search = PlaceSearch(sources: [slow], fallback: apple, patience: .seconds(7200))
    let task = Task {
      // Were the search ever to end without asking its source, the wait below ends too instead of hanging.
      defer { slow.asking.continuation.finish() }
      return try await search.results(for: PlaceSearchQuery("slow"))
    }
    // Cancelled only once the source is really being asked.
    var isAsking = false
    for await _ in slow.asking.stream { isAsking = true; break }
    try #require(isAsking)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    // The search ended while its source had still not answered: the cancel ended it, not the source's answer.
    #expect(await slow.asked == 1)
    #expect(await slow.answered == 0)
    #expect(await apple.asked == 0)
  }

  /// A source that answers only when let go: a store whose drive macOS is still asking about. A
  /// cancelled search stops waiting on it.
  final class Held: PlaceSearchSource, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var released = false
    let places: [PlaceSearchCandidate]
    init(_ places: [PlaceSearchCandidate]) { self.places = places }
    func release() {
      let all = lock.withLock { released = true; let all = waiting; waiting = [:]; return all }
      for one in all.values { one.resume() }
    }
    func candidates(for query: PlaceSearchQuery) async throws -> PlaceSearchBatch {
      let id = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
          let now: Bool? = lock.withLock {
            if released { return true }
            if Task.isCancelled { return nil }
            waiting[id] = continuation; return false
          }
          switch now {
          case true?: continuation.resume()
          case nil: continuation.resume(throwing: CancellationError())
          case false?: break
          }
        }
      } onCancel: {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
      }
      return PlaceSearchBatch(candidates: places)
    }
  }

  @Test func aSlowSourceShowsTheOthersAtOnceAndJoinsWhenItAnswers() async throws {
    let here = Self.at(1, 1)
    let slow = Held([Self.place("store", ["Lantern Inn Downtown"], at: here)])
    let trip = PlaceSearchListSource([Self.place("trip", ["Lantern Inn"], kind: .tripPlace, at: here)])
    let search = PlaceSearch(sources: [slow, trip], patience: .milliseconds(200))
    var updates: [PlaceSearchResponse] = []
    for try await update in search.updates(for: PlaceSearchQuery("lantern inn")) {
      updates.append(update)
      // The fast source's places are shown once the search's patience is up, the slow one still held
      // (it answers only once released below), so the answer never waited for it.
      if updates.count == 1 {
        #expect(update.results.map(\.id) == ["trip"])
        #expect(update.isLoading && update.isSettled && !update.isFinal)
        slow.release()
      }
    }
    #expect(updates.count == 2)
    #expect(Set(updates.last?.results.map(\.id) ?? []) == ["trip", "store"])
    #expect(updates.last.map { $0.isFinal && !$0.isLoading } == true)
  }

  @Test func aSearchThatNeverHearsFromASourceStillAnswers() async throws {
    let here = Self.at(1, 1)
    let stuck = Held([Self.place("store", ["Lantern Inn"], at: here)])
    defer { stuck.release() }
    let trip = PlaceSearchListSource([Self.place("trip", ["Lantern Inn"], kind: .tripPlace, at: here)])
    let apple = Counting([Self.place("apple", ["Lantern Inn Express"], kind: .apple, at: here)])
    // Found little: the fallback is asked once its patience is up, without waiting for the stuck source.
    let response = try await PlaceSearch(sources: [stuck, trip], fallback: apple, patience: .milliseconds(150), fallbackPatience: .milliseconds(300))
      .results(for: PlaceSearchQuery("lantern inn"))
    #expect(Set(response.results.map(\.id)) == ["trip", "apple"])
    #expect(response.isLoading && !response.isFinal)
    #expect(await apple.asked == 1)
    // Everything answering together is one final answer, as before.
    let quick = try await PlaceSearch(sources: [trip], patience: .milliseconds(150)).updates(for: PlaceSearchQuery("lantern"))
      .reduce(into: [PlaceSearchResponse]()) { $0.append($1) }
    #expect(quick.map(\.isFinal) == [true])
  }

  @Test func aSlowSourceThatAnswersInTimeDecidesTheFallback() async throws {
    let here = Self.at(1, 1)
    let slow = Held((0..<6).map { Self.place("store\($0)", ["Lantern Inn \($0)"], at: here) })
    let trip = PlaceSearchListSource([Self.place("trip", ["Lantern Inn"], kind: .tripPlace, at: here)])
    let apple = Counting([Self.place("apple", ["Lantern Inn Express"], kind: .apple, at: here)])
    let search = PlaceSearch(sources: [slow, trip], fallback: apple, patience: .milliseconds(100), fallbackPatience: .seconds(3600))
    var updates: [PlaceSearchResponse] = []
    for try await update in search.updates(for: PlaceSearchQuery("lantern inn")) {
      updates.append(update)
      // The trip's place is shown at patience; the fallback waits for the store, which then finds enough.
      if updates.count == 1 {
        #expect(update.results.map(\.id) == ["trip"])
        #expect(update.isLoading && !update.isSettled)
        slow.release()
      }
    }
    #expect(updates.last.map { $0.isFinal && $0.results.count == 7 } == true)
    #expect(await apple.asked == 0)
  }

  @Test func aSearchWithNoSourcesAsksItsFallback() async throws {
    let apple = Counting([Self.place("apple", ["Lantern Inn Express"], kind: .apple, at: Self.at(1, 1))])
    let updates = try await PlaceSearch(sources: [], fallback: apple).updates(for: PlaceSearchQuery("lantern"))
      .reduce(into: [PlaceSearchResponse]()) { $0.append($1) }
    #expect(updates.last.map { $0.isFinal && $0.results.map(\.id) == ["apple"] } == true)
    #expect(await apple.asked == 1)
    // Nothing to ask at all: one empty final answer.
    let none = try await PlaceSearch(sources: []).results(for: PlaceSearchQuery("lantern"))
    #expect(none.isFinal && none.results.isEmpty)
  }

  @Test func aStoreOpenedWithALimitStopsWaitingAtTheLimit() async throws {
    let gate = DispatchSemaphore(value: 0)
    let opener = OfflinePlaceStoreOpener { gate.wait(); return nil }
    defer { gate.signal() }
    // The opening is held until the test ends: the answer can only be the limit's.
    #expect(await opener.store(within: .milliseconds(100)) == nil)
    #expect(opener.openings == 1)
  }

  @Test func theStoreIsOpenedOnceForEveryoneWaitingAndNeverOnTheMainThread() async throws {
    let gate = DispatchSemaphore(value: 0)
    let onMain = NSLock()
    nonisolated(unsafe) var openedOnMain = false
    let opener = OfflinePlaceStoreOpener {
      onMain.withLock { openedOnMain = openedOnMain || Thread.isMainThread }
      gate.wait()
      return nil
    }
    let waiters = (0..<5).map { _ in Task { @MainActor in try await opener.store() } }
    try await Task.sleep(for: .milliseconds(100))
    // The main actor is free while the opening waits.
    #expect(await MainActor.run { true })
    #expect(opener.openings == 1)
    // A waiter cancelled stops waiting at once; the opening goes on for the others.
    waiters[0].cancel()
    await #expect(throws: CancellationError.self) { try await waiters[0].value }
    gate.signal()
    for waiter in waiters.dropFirst() { #expect(try await waiter.value == nil) }
    #expect(opener.openings == 1)
    #expect(!onMain.withLock { openedOnMain })
    // Asked again after it answered, the store is looked for again.
    gate.signal()
    #expect(try await opener.store() == nil)
    #expect(opener.openings == 2)
  }

  @Test func aStoreStillOpeningLeavesTheTripsPlacesToAnswer() async throws {
    let gate = DispatchSemaphore(value: 0)
    let opener = OfflinePlaceStoreOpener { gate.wait(); return nil }
    defer { gate.signal() }
    let trip = PlaceSearchListSource([Self.place("trip", ["Lantern Inn"], kind: .tripPlace, at: Self.at(1, 1))])
    let search = PlaceSearch(sources: [OfflinePlaceSearchSource(store: { try await opener.store() }), trip], patience: .milliseconds(150))
    for _ in 0..<3 {
      let response = try await search.results(for: PlaceSearchQuery("lantern inn"))
      #expect(response.results.map(\.id) == ["trip"] && response.isLoading)
    }
    // Three searches, one opening.
    #expect(opener.openings == 1)
  }

  // MARK: Synthetic store

  /// Around 10° N 20° E: a palace with Korean and English names, an accented church, a little-known
  /// viewpoint, a city, an airport; a museum far away.
  static var places: [String] {
    typealias T = OfflinePlaceStoreTests
    return [
      T.feature("way", 101, ["historic": "palace", "name": "아르덴궁", "name:ko": "아르덴궁", "name:en": "Ardenvale Palace", "name:fr": "Palais d'Ardenvale",
                             "wikidata": "Q10"], rings: [T.square(2, 2, 3)]),
      T.feature("node", 102, ["building": "church", "name": "Sacré-Vœu", "wikidata": "Q11"], point: (10.008, 20.001)),
      T.feature("node", 103, ["tourism": "viewpoint", "name": "Hidden Corner"], point: (10.006, 20.006)),
      T.feature("node", 104, ["place": "city", "name": "Testville", "name:ko": "테스트시"], point: (10.02, 20.02)),
      T.feature("way", 105, ["aeroway": "aerodrome", "iata": "TST", "icao": "XTST", "name": "Test Airport", "aerodrome:type": "international"],
                rings: [T.square(50, 50, 20)]),
      T.feature("node", 106, ["tourism": "museum", "name": "Far Museum", "wikidata": "Q12"], point: (45.0, 100.0)),
    ]
  }
}
