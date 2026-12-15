import Foundation
import Testing

@testable import JourneyCore

/// Naming a bus ride from the place store's bus lines: synthetic lines and paths written here; the
/// last test builds a tiny store from OPL text and runs it through a real library.
struct BusLineMatcherTests {
  static func point(_ a: Int, _ b: Int) -> E7Point { TransitLineMatcherTests.point(a, b) }
  static func coordinate(_ a: Int, _ b: Int) -> GeoCoordinate { TransitLineMatcherTests.coordinate(a, b) }
  static let departure = Date(timeIntervalSince1970: 1_781_395_200)

  /// A road path east along 10°N over ways 900, 901 and 902, a kilometre each, in `minutes`.
  static func ride(minutes: Double = 8, ways: [Int64] = [900, 901, 902]) -> BusLineMatcher.Ride {
    .init(geometry: (0...ways.count).map { coordinate(0, $0 * 10) }, wayIDs: ways,
          departure: departure, arrival: departure.addingTimeInterval(minutes * 60))
  }
  /// A bus line with stops (id, name, position) in this order, platforms when `platforms`.
  static func bus(_ id: Int64, ref: String? = "7", master: Int64? = nil, stops: [(Int64, String?, E7Point)], platforms: Bool = false) -> OfflineLine {
    OfflineLine(id: id, mode: .bus, master: master, ref: ref, names: OfflineNames(), masterNames: OfflineNames(), from: nil, to: nil,
      colour: nil, network: "City", operator: nil, lengthMetres: nil, geometry: nil,
      stops: stops.enumerated().map { seq, stop in
        OfflineLineStop(seq: seq, stop: OfflineStop(id: stop.0, kind: platforms ? .busStop : .stopPosition, modes: .bus, station: nil,
          point: stop.2, names: OfflineNames(name: stop.1)), isPlatform: platforms, part: nil, along: nil)
      })
  }
  /// Stops A, B and C beside the path at its start, middle and end.
  static let abc: [(Int64, String?, E7Point)] = [(1, "A", point(1, 0)), (2, "B", point(1, 15)), (3, "C", point(1, 30))]
  static func outcome(_ ride: BusLineMatcher.Ride, _ lines: [OfflineLine], ways: [Int64: Set<Int64>]? = nil) -> BusLineMatcher.Outcome {
    BusLineMatcher.outcome(ride, lines: lines, lineWays: ways ?? Dictionary(uniqueKeysWithValues: lines.map { ($0.id, Set([900, 901, 902])) }),
                           stations: [:], storeBuildID: "test")
  }
  static func text(_ outcome: BusLineMatcher.Outcome) -> String? {
    guard case .matched(let label) = outcome else { return nil }
    return label.text
  }

  // MARK: Evidence

  static func interval(_ type: String, from: Double = 0, to: Double = 480) -> SemanticInterval {
    SemanticInterval(id: UUID(), sourceID: UUID(), sourcePath: "s", kind: .activity, start: departure.addingTimeInterval(from),
      end: departure.addingTimeInterval(to), startCoordinate: nil, endCoordinate: nil, label: nil, providerType: type, providerProbabilityRaw: nil)
  }
  static func evidence(_ intervals: [SemanticInterval], reviews: [UUID: TripReviewRevision] = [:], owner: TravelMode? = nil) -> BusLineMatcher.Evidence? {
    BusLineMatcher.evidence(start: departure, end: departure.addingTimeInterval(480), intervals: intervals, reviews: reviews, ownerMode: owner)
  }

  @Test func onlyATimelineBusSegmentOverMostOfTheHopSaysItWasABus() {
    #expect(Self.evidence([]) == nil)
    #expect(Self.evidence([Self.interval("IN_PASSENGER_VEHICLE")]) == nil)
    #expect(Self.evidence([Self.interval("IN_BUS")]) == .timeline)
    #expect(Self.evidence([Self.interval("in_trolleybus")]) == .timeline)
    // A segment over less than half of the hop is not enough.
    #expect(Self.evidence([Self.interval("IN_BUS", from: 300, to: 900)]) == nil)
    // The owner's word wins: a hop saved as a walk, or a segment dismissed or reviewed as a train.
    #expect(Self.evidence([Self.interval("IN_BUS")], owner: .walking) == nil)
    #expect(Self.evidence([Self.interval("IN_BUS")], owner: .road) == .timeline)
    let segment = Self.interval("IN_BUS")
    func review(_ decision: TripReviewRevision.Decision, _ mode: TravelMode) -> [UUID: TripReviewRevision] {
      [segment.id: TripReviewRevision(id: UUID(), analysisID: UUID(), candidateID: segment.id, decision: decision, title: "", mode: mode,
                                      reason: "r", createdAt: Self.departure, supersedesID: nil)]
    }
    #expect(Self.evidence([segment], reviews: review(.dismissed, .road)) == nil)
    #expect(Self.evidence([segment], reviews: review(.accepted, .rail)) == nil)
    #expect(Self.evidence([segment], reviews: review(.accepted, .road)) == .timeline)
  }

  // MARK: Matching

  @Test func aLineAlongThePathWithStopsAtBothEndsNamesTheRide() throws {
    guard case .matched(let label) = Self.outcome(Self.ride(), [Self.bus(400, stops: Self.abc)]) else { Issue.record("no match"); return }
    #expect(label.text == "버스 7 A → C")
    #expect(label.legs.first?.mode == .bus && label.legs.first?.relationIDs == [400])
    #expect(label.legs.first?.boardStopID == 1 && label.legs.first?.alightStopID == 3)
    #expect(label.storeBuildID == "test" && label.matcherVersion == BusLineMatcher.version)
  }

  @Test func stopsInTheWrongOrderOrFarFromAnEndNameNothing() {
    let reversed = Self.bus(401, stops: Self.abc.reversed())
    #expect(Self.outcome(Self.ride(), [reversed]) == .unmatched)
    // The last stop 500 m before the path's end.
    let short = Self.bus(402, stops: [(1, "A", Self.point(1, 0)), (2, "B", Self.point(1, 25))])
    #expect(Self.outcome(Self.ride(), [short]) == .unmatched)
  }

  @Test func aFewStepsAlongABusStreetAreNoRide() {
    // 330 m on one way between stops A and B 330 m apart: too short to be a bus ride.
    let line = Self.bus(400, stops: [(1, "A", Self.point(1, 0)), (2, "B", Self.point(1, 3))])
    #expect(Self.outcome(Self.ride(minutes: 1, ways: [900]).shortened(to: 3), [line]) == .unmatched)
    // Two stops of one name at the two ends.
    let same = Self.bus(401, stops: [(1, "Square", Self.point(1, 0)), (2, "Square", Self.point(1, 30))])
    #expect(Self.outcome(Self.ride(), [same]) == .unmatched)
  }

  @Test func aLineOnLessThanSevenTenthsOfThePathNamesNothing() {
    let line = Self.bus(400, stops: Self.abc)
    #expect(Self.outcome(Self.ride(), [line], ways: [400: [900, 901]]) == .unmatched)
    #expect(Self.text(Self.outcome(Self.ride(), [line], ways: [400: [900, 901, 902]])) == "버스 7 A → C")
  }

  @Test func aPathWithoutOpenStreetMapWaysOrAtNoBusSpeedNamesNothing() {
    let line = Self.bus(400, stops: Self.abc)
    // A path drawn without OpenStreetMap ways carries none.
    #expect(Self.outcome(.init(geometry: Self.ride().geometry, wayIDs: [], departure: Self.departure,
                               arrival: Self.departure.addingTimeInterval(480)), [line]) == .unmatched)
    // 3.3 km in 25 minutes (2.2 m/s) is a walk with waits; in two minutes (27 m/s) not a bus.
    #expect(Self.outcome(Self.ride(minutes: 25), [line]) == .unmatched)
    #expect(Self.outcome(Self.ride(minutes: 2), [line]) == .unmatched)
    #expect(Self.text(Self.outcome(Self.ride(minutes: 15), [line])) == "버스 7 A → C")
  }

  @Test func twoLinesAreNamedTogetherAndMoreLeaveTheStops() {
    let seven = Self.bus(400, stops: Self.abc), twelve = Self.bus(410, ref: "12", stops: Self.abc)
    // A variant of 7 (the other direction's twin) is the same service.
    let variant = Self.bus(401, master: nil, stops: Self.abc)
    #expect(Self.text(Self.outcome(Self.ride(), [seven, variant])) == "버스 7 A → C")
    #expect(Self.text(Self.outcome(Self.ride(), [seven, twelve])) == "버스 7·12 A → C")
    let thirty = Self.bus(420, ref: "30", stops: Self.abc)
    #expect(Self.text(Self.outcome(Self.ride(), [seven, twelve, thirty])) == "A → C")
    // When the best two disagree on the stops, nothing is named.
    let far = Self.bus(410, ref: "12", stops: [(5, "D", Self.point(2, 0)), (6, "E", Self.point(2, 30))])
    let farther = Self.bus(420, ref: "30", stops: [(7, "F", Self.point(2, 0)), (8, "G", Self.point(2, 30))])
    #expect(Self.outcome(Self.ride(), [seven, far, farther]) == .ambiguous)
  }

  @Test func anUnnamedStopTakesTheNameOfTheLinesPlatformBesideIt() {
    // Unnamed stop positions on the road, named platforms 44 m beside them.
    let beside = { (b: Int32) in E7Point(lat: 100_004_000, lon: 200_000_000 + b * 10_000) }
    var line = Self.bus(400, stops: [(1, nil, Self.point(0, 0)), (11, "A", beside(0)), (3, nil, Self.point(0, 30)), (13, "C", beside(30))])
    for index in line.stops.indices { line.stops[index].isPlatform = index % 2 == 1 }
    guard case .matched(let label) = Self.outcome(Self.ride(), [line]) else { Issue.record("no match"); return }
    #expect(label.text == "버스 7 A → C" && label.legs.first?.boardStopID == 1)
  }

  @Test func aTrainLineOnTheSameWaysIsNotABus() {
    var tram = Self.bus(400, stops: Self.abc); tram.mode = .tram
    #expect(Self.outcome(Self.ride(), [tram]) == .unmatched)
  }

  // MARK: Through the store and the library

  /// Bus 7 along 10°N past stops A at 20.000°E, B at 20.015°E and C at 20.030°E, on ways 900–902.
  static let opl = """
    n20 Thighway=bus_stop,name=A x20.0000000 y10.0005000
    n21 Thighway=bus_stop,name=B x20.0150000 y10.0005000
    n22 Thighway=bus_stop,name=C x20.0300000 y10.0005000
    r400 Ttype=route,route=bus,ref=7 Mn20@platform,w900@,w901@,w902@,n21@platform,n22@platform
    """

  static func library(_ fixture: ArchiveFixture, activity: String) async throws -> (LibrarySession, UUID, UUID) {
    let library = try LibrarySession.create(at: fixture.library, title: "Bus ride")
    // 3.3 km east in eight minutes.
    let gpx = fixture.root.appendingPathComponent("hop.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='10' lon='20'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='10' lon='20.03'><time>2026-06-14T00:08:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let track = try await library.importEvidence(at: gpx)
    let timeline = fixture.root.appendingPathComponent("Generated-timeline.json")
    try Data(#"{"semanticSegments":[{"startTime":"2026-06-14T00:00:00Z","endTime":"2026-06-14T00:08:00Z","activity":{"topCandidate":{"type":"\#(activity)","probability":0.8}}}]}"#.utf8).write(to: timeline)
    let provider = try await library.importEvidence(at: timeline)
    let saved = try await library.saveTrip(title: "Bus", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [track.id, provider.id])
    let analysis = try await library.analyzeTrip(tripID: saved.trip.id)
    let movement = try #require(analysis.movements.first { $0.kind == .movement })
    let nodes = (0...3).map { "<node id='\($0 + 1)' lat='10' lon='\(20 + Double($0) * 0.01)'/>" }.joined()
    let ways = (0...2).map { "<way id='\(900 + $0)'><nd ref='\($0 + 1)'/><nd ref='\($0 + 2)'/><tag k='highway' v='primary'/></way>" }.joined()
    let osm = fixture.root.appendingPathComponent("roads.osm")
    try Data("<osm>\(nodes)\(ways)</osm>".utf8).write(to: osm)
    let network = try await library.importNetwork(at: osm, origin: .synthetic)
    let proposal = try await library.proposeRoadRoute(tripID: saved.trip.id, movementID: movement.id, datasetID: network.id, mode: .driving)
    #expect(proposal.options.first?.path.wayIDs.isEmpty == false)
    return (library, saved.trip.id, movement.id)
  }

  @Test func aBusHopTheStoreNamesKeepsItsNameWhenTheStoreIsGone() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(transit: Self.opl, in: folder)
    let (library, trip, movement) = try await Self.library(fixture, activity: "IN_BUS")

    let named = try #require(try await library.inferRecallBusLabels(tripID: trip, places: store).first)
    #expect(named.label.text == "버스 7 A → C" && named.movementID == movement)
    #expect(named.label.storeBuildID == store.buildID && !store.buildID.isEmpty)
    #expect(try await library.recallTransitLabels(tripID: trip) == [named])
    // Without the store the hop keeps its name, and so with a store that is gone; nothing throws.
    let kept = try #require(try await library.inferRecallBusLabels(tripID: trip, places: nil).first)
    #expect(kept.label == named.label && kept.id != named.id)
    try FileManager.default.removeItem(at: store.url)
    let unplugged = try #require(try await library.inferRecallBusLabels(tripID: trip, places: store).first)
    #expect(unplugged.label == named.label)
    #expect(try await library.recallTransitLabels(tripID: trip).count == 1)
  }

  @Test func withoutABusSignalOrWithTheOwnersOtherModeNothingIsNamed() async throws {
    let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try OfflinePlaceStoreTests.build(transit: Self.opl, in: folder)
    do {
      // The same road along bus 7, with Timeline saying a car.
      let fixture = try ArchiveFixture(); defer { fixture.clean() }
      let (library, trip, _) = try await Self.library(fixture, activity: "IN_PASSENGER_VEHICLE")
      #expect(try await library.inferRecallBusLabels(tripID: trip, places: store).isEmpty)
    }
    do {
      let fixture = try ArchiveFixture(); defer { fixture.clean() }
      let (library, trip, movement) = try await Self.library(fixture, activity: "IN_BUS")
      #expect(try await library.inferRecallBusLabels(tripID: trip, places: store).count == 1)
      // The owner saves the hop as a walk: the name goes, even with the store gone.
      let analysis = try #require(try await library.tripWorkspace(tripID: trip).analysis)
      _ = try await library.reviewTripCandidate(tripID: trip, analysisID: analysis.id, candidateID: movement,
        decision: .accepted, title: "도보", mode: .walking, reason: "걸었음")
      #expect(try await library.inferRecallBusLabels(tripID: trip, places: nil).isEmpty)
      #expect(try await library.recallTransitLabels(tripID: trip).isEmpty)
    }
  }
}

extension BusLineMatcher.Ride {
  /// The ride ending `thousandths` of a degree east of its start.
  func shortened(to thousandths: Int) -> Self {
    var ride = self
    ride.geometry = [geometry[0], BusLineMatcherTests.coordinate(0, thousandths)]
    return ride
  }
}
