import Foundation
import Testing

@testable import JourneyCore

/// Naming a train ride from the place store's lines: synthetic lines written here, no store file
/// except in the last two tests, which build a tiny one from OPL text.
struct TransitLineMatcherTests {
  /// `a` thousandths of a degree north of 10° and `b` east of 20°; 0.001° east is about 110 m.
  static func point(_ a: Int, _ b: Int) -> E7Point { E7Point(lat: Int32(100_000_000 + a * 10_000), lon: Int32(200_000_000 + b * 10_000)) }
  static func coordinate(_ a: Int, _ b: Int) -> GeoCoordinate { try! GeoCoordinate(latitude: 10 + Double(a) / 1000, longitude: 20 + Double(b) / 1000) }
  static let departure = Date(timeIntervalSince1970: 1_781_395_200)

  /// A line through `track`, with a stop at each of `stops` (id, name, position), measured along the track.
  static func line(_ id: Int64, mode: OfflineTransitMode = .subway, ref: String? = nil, master: Int64? = nil, masterName: String? = nil,
                   name: String? = nil, from: String? = nil, to: String? = nil, track: [E7Point],
                   stops: [(Int64, String, E7Point)], station: [Int64: Int64] = [:]) -> OfflineLine {
    let placed = stops.enumerated().map { seq, stop in
      let along = OfflinePlaceGeometry.project(stop.2, onto: [track])
      return OfflineLineStop(seq: seq, stop: OfflineStop(id: stop.0, kind: .stopPosition, modes: mode.set, station: station[stop.0], point: stop.2,
        names: OfflineNames(name: stop.1)), isPlatform: false, part: along?.part, along: along?.along)
    }
    return OfflineLine(id: id, mode: mode, master: master, ref: ref, names: OfflineNames(name: name), masterNames: OfflineNames(ko: masterName),
      from: from, to: to, colour: nil, network: "City", operator: nil, lengthMetres: Int(OfflinePlaceGeometry.length(track)),
      geometry: [track], stops: placed)
  }
  /// Line 7 east along 10°N with stops A–D a kilometre apart.
  static func seven(_ id: Int64 = 7, master: Int64? = 70, ref: String = "7", name: String = "7호선", a: Int = 0, ids: [Int64] = [1, 2, 3, 4]) -> OfflineLine {
    line(id, ref: ref, master: master, masterName: name, track: [point(a, 0), point(a, 10), point(a, 20), point(a, 30)],
         stops: zip(ids, ["A", "B", "C", "D"]).enumerated().map { ($1.0, $1.1, point(a, $0 * 10)) })
  }
  static func ride(_ from: (Int, Int), _ to: (Int, Int), minutes: Double = 6, fixes: [GeoCoordinate] = []) -> TransitLineMatcher.Ride {
    .init(start: coordinate(from.0, from.1), end: coordinate(to.0, to.1), departure: departure,
          arrival: departure.addingTimeInterval(minutes * 60), fixes: fixes)
  }
  static func match(_ ride: TransitLineMatcher.Ride, _ lines: [OfflineLine], stations: [Int64: OfflineStop] = [:]) -> TransitLineMatcher.Match? {
    guard case .matched(let match) = TransitLineMatcher.outcome(ride, lines: lines, stations: stations, lineWays: [:], storeBuildID: "test") else { return nil }
    return match
  }

  @Test func aRideFromTheFirstStopToTheThirdIsNamedAndDrawnBetweenThem() throws {
    let match = try #require(Self.match(Self.ride((0, 0), (0, 20)), [Self.seven()]))
    #expect(match.label.text == "7호선 A → C")
    #expect(match.label.legs.map(\.boardStopID) == [1] && match.label.legs.map(\.alightStopID) == [3])
    #expect(match.label.storeBuildID == "test" && match.label.matcherVersion == TransitLineMatcher.version)
    // The line's track between A and C, in travel order.
    let first = try #require(match.geometry.first), last = try #require(match.geometry.last)
    #expect(abs(first.longitude - 20) < 1e-6 && abs(last.longitude - 20.02) < 1e-6)
    #expect(match.geometry.allSatisfy { $0.longitude <= 20.020_001 })
  }

  @Test func aLineWithOneRelationIsRiddenEitherWayAndOneWithTwoOnlyAsEachRuns() throws {
    let back = try #require(Self.match(Self.ride((0, 20), (0, 0)), [Self.seven()]))
    #expect(back.label.text == "7호선 C → A")
    #expect(abs(try #require(back.geometry.first).longitude - 20.02) < 1e-6)
    // With a relation for each direction the westbound one carries the ride.
    let west = Self.line(8, ref: "7", master: 70, masterName: "7호선", track: [Self.point(0, 30), Self.point(0, 0)],
                         stops: [(14, "D", Self.point(0, 30)), (13, "C", Self.point(0, 20)), (12, "B", Self.point(0, 10)), (11, "A", Self.point(0, 0))])
    let both = try #require(Self.match(Self.ride((0, 20), (0, 0)), [Self.seven(), west]))
    #expect(both.label.legs.first?.relationIDs == [8] && both.label.legs.first?.boardStopID == 13)
  }

  @Test func twoLinesOnOneTrackAreNamedTogether() throws {
    let one = Self.seven(1, master: 10, ref: "1", name: "1호선"), four = Self.seven(4, master: 40, ref: "4", name: "4호선", ids: [41, 42, 43, 44])
    let match = try #require(Self.match(Self.ride((0, 0), (0, 20)), [one, four]))
    #expect(match.label.text == "1·4호선 A → C")
    #expect(match.label.legs.first?.relationIDs == [1, 4])
  }

  @Test func aRideTooFastForTheLineIsNotIt() {
    // 3.3 km in a minute is 55 m/s: no subway.
    #expect(Self.match(Self.ride((0, 0), (0, 30), minutes: 1), [Self.seven()]) == nil)
    // A slow one is still that line: the photos bracket the wait on the platform.
    #expect(Self.match(Self.ride((0, 0), (0, 30), minutes: 40), [Self.seven()])?.label.text == "7호선 A → D")
  }

  @Test func aRideWithOneChangeNamesBothLines() throws {
    let east = Self.line(1, ref: "1", master: 10, masterName: "1호선", track: [Self.point(0, 0), Self.point(0, 20)],
                         stops: [(1, "A", Self.point(0, 0)), (2, "T", Self.point(0, 20))])
    let north = Self.line(2, ref: "2", master: 20, masterName: "2호선", track: [Self.point(0, 20), Self.point(20, 20)],
                          stops: [(3, "T", Self.point(0, 20)), (4, "E", Self.point(20, 20))])
    let match = try #require(Self.match(Self.ride((0, 0), (20, 20), minutes: 12), [east, north]))
    #expect(match.label.text == "1호선 A → T, 2호선 → E")
    #expect(match.label.legs.count == 2)
    #expect(Self.match(Self.ride((0, 0), (20, 20), minutes: 12), [east]) == nil)
  }

  @Test func ridesWithOneChangeAreTheSameOnOneThreadAndOnMany() throws {
    // Twelve lines east from A to T and twelve north from T to E, two variants of each service, some on
    // the same track: no direct line, many ties in cost.
    let east = (0..<12).map { i in
      Self.line(Int64(100 + i), ref: "E\(i / 2)", master: Int64(1_000 + i / 2), masterName: "동\(i / 2)호선",
                track: [Self.point(0, 0), Self.point(i % 3, 10), Self.point(0, 20)],
                stops: [(Int64(1_000 + i), "A", Self.point(0, 0)), (Int64(2_000 + i), "T", Self.point(0, 20))])
    }
    let north = (0..<12).map { i in
      Self.line(Int64(200 + i), ref: "N\(i / 2)", master: Int64(2_000 + i / 2), masterName: "북\(i / 2)호선",
                track: [Self.point(0, 20), Self.point(10, 20 + i % 2), Self.point(20, 20)],
                stops: [(Int64(3_000 + i), "T", Self.point(0, 20)), (Int64(4_000 + i), "E", Self.point(20, 20))])
    }
    let lines = east + north, ride = Self.ride((0, 0), (20, 20), minutes: 12)
    func near(_ stops: [OfflineLineStop], _ target: E7Point) -> [OfflineLineStop] {
      stops.filter { OfflinePlaceGeometry.metres($0.stop.point, target) <= ride.radius }
    }
    func changes(_ width: Int) -> [[Int64]] {
      TransitLineMatcher.changes(ride, lines, start: Self.point(0, 0), end: Self.point(20, 20), reverse: { _ in false }, near: near,
                                 width: width) { TransitLineMatcher.option($0, ride: ride, fixes: [], lineWays: [:]) }
        .map { $0.legs.map(\.line.id) + [Int64($0.cost * 1_000)] }
    }
    let plain = changes(1)
    #expect(plain.count == 144)
    let outcome = TransitLineMatcher.outcome(ride, lines: lines, stations: [:], lineWays: [:], storeBuildID: "", width: 1)
    for width in [4, 8] {
      #expect(changes(width) == plain)
      #expect(TransitLineMatcher.outcome(ride, lines: lines, stations: [:], lineWays: [:], storeBuildID: "", width: width) == outcome)
    }
  }

  @Test func aParallelLineFartherFromTheFixesLoses() throws {
    let near = Self.seven(), far = Self.seven(9, master: 90, ref: "9", name: "9호선", a: 1, ids: [91, 92, 93, 94])
    let fixes = [5, 10, 15].map { Self.coordinate(0, $0) }
    let match = try #require(Self.match(Self.ride((0, 0), (0, 20), fixes: fixes), [far, near]))
    #expect(match.label.text == "7호선 A → C")
    // Fixes 2 km off every line: no line is named.
    #expect(Self.match(Self.ride((0, 0), (0, 20), fixes: [Self.coordinate(18, 10)]), [near]) == nil)
  }

  @Test func twoLinesFittingEquallyNameOnlyTheStationsOrNothing() throws {
    // The same stations served by two lines on separate tracks a few metres apart: only the stations.
    let red = Self.line(1, ref: "R", master: 10, masterName: "Red", track: [Self.point(0, 0), Self.point(1, 10), Self.point(0, 20)],
                        stops: [(1, "A", Self.point(0, 0)), (2, "C", Self.point(0, 20))])
    let blue = Self.line(2, ref: "B", master: 20, masterName: "Blue", track: [Self.point(0, 0), Self.point(-1, 10), Self.point(0, 20)],
                         stops: [(3, "A", Self.point(0, 0)), (4, "C", Self.point(0, 20))])
    let stations = try #require(Self.match(Self.ride((0, 0), (0, 20)), [red, blue]))
    #expect(stations.label.text == "A → C" && stations.label.legs.first?.display == nil)
    // Different stations as well: nothing is named.
    let other = Self.line(3, ref: "G", master: 30, masterName: "Green", track: [Self.point(0, 0), Self.point(-1, 10), Self.point(0, 20)],
                          stops: [(5, "A2", Self.point(0, 0)), (6, "C2", Self.point(0, 20))])
    #expect(TransitLineMatcher.outcome(Self.ride((0, 0), (0, 20)), lines: [red, other], stations: [:], lineWays: [:], storeBuildID: "") == .ambiguous)
  }

  /// A loop line round a 2 km square starting at its south-west corner; `order` lists the stops in the
  /// order the relation gives them, ending where it began.
  static func ring(order: [Int]) -> OfflineLine {
    let track = [point(0, 0), point(0, 20), point(20, 20), point(20, 0), point(0, 0)]
    let all: [(Int64, String, E7Point)] = [(1, "남서", point(0, 0)), (2, "남쪽", point(0, 5)), (3, "남동", point(0, 20)),
                                           (4, "북동", point(20, 20)), (5, "북서", point(20, 0))]
    var line = Self.line(2, ref: "2", master: 20, masterName: "순환선", track: track, stops: order.map { all[$0] })
    // As the store keeps it: the stop that closes the list is at the end of the ring, not its start.
    let ringLength = OfflinePlaceGeometry.length(track)
    line.stops = line.stops.map { stop in
      var stop = stop
      if stop.seq == line.stops.count - 1, stop.stop.id == line.stops[0].stop.id { stop.along = ringLength }
      else if stop.stop.id == 1 { stop.along = 0 }
      return stop
    }
    return line
  }

  @Test func aRideOnALoopLinePastWhereItsTrackStartsGoesTheShortWayRound() throws {
    // Stops listed from the track's own start, and from a corner the track reaches later.
    for order in [[0, 1, 2, 3, 4, 0], [3, 4, 0, 1, 2, 3]] {
      let line = Self.ring(order: order)
      // North-west corner to just past the south-west one: 2.8 km on through the start, not 6 km back round.
      let match = try #require(Self.match(Self.ride((20, 0), (0, 5)), [line]), "order \(order)")
      #expect(match.label.text == "순환선 북서 → 남쪽")
      #expect(match.geometry.contains { abs($0.latitude - 10) < 1e-6 && abs($0.longitude - 20) < 1e-6 })
      #expect(!match.geometry.contains { $0.latitude > 10.0005 && $0.longitude > 20.0005 })
      let length = zip(match.geometry, match.geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
      #expect(length > 2_600 && length < 3_000)
    }
    // To the stop that closes the list: ridden to the end of the ring.
    let closing = try #require(Self.match(Self.ride((20, 20), (0, 0)), [Self.ring(order: [0, 1, 2, 3, 4, 0])]))
    #expect(closing.label.text == "순환선 북동 → 남서")
  }

  @Test func aRideWhosePhotosAreKilometresOutLooksForStopsOnlyAKilometreAround() {
    let wide = TransitLineMatcher.Ride(start: Self.coordinate(0, -20), end: Self.coordinate(0, 20), departure: Self.departure,
      arrival: Self.departure.addingTimeInterval(600), radius: 5_000)
    #expect(wide.radius == 1_000)
    // 2.2 km from the first stop: no station that far off is named as where the ride began.
    #expect(Self.match(wide, [Self.seven()]) == nil)
    #expect(TransitLineMatcher.Ride(start: Self.coordinate(0, 0), end: Self.coordinate(0, 20), departure: Self.departure,
      arrival: Self.departure, radius: 100).radius == 400)
  }

  @Test func aStopsPlaceAlongALongDiagonalTrackIsMeasuredAsTheTrackIs() throws {
    let track = [Self.point(0, 0), Self.point(400, 300), Self.point(800, 900)]
    let along = try #require(OfflinePlaceGeometry.project(Self.point(800, 900), onto: [track])).along
    #expect(abs(along - OfflinePlaceGeometry.length(track)) < 0.5)
    let middle = try #require(OfflinePlaceGeometry.project(Self.point(400, 300), onto: [track])).along
    #expect(abs(middle - OfflinePlaceGeometry.length(Array(track.prefix(2)))) < 0.5)
  }

  @Test func aLineIsNamedByItsMasterThenItsOwnNameThenItsRef() {
    let named = Self.line(1, ref: "7", name: "Line 7: A => D", from: "A", to: "D", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(named, languages: ["ko", "en"]) == "Line 7")
    let plain = Self.line(2, ref: "7", name: "Line 7: Express", from: "A", to: "D", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(plain, languages: ["ko", "en"]) == "Line 7: Express")
    let ends = Self.line(4, mode: .train, ref: "IC", name: "IC A <=> D", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(ends, languages: ["ko", "en"]) == "철도 IC")
    let unnamed = Self.line(6, mode: .train, name: "A <=> D", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(unnamed, languages: ["ko", "en"]) == nil)
    let dashed = Self.line(7, ref: "F", name: "Metro - F Train", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(dashed, languages: ["ko", "en"]) == "Metro - F Train")
    let master = Self.line(5, mode: .train, master: 50, masterName: "S8: A <=> D", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(master, languages: ["ko", "en"]) == "S8")
    let bare = Self.line(3, mode: .tram, ref: "12", track: [Self.point(0, 0), Self.point(0, 1)], stops: [])
    #expect(TransitLineMatcher.display(bare, languages: ["ko", "en"]) == "노면전차 12")
    // A stop takes its station's name.
    let stop = OfflineStop(id: 1, kind: .stopPosition, modes: .subway, station: 9, point: Self.point(0, 0), names: OfflineNames(name: "A 1"))
    let area = OfflineStop(id: 9, kind: .stopArea, modes: .subway, station: nil, point: Self.point(0, 0), names: OfflineNames(name: "A", ko: "에이"))
    #expect(TransitLineMatcher.stationName(stop, stations: [9: area], languages: ["ko", "en"]) == "에이")
  }

  // MARK: Through the store and the library

  /// Subway line 7 along 0.001°N from 0.002°W to 0.032°E, stops A, B and C at 0°, 0.015° and 0.03°E.
  static let opl = """
    n1 Tpublic_transport=stop_position,name=A x0.0000000 y0.0010000
    n2 Tpublic_transport=stop_position,name=B x0.0150000 y0.0010000
    n3 Tpublic_transport=stop_position,name=C x0.0300000 y0.0010000
    w10 Trailway=subway Nn11x-0.0020000y0.0010000,n1x0.0000000y0.0010000,n2x0.0150000y0.0010000
    w11 Trailway=subway Nn2x0.0150000y0.0010000,n3x0.0300000y0.0010000,n12x0.0320000y0.0010000
    r100 Ttype=route,route=subway,ref=7,name=Line%20%7 Mn1@stop,w10@,n2@stop,w11@,n3@stop
    """

  @Test func aRideTheStoreNamesKeepsItsNameWhenTheStoreIsGone() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(transit: Self.opl, in: folder)
    // A 3.3 km hop in six minutes between two points by the railway (the rail line tests' trip).
    let library = try LibrarySession.create(at: fixture.library, title: "Named ride")
    let gpx = fixture.root.appendingPathComponent("hop.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let source = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
    _ = try await library.analyzeTrip(tripID: saved.trip.id)
    let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.001' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
    let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
    let osm = fixture.root.appendingPathComponent("rail.osm")
    try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
    _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)

    let named = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id, places: store).first)
    #expect(named.line?.text == "Line 7 A → C")
    #expect(named.line?.storeBuildID == store.buildID && !store.buildID.isEmpty)
    // Drawn along the line between the two stations.
    #expect(named.geometry.first.map { abs($0.longitude) < 2e-5 } == true && named.geometry.last.map { abs($0.longitude - 0.03) < 2e-5 } == true)
    // Without the store the ride keeps its name and track.
    let kept = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id).first)
    #expect(kept.line == named.line && kept.geometry == named.geometry && kept.id != named.id)
    // A store that disappears part way is the same, and nothing throws.
    try FileManager.default.removeItem(at: store.url)
    let unplugged = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id, places: store).first)
    #expect(unplugged.line == named.line)
    // An older ride record with no name still reads.
    let data = try JSONEncoder().encode(named)
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["line"] = nil
    let old = try JSONDecoder().decode(RecallRailLine.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.line == nil && old.id == named.id)
  }

  @Test func ridesAskedSideBySideAreNamedAsWhenAskedInTurn() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(transit: Self.opl, in: folder)
    // Rides back and forth along line 7 between A, B and C, with a 40-minute stay at each end.
    let stops = [0.0, 0.03, 0.0, 0.015, 0.03, 0.0, 0.03, 0.015, 0.0]
    var points: [String] = [], time = 0.0
    func point(_ lon: Double) {
      let stamp = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_781_395_200 + time))
      points.append("<trkpt lat='0' lon='\(lon)'><time>\(stamp)</time></trkpt>")
    }
    for (index, lon) in stops.enumerated() {
      if index > 0 { time += abs(lon - stops[index - 1]) > 0.02 ? 360 : 240 }
      point(lon); time += 1_200; point(lon); time += 1_200; point(lon)
    }
    let gpx = fixture.root.appendingPathComponent("rides.gpx")
    try Data("<gpx><trk><trkseg>\(points.joined())</trkseg></trk></gpx>".utf8).write(to: gpx)
    let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.001' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
    let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
    let osm = fixture.root.appendingPathComponent("rail.osm")
    try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
    var found: [[String]] = []
    for (number, width) in [1, 6].enumerated() {
      let library = try LibrarySession.create(at: fixture.root.appendingPathComponent("width\(number).journeylibrary"), title: "Rides")
      await library.useRoutingWorkers(width)
      let source = try await library.importEvidence(at: gpx)
      let saved = try await library.saveTrip(title: "Rail", start: Date(timeIntervalSince1970: 1_781_395_200 - 60),
        end: Date(timeIntervalSince1970: 1_781_395_200 + time + 60), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
      _ = try await library.analyzeTrip(tripID: saved.trip.id)
      _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
      func described(_ lines: [RecallRailLine]) -> [String] {
        lines.map { "\($0.start.timeIntervalSince1970) \($0.end.timeIntervalSince1970) \($0.basis) \($0.line?.text ?? "-") \($0.geometry)" }
      }
      // Cancelled once every ride is found (the last count is heard after the last check): the store is
      // still asked and the lines written and returned, as when the store was asked inside the search,
      // with the store and without it.
      for asking in [nil, store] {
        let tripID = saved.trip.id
        let cancelled = Task {
          try await library.inferRecallRailLines(tripID: tripID, places: asking, progress: { done, total in
            if done == total { withUnsafeCurrentTask { $0?.cancel() } }
          })
        }
        let late = try await cancelled.value
        let plain = try await library.inferRecallRailLines(tripID: tripID, places: asking)
        #expect(described(late) == described(plain) && !late.isEmpty)
      }
      found.append(described(try await library.inferRecallRailLines(tripID: saved.trip.id, places: store)))
    }
    #expect(found[0].count >= 4)
    #expect(found[0].filter { !$0.contains(" - ") }.count >= 4)
    #expect(found[1] == found[0])
  }
}
