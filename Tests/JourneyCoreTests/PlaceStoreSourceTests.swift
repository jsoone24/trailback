import Foundation
import Testing

@testable import JourneyCore

/// A trip's place names, landmarks and airports from the hosted place pack when no place store is on
/// this Mac: a synthetic library and a synthetic place store, exported as a pack and served by a
/// stand-in host inside the process (`RoadPackHostStub`). What the pack gives is what the store file
/// gives; a host that is down, out of reach, failing part way or ignoring ranges shows nothing, throws
/// nothing and leaves what the library kept; and the next calculation fills what is missing. No request
/// leaves the process and every name and position is made up.
struct PlaceStoreSourceTests {
  typealias Packs = HostedPlacePackTests
  typealias Places = OfflinePlaceStoreTests
  typealias Hosted = HostedPlacePackClientTests.Hosted
  typealias Host = RoadPackHostStub.Host

  // MARK: A trip and the places around it

  /// The end of the trip's track, three quarters of a degree south of its photos: in another cell of
  /// the pack, and too far for anything asked about the photos to reach.
  static func trackEnd(from spot: GeoCoordinate) throws -> GeoCoordinate { try GeoCoordinate(latitude: spot.latitude - 0.75, longitude: spot.longitude + 0.3) }

  /// A library with one trip: five photos at one spot over a quarter of an hour, and a location track
  /// that ends far from them.
  static func library(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID, GeoCoordinate) {
    for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
      _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
    }
    let library = try LibrarySession.create(at: fixture.library, title: "Places")
    _ = try await library.reference(folder: fixture.source, minimumAge: 0)
    let photos = try await library.snapshot().photos
    // Where the fixture's photos are, as the fixture writes it; the trip's own reading of it is given back below.
    let end = try trackEnd(from: try GeoCoordinate(latitude: -33.5, longitude: 151.2))
    let gpx = fixture.root.appendingPathComponent("track.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='\(end.latitude - 0.001)' lon='\(end.longitude)'><time>2026-06-14T01:00:00Z</time></trkpt><trkpt lat='\(end.latitude)' lon='\(end.longitude)'><time>2026-06-14T01:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let track = try await library.importEvidence(at: gpx)
    let trip = try await library.saveTrip(title: "Places", start: OfflinePlaceNameTests.start, end: OfflinePlaceNameTests.start.addingTimeInterval(86_400),
      timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [track.id])
    let spot = try #require(try await library.tripWorkspace(tripID: trip.trip.id).photos.first?.coordinate)
    #expect(abs(spot.latitude + 33.5) < 0.001 && abs(spot.longitude - 151.2) < 0.001)
    return (library, trip.trip.id, spot)
  }

  static func ring(_ centre: GeoCoordinate, _ half: Double) -> [[(Double, Double)]] {
    let s = centre.latitude - half, w = centre.longitude - half, n = centre.latitude + half, e = centre.longitude + half
    return [[(s, w), (s, e), (n, e), (n, w), (s, w)]]
  }

  /// Around the photos: a park, a monument inside it, a city and an airfield. At the track's end: a
  /// second airfield, which only the track's positions bring. A village far from all of it. And
  /// little-known sights around the photos, which no question of a calculation reads.
  static func places(around spot: GeoCoordinate) throws -> [String] {
    let end = try trackEnd(from: spot)
    let monument = ["historic": "monument", "name": "Test Monument", "name:ko": "시험 기념탑", "wikidata": "Q1", "wikipedia": "en:Test",
                    "name:fr": "Monument", "name:de": "Denkmal", "name:ja": "記念塔", "name:es": "Monumento"]
    var features = [
      Places.feature("way", 7, ["leisure": "park", "name": "Test Park", "name:ko": "시험 공원", "name:en": "Test Park"], rings: ring(spot, 0.002)),
      Places.feature("way", 21, monument, rings: ring(spot, 0.0002)),
      Places.feature("node", 9, ["place": "city", "name": "Testville", "name:ko": "시험시"], point: (spot.latitude + 0.01, spot.longitude + 0.01)),
      Places.feature("way", 58, ["aeroway": "aerodrome", "iata": "TST", "icao": "XTST", "name": "Test Airport", "name:ko": "테스트 공항",
        "aerodrome:type": "international"], rings: ring(try GeoCoordinate(latitude: spot.latitude + 0.1, longitude: spot.longitude + 0.1), 0.01)),
      Places.feature("way", 59, ["aeroway": "aerodrome", "iata": "TSU", "icao": "XTSU", "name": "Far Airport", "aerodrome:type": "international"],
        rings: ring(try GeoCoordinate(latitude: end.latitude - 0.1, longitude: end.longitude), 0.01)),
    ]
    // Enough of each kind that its block is more than one chunk, so that a block nobody asked for is
    // not fetched by lying beside one that was: hamlets some kilometres from the photos, sights and
    // small airfields around the track's end.
    for index in 0..<40 {
      features.append(Places.feature("node", Int64(400 + index), ["place": "hamlet", "name": "Hamlet \(index) beyond the hill"],
        point: (spot.latitude + 0.06 + 0.002 * Double(index % 8), spot.longitude - 0.06 - 0.002 * Double(index / 8))))
      var sight = monument
      sight["name"] = "Sight \(index) by the track"; sight["name:ko"] = "길가 명소 \(index)"; sight["wikidata"] = "Q\(500 + index)"
      features.append(Places.feature("node", Int64(500 + index), sight, point: (end.latitude + 0.0004 * Double(index % 8 - 4), end.longitude + 0.0004 * Double(index / 8 - 2))))
      features.append(Places.feature("node", Int64(600 + index), ["aeroway": "aerodrome", "icao": "Y\(String(format: "%03d", index))", "name": "Strip \(index) of the far cell"],
        point: (end.latitude - 0.2 + 0.003 * Double(index % 8), end.longitude + 0.003 * Double(index / 8))))
    }
    // In a cell no position of the trip is near, and more than one chunk of them: never fetched for it.
    for index in 0..<60 {
      features.append(Places.feature("node", Int64(300 + index), ["place": "village", "name": "Elsewhere \(index) of the far cell"],
        point: (spot.latitude + 3 + 0.002 * Double(index % 8), spot.longitude + 3 + 0.002 * Double(index / 8))))
    }
    for index in 0..<40 {
      features.append(Places.feature("node", Int64(100 + index), ["natural": "peak", "name": "Low Peak \(index)"],
        point: (spot.latitude + 0.003 * Double(index % 7 - 3), spot.longitude + 0.003 * Double(index / 7 - 3))))
    }
    return features
  }

  /// What a calculation keeps in the library about a trip's places, as far as two libraries can be compared.
  struct Kept: Equatable {
    var names: [String: OfflinePlaceNameSet.Entry]?
    var airports: [String]?
    var landmarks: [String]?
    var visits: [String]?
  }

  static func kept(_ library: LibrarySession, _ trip: UUID) async throws -> Kept {
    Kept(names: try await library.offlinePlaceNames(tripID: trip)?.names,
         airports: try await library.offlineAirportSet(tripID: trip)?.airports.compactMap(\.iata).sorted(),
         landmarks: try await library.landmarkCandidates(tripID: trip)?.candidates.map { "\($0.key) \($0.names.name ?? "")" },
         visits: try await library.recallLandmarkVisits(tripID: trip)?.visits.map { "\($0.title) \($0.memberPhotoIDs.count)" })
  }

  /// The place steps of a calculation, as the app runs them: what the questions read is fetched, then
  /// the airports, the names and the landmarks are asked for. Nothing here may throw for a host.
  @discardableResult
  static func calculate(_ library: LibrarySession, _ trip: UUID, from source: PlaceStoreSource) async throws -> Bool {
    try await source.fill(tripID: trip, in: library)
  }

  struct World {
    let fixture: ArchiveFixture
    let library: LibrarySession
    let trip: UUID
    let spot: GeoCoordinate
    let hosted: Hosted
    /// What the store file gives the same trip, in a library of its own.
    let expected: Kept
    func clean() { fixture.clean(); hosted.built.clean() }
    func source(_ client: HostedPlacePackClient, languages: [String] = ["ko", "en"]) -> PlaceStoreSource {
      PlaceStoreSource.current(.init(store: nil), allowsInternet: true, hosted: client, languages: languages)
    }
  }

  static func world() async throws -> World {
    let fixture = try ArchiveFixture()
    let (library, trip, spot) = try await library(fixture)
    let built = try Packs.built(try places(around: spot), samples: 3)
    let hosted = Hosted(built: built, host: Host(serving: built.out, packID: built.pack.packID), root: built.folder.appending(path: "kept"))
    // The same trip in another library, asked of the store file.
    let other = try ArchiveFixture(); defer { other.clean() }
    let (plain, plainTrip, _) = try await Self.library(other)
    #expect(try await calculate(plain, plainTrip, from: PlaceStoreSource(store: built.store)))
    let expected = try await kept(plain, plainTrip)
    // The store names the spot, finds both airfields, the monument and a visit to it: there is something to lose.
    #expect(expected.names?.count == 1 && expected.airports == ["TST", "TSU"] && (expected.landmarks?.count ?? 0) > 1 && expected.visits?.count == 1)
    return World(fixture: fixture, library: library, trip: trip, spot: spot, hosted: hosted, expected: expected)
  }

  static let nothing = Kept(names: nil, airports: nil, landmarks: nil, visits: nil)

  // MARK: The rule

  @Test func thePackIsUsedOnlyWithNoStoreNoDriveToWaitForAndFetchingOn() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let client = world.hosted.client()
    typealias Access = OfflineStoreAccess.Resolution<OfflinePlaceStore>
    func source(_ access: Access, internet: Bool = true, hosted: HostedPlacePackClient? = client) -> PlaceStoreSource {
      PlaceStoreSource.current(access, allowsInternet: internet, hosted: hosted)
    }
    let none = source(Access(store: nil))
    #expect(none.pack === client && none.store == nil && none.answers)
    // The store file comes first, and a drive that has not answered or was refused is not gone round.
    let file = source(Access(store: world.hosted.built.store))
    #expect(file.pack == nil && file.store == world.hosted.built.store && file.answers && file.kept == world.hosted.built.store)
    #expect(source(Access(store: nil, block: .pending)).pack == nil && !source(Access(store: nil, block: .pending)).answers)
    #expect(source(Access(store: nil, block: .denied)).pack == nil && source(Access(store: nil, block: .denied)).block == .denied)
    // Fetching turned off in Settings, or no pack hosted: nothing answers, and nothing is asked.
    #expect(source(Access(store: nil), internet: false).pack == nil && !source(Access(store: nil), internet: false).answers)
    #expect(source(Access(store: nil), hosted: nil).pack == nil)
    let suite = "place-source-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
    #expect(PlaceStoreSource.current(Access(store: nil), defaults, hosted: client).pack === client)
    defaults.set(false, forKey: OfflineRoadStore.publicServerKey)
    #expect(PlaceStoreSource.current(Access(store: nil), defaults, hosted: client).pack == nil)
    // A Mac that was never told of a place store has none to speak of as not connected.
    #expect(!OfflinePlaceStore.isKnown(defaults, withoutStores: false))
    defaults.set([""], forKey: OfflinePlaceStore.registryKey)
    #expect(!OfflinePlaceStore.isKnown(defaults, withoutStores: false))
    defaults.set(["/Volumes/none/\(OfflinePlaceStore.fileName)"], forKey: OfflinePlaceStore.registryKey)
    #expect(OfflinePlaceStore.isKnown(defaults, withoutStores: false) && !OfflinePlaceStore.isKnown(defaults, withoutStores: true))
    defaults.removeObject(forKey: OfflinePlaceStore.registryKey)
    defaults.set("/Volumes/none/\(OfflinePlaceStore.fileName)", forKey: OfflinePlaceStore.locationKey)
    #expect(OfflinePlaceStore.isKnown(defaults, withoutStores: false))
    // With neither, a calculation is given no store and reads nothing; with the file, the file.
    #expect(try await source(Access(store: nil), hosted: nil).prepared(for: world.trip, in: world.library).store == nil)
    #expect(try await file.prepared(for: world.trip, in: world.library).complete)
    #expect(world.hosted.host.requests.isEmpty)
    // A pack holds no stops or lines: whoever reads those is given no store at all.
    #expect(world.hosted.built.store.forTransit != nil && world.hosted.built.hosted.forTransit == nil)
    #expect(LibrarySession.placeLookup(world.hosted.built.hosted) == nil && LibrarySession.placeLookup(world.hosted.built.store) != nil)
    #expect(AppLanguage.placePackLanguages == ["ko", "en"])
  }

  // MARK: A trip from the pack

  @Test func aTripIsNamedFromThePackAsFromTheStoreAndTheNextRunAsksNothing() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let host = world.hosted.host, client = world.hosted.client()
    #expect(try await Self.kept(world.library, world.trip) == Self.nothing)
    #expect(try await Self.calculate(world.library, world.trip, from: world.source(client)))
    #expect(try await Self.kept(world.library, world.trip) == world.expected)
    // What the command-line check prints of it.
    let held = try await world.library.placesHeld(tripID: world.trip)
    #expect(held.names == ["시험 기념탑 / 시험시"])
    #expect(held.airports.filter { !$0.hasPrefix("Y") } == ["TST", "TSU"])
    #expect(held.landmarkCandidates.contains("Test Monument") && held.visits.count == 1)
    // The directory whole, then ranges; and nothing of the little-known sights, which no question read.
    #expect(host.requests.filter { $0.range == nil }.map(\.name) == [HostedPlacePack.directoryName])
    let rest = world.hosted.needed([.world], [.rest], [])
    #expect(!rest.isEmpty && Set(world.hosted.chunksAsked).isDisjoint(with: rest.subtracting(world.hosted.needed([.world], [.settlement, .landmark, .wide, .airport], ["ko", "en"]))))
    #expect(try world.hosted.keptIsTrue())

    // The same calculation again asks the host nothing and changes nothing.
    host.forget()
    #expect(try await Self.calculate(world.library, world.trip, from: world.source(client)))
    #expect(host.requests.isEmpty)
    #expect(try await Self.kept(world.library, world.trip) == world.expected)

    // Everything the three questions read was fetched: with the host out of reach, in another launch
    // and in a library that has nothing kept, each of them is still answered in full.
    host.answering { _, _, _, answer in answer.error = .notConnectedToInternet }
    let other = try ArchiveFixture(); defer { other.clean() }
    let (fresh, freshTrip, _) = try await Self.library(other)
    let later = world.hosted.client()
    #expect(try await Self.calculate(fresh, freshTrip, from: world.source(later)))
    #expect(try await Self.kept(fresh, freshTrip) == world.expected)
    #expect(host.requests.isEmpty && !later.isBackedOff)

    // A reader nobody started is given the kept chunks and never asks the host.
    host.answering(nil)
    let idle = try #require(world.source(world.hosted.client()).kept)
    #expect(try idle.placeName(at: world.spot)?.name == world.expected.names?.values.first?.name)
    // A spot whose chunks were never fetched is not answered, which is not "no name here".
    let far = try GeoCoordinate(latitude: world.spot.latitude + 20, longitude: world.spot.longitude - 40)
    #expect(try world.hosted.built.store.placeName(at: far) == nil)
    #expect(try idle.placeName(at: far) == nil)
    let unfetched = try GeoCoordinate(latitude: world.spot.latitude + 3.001, longitude: world.spot.longitude + 3)
    #expect(try world.hosted.built.store.placeName(at: unfetched) != nil)
    #expect(HostedPlacePackTests.unavailable { _ = try idle.placeName(at: unfetched) } == .missing)
    #expect(host.requests.isEmpty)
    // With no chunk kept at all there is no store to ask, and still no request.
    let empty = world.hosted.client(root: world.hosted.built.folder.appending(path: "empty"))
    #expect(world.source(empty).kept == nil && host.requests.isEmpty)
  }

  @Test func anEnglishReaderFetchesEnglishNamesAlone() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let client = world.hosted.client()
    #expect(try await Self.calculate(world.library, world.trip, from: world.source(client, languages: ["en"])))
    #expect(!world.hosted.chunksAsked.contains { $0.hasPrefix("names.ko.") } && world.hosted.chunksAsked.contains { $0.hasPrefix("names.en.") })
    let names = try #require(try await Self.kept(world.library, world.trip).names?.values.first)
    #expect(names.names?.ko == nil && names.names?.name == world.expected.names?.values.first?.names?.name)
    #expect(try await Self.kept(world.library, world.trip).airports == world.expected.airports)
  }

  // MARK: A host that does not answer as it should

  /// The ways a host fails, each as a change to the answers of a host that serves `folder`.
  static func failures(_ folder: URL) -> [(name: String, change: Host.Change)] {
    [("down", { _, _, _, answer in answer.error = .cannotConnectToHost }),
     ("no network", { _, _, _, answer in answer.error = .notConnectedToInternet }),
     ("times out", { _, _, _, answer in answer.error = .timedOut }),
     ("fails after the directories", { name, _, _, answer in
       if name.contains(".blk") { answer.status = 503; answer.body = Data("busy".utf8); answer.headers = [:] }
     }),
     // The places come and are kept; the names, from another file, do not.
     ("fails part way", { name, _, _, answer in if name.hasPrefix("names.") && name.hasSuffix(".blk") { answer.error = .networkConnectionLost } }),
     // Every answer is the whole file with a 200, whatever range was asked for.
     ("ignores ranges", { name, range, _, answer in
       guard range != nil, let whole = try? Data(contentsOf: folder.appending(path: name)) else { return }
       answer.status = 200; answer.body = whole; answer.headers = [:]
     }),
     ("answers with other bytes", { name, _, _, answer in if name.contains(".blk") { answer.body = Data(repeating: 7, count: answer.body.count) } })]
  }

  @Test(arguments: 0..<7) func aHostThatFailsShowsNothingKeepsWhatWasKeptAndTheNextRunFills(_ index: Int) async throws {
    let world = try await Self.world(); defer { world.clean() }
    let all = Self.failures(world.hosted.built.out)
    #expect(all.count == 7)
    let failure = all[index]
    let host = world.hosted.host
    // A zero quiet time: the run after the failure asks the host again at once, as one five minutes later would.
    let client = world.hosted.client(backOff: .zero)
    host.answering(failure.change)

    // Nothing kept yet: nothing is saved, least of all "no airports" or "no landmarks", and nothing throws.
    #expect(try await !Self.calculate(world.library, world.trip, from: world.source(client)), "\(failure.name)")
    #expect(try await Self.kept(world.library, world.trip) == Self.nothing, "\(failure.name)")
    #expect(!host.requests.isEmpty)
    // Nothing that is not the pack's own bytes was kept.
    #expect(try world.hosted.keptIsTrue(), "\(failure.name)")

    // The host answers again: the next calculation fills everything.
    host.answering(nil)
    #expect(try await Self.calculate(world.library, world.trip, from: world.source(client)), "\(failure.name)")
    #expect(try await Self.kept(world.library, world.trip) == world.expected, "\(failure.name)")

    // The kept chunks are gone (cleared in Settings, or another Mac's cache) and the host fails again:
    // what the library kept stays exactly as it is.
    host.answering(failure.change)
    let cleared = world.hosted.client(root: world.hosted.built.folder.appending(path: "cleared"), backOff: .zero)
    #expect(try await !Self.calculate(world.library, world.trip, from: world.source(cleared)), "\(failure.name)")
    #expect(try await Self.kept(world.library, world.trip) == world.expected, "\(failure.name)")
  }

  /// Whatever is left of the kept chunks (some gone, some cut short, some with other bytes of the
  /// right length, a names directory or the directory itself among them) with a host that cannot be
  /// reached: a trip never named before gets, of each kind of answer, either exactly what the store
  /// file gives or nothing at all, never part of it; and a trip named before keeps every answer.
  @Test func whateverIsLeftOfTheKeptChunksGivesAWholeAnswerOrNone() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let host = world.hosted.host
    let whole = world.hosted.root
    #expect(try await Self.calculate(world.library, world.trip, from: world.source(world.hosted.client())))
    #expect(try await Self.kept(world.library, world.trip) == world.expected)
    let files = world.hosted.kept()
    #expect(files.count > 8 && files.contains("names.ko.dir.0") && files.contains(HostedPlacePack.directoryName))
    host.answering { _, _, _, answer in answer.error = .cannotConnectToHost }
    var random = HostedRoadPackTests.Seeded(state: 77)
    var outcomes = Set<String>()
    for turn in 0..<14 {
      // A copy of everything kept, with some of it damaged; the first turns damage one file each.
      let root = world.hosted.built.folder.appending(path: "left-\(turn)")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let folder = root.appending(path: world.hosted.built.pack.packID)
      try FileManager.default.copyItem(at: whole.appending(path: world.hosted.built.pack.packID), to: folder)
      let damaged = turn < files.count && turn < 6 ? [files[(turn * 5) % files.count]] : files.filter { _ in Int.random(in: 0..<4, using: &random) == 0 }
      for name in damaged {
        let url = folder.appending(path: name)
        let bytes = try Data(contentsOf: url)
        switch Int.random(in: 0..<4, using: &random) {
        case 0: try FileManager.default.removeItem(at: url)
        case 1: try bytes.prefix(bytes.count / 2).write(to: url)
        case 2: try Data(repeating: 0x5A, count: bytes.count).write(to: url)
        default:
          var changed = bytes
          changed[changed.startIndex + Int.random(in: 0..<changed.count, using: &random)] ^= 0x10
          try changed.write(to: url)
        }
      }
      let client = world.hosted.client(root: root, backOff: .zero)
      // A trip never named: each kind of answer whole, or not there.
      let fixture = try ArchiveFixture(); defer { fixture.clean() }
      let (fresh, freshTrip, _) = try await Self.library(fixture)
      let complete = try await Self.calculate(fresh, freshTrip, from: world.source(client))
      let got = try await Self.kept(fresh, freshTrip)
      #expect(got.names == nil || got.names == world.expected.names, "names, turn \(turn), damaged \(damaged)")
      #expect(got.airports == nil || got.airports == world.expected.airports, "airports, turn \(turn), damaged \(damaged)")
      #expect(got.landmarks == nil || got.landmarks == world.expected.landmarks, "landmarks, turn \(turn), damaged \(damaged)")
      #expect(got.visits == nil || got.visits == world.expected.visits, "visits, turn \(turn), damaged \(damaged)")
      // Only a run that had everything says so, and then it has every answer.
      #expect(complete == damaged.isEmpty, "turn \(turn), damaged \(damaged)")
      if complete { #expect(got == world.expected, "turn \(turn)") }
      outcomes.insert("\(got.names != nil)\(got.airports != nil)\(got.landmarks != nil)")
      // The trip named before keeps everything, whatever is left.
      _ = try await Self.calculate(world.library, world.trip, from: world.source(world.hosted.client(root: root, backOff: .zero)))
      #expect(try await Self.kept(world.library, world.trip) == world.expected, "turn \(turn), damaged \(damaged)")
    }
    // The damage did something, and not always the same: some answers were given and some were not.
    #expect(outcomes.count >= 3, "\(outcomes)")
  }

  @Test func whileAHostIsLeftAloneACalculationAsksItNothingAndKeepsWhatItHas() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let host = world.hosted.host, client = world.hosted.client()
    host.answering { _, _, _, answer in answer.error = .cannotConnectToHost }
    #expect(try await !Self.calculate(world.library, world.trip, from: world.source(client)))
    #expect(client.isBackedOff)
    // Within the quiet time the host is not asked again, even when it is back; after it, the run fills.
    host.answering(nil); host.forget()
    #expect(try await !Self.calculate(world.library, world.trip, from: world.source(client)))
    #expect(host.requests.isEmpty)
    #expect(try await Self.kept(world.library, world.trip) == Self.nothing)
    client.forgetFailure()
    #expect(try await Self.calculate(world.library, world.trip, from: world.source(client)))
    #expect(try await Self.kept(world.library, world.trip) == world.expected)
  }

  @Test func aCalculationStoppedWhileThePackIsOnItsWayThrowsOnlyThat() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let client = world.hosted.client()
    world.hosted.host.answering { name, _, _, answer in if name.contains(".blk") { answer.delay = 0.3 } }
    let source = world.source(client), library = world.library, trip = world.trip
    let run = Task { try await Self.calculate(library, trip, from: source) }
    try await Task.sleep(for: .milliseconds(100))
    run.cancel()
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(try await Self.kept(world.library, world.trip) == Self.nothing)
  }

  // MARK: One spot

  @Test func aClickedSpotIsNamedAfterFetchingWhatItsNameReadsAndNeverWaitsPastItsLimit() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let host = world.hosted.host, client = world.hosted.client()
    let source = world.source(client)
    let store = try #require(await source.naming(world.spot, within: .seconds(300)))
    #expect(try store.placeName(at: world.spot) == world.hosted.built.store.placeName(at: world.spot))
    // Only what a name reads: no airports, none of the rest, nothing of the track's far end.
    let named = world.hosted.needed([Packs.e7(world.spot.latitude - 0.2, world.spot.longitude - 0.2, world.spot.latitude + 0.2, world.spot.longitude + 0.2)],
                                    [.settlement, .landmark, .wide], ["ko", "en"])
    #expect(Set(world.hosted.chunksAsked).isSubset(of: named) && !world.hosted.chunksAsked.isEmpty)
    // The store file needs no fetch and is the answer itself.
    host.forget()
    #expect(await PlaceStoreSource(store: world.hosted.built.store).naming(world.spot, within: .seconds(300)) == world.hosted.built.store)
    #expect(host.requests.isEmpty)

    // A host that is slow: after the limit the click goes on without a name, and nothing says "no name".
    // The host holds every answer back until the test lets it go, so nothing here is a matter of how
    // busy this Mac is. Three clicks on the spot while the first one's fetch is on its way.
    let slow = world.hosted.client(root: world.hosted.built.folder.appending(path: "slow"))
    let held = Held()
    host.forget()
    host.answering { _, _, _, _ in held.wait() }
    for _ in 0..<3 {
      let late = await world.source(slow).naming(world.spot, within: .milliseconds(150))
      #expect((try? late?.placeName(at: world.spot)) == nil)
    }
    // Each click came back while the host still held its first answer.
    #expect(!held.isLetGo && host.requests.count == 1)
    // What the click asked for still comes, so the next click on a slow line is not where the first
    // was: once it is kept, the spot is named with the host asked nothing more.
    held.letGo()
    let expected = try world.hosted.built.store.placeName(at: world.spot)
    var later: OfflinePlaceName?
    for _ in 0..<600 where later == nil {
      try await Task.sleep(for: .milliseconds(50))
      later = try? slow.store(languages: ["ko", "en"])?.placeName(at: world.spot)
    }
    #expect(later == expected && expected != nil)
    // The three clicks shared one download: nothing was asked for twice.
    let asked = host.requests.map { "\($0.name) \($0.range.map { "\($0)" } ?? "whole")" }
    #expect(Set(asked).count == asked.count && asked.count >= 3, "\(asked.sorted())")
    host.forget()
    host.answering { _, _, _, answer in answer.error = .cannotConnectToHost }
    #expect(try await world.source(slow).naming(world.spot, within: .seconds(20))?.placeName(at: world.spot) == expected)
    #expect(host.requests.isEmpty)
    host.answering(nil)
  }

  /// A click that is given up (the owner clicked elsewhere) gives up its fetch too.
  @Test func aClickGivenUpStopsFetching() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let host = world.hosted.host, client = world.hosted.client()
    let held = Held()
    host.answering { _, _, _, _ in held.wait() }
    let source = world.source(client), spot = world.spot
    let click = Task { await source.naming(spot, within: .seconds(120)) }
    // Its first request is on its way.
    for _ in 0..<3_000 where host.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(host.requests.count == 1)
    click.cancel()
    _ = await click.value
    // It came back with the answer still held, long before its limit.
    #expect(!held.isLetGo)
    // Nothing came of it: with the host answering again, the request that was under way is not used
    // and no other follows.
    held.letGo()
    try await Task.sleep(for: .milliseconds(1_500))
    #expect(host.requests.count == 1 && world.hosted.kept().isEmpty)
    host.answering(nil)
  }

  /// Holds a stand-in host's answers back until the test lets them go. Left alone it lets go by itself
  /// after a minute, so a click that wrongly waited for its fetch fails its test and does not hang it.
  final class Held: @unchecked Sendable {
    private let condition = NSCondition()
    private var gone = false
    var isLetGo: Bool { condition.withLock { gone } }
    func letGo() { condition.withLock { gone = true; condition.broadcast() } }
    func wait() {
      condition.lock(); defer { condition.unlock() }
      let end = Date().addingTimeInterval(60)
      while !gone { if !condition.wait(until: end) { gone = true; condition.broadcast() } }
    }
  }

  // MARK: Readers nobody started

  @Test func anIdleReaderAsksTheKeptChunksAloneAndLosesNothing() async throws {
    let world = try await Self.world(); defer { world.clean() }
    let host = world.hosted.host, client = world.hosted.client()
    // A library named from a store file of another build, on a Mac that now has no drive: every name
    // and landmark it keeps is asked about again.
    let older = try Places.folder(); defer { try? FileManager.default.removeItem(at: older) }
    let (drive, _) = try Places.build(places: try Self.places(around: world.spot), in: older, meta: ["osm_base": "1999-01-01T00:00:00Z"])
    #expect(try await Self.calculate(world.library, world.trip, from: PlaceStoreSource(store: drive)))
    #expect(drive.buildID != world.hosted.built.store.buildID)
    let held = try await world.library.placesHeld(tripID: world.trip)
    #expect(!held.names.isEmpty && !held.landmarkCandidates.isEmpty && !held.visits.isEmpty)
    func idle(_ places: OfflinePlaceStore) async throws {
      for trip in try await world.library.tripsWithUnlocalizedPlaceNames(buildID: places.buildID) {
        _ = try await world.library.localizeOfflinePlaceNames(tripID: trip, places: places)
        _ = try await world.library.renameLandmarks(tripID: trip, places: places)
      }
      _ = try await world.library.recognizeMissingLandmarkVisits(tripID: world.trip) { places }
    }
    // Nothing kept: there is no store to ask, and asking for one fetches nothing.
    #expect(world.source(client).kept == nil && host.requests.isEmpty)
    // Only what names the photo spot is kept: the landmarks at the track's end are not.
    #expect(try await client.prepare(PlaceStoreSource.nameAsks([world.spot]), languages: ["ko", "en"]))
    host.forget()
    let partly = try #require(world.source(client).kept)
    #expect(partly.buildID == world.hosted.built.store.buildID && !partly.holdsTransit)
    #expect(try await world.library.tripsWithUnlocalizedPlaceNames(buildID: partly.buildID) == [world.trip])
    try await idle(partly)
    #expect(host.requests.isEmpty)
    #expect(try await world.library.placesHeld(tripID: world.trip) == held)
    // Everything the trip reads is kept: the same texts still, and still nothing asked of the host.
    #expect(try await world.source(client).prepared(for: world.trip, in: world.library).complete)
    host.forget()
    try await idle(try #require(world.source(client).kept))
    #expect(host.requests.isEmpty)
    #expect(try await world.library.placesHeld(tripID: world.trip) == held)
  }

  // MARK: Stops and lines

  @Test func aPackIsNotAskedAboutBusLinesOrTrainRidesAndTheirNamesStay() async throws {
    // Bus: a hop the store file names keeps its name when a pack is what there is.
    do {
      let built = try Packs.built(transit: BusLineMatcherTests.opl); defer { built.clean() }
      let hosted = Hosted(built: built, host: Host(serving: built.out, packID: built.pack.packID), root: built.folder.appending(path: "kept"))
      let client = hosted.client()
      #expect(try await client.prepare([([.world], Set(HostedPlacePack.Group.allCases))], languages: ["ko", "en"]))
      let pack = try #require(client.store(languages: ["ko", "en"]))
      #expect(!pack.holdsTransit && pack.forTransit == nil && built.store.holdsTransit && built.store.forTransit == built.store)
      let fixture = try ArchiveFixture(); defer { fixture.clean() }
      let (library, trip, _) = try await BusLineMatcherTests.library(fixture, activity: "IN_BUS")
      // Before anything named it: a pack names nothing, as no store names nothing.
      #expect(try await library.inferRecallBusLabels(tripID: trip, places: pack).isEmpty)
      let named = try #require(try await library.inferRecallBusLabels(tripID: trip, places: built.store).first)
      let kept = try #require(try await library.inferRecallBusLabels(tripID: trip, places: pack).first)
      #expect(kept.label == named.label && named.label.text == "버스 7 A → C")
      #expect(try await library.recallTransitLabels(tripID: trip).map(\.label) == [named.label])
    }
    // Train: the same for a ride and the track drawn along its line.
    do {
      let built = try Packs.built(transit: TransitLineMatcherTests.opl); defer { built.clean() }
      let hosted = Hosted(built: built, host: Host(serving: built.out, packID: built.pack.packID), root: built.folder.appending(path: "kept"))
      let client = hosted.client()
      #expect(try await client.prepare([([.world], Set(HostedPlacePack.Group.allCases))], languages: ["ko", "en"]))
      let pack = try #require(client.store(languages: ["ko", "en"]))
      let fixture = try ArchiveFixture(); defer { fixture.clean() }
      let library = try LibrarySession.create(at: fixture.library, title: "Ride")
      let gpx = fixture.root.appendingPathComponent("hop.gpx")
      try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
      let track = try await library.importEvidence(at: gpx)
      let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
        timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [track.id])
      _ = try await library.analyzeTrip(tripID: saved.trip.id)
      let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.001' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
      let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
      let osm = fixture.root.appendingPathComponent("rail.osm")
      try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
      _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
      // A pack gives the ride what no store gives it: no line name.
      let plain = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id, places: pack).first)
      #expect(plain.line == nil)
      let named = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id, places: built.store).first)
      #expect(named.line?.text == "Line 7 A → C")
      let kept = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id, places: pack).first)
      #expect(kept.line == named.line && kept.geometry == named.geometry)
    }
  }
}
