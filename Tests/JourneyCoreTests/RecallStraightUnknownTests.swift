import Foundation
import Testing

@testable import JourneyCore

/// A move the owner gave a walk, drive, cycle, train or ferry that no line of that mode covers: a
/// straight connection from photo to photo, never a flight's arc, an airport elbow or a bend at a
/// position the map only placed. A train or ferry ride (`unconfirmed`) is the faint unknown line; a
/// move on the ground (`ground`) keeps the kind it has with no saved mode.
struct RecallStraightUnknownTests {
  private let base = Date(timeIntervalSince1970: 2_000_000)
  private func time(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
  /// `north` and `east` metres from a synthetic origin.
  private func at(_ north: Double, _ east: Double) -> GeoCoordinate {
    try! GeoCoordinate(latitude: 10 + north / 111_195, longitude: 20 + east / (111_195 * cos(10 * Double.pi / 180)))
  }
  private func point(_ minutes: Double, _ north: Double, _ east: Double, observed: Bool = false, pinned: Bool = false)
    -> RecallConnectorBuilder.Point
  {
    .init(time: time(minutes), coordinate: at(north, east), pinned: pinned, observed: observed)
  }
  private func span(_ from: RecallConnectorBuilder.Point, _ to: RecallConnectorBuilder.Point) -> DateInterval {
    DateInterval(start: from.time, end: to.time)
  }

  @Test func aFastLongMoveSavedOnTheGroundIsOneStraightUnknownLineNotAFlightsArc() {
    // 600 km in two hours reads as a flight, drawn along its great circle.
    let a = point(0, 0, 0, observed: true), b = point(120, 600_000, 300_000, observed: true)
    let plain = RecallConnectorBuilder.connectors(points: [a, b], covered: [])
    #expect(plain.count == 1 && plain[0].kind == .flight && plain[0].parts[0].count > 2 && !plain[0].straight)
    // Saved as a drive with no road found, or as a train with no track: one straight unknown edge
    // between the two photos, with nothing else said about flights.
    for saved in [RecallConnectorBuilder.connectors(points: [a, b], ground: [span(a, b)], covered: []),
                  RecallConnectorBuilder.connectors(points: [a, b], unconfirmed: [span(a, b)], covered: [])] {
      #expect(saved.count == 1)
      #expect(saved[0].kind == .unknown && saved[0].straight)
      #expect(saved[0].parts == [[a.coordinate, b.coordinate]])
    }
  }

  @Test func aSlowLongMoveSavedWithoutItsLineIsNotBowedAlongTheGreatCircle() {
    // 250 km in five hours is unknown either way; only the saved move is drawn straight.
    let a = point(0, 0, 0), b = point(300, 250_000, 0)
    let plain = RecallConnectorBuilder.connectors(points: [a, b], covered: [])
    #expect(plain.count == 1 && plain[0].kind == .unknown && plain[0].parts[0].count > 2)
    for saved in [RecallConnectorBuilder.connectors(points: [a, b], ground: [span(a, b)], covered: []),
                  RecallConnectorBuilder.connectors(points: [a, b], unconfirmed: [span(a, b)], covered: [])] {
      #expect(saved.count == 1 && saved[0].kind == .unknown && saved[0].straight && saved[0].parts == [[a.coordinate, b.coordinate]])
    }
  }

  @Test func theLinePassesOnlyThePositionsThatAreEvidence() {
    let a = point(0, 0, 0, observed: true), b = point(120, 30_000, 0, observed: true)
    let move = span(a, b)
    // A position the map placed off the way between them is not a corner of the line.
    let placed = point(60, 15_000, 8_000)
    let past = RecallConnectorBuilder.connectors(points: [a, placed, b], unconfirmed: [move], covered: [])
    #expect(past.count == 1 && past[0].kind == .unknown && past[0].parts == [[a.coordinate, b.coordinate]])
    // Without the saved mode the photo-order line still runs through it.
    let plain = RecallConnectorBuilder.connectors(points: [a, placed, b], covered: [])
    #expect(plain.count == 1 && plain[0].kind == .photoOrder && plain[0].parts == [[a.coordinate, placed.coordinate, b.coordinate]])
    // Saved on the ground, the line runs past it too and stays in photo order: two short hops joined
    // into one edge are no less certain than they were.
    let walked = RecallConnectorBuilder.connectors(points: [a, placed, b], ground: [move], covered: [])
    #expect(walked.count == 1 && walked[0].kind == .photoOrder && walked[0].straight && walked[0].parts == [[a.coordinate, b.coordinate]])
    // A GPS reading, or a position the owner pinned, there is: two straight edges meet at it.
    for evidence in [point(60, 15_000, 8_000, observed: true), point(60, 15_000, 8_000, pinned: true)] {
      let through = RecallConnectorBuilder.connectors(points: [a, evidence, b], unconfirmed: [move], covered: [])
      #expect(through.map(\.parts) == [[[a.coordinate, evidence.coordinate]], [[evidence.coordinate, b.coordinate]]])
      #expect(through.allSatisfy { $0.kind == .unknown && $0.straight })
      // The edges of a move on the ground are one line in photo order, with its corner at that position.
      let onGround = RecallConnectorBuilder.connectors(points: [a, evidence, b], ground: [move], covered: [])
      #expect(onGround.map(\.parts) == [[[a.coordinate, evidence.coordinate, b.coordinate]]])
      #expect(onGround.allSatisfy { $0.kind == .photoOrder && $0.straight })
    }
  }

  @Test func anEdgeJoinedAcrossAPlacedStopIsInPhotoOrderOnlyWhenBothItsHopsWere() {
    // Five hours to a position the map placed, then half an hour on: an unknown hop and one in photo order.
    let a = point(0, 0, 0, observed: true), placed = point(300, 20_000, 5_000), b = point(330, 30_000, 0, observed: true)
    let plain = RecallConnectorBuilder.connectors(points: [a, placed, b], covered: [])
    #expect(plain.map(\.kind) == [.unknown, .photoOrder])
    let saved = RecallConnectorBuilder.connectors(points: [a, placed, b], ground: [span(a, b)], covered: [])
    #expect(saved.count == 1 && saved[0].kind == .unknown && saved[0].straight && saved[0].parts == [[a.coordinate, b.coordinate]])
  }

  @Test func photosTakenTogetherAtAPlacedStopAreNoCornerEither() {
    let a = point(0, 0, 0, observed: true), b = point(120, 30_000, 0, observed: true)
    let move = span(a, b)
    // Two photos the map placed a few metres and seconds apart: one stop, and no evidence.
    let first = point(60, 15_000, 8_000), second = point(60.1, 15_005, 8_000)
    let past = RecallConnectorBuilder.connectors(points: [a, first, second, b], unconfirmed: [move], covered: [])
    #expect(past.count == 1 && past[0].parts == [[a.coordinate, b.coordinate]])
    let walked = RecallConnectorBuilder.connectors(points: [a, first, second, b], ground: [move], covered: [])
    #expect(walked.count == 1 && walked[0].kind == .photoOrder && walked[0].parts == [[a.coordinate, b.coordinate]])
    // With a GPS photo among them, the edges meet at that photo.
    let gps = point(60.1, 15_005, 8_000, observed: true)
    let through = RecallConnectorBuilder.connectors(points: [a, first, gps, b], unconfirmed: [move], covered: [])
    #expect(through.map(\.parts) == [[[a.coordinate, gps.coordinate]], [[gps.coordinate, b.coordinate]]])
    let gpsFirst = point(60, 15_000, 8_000, observed: true), placed = point(60.1, 15_005, 8_000)
    let after = RecallConnectorBuilder.connectors(points: [a, gpsFirst, placed, b], unconfirmed: [move], covered: [])
    #expect(after.map(\.parts) == [[[a.coordinate, gpsFirst.coordinate]], [[gpsFirst.coordinate, b.coordinate]]])
    // The same corners in a move on the ground, whose edges are one line in photo order.
    for points in [[a, first, gps, b], [a, gpsFirst, placed, b]] {
      let lines = RecallConnectorBuilder.connectors(points: points, ground: [move], covered: [])
      #expect(lines.map(\.parts) == [[[a.coordinate, points.first { $0.observed && $0 != a && $0 != b }!.coordinate, b.coordinate]]])
      #expect(lines.allSatisfy { $0.kind == .photoOrder && $0.straight })
    }
  }

  @Test func twoSavedMovesAreNeverJoinedIntoOneEdge() {
    let a = point(0, 0, 0), m = point(60, 15_000, 8_000), b = point(120, 30_000, 0)
    let lines = RecallConnectorBuilder.connectors(points: [a, m, b], unconfirmed: [span(a, m), span(m, b)], covered: [])
    #expect(lines.map(\.parts) == [[[a.coordinate, m.coordinate]], [[m.coordinate, b.coordinate]]])
    // Nor are two moves on the ground, or a ride and a move on the ground: each is a line of its own.
    let walks = RecallConnectorBuilder.connectors(points: [a, m, b], ground: [span(a, m), span(m, b)], covered: [])
    #expect(walks.map(\.parts) == [[[a.coordinate, m.coordinate]], [[m.coordinate, b.coordinate]]])
    #expect(walks.allSatisfy { $0.kind == .photoOrder && $0.straight })
    let mixed = RecallConnectorBuilder.connectors(points: [a, m, b], unconfirmed: [span(a, m)], ground: [span(m, b)], covered: [])
    #expect(mixed.map(\.parts) == [[[a.coordinate, m.coordinate]], [[m.coordinate, b.coordinate]]])
    #expect(mixed.map(\.kind) == [.unknown, .photoOrder] && mixed.allSatisfy(\.straight))
  }

  @Test func aGroundMoveBesideARealFlightStaysOnTheGroundAndTheFlightKeepsItsArc() {
    // A 900 km flight in an hour, then 60 km in 40 minutes from where it came down: on its own that
    // hop is read as the flight's last leg.
    let a = point(0, 0, 0, observed: true), b = point(60, 900_000, 0, observed: true), c = point(100, 900_000, 60_000, observed: true)
    let plain = RecallConnectorBuilder.connectors(points: [a, b, c], covered: [])
    #expect(plain.count == 1 && plain[0].kind == .flight)
    // Saved as a drive it is the short hop it is with no flight beside it: in photo order, and straight.
    let drive = span(b, c)
    let lines = RecallConnectorBuilder.connectors(points: [a, b, c], ground: [drive], covered: [])
    #expect(lines.count == 2)
    #expect(lines[0].kind == .flight && !lines[0].straight && lines[0].parts[0].count > 2)
    #expect(lines[1].kind == .photoOrder && lines[1].straight && lines[1].parts == [[b.coordinate, c.coordinate]])
    #expect(RecallConnectorBuilder.connectors(points: [b, c], covered: []).map(\.kind) == [.photoOrder])
  }

  @Test func aSlowHopBesideASavedFlightIsNoTaxiOfItWhenSavedOnTheGround() {
    // A flight the owner saved, then 2 km in five minutes from where it came down: on its own the
    // hop is the aircraft taxiing, part of the flight.
    let a = point(0, 0, 0, observed: true), b = point(60, 900_000, 0, observed: true), c = point(65, 900_000, 2_000, observed: true)
    let flight = span(a, b)
    let plain = RecallConnectorBuilder.connectors(points: [a, b, c], flights: [flight], covered: [])
    #expect(plain.map(\.kind) == [.flight])
    let lines = RecallConnectorBuilder.connectors(points: [a, b, c], flights: [flight], ground: [span(b, c)], covered: [])
    #expect(lines.map(\.kind) == [.flight, .photoOrder])
    #expect(lines[1].straight && lines[1].parts == [[b.coordinate, c.coordinate]])
  }

  @Test func aGroundMoveToAFarAirportGetsNoAirportElbow() {
    // A town photo, its airport 30 km east, and a photo 900 km north at the airport there, 2.5 hours later.
    func airport(_ id: String, north: Double, east: Double) -> AirportPlace {
      let half = 1_500.0
      let ring = [at(north - half, east - half), at(north - half, east + half), at(north + half, east + half),
                  at(north + half, east - half), at(north - half, east - half)].map { E7Point(latitude: $0.latitude, longitude: $0.longitude) }
      var place = AirportPlace(id: id, iata: id, name: id, coordinate: at(north, east), country: "", type: "large_airport", scheduledService: true)
      place.footprint = [E7Part(points: ring)]
      return place
    }
    let airports = AirportCatalog(airports: [airport("AAA", north: 0, east: 30_000), airport("BBB", north: 900_000, east: 0)],
                                  sourceDigest: "test").flightAirports
    let town = point(0, 0, 0, observed: true), far = point(150, 900_000, 0, observed: true)
    let plain = RecallConnectorBuilder.connectors(points: [town, far], covered: [], airports: airports)
    #expect(plain.contains { $0.kind == .flight })
    #expect(plain.count >= 2)
    let move = span(town, far)
    let saved = RecallConnectorBuilder.connectors(points: [town, far], ground: [move], covered: [], airports: airports)
    #expect(saved.count == 1 && saved[0].kind == .unknown && saved[0].straight)
    #expect(saved[0].parts == [[town.coordinate, far.coordinate]])
  }

  @Test func aMoveIsStraightFromItsFirstPhotoToItsLastButNotBeforeIt() {
    let before = point(0, 0, 0), a = point(30, 3_000, 0), b = point(90, 20_000, 0)
    // Photos at exactly the move's start and end are inside it.
    let lines = RecallConnectorBuilder.connectors(points: [before, a, b], unconfirmed: [span(a, b)], covered: [])
    #expect(lines.map(\.kind) == [.photoOrder, .unknown])
    #expect(lines[1].straight && lines[1].parts == [[a.coordinate, b.coordinate]])
    // A move on the ground is in photo order like the hop before it, and still a line of its own.
    let walked = RecallConnectorBuilder.connectors(points: [before, a, b], ground: [span(a, b)], covered: [])
    #expect(walked.map(\.kind) == [.photoOrder, .photoOrder])
    #expect(!walked[0].straight && walked[0].parts == [[before.coordinate, a.coordinate]])
    #expect(walked[1].straight && walked[1].parts == [[a.coordinate, b.coordinate]])
    // A hop that starts a second before the move keeps its automatic kind.
    let late = DateInterval(start: a.time.addingTimeInterval(1), end: b.time)
    for outside in [RecallConnectorBuilder.connectors(points: [before, a, b], unconfirmed: [late], covered: []),
                    RecallConnectorBuilder.connectors(points: [before, a, b], ground: [late], covered: [])] {
      #expect(outside.map(\.kind) == [.photoOrder] && !outside[0].straight)
    }
  }

  @Test func aMovePartlyDrawnLeavesOnlyTheRestStraight() {
    let a = point(0, 0, 0, observed: true), m = point(60, 10_000, 0), b = point(120, 25_000, 5_000, observed: true)
    // A drawn line covers the first half, from a to the placed m.
    let cover = RecallConnectorBuilder.Cover(start: a.time, end: m.time, first: a.coordinate, last: m.coordinate)
    let lines = RecallConnectorBuilder.connectors(points: [a, m, b], unconfirmed: [span(a, b)], covers: [cover])
    #expect(lines.count == 1)
    #expect(lines[0].kind == .unknown && lines[0].straight && lines[0].parts == [[m.coordinate, b.coordinate]])
    let walked = RecallConnectorBuilder.connectors(points: [a, m, b], ground: [span(a, b)], covers: [cover])
    #expect(walked.count == 1)
    #expect(walked[0].kind == .photoOrder && walked[0].straight && walked[0].parts == [[m.coordinate, b.coordinate]])
  }

  @Test func aShortMoveSavedOnTheGroundHasTheKindItHasWithNoSavedMode() {
    let a = point(0, 0, 0), b = point(200, 20_000, 0)
    let plain = RecallConnectorBuilder.connectors(points: [a, b], covered: [])
    #expect(plain.map(\.kind) == [.photoOrder])
    // Saved as a walk, a drive or a cycle with no road found: the same kind, one straight edge.
    let saved = RecallConnectorBuilder.connectors(points: [a, b], ground: [span(a, b)], covered: [])
    #expect(saved.map(\.kind) == plain.map(\.kind))
    #expect(saved.count == 1 && saved[0].straight && saved[0].parts == [[a.coordinate, b.coordinate]])
    // The days without a flight the map passes beside it change nothing.
    #expect(RecallConnectorBuilder.connectors(points: [a, b], ground: [span(a, b)], covered: [], grounded: [span(a, b)]) == saved)
    // Saved as a train or ferry ride with no track found, it is the unknown connection.
    let ride = RecallConnectorBuilder.connectors(points: [a, b], unconfirmed: [span(a, b)], covered: [])
    #expect(ride.count == 1 && ride[0].kind == .unknown && ride[0].straight && ride[0].parts == [[a.coordinate, b.coordinate]])
  }

  @Test func aLongMoveSavedOnTheGroundIsUnknownFromAHundredKilometresOrFourHours() {
    // 120 km in two hours, and 20 km in four hours: unknown with no saved mode, and so saved on the ground.
    for b in [point(120, 120_000, 0), point(240, 20_000, 0)] {
      let a = point(0, 0, 0)
      #expect(RecallConnectorBuilder.connectors(points: [a, b], covered: []).map(\.kind) == [.unknown])
      let saved = RecallConnectorBuilder.connectors(points: [a, b], ground: [span(a, b)], covered: [])
      #expect(saved.count == 1 && saved[0].kind == .unknown && saved[0].straight && saved[0].parts == [[a.coordinate, b.coordinate]])
    }
  }

  @Test func aStraightLineStaysStraightOnItsDayAndWhileLookingBack() {
    let a = point(0, 0, 0), b = point(300, 250_000, 0)
    let day = TripRecallDay(id: "day1", number: 1, interval: DateInterval(start: time(-60), duration: 86_400))
    for line in [RecallConnectorBuilder.connectors(points: [a, b], unconfirmed: [span(a, b)], covered: [])[0],
                 RecallConnectorBuilder.connectors(points: [a, b], ground: [span(a, b)], covered: [])[0]] {
      let pieces = RecallConnectorBuilder.dayPieces([line], days: [day], photoTimes: [a.time, b.time])
      #expect(pieces.count == 1 && pieces[0].straight && pieces[0].parts == [[a.coordinate, b.coordinate]])
      #expect(line.reached(by: b.time) == line)
      // Its piece for the pointer follows the drawn edge, not the great circle.
      #expect(line.pieces.map(\.geometry) == [[a.coordinate, b.coordinate]])
    }
    // A move on the ground through three GPS photos: one line, straight up to the photo reached.
    let c = point(0, 0, 0, observed: true), d = point(60, 20_000, 0, observed: true), e = point(120, 20_000, 20_000, observed: true)
    let walk = RecallConnectorBuilder.connectors(points: [c, d, e], ground: [span(c, e)], covered: [])
    #expect(walk.count == 1 && walk[0].kind == .photoOrder && walk[0].straight)
    let reached = walk[0].reached(by: d.time)
    #expect(reached?.straight == true && reached?.kind == .photoOrder && reached?.parts == [[c.coordinate, d.coordinate]])
  }

  /// Per-minute records from `from` to `to` (inclusive) that bend `bend` metres east of the straight way between them.
  private func samples(_ from: Double, _ to: Double, north: (Double) -> Double, bend: Double) -> [RecallConnectorBuilder.TrackSample] {
    stride(from: from, through: to, by: 1).map { minute in
      let middle = 1 - abs((minute - from) / max(1, to - from) * 2 - 1)
      return .init(time: time(minute), coordinate: at(north(minute), bend * middle), accuracyMeters: 20)
    }
  }

  @Test func aRecordedTrackInsideASavedMoveKeepsItsLineThroughTheRecords() {
    // A 30-minute ride of 6 km whose records, a minute and 200 m apart, bend 500 m off the straight way.
    let a = point(0, 0, 0, observed: true), b = point(30, 6_000, 0, observed: true)
    let records = RecallConnectorBuilder.trackWaypoints(photos: [a, b], track: samples(0, 30, north: { $0 * 200 }, bend: 500))
    #expect(records.count == 29 && records.allSatisfy(\.record))
    let move = span(a, b)
    for lines in [RecallConnectorBuilder.connectors(points: [a, b] + records, unconfirmed: [move], covered: []),
                  RecallConnectorBuilder.connectors(points: [a, b] + records, ground: [move], covered: [], grounded: [move])] {
      #expect(lines.count == 1)
      #expect(lines[0].kind == .photoOrder && !lines[0].straight)
      #expect(lines[0].waypoints.count == 31 && lines[0].waypoints.filter(\.record).count == 29)
      #expect(lines[0].waypoints.first == a && lines[0].waypoints.last == b)
    }
  }

  @Test func onlyThePartOfASavedMoveWithoutRecordsIsStraight() {
    // Records from a to m; none from m to b.
    let a = point(0, 0, 0, observed: true), m = point(30, 6_000, 0, observed: true), b = point(90, 12_000, 2_000, observed: true)
    let records = RecallConnectorBuilder.trackWaypoints(photos: [a, m, b], track: samples(0, 30, north: { $0 * 200 }, bend: 500))
    #expect(records.count == 29)
    let move = span(a, b)
    // A ride without its track: the rest is unknown.
    let lines = RecallConnectorBuilder.connectors(points: [a, m, b] + records, unconfirmed: [move], covered: [])
    #expect(lines.map(\.kind) == [.photoOrder, .unknown])
    #expect(!lines[0].straight && lines[0].waypoints.first == a && lines[0].waypoints.last == m)
    #expect(lines[1].straight && lines[1].parts == [[m.coordinate, b.coordinate]])
    // A move on the ground: the rest is in photo order, and a line apart from the recorded one.
    let walked = RecallConnectorBuilder.connectors(points: [a, m, b] + records, ground: [move], covered: [], grounded: [move])
    #expect(walked.map(\.kind) == [.photoOrder, .photoOrder])
    #expect(!walked[0].straight && walked[0].waypoints.first == a && walked[0].waypoints.last == m)
    #expect(walked[1].straight && walked[1].parts == [[m.coordinate, b.coordinate]])
  }

  @Test func aGapInARecordedStretchInsideASavedMoveStaysUnknownAndStraight() {
    // Records of their own, more than ten minutes from either photo, with a 15-minute gap between two of them.
    let a = point(0, 0, 0, observed: true), b = point(120, 24_000, 0, observed: true)
    let track = [20.0, 21, 36, 37].map { minute in
      RecallConnectorBuilder.TrackSample(time: time(minute), coordinate: at(minute * 200, 300), accuracyMeters: 20)
    }
    let records = RecallConnectorBuilder.trackWaypoints(photos: [a, b], track: track)
    #expect(records.count == 4)
    let move = span(a, b)
    // The two recorded steps keep their lines; the photo hops and the gap are straight unknown edges,
    // in a move on the ground as in a ride (the gap rule makes them unknown with no saved mode too).
    for lines in [RecallConnectorBuilder.connectors(points: [a, b] + records, unconfirmed: [move], covered: []),
                  RecallConnectorBuilder.connectors(points: [a, b] + records, ground: [move], covered: [], grounded: [move])] {
      let recorded = lines.filter { $0.kind == .photoOrder }
      #expect(recorded.map { $0.waypoints.map(\.time) } == [[time(20), time(21)], [time(36), time(37)]])
      #expect(recorded.allSatisfy { !$0.straight })
      let gap = lines.filter { $0.kind == .unknown }
      #expect(gap.count == 3 && gap.allSatisfy(\.straight))
      #expect(gap.contains { $0.parts == [[records[1].coordinate, records[2].coordinate]] })
    }
  }

  @Test func aRecordedGapBesideASavedFlightIsUnknownWhenSavedOnTheGround() {
    // A flight the owner saved, then a location record 2 km on a quarter of an hour later: on its own
    // the hop is the aircraft taxiing; with no flight it is a gap no recorded way has, so unknown.
    let a = point(0, 0, 0, observed: true), b = point(60, 900_000, 0, observed: true)
    let record = RecallConnectorBuilder.Point(time: time(75), coordinate: at(900_000, 2_000), record: true)
    #expect(RecallConnectorBuilder.connectors(points: [a, b, record], flights: [span(a, b)], covered: []).map(\.kind) == [.flight])
    #expect(RecallConnectorBuilder.connectors(points: [b, record], covered: []).map(\.kind) == [.unknown])
    // Saved on the ground it is that unknown gap, straight, never a step of a recorded track.
    let lines = RecallConnectorBuilder.connectors(points: [a, b, record], flights: [span(a, b)], ground: [span(b, record)], covered: [])
    #expect(lines.map(\.kind) == [.flight, .unknown])
    #expect(lines[1].straight && lines[1].parts == [[b.coordinate, record.coordinate]])
  }
}
