import Foundation
import Testing
@testable import JourneyCore

struct TransportGapTests {
  private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
    .init(time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
  }
  private func fix(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> PhotoFixFusion.Fix {
    .init(id: UUID(), time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60),
      coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), camera: "Phone")
  }

  @Test func aTrainNeedsASceneAtBothEndsOrDuringTheMoveAndCarPhotosWin() {
    // One station photo at one end is not a train ride.
    #expect(!LibrarySession.railSceneDecision(trainAtStart: true, trainAtEnd: false, trainDuring: false, trains: 1, cars: 0))
    #expect(LibrarySession.railSceneDecision(trainAtStart: true, trainAtEnd: true, trainDuring: false, trains: 2, cars: 0))
    // One label alone is never a train ride, wherever the photo was taken.
    #expect(!LibrarySession.railSceneDecision(trainAtStart: false, trainAtEnd: false, trainDuring: true, trains: 1, cars: 0))
    #expect(LibrarySession.railSceneDecision(trainAtStart: false, trainAtEnd: false, trainDuring: true, trains: 2, cars: 0))
    // A single train scene does not outweigh photos from inside a car.
    #expect(!LibrarySession.railSceneDecision(trainAtStart: false, trainAtEnd: false, trainDuring: true, trains: 1, cars: 1))
    #expect(!LibrarySession.railSceneDecision(trainAtStart: true, trainAtEnd: true, trainDuring: false, trains: 2, cars: 2))
  }

  @Test func anEmptyModelAnswerIsNotKeptAsAScene() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    _ = try f.photo("a.jpg", camera: "Phone", wallTime: "2026:06:14 10:00:00")
    let session = try LibrarySession.create(at: f.library, title: "Scenes")
    _ = try await session.reference(folder: f.source, minimumAge: 0)
    let id = try #require(try await session.snapshot().photos.first?.id)
    try await session.recordPhotoScene(photoID: id, setting: "", model: "local")
    #expect(try await session.photoScenes().isEmpty)
    try await session.recordPhotoScene(photoID: id, setting: "vehicle", model: "local")
    #expect(try await session.photoScenes() == [id: "vehicle"])
  }

  @Test func aStopOnTheTaxiwayStaysPartOfTheFlightWhenThePhotosShowAnAircraftOnTheGround() throws {
    // Gate, a long wait on the taxiway (far slower than taxiing speed), then the flight.
    let gate = try point(0, 10.0000, 20.0000), hold = try point(30, 9.9960, 20.0000)
    let runway = try point(35, 9.9850, 19.9984), cabin = try point(155, 11.00000, 9.00000)
    let first = UUID(), second = UUID(), flight = UUID()
    let movements: [(id: UUID, points: [RecallConnectorBuilder.Point])] =
      [(first, [gate, hold]), (second, [hold, runway]), (flight, [runway, cabin])]
    // By speed alone the slow first step breaks the chain.
    #expect(TaxiHops.movements(movements) == [second])
    #expect(TaxiHops.movements(movements, groundScenes: [gate.time, hold.time]) == [first, second])
    // A scene far from the flight's ground end changes nothing.
    let far = try point(-300, 10.0000, 20.0000), farHold = try point(-270, 9.9960, 20.0000)
    #expect(TaxiHops.movements([(first, [far, farHold]), (flight, [runway, cabin])], groundScenes: [far.time, farHold.time]).isEmpty)
  }

  @Test func aPhotoWithoutAPositionTakenInTheAirIsPlacedOnTheFlightLineAtItsMoment() throws {
    // Ten hours gate to gate on a very long flight: too little for 8,900 km at the usual pace with taxiing
    // at both ends, so the aircraft was in the air for all but twenty minutes at each end.
    let departure = try fix(0, 10.0, 20.0), arrival = try fix(600, -51.00, 81.00)
    let cabin = UUID(), later = UUID()
    let placed = PhotoFixFusion.timeEstimates(unlocated: [(cabin, departure.time.addingTimeInterval(150 * 60)),
      (later, departure.time.addingTimeInterval(450 * 60))], trusted: [departure, arrival])
    let flown = try #require(GeoMath.interpolate(departure.coordinate, arrival.coordinate, fraction: 130.0 / 560))
    let estimate = try #require(placed[cabin])
    #expect(GeoMath.distance(estimate, flown) < 1)
    #expect(try GeoMath.distance(#require(placed[later]), arrival.coordinate) < GeoMath.distance(estimate, arrival.coordinate))
    // Two hours apart on the ground at walking pace is no flight: no estimate is made up.
    let slow = try fix(120, 9.96, 19.9517)
    #expect(PhotoFixFusion.timeEstimates(unlocated: [(cabin, departure.time.addingTimeInterval(3600))], trusted: [departure, slow]).isEmpty)
  }

  @Test func aPhotoWithoutAPositionTakenOnTheGroundAroundAFlightIsNotPutOnTheFlightLine() throws {
    let departure = try fix(0, 10.0, 20.0), arrival = try fix(600, -51.00, 81.00)
    let gate = UUID(), taxiing = UUID(), landed = UUID()
    let placed = PhotoFixFusion.timeEstimates(unlocated: [(gate, departure.time.addingTimeInterval(3 * 60)),
      (taxiing, departure.time.addingTimeInterval(12 * 60)), (landed, arrival.time.addingTimeInterval(-12 * 60))], trusted: [departure, arrival])
    // At the gate minutes after a reading: that reading, not a point pushed along the flight.
    #expect(placed[gate] == departure.coordinate)
    // Still within taxiing time of either end: no estimate.
    #expect(placed[taxiing] == nil && placed[landed] == nil)
    // A day and a half between the readings is a long, fast jump, but most of it was on the ground:
    // a photo from the hotel the evening before is not placed over the sea.
    let nextDay = try fix(36 * 60, -51.00, 81.00), hotel = UUID()
    #expect(TaxiHops.isFlight(from: .init(time: departure.time, coordinate: departure.coordinate), to: .init(time: nextDay.time, coordinate: nextDay.coordinate)))
    #expect(PhotoFixFusion.timeEstimates(unlocated: [(hotel, departure.time.addingTimeInterval(8 * 3600))], trusted: [departure, nextDay]).isEmpty)
  }

  @Test func anImpossiblePositionRecordedDuringAFlightIsSetAsideWithAnEstimateOnTheFlightLine() throws {
    let departure = try fix(0, 10.0, 20.0), arrival = try fix(120, 11.0, 9.0)
    // Halfway through the flight the camera wrote a place thousands of kilometres off the way.
    let absurd = try fix(60, -51.09, 81.29)
    let fixes = [departure, absurd, arrival]
    let outlier = try #require(PhotoFixFusion.flightOutliers(fixes).first)
    let middle = try #require(GeoMath.interpolate(departure.coordinate, arrival.coordinate, fraction: 0.5))
    #expect(outlier.id == absurd.id && GeoMath.distance(outlier.estimate, middle) < 1)
    #expect(PhotoFixFusion.setAside(fixes) == [absurd.id])
    #expect(PhotoFixFusion.estimates(fixes)[absurd.id] == outlier.estimate)
    // A plausible position along the way is left alone.
    let onRoute = try fix(60, 10.50, 14.50)
    #expect(PhotoFixFusion.flightOutliers([departure, onRoute, arrival]).isEmpty)
  }

  @Test func aRectangleAlreadyAnsweredIsNotAskedForAgain() throws {
    let a = try GeoCoordinate(latitude: 10.0000, longitude: 20.0000), b = try GeoCoordinate(latitude: 10.0100, longitude: 20.0200)
    let hop = OpenStreetMapAreas.Hop(from: a, to: b, seconds: 20 * 60)
    #expect(!OpenStreetMapAreas.areas(for: [hop]) { _, _, _ in false }.isEmpty)
    let streets = OpenStreetMapAreas.Box(south: 9.99, west: 19.99, north: 10.02, east: 20.03)
    // Every street was asked for there: it answers for streets and for rail and main roads.
    #expect(OpenStreetMapAreas.areas(for: [hop]) { from, to, all in
      OpenStreetMapAreas.answered([(streets, true)], from: from, to: to, allStreets: all)
    }.isEmpty)
    // Only main roads were asked for: streets are still missing.
    let remaining = OpenStreetMapAreas.areas(for: [hop]) { from, to, all in
      OpenStreetMapAreas.answered([(streets, false)], from: from, to: to, allStreets: all)
    }
    #expect(remaining.map(\.allStreets) == [true])
    #expect(!OpenStreetMapAreas.hasWays(Data("<osm version='0.6'></osm>".utf8)))
    #expect(OpenStreetMapAreas.hasWays(Data("<osm><way id='1'/></osm>".utf8)))
  }

  @Test func anAnsweredRectangleIsKeptInTheLibrary() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    let session = try LibrarySession.create(at: f.library, title: "Areas")
    let area = OpenStreetMapAreas.Area(box: .init(south: 1, west: 2, north: 1.1, east: 2.1), allStreets: false)
    try await session.rememberOpenStreetMapArea(area, datasetID: nil)
    let kept = try await LibrarySession.open(at: f.library).openStreetMapAreaRequests()
    #expect(kept.map(\.box) == [area.box] && kept.first?.datasetID == nil && kept.first?.allStreets == false)
  }

  @Test func removingAnAutomaticAreaForgetsThatItWasAnsweredSoItCanBeAskedForAgain() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    let session = try LibrarySession.create(at: f.library, title: "Areas")
    let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
    try Data("<osm><node id='1' lat='0.001' lon='0.001'/><node id='2' lat='0.001' lon='0.003'/><way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/></way></osm>".utf8).write(to: file)
    let dataset = try await session.importNetwork(at: file, origin: .openStreetMap, includeTransportWays: true)
    let fetched = OpenStreetMapAreas.Area(box: .init(south: 0, west: 0, north: 0.01, east: 0.01), allStreets: true)
    let empty = OpenStreetMapAreas.Area(box: .init(south: 5, west: 5, north: 5.01, east: 5.01), allStreets: true)
    try await session.rememberOpenStreetMapArea(fetched, datasetID: dataset.id)
    try await session.rememberOpenStreetMapArea(empty, datasetID: nil)
    let from = try GeoCoordinate(latitude: 0.002, longitude: 0.002), to = try GeoCoordinate(latitude: 0.008, longitude: 0.008)
    func answered() async throws -> Bool {
      OpenStreetMapAreas.answered(try await session.openStreetMapAreaRequests().map { ($0.box, $0.allStreets) }, from: from, to: to, allStreets: true)
    }
    #expect(try await answered())
    // The note that the area was fetched does not count as the owner's saved work.
    try await session.deleteAutomaticNetwork(datasetID: dataset.id)
    #expect(try await !answered())
    // An area with nothing mapped has no data to remove and stays answered.
    #expect(try await session.openStreetMapAreaRequests().map(\.box) == [empty.box])
  }

  @Test func movementsOfANewAnalysisArePairedByTheirEndsAndTimes() throws {
    let start = Date(timeIntervalSince1970: 2_000_000)
    let a = try GeoCoordinate(latitude: 10, longitude: 10), b = try GeoCoordinate(latitude: 10.05, longitude: 10)
    let c = try GeoCoordinate(latitude: 10.2, longitude: 10)
    func span(_ from: GeoCoordinate, _ to: GeoCoordinate, _ begin: Double, _ finish: Double) -> RecallMovementMatch.Span {
      .init(id: UUID(), start: start.addingTimeInterval(begin), end: start.addingTimeInterval(finish), from: from, to: to)
    }
    let old = [span(a, b, 0, 600), span(b, c, 900, 1800)]
    let same = span(a, b, 0, 600), moved = span(b, try GeoCoordinate(latitude: 10.3, longitude: 10), 900, 1800)
    let pairs = RecallMovementMatch.pairs(old: old, new: [moved, same])
    // The unchanged move keeps its counterpart; the one whose end moved has none.
    #expect(pairs == [old[0].id: same.id])
    #expect(RecallMovementMatch.pairs(old: old, new: [span(a, b, 0, 900)]).isEmpty)
  }

  @Test func aSavedModeStaysWithTheSameMoveWhenTheTripIsAnalysedAgain() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let library = try LibrarySession.create(at: fixture.library, title: "Carry")
    let gpx = fixture.root.appendingPathComponent("hop.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let source = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Carry", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
    let first = try await library.analyzeTrip(tripID: saved.trip.id)
    let movement = try #require(first.movements.first)
    _ = try await library.reviewTripCandidate(tripID: saved.trip.id, analysisID: first.id, candidateID: movement.id,
      decision: .accepted, title: "철도", mode: .rail, reason: "직접 고른 이동 수단")
    // The trip changes (a longer end), so it is analysed again with new movement IDs.
    _ = try await library.saveTrip(id: saved.trip.id, title: "Carry", start: TripTests.start, end: TripTests.start.addingTimeInterval(7200),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
    let second = try await library.analyzeTrip(tripID: saved.trip.id)
    #expect(second.id != first.id)
    let next = try #require(second.movements.first)
    #expect(next.id != movement.id)
    let workspace = try await library.tripWorkspace(tripID: saved.trip.id)
    #expect(try await library.acceptedRecallMovementModes(workspace: workspace) == [next.id: .rail])
  }

  @Test func aPositionAtZeroZeroIsNoPosition() throws {
    #expect(try GeoCoordinate(latitude: 0, longitude: 0).isNullIsland)
    #expect(try !GeoCoordinate(latitude: 0.01, longitude: 0).isNullIsland)
  }
  // MARK: Photos taken in the air, placed on the flight line by their time

  /// 4,968 km along the equator: six hours in the air at the usual pace.
  private func sixHourFlight(start minutes: Double = 0, ground: Double = 45) throws -> (PhotoFixFusion.Fix, PhotoFixFusion.Fix) {
    (try fix(minutes, 0, 10), try fix(minutes + 360 + 2 * ground, 0, 10 + 44.678235669835))
  }

  @Test func cabinPhotosStandAtTheShareOfTheFlightFlownAtTheirMoment() throws {
    // Forty-five minutes on the ground at each end, so the aircraft left 45 minutes after the
    // departure reading and landed 45 minutes before the arrival one.
    let (departure, arrival) = try sixHourFlight()
    let quarter = UUID(), threeQuarters = UUID()
    let placed = PhotoFixFusion.timePlacements(unlocated: [(quarter, departure.time.addingTimeInterval((45 + 90) * 60)),
      (threeQuarters, departure.time.addingTimeInterval((45 + 270) * 60))], trusted: [departure, arrival])
    for (id, share) in [(quarter, 0.25), (threeQuarters, 0.75)] {
      let placement = try #require(placed[id])
      #expect(placement.onFlightPath && abs(placement.fraction - share) < 1e-6)
      #expect(try GeoMath.distance(placement.coordinate, #require(GeoMath.interpolate(departure.coordinate, arrival.coordinate, fraction: share))) < 1)
      #expect(placement.from?.id == departure.id && placement.to?.id == arrival.id)
    }
  }

  @Test func aPhotoTakenBeforeTakeOffStaysAtTheDeparture() throws {
    let (departure, arrival) = try sixHourFlight()
    let gate = UUID(), boarding = UUID(), cabin = UUID(), meal = UUID()
    let placed = PhotoFixFusion.timePlacements(unlocated: [(gate, departure.time.addingTimeInterval(3 * 60)),
      (boarding, departure.time.addingTimeInterval(30 * 60)), (cabin, departure.time.addingTimeInterval(60 * 60)),
      (meal, departure.time.addingTimeInterval(240 * 60))], trusted: [departure, arrival])
    // Minutes after the reading at the gate: that reading.
    #expect(placed[gate]?.coordinate == departure.coordinate && placed[gate]?.onFlightPath == false)
    // Before the aircraft left: not pushed out along the flight line.
    #expect(placed[boarding] == nil)
    // A quarter of an hour into the flight: just out of the departure, on the line.
    let flying = try #require(placed[cabin])
    #expect(flying.onFlightPath && abs(flying.fraction - 15.0 / 360) < 1e-6)
  }

  @Test func aLongStayAroundAFlightKeepsItsPhotosOnTheGround() throws {
    // Thirty hours between the readings: a day of photos at the stopover, the night flight in the
    // only photo-free stretch long enough for it, then photos in the arrival hall and the city.
    let departure = try fix(0, 0, 10), arrival = try fix(30 * 60, 0, 10 + 44.678235669835)
    let stay = (2...40).map { (UUID(), departure.time.addingTimeInterval(Double($0) * 30 * 60)) }
    let city = (55...59).map { (UUID(), departure.time.addingTimeInterval(Double($0) * 30 * 60)) }
    let meters = GeoMath.distance(departure.coordinate, arrival.coordinate)
    let airborne = try #require(PhotoFixFusion.airborne(from: departure.time, to: arrival.time, meters: meters,
      photoTimes: (stay + city).map(\.1)[...]))
    // In the middle of the stretch from the last photo of the stay (20 h) to the first at arrival (27.5 h).
    #expect(abs(airborne.start.timeIntervalSince(departure.time) - 20.75 * 3600) < 1 && abs(airborne.duration - 6 * 3600) < 1)
    let placed = PhotoFixFusion.timePlacements(unlocated: stay + city, trusted: [departure, arrival])
    #expect((stay + city).allSatisfy { placed[$0.0]?.onFlightPath != true })
    // A stretch shorter than the flight is no room for it: the photos either side of it are not put in the air.
    let later = [departure.time.addingTimeInterval(5.6 * 3600)] + (14...59).map { departure.time.addingTimeInterval(Double($0) * 30 * 60) }
    #expect(PhotoFixFusion.airborne(from: departure.time, to: arrival.time, meters: meters, photoTimes: later[...]) == nil)
    // Photos every half hour from end to end: which of them were taken in the air is not known.
    let busy = (1...59).map { departure.time.addingTimeInterval(Double($0) * 30 * 60) }
    #expect(PhotoFixFusion.airborne(from: departure.time, to: arrival.time, meters: meters, photoTimes: busy[...]) == nil)
  }

  @Test func theOwnersPlacesAndRealReadingsTakenInTheAirAreNeverMoved() throws {
    // A pin nobody could have reached from the readings in time says the traveller was somewhere else: no photo is put in the air across it.
    let (departure, arrival) = try sixHourFlight()
    func moment(_ minutes: Double, _ coordinate: GeoCoordinate?, _ basis: TripPhotoMoment.LocationBasis) -> TripPhotoMoment {
      .init(photoID: UUID(), time: departure.time.addingTimeInterval(minutes * 60), coordinate: coordinate, locationBasis: basis,
        clockRevisionID: nil, locationRevisionID: nil)
    }
    let start = moment(0, departure.coordinate, .embedded), end = moment(450, arrival.coordinate, .embedded)
    // 4,900 km from the departure three hours after it: faster than any aircraft flies.
    let owners = moment(180, try GeoCoordinate(latitude: 40, longitude: 30), .humanAnchor)
    let cabin = moment(135, nil, .unknown)
    let placements = PhotoFixFusion.anchoredPlacements([start, end, owners, cabin]) { _ in nil }
    #expect(placements[owners.id] == nil && placements[start.id] == nil && placements[end.id] == nil)
    #expect(placements[cabin.id]?.onFlightPath != true)
    #expect(PhotoFixFusion.anchoredPlacements([start, end, cabin]) { _ in nil }[cabin.id]?.onFlightPath == true)
    // A position recorded in the cabin is a reading: kept where it was taken, and the flight runs through it.
    let reading = moment(225, try #require(GeoMath.interpolate(departure.coordinate, arrival.coordinate, fraction: 0.5)), .embedded)
    let withReading = PhotoFixFusion.anchoredPlacements([start, end, reading, cabin]) { _ in nil }
    #expect(withReading[reading.id] == nil)
    #expect(withReading[cabin.id]?.to?.id == reading.id)
  }

  /// A stopover the owner pinned: the flight across it is two flights, and each one's photos stand on its own line.
  @Test func aPinAtAStopoverSplitsTheFlightAndKeepsThePhotosTakenInTheAirOnBothLegs() throws {
    let (departure, stopover) = try sixHourFlight()
    let end = try fix(2 * 450, 0, 10 + 2 * 44.678235669835)
    func moment(_ minutes: Double, _ coordinate: GeoCoordinate?, _ basis: TripPhotoMoment.LocationBasis) -> TripPhotoMoment {
      .init(photoID: UUID(), time: departure.time.addingTimeInterval(minutes * 60), coordinate: coordinate, locationBasis: basis,
        clockRevisionID: nil, locationRevisionID: nil)
    }
    let start = moment(0, departure.coordinate, .embedded), finish = moment(900, end.coordinate, .embedded)
    let pin = moment(450, stopover.coordinate, .humanAnchor)
    let first = moment(135, nil, .unknown), second = moment(450 + 135, nil, .unknown)
    let placements = PhotoFixFusion.anchoredPlacements([start, finish, pin, first, second]) { _ in nil }
    let one = try #require(placements[first.id]), two = try #require(placements[second.id])
    #expect(one.onFlightPath && one.from?.id == start.id && one.to?.id == pin.id)
    #expect(two.onFlightPath && two.from?.id == pin.id && two.to?.id == finish.id)
    // Each on its own leg: a quarter of the way along the first, and of the second.
    #expect(try GeoMath.distance(one.coordinate, #require(GeoMath.interpolate(departure.coordinate, stopover.coordinate, fraction: one.fraction))) < 1)
    #expect(try GeoMath.distance(two.coordinate, #require(GeoMath.interpolate(stopover.coordinate, end.coordinate, fraction: two.fraction))) < 1)
    // Without the pin there is no stopover to cut at, and the same photos are in no flight at all: two flights' length of time.
    #expect(PhotoFixFusion.anchoredPlacements([start, finish, first, second]) { _ in nil }.values.filter(\.onFlightPath).count <= 1)
  }

  /// Two stopovers the owner pinned: three flights, each photo on the line of the one it was taken in.
  @Test func twoPinsAtStopoversCutTheFlightIntoThreeAndEachPhotoStandsOnItsOwnLeg() throws {
    let step = 44.678235669835
    let places = try (0...3).map { try fix(Double($0) * 450, 0, 10 + Double($0) * step) }
    func moment(_ minutes: Double, _ coordinate: GeoCoordinate?, _ basis: TripPhotoMoment.LocationBasis) -> TripPhotoMoment {
      .init(photoID: UUID(), time: places[0].time.addingTimeInterval(minutes * 60), coordinate: coordinate, locationBasis: basis,
        clockRevisionID: nil, locationRevisionID: nil)
    }
    let start = moment(0, places[0].coordinate, .embedded), finish = moment(1350, places[3].coordinate, .embedded)
    let pins = [moment(450, places[1].coordinate, .humanAnchor), moment(900, places[2].coordinate, .humanAnchor)]
    let cabin = [moment(135, nil, .unknown), moment(450 + 135, nil, .unknown), moment(900 + 135, nil, .unknown)]
    let placements = PhotoFixFusion.anchoredPlacements([start, finish] + pins + cabin) { _ in nil }
    let ends = [start.id, pins[0].id, pins[1].id, finish.id]
    for (leg, photo) in cabin.enumerated() {
      let placed = try #require(placements[photo.id])
      #expect(placed.onFlightPath && placed.from?.id == ends[leg] && placed.to?.id == ends[leg + 1], "leg \(leg)")
      #expect(try GeoMath.distance(placed.coordinate, #require(GeoMath.interpolate(places[leg].coordinate, places[leg + 1].coordinate, fraction: placed.fraction))) < 1)
    }
  }

  /// A pin with a reading on one side only still ends a flight: the leg between the last reading and
  /// the pin holds the photos taken in the air, and a pin out of reach of that reading does not.
  @Test func aPinWithAReadingOnOneSideOnlyIsTheEndOfTheLastFlight() throws {
    let (departure, arrival) = try sixHourFlight()
    let beyond = try fix(2 * 450, 0, 10 + 2 * 44.678235669835)
    func moment(_ minutes: Double, _ coordinate: GeoCoordinate?, _ basis: TripPhotoMoment.LocationBasis) -> TripPhotoMoment {
      .init(photoID: UUID(), time: departure.time.addingTimeInterval(minutes * 60), coordinate: coordinate, locationBasis: basis,
        clockRevisionID: nil, locationRevisionID: nil)
    }
    let start = moment(0, departure.coordinate, .embedded), landed = moment(450, arrival.coordinate, .embedded)
    let cabin = moment(450 + 135, nil, .unknown)
    let reachable = moment(900, beyond.coordinate, .humanAnchor)
    let placed = try #require(PhotoFixFusion.anchoredPlacements([start, landed, reachable, cabin]) { _ in nil }[cabin.id])
    #expect(placed.onFlightPath && placed.from?.id == landed.id && placed.to?.id == reachable.id)
    // A pin farther than an aircraft covers in that time: nobody was there, so no flight is read to it.
    let far = moment(900, try GeoCoordinate(latitude: 0, longitude: -170), .humanAnchor)
    #expect(PhotoFixFusion.anchoredPlacements([start, landed, far, cabin]) { _ in nil }[cabin.id] == nil)
  }

  @Test func anOvernightFlightAcrossTimeZonesIsPacedByTheCorrectedTimes() throws {
    // Leaves late in the evening and lands after midnight five time zones west: the readings and photos
    // are instants, however their clocks were set.
    func at(_ wall: String, _ zone: String) throws -> Date {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy-MM-dd HH:mm"
      formatter.timeZone = TimeZone(identifier: zone)
      return try #require(formatter.date(from: wall))
    }
    let from = try GeoCoordinate(latitude: 0, longitude: 10), to = try GeoCoordinate(latitude: 0, longitude: 10 + 44.678235669835)
    let departure = PhotoFixFusion.Fix(id: UUID(), time: try at("2026-03-01 23:10", "Etc/GMT-9"), coordinate: from, camera: "Phone")
    let arrival = PhotoFixFusion.Fix(id: UUID(), time: try at("2026-03-02 01:40", "Etc/GMT-4"), coordinate: to, camera: "Phone")
    // One phone still on the home clock, one already set to the destination's: the later photo reads earlier.
    let homeClock = UUID(), destinationClock = UUID()
    let placed = PhotoFixFusion.timePlacements(unlocated: [(homeClock, try at("2026-03-02 02:25", "Etc/GMT-9")),
      (destinationClock, try at("2026-03-02 00:25", "Etc/GMT-4"))], trusted: [departure, arrival])
    let first = try #require(placed[homeClock]), second = try #require(placed[destinationClock])
    #expect(abs(first.fraction - 2.5 / 6) < 1e-6 && abs(second.fraction - 5.5 / 6) < 1e-6)
  }

  @Test func aFlightOverTheAntimeridianIsPlacedOnTheShortGreatCircle() throws {
    // West to east across the date line: 4,119 km over the north Pacific.
    let west = try GeoCoordinate(latitude: 10.0, longitude: 165.0), east = try GeoCoordinate(latitude: 35.0, longitude: -165.0)
    let meters = GeoMath.distance(west, east), flight = meters / PhotoFixFusion.flightMetersPerSecond
    let departure = PhotoFixFusion.Fix(id: UUID(), time: Date(timeIntervalSince1970: 1_000_000), coordinate: west, camera: "Phone")
    let arrival = PhotoFixFusion.Fix(id: UUID(), time: departure.time.addingTimeInterval(flight + 90 * 60), coordinate: east, camera: "Phone")
    let cabin = UUID()
    let placed = PhotoFixFusion.timePlacements(unlocated: [(cabin, departure.time.addingTimeInterval(45 * 60 + flight / 2))],
      trusted: [departure, arrival])
    let middle = try #require(placed[cabin]?.coordinate)
    #expect(abs(middle.longitude) > 160)
    #expect(abs(GeoMath.distance(west, middle) - meters / 2) < 1_000 && abs(GeoMath.distance(middle, east) - meters / 2) < 1_000)
  }

  @Test func aFlightSplitByAReadingFromSomewhereElseIsAFlightAgainWithoutIt() throws {
    let (departure, arrival) = try sixHourFlight()
    func moment(_ minutes: Double, _ coordinate: GeoCoordinate?) -> TripPhotoMoment {
      .init(photoID: UUID(), time: departure.time.addingTimeInterval(minutes * 60), coordinate: coordinate,
        locationBasis: coordinate == nil ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }
    // An hour into the flight a phone wrote a place on another continent twice, faster than any aircraft.
    let start = moment(0, departure.coordinate), end = moment(450, arrival.coordinate)
    let stray = try [100.0, 102].map { moment($0, try GeoCoordinate(latitude: 50, longitude: -100)) }
    let cabin = moment(315, nil)
    let photos = [start, end, cabin] + stray
    #expect(PhotoFixFusion.anchoredPlacements(photos) { _ in nil }[cabin.id] == nil)
    let placement = try #require(PhotoFixFusion.anchoredPlacements(photos, unreachable: Set(stray.map(\.id))) { _ in nil }[cabin.id])
    #expect(placement.onFlightPath && abs(placement.fraction - 0.75) < 1e-6)
  }

  /// A photo moment for the flight tests, with what its camera recorded.
  private func shot(_ time: Date, _ coordinate: GeoCoordinate? = nil, basis: TripPhotoMoment.LocationBasis? = nil) -> TripPhotoMoment {
    .init(photoID: UUID(), time: time, coordinate: coordinate, locationBasis: basis ?? (coordinate == nil ? .unknown : .embedded),
      clockRevisionID: nil, locationRevisionID: nil)
  }
  /// What a camera wrote: its model, and its clock's wall time `offset` hours east of UTC at `time`.
  private func recorded(_ camera: String, _ time: Date?, offset hours: Double) -> PhotoMetadata {
    let wall = DateFormatter()
    wall.locale = Locale(identifier: "en_US_POSIX"); wall.timeZone = .gmt; wall.dateFormat = "yyyy:MM:dd HH:mm:ss"
    return PhotoMetadata(capturedAt: time.map { wall.string(from: $0.addingTimeInterval(hours * 3600)) }, timezoneOffset: nil,
      camera: camera, lens: nil, width: 1, height: 1, orientation: 1, latitude: nil, longitude: nil)
  }

  @Test func aDayOrATripTheOwnerSaysHadNoFlightPutsNoPhotoInTheAir() throws {
    let (departure, arrival) = try sixHourFlight()
    let start = shot(departure.time, departure.coordinate), end = shot(arrival.time, arrival.coordinate)
    let cabin = shot(departure.time.addingTimeInterval(135 * 60))
    let photos = [start, end, cabin]
    #expect(PhotoFixFusion.anchoredPlacements(photos) { _ in nil }[cabin.id]?.onFlightPath == true)
    let day = DateInterval(start: departure.time.addingTimeInterval(-3600), duration: 86_400)
    #expect(PhotoFixFusion.anchoredPlacements(photos, modes: .init(grounded: [day])) { _ in nil }[cabin.id] == nil)
    #expect(PhotoFixFusion.anchoredPlacements(photos, modes: .init(infersFlights: false)) { _ in nil }[cabin.id] == nil)
    // A ride the owner saved as a train while the aircraft would have been in the air: no flight then.
    let ride = DateInterval(start: departure.time.addingTimeInterval(60 * 60), duration: 3600)
    #expect(PhotoFixFusion.anchoredPlacements(photos, modes: .init(ground: [ride])) { _ in nil }[cabin.id] == nil)
    // A move the owner saved as a flight is one on a trip without others.
    #expect(PhotoFixFusion.anchoredPlacements(photos, modes: .init(infersFlights: false, flights: [DateInterval(start: departure.time, end: arrival.time)])) { _ in nil }[cabin.id]?.onFlightPath == true)
  }

  @Test func photosOfADeviceThatWasNotOnBoardAreNotPutInTheAirNorSplitTheFlight() throws {
    let (departure, arrival) = try sixHourFlight()
    let start = shot(departure.time, departure.coordinate), end = shot(arrival.time, arrival.coordinate)
    let cabin = shot(departure.time.addingTimeInterval(135 * 60))
    // Received from someone at home, whose phone recorded no position on this trip, all through the flight.
    let received = (1...14).map { shot(departure.time.addingTimeInterval(Double($0) * 30 * 60)) }
    let cameras = Dictionary(uniqueKeysWithValues: [(start.id, "Phone"), (end.id, "Phone"), (cabin.id, "Phone")] + received.map { ($0.id, "Friend") })
    let placements = PhotoFixFusion.anchoredPlacements([start, end, cabin] + received) { id in cameras[id].map { recorded($0, nil, offset: 0) } }
    #expect(placements[cabin.id]?.onFlightPath == true)
    #expect(received.allSatisfy { placements[$0.id] == nil })
  }

  @Test func cabinPhotosOnTheDeparturesClockAreTakenInTheAirAndTheChangeOfZoneSaysWhenItLanded() throws {
    // A night flight west: the phone left at UTC+4 and took the arrival's UTC+1 from the network on landing.
    // Photos at the gate, a sleep, a burst in the cabin still on the departure's clock, then the city.
    let departure = try fix(0, 0, 10), arrival = try fix(26 * 60, 0, 10 + 44.678235669835)
    let start = shot(departure.time, departure.coordinate), end = shot(arrival.time, arrival.coordinate)
    let gate = (0..<10).map { shot(departure.time.addingTimeInterval(4 * 3600 + Double($0) * 15 * 60)) }
    // In the cabin from 12 h to 14 h, every ten minutes.
    let cabin = (0...12).map { shot(departure.time.addingTimeInterval(12 * 3600 + Double($0) * 10 * 60)) }
    let city = (0..<12).map { shot(departure.time.addingTimeInterval(18 * 3600 + Double($0) * 30 * 60)) }
    var clocks: [UUID: Double] = [start.id: 4, end.id: 1]
    for photo in gate + cabin { clocks[photo.id] = 4 }
    for photo in city { clocks[photo.id] = 1 }
    let photos = [start, end] + gate + cabin + city
    let times = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.time) })
    let placements = PhotoFixFusion.anchoredPlacements(photos) { id in clocks[id].map { recorded("Phone", times[id] ?? nil, offset: $0) } }
    // Landed between the last photo on the departure's clock (14 h) and the first on the arrival's
    // (18 h): at 16 h, six hours after it left.
    let last = try #require(placements[cabin[12].id]), first = try #require(placements[cabin[0].id])
    #expect(last.onFlightPath && abs(last.fraction - 4.0 / 6) < 1e-6)
    #expect(first.onFlightPath && abs(first.fraction - 2.0 / 6) < 1e-6)
    #expect((gate + city).allSatisfy { placements[$0.id] == nil })
    // Read without the clocks, the cabin photos split every stretch: which were taken on board is not known.
    let unclocked = PhotoFixFusion.anchoredPlacements(photos) { _ in nil }
    #expect(cabin.allSatisfy { unclocked[$0.id] == nil })
  }

  @Test func aReadingSetAsideInTheAirStandsWhereAPhotoTakenThenDoes() throws {
    let (departure, arrival) = try sixHourFlight()
    let start = shot(departure.time, departure.coordinate), end = shot(arrival.time, arrival.coordinate)
    let moment = departure.time.addingTimeInterval(135 * 60)
    let cabin = shot(moment), absurd = shot(moment, try GeoCoordinate(latitude: 45.0, longitude: -150.0))
    let placements = PhotoFixFusion.anchoredPlacements([start, end, cabin, absurd]) { _ in nil }
    let reading = try #require(placements[absurd.id]), photo = try #require(placements[cabin.id])
    #expect(reading.onFlightPath && photo.onFlightPath && abs(reading.fraction - photo.fraction) < 1e-9)
  }

  @Test func aReadingInTheCabinBetweenTwoFlightsHasNoTaxiingAtIt() throws {
    // Two legs of one flight with a position recorded on board between them: the aircraft was in the
    // air at the reading, so a photo taken minutes after it is on the second leg, not on the ground.
    let departure = try fix(0, 0, 10), aboard = try fix(20 + 180, 0, 10 + 22.339), arrival = try fix(20 + 360 + 20, 0, 10 + 44.678235669835)
    let soon = UUID()
    let placed = PhotoFixFusion.timePlacements(unlocated: [(soon, aboard.time.addingTimeInterval(10 * 60))], trusted: [departure, aboard, arrival])
    let placement = try #require(placed[soon])
    #expect(placement.onFlightPath && placement.from?.id == aboard.id)
  }
}
