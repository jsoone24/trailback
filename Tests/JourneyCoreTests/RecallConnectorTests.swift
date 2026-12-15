import Foundation
import Testing

@testable import JourneyCore

struct RecallConnectorTests {
  private func point(_ hours: Double, _ latitude: Double, _ longitude: Double) throws
    -> RecallConnectorBuilder.Point
  {
    .init(
      time: Date(timeIntervalSince1970: 1_000_000 + hours * 3600),
      coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
  }

  @Test func walkBetweenPhotosIsOnePhotoOrderLineAndStationaryPhotosAddNothing() throws {
    let points = [
      try point(0, 10.0000, 20.0000), try point(0.01, 10.0001, 20.0001),
      try point(0.5, 10.0022, 20.0288), try point(1.0, 9.9946, 20.0370),
    ]
    let lines = RecallConnectorBuilder.connectors(points: points.reversed(), covered: [])
    #expect(lines.count == 1)
    #expect(lines[0].kind == .photoOrder)
    #expect(lines[0].parts == [[points[1].coordinate, points[2].coordinate, points[3].coordinate]])
    #expect(lines[0].start == points[1].time && lines[0].end == points[3].time)
  }

  @Test func coveredTimeIsLeftToTheRouteLine() throws {
    let points = [try point(0, 10.0, 20.0), try point(1, 10.02, 20.0), try point(2, 10.04, 20.0)]
    let covered = [DateInterval(start: points[0].time, end: points[1].time)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: covered)
    #expect(lines.count == 1)
    #expect(lines[0].parts == [[points[1].coordinate, points[2].coordinate]])
  }

  @Test func fastLongJumpIsAFlightSplitAtTheAntimeridian() throws {
    let farSouth = try point(0, -30.00, 125.00)
    let farNorth = try point(15, 45.00, -150.00)
    let lines = RecallConnectorBuilder.connectors(points: [farSouth, farNorth], covered: [])
    #expect(lines.count == 1 && lines[0].kind == .flight)
    #expect(lines[0].parts.count == 2)
    #expect(lines[0].parts[0].first == farSouth.coordinate)
    #expect(lines[0].parts[0].last?.longitude == 180)
    #expect(lines[0].parts[1].first?.longitude == -180)
    #expect(lines[0].parts[1].last == farNorth.coordinate)
    for part in lines[0].parts {
      for (a, b) in zip(part, part.dropFirst()) { #expect(abs(a.longitude - b.longitude) < 180) }
    }
  }

  @Test func cabinPhotosAndTheLandingLegBelongToOneRoundedFlight() throws {
    // A far departure, two photos from the cabin on approach (the second farther out), then the arrival airport.
    let points = [try point(0, -30.00, 125.00), try point(14.45, 44.89, -149.79), try point(14.48, 44.83, -149.52),
                  try point(15.1, 45.005, -150.00), try point(15.3, 45.006, -149.998)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
    let flights = lines.filter { $0.kind == .flight }
    #expect(flights.count == 1 && !lines.contains { $0.kind == .unknown })
    let flight = try #require(flights.first)
    #expect(flight.start == points[0].time && flight.end == points[3].time)
    let last = try #require(flight.parts.last)
    #expect(last.last == points[3].coordinate)
    // The line still passes the farthest cabin photo, but turns there instead of pivoting:
    // no two neighbouring pieces of the line change heading by more than a gentle bend.
    #expect(last.contains { GeoMath.distance($0, points[2].coordinate) < 1 })
    let scale = cos(49.1 * Double.pi / 180)
    var sharpest = 0.0
    for index in 1..<(last.count - 1) {
      let a = last[index - 1], b = last[index], c = last[index + 1]
      let one = atan2(b.latitude - a.latitude, (b.longitude - a.longitude) * scale)
      let two = atan2(c.latitude - b.latitude, (c.longitude - b.longitude) * scale)
      var turn = abs(two - one) * 180 / .pi
      if turn > 180 { turn = 360 - turn }
      sharpest = max(sharpest, turn)
    }
    #expect(sharpest < 45, "sharpest turn \(sharpest)")
    for part in flight.parts { for (a, b) in zip(part, part.dropFirst()) { #expect(abs(a.longitude - b.longitude) < 180) } }
  }

  @Test func onlyAnUnreviewedLineAtAircraftSpeedIsLeftToTheFlightCurve() throws {
    func layer(_ kind: RecallMapLayer.Kind, minutes: Double, to: GeoCoordinate) throws -> RecallMapLayer {
      .init(id: "x", dayKey: nil, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: minutes * 60),
        geometry: [try GeoCoordinate(latitude: 44.89, longitude: -149.79), to], observationIDs: [], kind: kind,
        title: "", attribution: "", licenseURL: nil)
    }
    let far = try GeoCoordinate(latitude: 44.83, longitude: -149.52)
    #expect(try layer(.unreviewedHypothesis, minutes: 2, to: far).isUnreviewedFlightHop)
    #expect(try !layer(.reviewedHypothesis, minutes: 2, to: far).isUnreviewedFlightHop)
    #expect(try !layer(.unreviewedHypothesis, minutes: 30, to: far).isUnreviewedFlightHop)
    #expect(try !layer(.unreviewedHypothesis, minutes: 0.1, to: GeoCoordinate(latitude: 44.891, longitude: -149.79)).isUnreviewedFlightHop)
  }

  /// More lines than are drawn on the calling thread: short walks with nights between them, and now and
  /// then a long flight.
  @Test func linesDrawnSideBySideAreThoseDrawnInTurn() throws {
    var points: [RecallConnectorBuilder.Point] = []
    for day in 0..<150 {
      // Every 25th day starts 40° east some three hours after the day before ended: a flight.
      let jumps = day % 25 == 24, start = Double(day) * 24 - (jumps ? 21 : 0), east = jumps ? 40.0 : 0
      let base = 10 + Double(day % 25) * 0.05 + east
      points += [try point(start, -51.5, base), try point(start + 0.2, -51.51, base + 0.01), try point(start + 0.4, -51.52, base + 0.02)]
    }
    let inTurn = RecallConnectorBuilder.connectors(points: points, covered: [], width: 1)
    let sideBySide = RecallConnectorBuilder.connectors(points: points, covered: [], width: 4)
    #expect(inTurn.count > 200 && inTurn.contains { $0.kind == .flight })
    #expect(inTurn == sideBySide)
  }

  @Test func slowOrDistantGapsStayUnknownAndHighSpeedRailIsNotAFlight() throws {
    #expect(RecallConnectorBuilder.kind(distance: 390_000, seconds: 2 * 3600) == .unknown)
    #expect(RecallConnectorBuilder.kind(distance: 550_000, seconds: 1.5 * 3600) == .flight)
    #expect(RecallConnectorBuilder.kind(distance: 5_000, seconds: 9 * 3600) == .unknown)
    #expect(RecallConnectorBuilder.kind(distance: 5_000, seconds: 1800) == .photoOrder)
    let overnight = [try point(0, 10.0, 29.88), try point(10, 10.02, 29.90), try point(10.2, 10.03, 29.91)]
    let lines = RecallConnectorBuilder.connectors(points: overnight, covered: [])
    #expect(lines.map(\.kind) == [.unknown, .photoOrder])
  }
}

struct ImpossibleExcursionTests {
  private func point(_ hours: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
    .init(time: Date(timeIntervalSince1970: 2_000_000 + hours * 3600), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
  }

  @Test func farPhotosBetweenTwoNearbyOnesTooSoonToReturnAreNotRouted() throws {
    // The home town in the morning and evening, with two photos from a far town in between: a shared album.
    let points = [try point(0, -38.00, -40.00), try point(3, -36.00, 165.00), try point(3.2, -35.98, 164.98), try point(9, -38.01, -39.99), try point(10, -38.05, -39.94)]
    let kept = RecallConnectorBuilder.withoutImpossibleExcursions(points)
    #expect(kept.map(\.coordinate.longitude) == [-40.00, -39.99, -39.94])
    let excursions = RecallConnectorBuilder.impossibleExcursions(points)
    #expect(excursions.map(\.index) == [1, 2] && excursions.allSatisfy { $0.before == 0 && $0.after == 3 && $0.meters > 7_000_000 })
    #expect(!RecallConnectorBuilder.connectors(points: points, covered: []).contains { $0.kind == .flight })
  }

  @Test func aStaleFixAtTheDepartureAirportAfterLandingIsTheOddOneOut() throws {
    // The departure airport, a photo on arrival at the next, one more still stamped at the departure, then onward.
    let points = [try point(0, 2.00, 75.00), try point(5, -28.00, 90.00), try point(6, 2.00, 75.00),
                  try point(8, -28.01, 89.89), try point(9, -28.59, 89.77), try point(30, -28.86, 89.73)]
    let excursions = RecallConnectorBuilder.impossibleExcursions(points)
    #expect(excursions.map(\.index) == [2])
    #expect(excursions.first?.before == 1 && excursions.first?.after == 3)
    let kept = RecallConnectorBuilder.withoutImpossibleExcursions(points)
    #expect(kept.map(\.coordinate.latitude) == [2.00, -28.00, -28.01, -28.59, -28.86])
  }

  /// A, a burst at a stopover B, two fixes 106 s apart still at A, then a third place C. Nobody gets
  /// from A to C that fast, while B to C is an ordinary flight: the pair is the phone in the air.
  private func stopover(pinnedReturn: Bool = false) throws -> [RecallConnectorBuilder.Point] {
    let a = (45.00, -20.00), b = (2.00, 75.00), c = (-29.99, 125.00)
    var points = [try point(0, a.0, a.1), try point(0.5, a.0 + 0.01, a.1)]
    for step in 0..<5 { points.append(try point(13 + Double(step) * 0.4, b.0 + Double(step) * 0.002, b.1)) }
    for seconds in [0.0, 106] {
      let stale = try point(16 + seconds / 3600, a.0, a.1)
      points.append(.init(time: stale.time, coordinate: stale.coordinate, pinned: pinnedReturn))
    }
    points += [try point(24, c.0, c.1), try point(24.5, c.0 + 0.01, c.1)]
    return points
  }

  @Test func aStaleDeparturePairAfterAStopoverIsTheOddOneOutWhenAThirdPlaceFollows() throws {
    let points = try stopover()
    let excursions = RecallConnectorBuilder.impossibleExcursions(points)
    #expect(excursions.map(\.index) == [7, 8])
    #expect(excursions.allSatisfy { $0.before == 6 && $0.after == 9 })
    let flights = RecallConnectorBuilder.connectors(points: points, covered: []).filter { $0.kind == .flight }
    #expect(flights.count == 2)
    #expect(flights.first?.start == points[1].time && flights.first?.end == points[2].time)
    #expect(flights.last?.start == points[6].time && flights.last?.end == points[9].time)
  }

  @Test func aReturnTheOwnerConfirmedStandsAgainstTheStopover() throws {
    let points = try stopover(pinnedReturn: true)
    #expect(RecallConnectorBuilder.farExcursions(points).map(\.index) == [2, 3, 4, 5, 6])
  }

  @Test func aSharedAlbumFollowedByAnOrdinaryTripOnIsStillASharedAlbum() throws {
    // Home, two pictures from a far town, home again, then three hours on to a neighbouring town: the
    // hop on is one anybody could make from home, so the far town stays the odd one out.
    let points = [try point(0, -38.00, -40.00), try point(3, -36.00, 165.00), try point(3.2, -35.98, 164.98),
                  try point(9, -38.01, -39.99), try point(12, -37.00, -52.50)]
    #expect(RecallConnectorBuilder.impossibleExcursions(points).map(\.index) == [1, 2])
  }

  @Test func aFriendsPicturesFromTwoPlacesDoNotSetTheOwnersHomePhotosAside() throws {
    // The owner at home all day; a friend's pictures from a far place, then from a third place nine
    // hours on. The friend's are the odd ones out, not the owner's two in between.
    let home = (45.00, -20.00), far = (2.00, 75.00), third = (-29.99, 125.00)
    var points = [try point(0, home.0, home.1), try point(1, home.0, home.1)]
    for step in 0..<5 { points.append(try point(2 + Double(step) * 0.4, far.0, far.1)) }
    points += [try point(4, home.0, home.1), try point(4.03, home.0, home.1), try point(12, third.0, third.1),
               try point(12.2, third.0, third.1), try point(13, home.0, home.1), try point(14, home.0, home.1), try point(15, home.0, home.1)]
    #expect(RecallConnectorBuilder.impossibleExcursions(points).map(\.index) == [2, 3, 4, 5, 6, 9, 10])
    // One picture of each.
    let single = [try point(0, home.0, home.1), try point(1, home.0, home.1), try point(2, far.0, far.1),
                  try point(4, home.0, home.1), try point(12, third.0, third.1), try point(13, home.0, home.1)]
    #expect(RecallConnectorBuilder.impossibleExcursions(single).map(\.index) == [2, 4])
  }

  @Test func aReceivedPictureNearTheFarPlaceAfterASharedAlbumLeavesTheOwnersPhotosOnTheRoute() throws {
    // Home; a received pair from a far town; two of the owner's own at home; one received picture from
    // a town near the far one; home again for the evening.
    let home = (-38.00, -40.00)
    var points = [try point(0, home.0, home.1), try point(1, home.0, home.1), try point(2, home.0, home.1),
                  try point(3, -36.00, 165.00), try point(3.2, -35.98, 164.98),
                  try point(4, home.0, home.1), try point(4.03, home.0, home.1), try point(5.5, -39.50, 158.50)]
    for hour in 6...9 { points.append(try point(Double(hour), home.0, home.1)) }
    #expect(RecallConnectorBuilder.impossibleExcursions(points).map(\.index) == [3, 4, 7])
    // Two from the town near the far one.
    points.insert(try point(5.6, -39.49, 158.51), at: 8)
    #expect(RecallConnectorBuilder.impossibleExcursions(points).map(\.index) == [3, 4, 7, 8])
  }

  @Test func aStopoverWhoseLegsAreRealButWhoseThirdPlaceJumpsBackHomeIsNotAStopover() throws {
    // The outbound leg is an ordinary flight, but right after the third place the trip is home again
    // sooner than any aircraft: the "third place" is a received picture, the return stands.
    var points = try stopover()
    points.append(try point(25, 45.00, -20.00))
    #expect(RecallConnectorBuilder.farExcursions(points).map(\.index) == [2, 3, 4, 5, 6, 9, 10])
  }

  @Test func aLongStayBetweenTwoBatchesOfForeignPhotosIsNotMistakenForAStaleFix() throws {
    // The traveller's own photos at home all day, with shared pictures from a far town before and after.
    var points = [try point(0, -38.00, -40.00), try point(1, -36.00, 165.00)]
    for step in 0..<12 { points.append(try point(2 + Double(step) * 0.5, -38.00 + Double(step) * 0.001, -40.00)) }
    points += [try point(9, -36.00, 165.00), try point(9.1, -35.99, 165.01), try point(9.2, -35.98, 165.02), try point(10, -37.99, -39.99)]
    let excursions = RecallConnectorBuilder.impossibleExcursions(points)
    #expect(Set(excursions.map(\.index)) == [1, 14, 15, 16])
  }

  @Test func aRealFlightOutAndALaterReturnAreKept() throws {
    // A far departure, the destination 15 hours later, then the departure again two weeks on.
    let points = [try point(0, -30.00, 125.00), try point(15, 45.00, -150.00), try point(40, 45.09, -149.94), try point(350, -30.00, 125.00)]
    #expect(RecallConnectorBuilder.withoutImpossibleExcursions(points) == points)
    #expect(RecallConnectorBuilder.connectors(points: points, covered: []).filter { $0.kind == .flight }.count == 1)
  }
}

struct BookChapterPhotoSpreadTests {
  @Test func longDaysAreThinnedEvenlyKeepingFirstAndLast() {
    let ids = (0..<557).map { _ in UUID() }
    let picked = BookChapter.spread(ids, limit: 40)
    #expect(picked.count == 40 && Set(picked).count == 40)
    #expect(picked.first == ids.first && picked.last == ids.last)
    #expect(picked == picked.sorted { ids.firstIndex(of: $0)! < ids.firstIndex(of: $1)! })
    let short = Array(ids.prefix(12))
    #expect(BookChapter.spread(short, limit: 40) == short)
  }
}

struct RoadAccessDiskCacheTests {
  @Test func summaryRoundTripsByDigestAndIgnoresOtherVersionsOrDamage() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let xml = """
      <osm version="0.6">
        <node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.001"/><node id="3" lat="0.001" lon="0.001"/>
        <way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
        <way id="11"><nd ref="2"/><nd ref="3"/><tag k="highway" v="service"/><tag k="access" v="private"/></way>
      </osm>
      """
    let graph = try OSMNetworkParser.parse(Data(xml.utf8))
    let summary = RoadAccessSummary(graph)
    let key = RetainedRoadNetworkKey(id: UUID(), digest: String(repeating: "ab", count: 32), includesTransportWays: false)
    #expect(RoadAccessDiskCache.read(.init(id: UUID(), digest: "../escape", includesTransportWays: false), in: directory) == nil)
    #expect(RoadAccessDiskCache.read(key, in: directory) == nil)
    RoadAccessDiskCache.write(summary, for: key, in: directory)
    let saved = try #require(RoadAccessDiskCache.read(key, in: directory))
    #expect(saved.access == summary.access && saved.walkingRings == summary.walkingRings)
    let file = try #require(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
    try Data("{".utf8).write(to: file)
    #expect(RoadAccessDiskCache.read(key, in: directory) == nil)
  }
}

struct LongitudeWindowTests {
  @Test func windowStartsAfterTheWidestEmptyGap() throws {
    let wrapped = try #require(LongitudeWindow.enclosing([-60, 143.4, -62.6, 144]))
    #expect(wrapped.west == 143.4 && abs(wrapped.span - 156.6) < 0.001)
    let aroundTheWorld = try #require(LongitudeWindow.enclosing([100, 40, 0, -50, -70, -110]))
    #expect(aroundTheWorld.west == -110 && aroundTheWorld.span == 210)
    let city = try #require(LongitudeWindow.enclosing([20.29, 20.35, 20.33]))
    #expect(city.west == 20.29 && abs(city.span - 0.06) < 0.0001)
    let dateline = try #require(LongitudeWindow.enclosing([179.5, -179.5]))
    #expect(dateline.west == 179.5 && abs(dateline.span - 1) < 0.0001)
    // Wider than the map can show: keep the part around the median, inside the full window.
    let mostlyWest = [100.0, 40, 0, -50, -50, -70, -110, -110, -110, -107]
    let shown = try #require(LongitudeWindow.visible(mostlyWest, limit: 160))
    #expect(shown.west == -110 && shown.span == 160)
    let mostlyEast = [110.0, 110, 109, 112, 40, 0, -60]
    let east = try #require(LongitudeWindow.visible(mostlyEast, limit: 160))
    #expect(abs(east.west - (-48)) < 0.001 && east.span == 160)
    #expect(LongitudeWindow.visible([-60, 143.4], limit: 170)?.span ?? 0 < 170)
    #expect(LongitudeWindow.enclosing([]) == nil)
    #expect(LongitudeWindow.enclosing([10])?.span == 0)
  }
}

struct NullIslandTests {
  @Test func onlyExactlyZeroZeroIsNoFix() throws {
    #expect(try GeoCoordinate(latitude: 0, longitude: 0).isNullIsland)
    #expect(try !GeoCoordinate(latitude: 0, longitude: 6.5).isNullIsland)
    #expect(try !GeoCoordinate(latitude: 0.5, longitude: 7.5).isNullIsland)
    #expect(try !GeoCoordinate(latitude: 12.5, longitude: -33.5).isNullIsland)
  }

  @Test func aFlightDayOpensOnThePlaceWithMostPoints() throws {
    let farSouth = try (0..<3).map { try GeoCoordinate(latitude: -30.0 + Double($0) * 0.001, longitude: 120.0) }
    let farNorth = try (0..<9).map { try GeoCoordinate(latitude: 45.0 + Double($0) * 0.01, longitude: -150.0) }
    #expect(GeoClusters.largest(farSouth + farNorth) == farNorth)
    #expect(GeoClusters.largest(farNorth) == farNorth)
  }

  @Test func cabinPhotosSecondsApartKeepTheFlightOneLine() throws {
    func point(_ hours: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + hours * 3600), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    // A departure airport, four cabin photos over open sea 27 seconds apart, then an island airport.
    let points = [try point(0, 46.0, -130.0), try point(8.000, 25.0000, -160.0000), try point(8.0014, 24.9900, -160.0000),
                  try point(8.0064, 24.9540, -160.0000), try point(8.0075, 24.9460, -160.0000), try point(8.95, 21.0, -163.0)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
    #expect(lines.count == 1 && lines[0].kind == .flight)
    #expect(lines[0].start == points[0].time && lines[0].end == points[5].time)
    // Two ground photos a minute apart stay a ground hop.
    let walk = [try point(0, 46.0, -130.0), try point(8.0, 25.0, -160.0), try point(8.25, 25.01, -160.0), try point(9, 21.0, -163.0)]
    #expect(RecallConnectorBuilder.connectors(points: walk, covered: []).contains { $0.kind == .photoOrder })
  }

  @Test func aRouteThatStartsAwayFromThePhotoIsJoinedToIt() throws {
    func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    let a = try point(0, -36.5000, 21.5000), b = try point(30, -36.4900, 21.5200)
    // The road route covers the half hour but starts 200 m from the first photo and ends 60 m from the second.
    let cover = RecallConnectorBuilder.Cover(start: a.time, end: b.time,
      first: try GeoCoordinate(latitude: -36.4982, longitude: 21.5000), last: try GeoCoordinate(latitude: -36.4900, longitude: 21.52068))
    let lines = RecallConnectorBuilder.connectors(points: [a, b], covers: [cover])
    #expect(lines.count == 2 && lines.allSatisfy { $0.parts.count == 1 })
    #expect(lines.contains { $0.parts[0] == [a.coordinate, cover.first] } && lines.contains { $0.parts[0] == [cover.last, b.coordinate] })
    // The short join is the snap of a photo to its road. The long one is a stretch the line says nothing
    // about: an unconfirmed connection, not part of the inferred way.
    #expect(lines.first { $0.parts[0] == [cover.last, b.coordinate] }?.kind == .photoOrder)
    #expect(lines.first { $0.parts[0] == [a.coordinate, cover.first] }?.kind == .unknown)
    // A route that starts at the photo needs no join.
    let exact = RecallConnectorBuilder.Cover(start: a.time, end: b.time, first: a.coordinate, last: b.coordinate)
    #expect(RecallConnectorBuilder.connectors(points: [a, b], covers: [exact]).isEmpty)
  }

  /// Two photos six seconds apart from a car, the first stood on the carriageway travelled 31 m from
  /// where it was recorded. The road drawn for the hop runs from where the first stands to a few
  /// metres from the second. It is the one line of the hop: no join runs it back.
  @Test func aHopOfSecondsIsNotJoinedBackToThePhotoOfItsOtherEnd() throws {
    func point(_ seconds: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    let recorded = try GeoCoordinate(latitude: 10.0, longitude: 20.0)
    // The first photo where the map stands it (about 31 m north of its record), the second about 100 m west.
    let a = try point(0, 10.00028, 20.0), b = try point(6, 10.00028, 19.9991)
    // Photos without a position of their own, estimated at the first photo's record minutes before.
    let estimated = [try point(-160, recorded.latitude, recorded.longitude), try point(-140, recorded.latitude, recorded.longitude)]
    // The road ends on the carriageway about 4 m from the second photo.
    let road = RecallConnectorBuilder.Cover(start: a.time, end: b.time, first: a.coordinate,
      last: try GeoCoordinate(latitude: 10.000245, longitude: 19.9991))
    #expect(RecallConnectorBuilder.connectors(points: estimated + [a, b], covers: [road]).isEmpty)
    // The same hop not corrected: the road starts at the snap of the record, a few metres from it.
    let asRecorded = try point(0, recorded.latitude, recorded.longitude)
    let uncorrected = RecallConnectorBuilder.Cover(start: a.time, end: b.time,
      first: try GeoCoordinate(latitude: 10.00003, longitude: 20.0), last: road.last)
    #expect(RecallConnectorBuilder.connectors(points: estimated + [asRecorded, b], covers: [uncorrected]).isEmpty)
    // A short road whose ends do lie away from its two photos is still joined to each, at its own end.
    let apart = RecallConnectorBuilder.Cover(start: a.time, end: b.time,
      first: try GeoCoordinate(latitude: 10.0007, longitude: 20.0), last: try GeoCoordinate(latitude: 10.0007, longitude: 19.9991))
    let joins = RecallConnectorBuilder.connectors(points: [a, b], covers: [apart])
    #expect(joins.count == 2)
    #expect(joins.contains { $0.parts == [[a.coordinate, apart.first]] } && joins.contains { $0.parts == [[apart.last, b.coordinate]] })
  }

  /// A photo taken on the way along a line is not the photo of its end while another was taken at
  /// that end: no join runs from it back along the line.
  @Test func aPhotoTakenOnTheWayIsNotJoinedToTheLinesEnds() throws {
    func point(_ seconds: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    // Three minutes along a straight road of about 3 km, with photos half a minute from each end too.
    let a = try point(0, 10.0, 20.0), early = try point(30, 10.005, 20.0), late = try point(150, 10.025, 20.0), b = try point(180, 10.03, 20.0)
    let road = RecallConnectorBuilder.Cover(start: a.time, end: b.time, first: a.coordinate, last: b.coordinate)
    #expect(RecallConnectorBuilder.connectors(points: [a, early, late, b], covers: [road]).isEmpty)
    // With no photo at an end, the one taken half a minute from it is still the photo of that end.
    let joins = RecallConnectorBuilder.connectors(points: [early, late], covers: [road])
    #expect(joins.count == 2)
    #expect(joins.contains { $0.parts == [[early.coordinate, road.first]] } && joins.contains { $0.parts == [[road.last, late.coordinate]] })
  }

  /// A line of two minutes or more is joined exactly as before: to the photo taken up to a minute
  /// into it, and to the one taken up to a minute before its end.
  @Test func aLongerLineKeepsTheMinuteOfSlackAtEachEnd() throws {
    func point(_ seconds: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    let a = try point(50, 10.0, 20.0), b = try point(550, 10.02, 20.0)
    let start = Date(timeIntervalSince1970: 1_668_550_400), end = start.addingTimeInterval(600)
    let cover = RecallConnectorBuilder.Cover(start: start, end: end,
      first: try GeoCoordinate(latitude: 10.001, longitude: 20.0), last: try GeoCoordinate(latitude: 10.019, longitude: 20.0))
    let joins = RecallConnectorBuilder.connectors(points: [a, b], covers: [cover])
    #expect(joins.map(\.id).sorted() == ["join:in:\(start.timeIntervalSince1970):\(end.timeIntervalSince1970)", "join:out:\(start.timeIntervalSince1970):\(end.timeIntervalSince1970)"])
    #expect(joins.contains { $0.parts == [[a.coordinate, cover.first]] } && joins.contains { $0.parts == [[cover.last, b.coordinate]] })
  }
}

struct RecallConnectorGapTests {
  private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
    .init(time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
  }

  @Test func aSlowWalkOfShortStepsIsStillDrawn() throws {
    // Six photos about 100 m apart: no single step reaches the stationary distance.
    let walk = try (0..<6).map { try point(Double($0) * 5, 10.0 + Double($0) * 0.0009, 20.0) }
    let lines = RecallConnectorBuilder.connectors(points: walk, covered: [])
    #expect(lines.count == 1 && lines[0].kind == .photoOrder)
    // One unbroken line from the last photo of the first stop through every stop it reaches.
    #expect(lines[0].parts == [walk[1...4].map(\.coordinate)])
    // Photos that never leave one spot add no line.
    let still = try (0..<6).map { try point(Double($0) * 5, 10.0 + Double($0 % 2) * 0.0003, 20.0) }
    #expect(RecallConnectorBuilder.connectors(points: still, covered: []).isEmpty)
  }

  @Test func aFlightDayOpensWhereMostPhotosAreNotWhereTheTrackIsLongest() throws {
    let farSouth = try (0..<2).map { try GeoCoordinate(latitude: -30.00 + Double($0) * 0.001, longitude: 125.00) }
    let farNorth = try (0..<5).map { try GeoCoordinate(latitude: 45.09 + Double($0) * 0.01, longitude: -149.94) }
    // A long recorded track out of the departure must not outweigh the photos.
    let track = try (0..<40).map { try GeoCoordinate(latitude: -29.95 + Double($0) * 0.01, longitude: 125.02) }
    let fit = GeoClusters.largest(photos: farSouth + farNorth, others: track)
    #expect(fit == farNorth)
    // More than sixteen far-apart places still open on the one with most photos.
    let scattered = try (0..<20).map { try GeoCoordinate(latitude: -60 + Double($0) * 6, longitude: -170 + Double($0) * 17) }
    #expect(GeoClusters.largest(photos: scattered + farNorth, others: []) == farNorth)
  }

  @Test func rawRecordsShapeTheLineOnlyWhenTheyJoinBothPhotosCleanly() throws {
    let a = try point(0, -36.5000, 21.5000), b = try point(10, -36.4900, 21.5200)
    func sample(_ minutes: Double, _ latitude: Double, _ longitude: Double, accuracy: Double? = 10) throws -> RecallConnectorBuilder.TrackSample {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), accuracyMeters: accuracy)
    }
    let clean = [try sample(0.5, -36.4999, 21.5001), try sample(5, -36.4950, 21.5100), try sample(9.5, -36.4901, 21.5199)]
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [a, b], track: clean).count == 3)
    // A record with a wide error, a track that starts far from the photo, and a long gap are all left out.
    let vague = [clean[0], try sample(5, -36.4950, 21.5100, accuracy: 500), clean[2]]
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [a, b], track: vague).isEmpty)
    let detached = [try sample(0.5, -36.4600, 21.5001), clean[1], clean[2]]
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [a, b], track: detached).isEmpty)
    let c = try point(40, -36.4900, 21.5200)
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [a, c], track: [clean[0], try sample(39.5, -36.4901, 21.5199)]).isEmpty)
  }

  @Test func aSparseRecordedTrackIsDrawnWithoutPhotosAroundIt() throws {
    func sample(_ minutes: Double, _ latitude: Double, _ longitude: Double, accuracy: Double? = 10) throws -> RecallConnectorBuilder.TrackSample {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), accuracyMeters: accuracy)
    }
    // A record every five minutes, about 550 m apart: too sparse for the recorded-track layer.
    let track = try (0..<6).map { try sample(Double($0) * 5, 10.0000 + Double($0) * 0.005, 20.0000) }
    // No located photo at all: the whole record is the line.
    let alone = RecallConnectorBuilder.trackWaypoints(photos: [], track: track)
    #expect(alone.count == 6)
    let line = RecallConnectorBuilder.connectors(points: alone, covered: [])
    #expect(line.count == 1 && line[0].kind == .photoOrder && line[0].parts == [track.map(\.coordinate)])
    // One photo in the middle: the records before and after it are both kept.
    let photo = try point(12, 10.0120, 20.0000)
    let around = RecallConnectorBuilder.trackWaypoints(photos: [photo], track: track)
    #expect(around.count == 6)
    #expect(RecallConnectorBuilder.connectors(points: [photo] + around, covered: []).first?.parts.first?.count == 7)
    // A day of records between two photos, hours away from both, is its own stretch and is kept;
    // a vague record in it is not.
    let before = try point(-600, 9.9200, 19.9500), after = try point(600, 10.0700, 20.0330)
    let between = RecallConnectorBuilder.trackWaypoints(photos: [before, after], track: track + [try sample(40, 10.03, 20.0, accuracy: 900)])
    #expect(between.map(\.coordinate) == track.map(\.coordinate))
    // Records that reach a photo within ten minutes are between-photo fill and must still join it cleanly.
    let near = try point(-3, 10.0600, 20.0000)
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [near, after], track: track).isEmpty)
  }

  @Test func aStretchAwayFromPhotosDropsOnlyJumpsAndDrawsGapsAsUnknown() throws {
    func sample(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.TrackSample {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), accuracyMeters: 10)
    }
    // Before the first photo: a walk, one fix 50 km away between its records, and a lone record
    // half an hour before the rest. Only the jump is left out; the lone record is joined as unknown.
    let walk = try (0..<4).map { try sample(60 + Double($0) * 2, 10.0 + Double($0) * 0.001, 20.0) }
    let jump = try sample(63, 10.45, 20.0)
    let lone = try sample(20, 9.99, 20.0)
    let photo = try point(70, 10.02, 20.0)
    let kept = RecallConnectorBuilder.trackWaypoints(photos: [photo], track: walk + [jump, lone])
    #expect(kept.map(\.coordinate) == ([lone] + walk).map(\.coordinate))
    #expect(kept.allSatisfy { $0.record })
    let lines = RecallConnectorBuilder.connectors(points: [photo] + kept, covered: [])
    #expect(lines.map(\.kind) == [.unknown, .photoOrder])
    #expect(lines[0].parts == [[lone.coordinate, walk[0].coordinate]])
    // After the last photo and with no photo at all the same rules apply.
    let late = try (0..<4).map { try sample(300 + Double($0) * 2, 10.0 + Double($0) * 0.001, 20.0) }
    let far = try sample(400, 10.02, 19.95)
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [photo], track: late + [far]).map(\.coordinate) == (late + [far]).map(\.coordinate))
    #expect(RecallConnectorBuilder.trackWaypoints(photos: [], track: walk + [jump, lone]).count == walk.count + 1)
  }

  @Test func aDayOfRecordsAQuarterHourApartStillGetsUnknownConnections() throws {
    func sample(_ minutes: Double, _ latitude: Double) throws -> RecallConnectorBuilder.TrackSample {
      .init(time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: 20.0), accuracyMeters: 20)
    }
    // Photos the day before and the day after; on the day between, only a reported location
    // every 15 minutes, about 1 km apart.
    let before = try point(-1440, 9.92, 20.0), after = try point(2880, 10.12, 20.0)
    let track = try (0..<8).map { try sample(Double($0) * 15, 10.0 + Double($0) * 0.01) }
    let kept = RecallConnectorBuilder.trackWaypoints(photos: [before, after], track: track)
    #expect(kept.map(\.coordinate) == track.map(\.coordinate))
    let day = RecallConnectorBuilder.connectors(points: [before, after] + kept, covered: [])
      .filter { $0.start >= track[0].time && $0.end <= track[7].time }
    #expect(day.count == 7 && day.allSatisfy { $0.kind == .unknown })
    #expect(day.flatMap(\.parts).flatMap { $0 }.count == 14)
  }

  @Test func aHopSavedAsTrainOrFerryWithoutItsLineIsUnknown() throws {
    // Two photos 30 km and an hour apart would be a photo-order link; saved as a train ride with
    // no track, the hop stays an unknown connection instead.
    let points = [try point(0, 10.0, 20.0), try point(60, 10.27, 20.0), try point(90, 10.28, 20.0)]
    let ride = DateInterval(start: points[0].time, end: points[1].time)
    let plain = RecallConnectorBuilder.connectors(points: points, covered: [])
    #expect(plain.map(\.kind) == [.photoOrder])
    let saved = RecallConnectorBuilder.connectors(points: points, unconfirmed: [ride], covered: [])
    #expect(saved.map(\.kind) == [.unknown, .photoOrder])
    #expect(saved[0].parts == [[points[0].coordinate, points[1].coordinate]])
  }

  @Test func aLinkGrowsRecordByRecordWhileLookingBackByTime() throws {
    // One walk through five places 300 m apart is one connector.
    let walk = try (0..<5).map { try point(Double($0) * 10, 10.0 + Double($0) * 0.0027, 20.0) }
    let lines = RecallConnectorBuilder.connectors(points: walk, covered: [])
    #expect(lines.count == 1)
    let whole = lines[0]
    // Before the second photo there is nothing to draw; then the line reaches each photo in turn.
    #expect(whole.reached(by: walk[0].time.addingTimeInterval(60)) == nil)
    let partial = try #require(whole.reached(by: walk[2].time.addingTimeInterval(60)))
    #expect(partial.parts == [walk[0...2].map(\.coordinate)] && partial.end == walk[2].time && partial.kind == .photoOrder)
    #expect(whole.reached(by: walk[4].time) == whole)
  }
}

/// A flight that ends at a photo placed by its time, with a located photo taken at the same spot a
/// few minutes later: the line leaves from the later photo, and the hop is still joined to the flight.
struct StopContinuityTests {
  private func point(_ seconds: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
    .init(time: Date(timeIntervalSince1970: 3_000_000 + seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
  }

  /// Departure, then the estimated photo where the flight arc ends about 500 km on, then a located
  /// photo under a metre from it 164 s later.
  private func arrival() throws -> [RecallConnectorBuilder.Point] {
    [try point(0, 10.0, 20.0), try point(3600, 14.5, 20.0), try point(3764, 14.500003, 20.0)]
  }

  @Test func aCabinStepLeavingFromAnotherPhotoAtTheArrivalStaysTheFlight() throws {
    // 62 km in under ten minutes from the located photo: a sample from the cabin, not a jump.
    let points = try arrival() + [try point(4342, 15.06, 20.0)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
    #expect(lines.map(\.kind) == [.flight])
    #expect(lines.first?.start == points[0].time && lines.first?.end == points[3].time)
    #expect(lines.first?.waypoints == points)
  }

  @Test func anApproachLeavingFromAnotherPhotoAtTheArrivalStaysTheFlight() throws {
    // 60 km in 20 minutes: under cabin speed, but a 5-150 km hop beside a flight.
    let points = try arrival() + [try point(4964, 15.04, 20.0)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
    #expect(lines.map(\.kind) == [.flight])
  }

  @Test func aTaxiLeavingFromAnotherPhotoAtTheArrivalStaysTheFlight() throws {
    // 1.5 km in three minutes near where the flight landed: the aircraft rolling to the gate.
    let points = try arrival() + [try point(3944, 14.5135, 20.0)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
    #expect(lines.map(\.kind) == [.flight])
  }

  @Test func aHopAfterADrawnRouteIsNotJoinedToTheFlightBeforeIt() throws {
    // A drawn route covers the time after landing; the 60 km hop after it is not the approach.
    let points = try arrival() + [try point(5000, 14.52, 20.0), try point(6200, 15.06, 20.0)]
    let covered = [DateInterval(start: points[2].time, end: points[3].time)]
    let lines = RecallConnectorBuilder.connectors(points: points, covered: covered)
    #expect(lines.map(\.kind) == [.flight, .photoOrder])
  }
}

/// A connector is drawn day by day: each hop on the day it left, cut only where the line is on the ground.
struct RecallConnectorDayPieceTests {
  private let base = Date(timeIntervalSince1970: 1_668_556_800)
  private func time(_ hours: Double) -> Date { base.addingTimeInterval(hours * 3600) }
  private func point(_ hours: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
    .init(time: time(hours), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
  }
  /// Three whole days from `base`, in one time zone.
  private var days: [TripRecallDay] {
    (0..<3).map { TripRecallDay(id: "day\($0 + 1)", number: $0 + 1, interval: .init(start: time(Double($0) * 24), duration: 24 * 3600)) }
  }
  private func day(of piece: RecallConnector) -> String? { days.first { $0.contains(piece.start) }?.id }

  /// More connectors than are cut on the calling thread, walks and long flights over the three days.
  @Test func connectorsCutSideBySideAreThoseCutInTurn() throws {
    var lines: [RecallConnector] = []
    for step in 0..<240 {
      let start = Double(step) * 0.29, east = Double(step) * 0.01
      let points = step % 10 == 0
        ? [try point(start, 0, 100 + east), try point(start + 6, 0, 55 + east)]
        : [try point(start, 0, 100 + east), try point(start + 0.1, 0.001, 100 + east), try point(start + 0.2, 0.002, 100.001 + east)]
      lines += RecallConnectorBuilder.connectors(points: points, covered: [])
    }
    let photoTimes = stride(from: 0.0, to: 72, by: 0.05).map(time)
    let inTurn = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: photoTimes, width: 1)
    let sideBySide = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: photoTimes, width: 4)
    #expect(lines.count >= 240)
    #expect(inTurn == sideBySide)
    #expect(Set(inTurn.compactMap(day)).count == 3)
  }

  /// Two long flights through one located photo at a stopover. The stay there was photographed only
  /// without positions, until a photo-free stretch long enough for the second flight.
  @Test func aFlightAfterAStayAtTheStopoverIsOnTheDayItLeft() throws {
    let a = try point(20, 0, 100), b = try point(43, 0, 55), c = try point(58, 0, 10)
    let lines = RecallConnectorBuilder.connectors(points: [a, b, c], covered: [])
    #expect(lines.count == 1 && lines[0].kind == .flight && lines[0].waypoints.count == 3)
    // Cabin and stopover photos without a position: none of the first hop's gaps fits a flight of
    // about 5,000 km; on day 3 the last one is at 03:00, then six hours without photos.
    let unlocated = [21, 23, 25, 27.5] + stride(from: 30.0, through: 51, by: 1)
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: unlocated.map(time) + [a, b, c].map(\.time))
    #expect(pieces.count == 2)
    #expect(pieces.map(day) == ["day1", "day3"])
    #expect(pieces.map(\.id) == [lines[0].id + ":day1", lines[0].id + ":day3"])
    #expect(pieces[0].waypoints == [a, b] && pieces[0].start == a.time)
    // The second piece still starts where the line arrived; only its day and start move.
    #expect(pieces[1].waypoints == [b, c] && pieces[1].start == time(51) && pieces[1].end == c.time)
    #expect(pieces[1].parts.first?.first == b.coordinate)
    #expect(!pieces.contains { days[1].contains($0.start) })
    // Without the photo-free stretch the second flight leaves from the stopover photo, on day 2.
    let early = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: [])
    #expect(early.map(day) == ["day1", "day2"])
  }

  /// The same stopover with two located photos at it, about 11 m apart, seven hours across midnight:
  /// the stay is drawn on neither day, and the second flight is still day 3's.
  @Test func aStopoverWithTwoLocatedPhotosIsCutOnBothSidesOfTheStay() throws {
    let a = try point(20, 0, 100), b1 = try point(43, 0, 55), b2 = try point(50, 0.0001, 55), c = try point(58, 0, 10)
    let lines = RecallConnectorBuilder.connectors(points: [a, b1, b2, c], covered: [])
    #expect(lines.count == 1 && lines[0].kind == .flight && lines[0].waypoints == [a, b1, b2, c])
    let unlocated = [21, 23, 25, 27.5] + stride(from: 30.0, through: 51, by: 1)
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: unlocated.map(time) + [a, b1, b2, c].map(\.time))
    #expect(pieces.map(day) == ["day1", "day3"])
    #expect(pieces[0].waypoints == [a, b1] && pieces[0].start == a.time)
    #expect(pieces[1].waypoints == [b2, c] && pieces[1].start == time(51) && pieces[1].end == c.time)
    #expect(!pieces.contains { days[1].contains($0.start) })
  }

  /// Two short flights the owner saved, `kilometres` long each, with a night at the airport between
  /// them photographed in the morning only without positions.
  @Test(arguments: [(200.0, false), (80.0, true)]) func savedShortFlightsAroundANightAreCutAtTheStopover(kilometres: Double, needsSaved: Bool) throws {
    let degrees = kilometres / 111.32
    let a = try point(18, 0, 100), b = try point(19, 0, 100 - degrees), c = try point(34, 0, 100 - 2 * degrees)
    let flights = [DateInterval(start: a.time, end: b.time), DateInterval(start: b.time, end: c.time)]
    let lines = RecallConnectorBuilder.connectors(points: [a, b, c], flights: flights, covered: [])
    #expect(lines.count == 1 && lines[0].kind == .flight && lines[0].waypoints.count == 3)
    let times = [a.time, b.time, time(31), time(32), c.time]
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: times, flights: flights)
    #expect(pieces.map(day) == ["day1", "day2"])
    #expect(pieces[0].waypoints == [a, b] && pieces[1].waypoints == [b, c] && pieces[1].start == time(32))
    // Under the shortest flight read for its length alone, only the saved flights tell it was one.
    let unsaved = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: times)
    #expect(unsaved.map(day) == (needsSaved ? ["day1"] : ["day1", "day2"]))
  }

  /// A walk in the evening, a night at the hotel, and a walk the next morning from a photo `apart`
  /// metres from the last one of the evening.
  private func overnight(apart meters: Double) throws -> (evening: [RecallConnectorBuilder.Point], morning: [RecallConnectorBuilder.Point]) {
    let step = 0.0027, east = meters / 111_320
    let evening = try (0..<5).map { try point(18 + Double($0) * 0.5, 41.0 + Double($0) * step, -30.0) }
    let hotel = evening[evening.count - 1].coordinate
    let morning = try [point(32, hotel.latitude, hotel.longitude + east)]
      + (1..<4).map { try point(32 + Double($0) * 0.5, hotel.latitude - Double($0) * step, hotel.longitude + east) }
    return (evening, morning)
  }

  @Test(arguments: [20.0, 30.0]) func aWalkTheMorningAfterIsDrawnOnlyOnItsOwnDay(apart meters: Double) throws {
    let (evening, morning) = try overnight(apart: meters)
    let lines = RecallConnectorBuilder.connectors(points: evening + morning, covered: [])
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: (evening + morning).map(\.time))
    let first = pieces.filter { days[0].contains($0.start) }, second = pieces.filter { days[1].contains($0.start) }
    #expect(first.count + second.count == pieces.count)
    // The evening's walk is day 1's, and no morning step is drawn on it.
    #expect(Set(first.flatMap(\.waypoints).map(\.time)).isSuperset(of: evening.map(\.time)))
    #expect(!first.flatMap(\.waypoints).contains { $0.time > morning[0].time })
    // The morning's walk is day 2's, and nothing of the evening is.
    #expect(Set(second.flatMap(\.waypoints).map(\.time)) == Set(morning.map(\.time)))
    #expect(second.allSatisfy { $0.kind == .photoOrder })
  }

  @Test func aFlightWithCabinPhotosAcrossMidnightIsOnePiece() throws {
    // A photo at the gate at 22:00, then one from the cabin every 20 minutes until 04:20.
    let gate = try point(22, 0, 100)
    let cabin = try (1...19).map { try point(22 + Double($0) / 3, 0, 100 - Double($0) * 2.6) }
    let lines = RecallConnectorBuilder.connectors(points: [gate] + cabin, covered: [])
    #expect(lines.count == 1 && lines[0].kind == .flight)
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: ([gate] + cabin).map(\.time))
    #expect(pieces.count == 1)
    #expect(pieces[0].id == lines[0].id + ":day1" && pieces[0].start == gate.time && pieces[0].end == cabin[cabin.count - 1].time)
    #expect(pieces[0].parts == lines[0].parts && pieces[0].waypoints == lines[0].waypoints)
    // Looking back by time from after midnight, the flight drawn so far is still day 1's piece.
    let reached = try #require(pieces[0].reached(by: time(25)))
    #expect(reached.start == gate.time && reached.id.hasPrefix(pieces[0].id) && reached.waypoints.count == 10)
  }

  @Test func aWalkAcrossMidnightIsCutAtItsFirstPhotoOfTheNewDayWithNothingLeftOut() throws {
    let walk = try (0..<6).map { try point(23.5 + Double($0) / 6, 41.0 + Double($0) * 0.0027, -30.0) }
    let lines = RecallConnectorBuilder.connectors(points: walk, covered: [])
    #expect(lines.count == 1)
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: walk.map(\.time))
    #expect(pieces.map(day) == ["day1", "day2"])
    // The step that crosses midnight is the evening's; the next day starts at its first photo.
    #expect(pieces[0].waypoints == Array(walk[0...3]) && pieces[1].waypoints == Array(walk[3...]))
  }

  @Test func aDayMapKeepsOnlyThePiecesThatLeftOnIt() throws {
    let (evening, morning) = try overnight(apart: 20)
    let lines = RecallConnectorBuilder.connectors(points: evening + morning, covered: [])
    // Today the evening walk and the morning one are one line across the night.
    #expect(lines.count == 1)
    let pieces = RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: [])
    let dayOne = RecallMapDayScope(days: days, included: ["day1"])
    let shown = pieces.filter { dayOne.contains($0.start) }
    #expect(shown.count == 1 && shown[0].end == evening[evening.count - 1].time)
    #expect(pieces.filter { RecallMapDayScope(days: days, included: ["day2"]).contains($0.start) }.flatMap(\.waypoints) == morning)
  }
}
