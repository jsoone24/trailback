import Foundation
import Testing

@testable import JourneyCore

struct OpenStreetMapAreasTests {
  private func hop(_ a: (Double, Double), _ b: (Double, Double), minutes: Double) throws -> OpenStreetMapAreas.Hop {
    .init(from: try GeoCoordinate(latitude: a.0, longitude: a.1), to: try GeoCoordinate(latitude: b.0, longitude: b.1), seconds: minutes * 60)
  }

  @Test func shortHopsGetStreetsAndFastLongerHopsGetRailAndMainRoads() throws {
    let walk = try hop((10.0, 20.0), (10.0077, 19.9983), minutes: 15)
    let train = try hop((10.0, 20.0), (10.403, 20.383), minutes: 63)
    let flight = try hop((-30.0, 60.0), (60.0, -150.0), minutes: 800)
    let areas = OpenStreetMapAreas.areas(for: [walk, train, flight]) { _, _, _ in false }
    // The walk's box, and the train's band of every street along its line.
    let streets = areas.filter(\.allStreets)
    #expect(streets.contains { $0.box.contains(walk.from) && $0.box.contains(walk.to) })
    #expect(streets.contains { $0.box.contains(train.from) } && streets.contains { $0.box.contains(train.to) })
    for step in 0...20 {
      let along = try #require(GeoMath.interpolate(train.from, train.to, fraction: Double(step) / 20))
      #expect(streets.contains { $0.box.contains(along) })
    }
    let main = try #require(areas.first { !$0.allStreets })
    #expect(main.box.contains(train.from) && main.box.contains(train.to))
    // A flight, or anything already covered, asks for nothing.
    #expect(OpenStreetMapAreas.areas(for: [flight]) { _, _, _ in false }.isEmpty)
    #expect(OpenStreetMapAreas.areas(for: [walk, train]) { _, _, _ in true }.isEmpty)
  }

  @Test func aDayLongHighwayDriveGetsItsRoadsAllTheWay() throws {
    // About 400 km in four and a half hours: a highway drive between two photos, not a flight.
    let drive = try hop((10.0, 20.0), (13.6, 20.0), minutes: 270)
    let main = OpenStreetMapAreas.areas(for: [drive]) { _, _, _ in false }.filter { !$0.allStreets }
    #expect(GeoMath.distance(drive.from, drive.to) > 300_000)
    for step in 0...40 {
      let along = try #require(GeoMath.interpolate(drive.from, drive.to, fraction: Double(step) / 40))
      #expect(main.contains { $0.box.contains(along) })
    }
  }

  @Test func aLongJumpFasterThanAHighwayGetsNoRoadsAndAVeryLongDriveStillDoes() throws {
    // About 1,000 km in three hours is a flight; the same in eleven hours is a long day's drive.
    let flight = try hop((10.0, 20.0), (18.0, 23.0), minutes: 180)
    #expect(OpenStreetMapAreas.areas(for: [flight]) { _, _, _ in false }.isEmpty)
    let drive = try hop((10.0, 20.0), (18.0, 23.0), minutes: 660)
    let main = OpenStreetMapAreas.areas(for: [drive]) { _, _, _ in false }.filter { !$0.allStreets }
    let middle = try #require(GeoMath.interpolate(drive.from, drive.to, fraction: 0.5))
    #expect(main.contains { $0.box.contains(middle) })
  }

  @Test func overlappingBoxesJoinButFarApartPlacesStaySeparate() throws {
    let a = try hop((10.0, 20.0), (10.01, 20.01), minutes: 20), b = try hop((10.01, 20.01), (10.015, 20.02), minutes: 20)
    let far = try hop((14.0, 26.0), (14.01, 26.01), minutes: 20)
    let streets = OpenStreetMapAreas.areas(for: [a, b, far]) { _, _, _ in false }.filter(\.allStreets)
    #expect(streets.count == 2)
  }

  @Test func aHopTooLongForOneAreaIsAskedForInAChain() throws {
    // 93 km mostly north: one box would be more than 0.8 degrees tall, more than one area may be.
    let drive = try hop((10.0, 20.0), (10.80, 20.25), minutes: 50)
    let main = OpenStreetMapAreas.areas(for: [drive]) { _, _, _ in false }.filter { !$0.allStreets }
    #expect(main.count == 2)
    #expect(main.allSatisfy { $0.box.height <= OpenStreetMapAreas.largestMainRoadDegrees && $0.box.width <= OpenStreetMapAreas.largestMainRoadDegrees })
    #expect(main.contains { $0.box.contains(drive.from) } && main.contains { $0.box.contains(drive.to) })
    // The chain leaves no gap along the hop.
    for step in 0...20 {
      let along = try #require(GeoMath.interpolate(drive.from, drive.to, fraction: Double(step) / 20))
      #expect(main.contains { $0.box.contains(along) })
    }
    // A coach covering the same ground at ferry pace is asked for in the same chain.
    let coach = try hop((10.0, 20.0), (10.80, 20.25), minutes: 150)
    #expect(OpenStreetMapAreas.areas(for: [coach]) { _, _, _ in false }.filter { !$0.allStreets }.map(\.box) == main.map(\.box))
  }

  @Test func aLongHopIsAskedForWideEnoughForTheRoadToStrayFromTheLine() throws {
    // 55 km due east: the road between the towns may bend kilometres off the straight line.
    let drive = try hop((10.0, 20.0), (10.0, 20.50), minutes: 40)
    let main = try #require(OpenStreetMapAreas.areas(for: [drive]) { _, _, _ in false }.first { !$0.allStreets })
    let off = try GeoCoordinate(latitude: 10.0 + 12_000 / 111_320, longitude: 20.25)
    #expect(main.box.contains(off))
    // A thin area answered before holds both ends but not the margin: it does not count as covering the hop.
    let thin = OpenStreetMapAreas.Box(drive.from, drive.to, padMeters: 1_500)
    let again = OpenStreetMapAreas.areas(for: [drive]) { from, to, _ in thin.contains(from) && thin.contains(to) }
    #expect(again.contains { !$0.allStreets })
    #expect(OpenStreetMapAreas.areas(for: [drive]) { from, to, _ in main.box.contains(from) && main.box.contains(to) }.isEmpty)
    // A short hop keeps a narrow margin.
    #expect(OpenStreetMapAreas.mainRoadMargin(3_000, latitude: 10) == 1_500)
    // 180 km due east far north: the chain still fits, every piece of it asked for.
    let north = try hop((68.0, 40.0), (68.0, 44.35), minutes: 150)
    let chain = OpenStreetMapAreas.areas(for: [north]) { _, _, _ in false }.filter { !$0.allStreets }
    #expect(!chain.isEmpty && chain.allSatisfy { $0.box.width <= OpenStreetMapAreas.largestMainRoadDegrees })
    for step in 0...20 {
      let along = try #require(GeoMath.interpolate(north.from, north.to, fraction: Double(step) / 20))
      #expect(chain.contains { $0.box.contains(along) })
    }
  }

  @Test func onlyAnUnreachableServerStopsTheRemainingAreas() {
    #expect(OpenStreetMapAreas.isUnreachable(URLError(.notConnectedToInternet)))
    #expect(OpenStreetMapAreas.isUnreachable(URLError(.cannotFindHost)))
    #expect(!OpenStreetMapAreas.isUnreachable(URLError(.timedOut)))
    #expect(!OpenStreetMapAreas.isUnreachable(LibraryError.temporal("busy")))
  }

  @Test func theFirmPositionsEitherSideOfAKeptFixAreOneHop() throws {
    // Along a diagonal, so the 91 km drive fits in one area.
    func photo(_ number: Int, _ seconds: Double, _ along: Double) -> TrackObservation {
      let id = UUID(uuidString: String(format: "00000000-0000-4000-9000-%012d", number))!
      let degrees = along / 2.squareRoot() / 111_195
      return TrackObservation(sourceID: UUID(), segmentID: "photo:fixture:camera", timestamp: Date(timeIntervalSince1970: 1_800_000_000 + seconds),
        coordinate: try! GeoCoordinate(latitude: 0.0003 + degrees, longitude: degrees), accuracyMeters: 10, origin: .photoGPS,
        sourcePath: "photos/\(id.uuidString)/embeddedGPS", id: id)
    }
    // An hour on one kept fix while the car drove 91 km: the hop out of it is impossible and asks for
    // nothing; the hop from the position before it to the next firm one is a drive.
    let points = [photo(0, 0, 0), photo(1, 3_540, 460), photo(2, 3_541, 462), photo(3, 4_255, 91_500), photo(4, 4_282, 92_400), photo(5, 4_300, 93_000)]
    let hops = LibrarySession.firmHopsAcrossWeakPositions(points, owners: [], parameters: .init())
    #expect(hops.count == 1)
    let hop = try #require(hops.first)
    #expect(hop.from == points[0].coordinate && hop.to == points[3].coordinate && hop.seconds == 4_255)
    let areas = OpenStreetMapAreas.areas(for: hops) { _, _, _ in false }.filter { !$0.allStreets }
    #expect(areas.contains { $0.box.contains(points[0].coordinate) } && areas.contains { $0.box.contains(points[3].coordinate) })
    // A trusted position is not left out.
    #expect(LibrarySession.firmHopsAcrossWeakPositions(points, owners: [points[1].id, points[2].id], parameters: .init()).isEmpty)
  }

  @Test func theQueryAsksOnlyForWaysInsideTheRectangle() throws {
    let area = OpenStreetMapAreas.Area(box: .init(south: 9.9, west: 19.9, north: 10.05, east: 20.1), allStreets: false)
    let query = OpenStreetMapAreas.query(area)
    #expect(query.contains("9.90000,19.90000,10.05000,20.10000"))
    #expect(query.contains("railway") && query.contains("motorway") && !query.contains("residential"))
    let streets = OpenStreetMapAreas.query(.init(box: area.box, allStreets: true))
    #expect(streets.contains("way[\"highway\"](9.90000"))
  }

  @Test func ferriesComeWithTheRoadsAndAFailedQueryIsNeverAnEmptyArea() throws {
    let area = OpenStreetMapAreas.Area(box: .init(south: 9.9, west: 19.9, north: 10.05, east: 20.1), allStreets: false)
    #expect(OpenStreetMapAreas.query(area).contains("way[\"route\"=\"ferry\"]"))
    #expect(OpenStreetMapAreas.query(.init(box: area.box, allStreets: true)).contains("way[\"route\"=\"ferry\"]"))
    // A document that only reports the query running out of time asks for the area in quarters.
    let timedOut = Data("<?xml version='1.0'?><osm><remark> runtime error: Query timed out in \"query\" at line 1 after 120 seconds. </remark></osm>".utf8)
    #expect(!OpenStreetMapAreas.hasWays(timedOut))
    #expect(throws: OpenStreetMapAreas.TooLarge.self) { try OpenStreetMapAreas.check(timedOut) }
    #expect(throws: OpenStreetMapAreas.Busy.self) { try OpenStreetMapAreas.check(Data("<osm><remark>runtime error: rate_limited</remark></osm>".utf8)) }
    #expect(throws: Never.self) { try OpenStreetMapAreas.check(Data("<osm><way id='1'/></osm>".utf8)) }
    let quarters = try #require(OpenStreetMapAreas.quarters(area.box))
    #expect(quarters.count == 4 && quarters.allSatisfy { abs($0.height - area.box.height / 2) < 1e-9 && abs($0.width - area.box.width / 2) < 1e-9 })
    #expect(OpenStreetMapAreas.quarters(.init(south: 0, west: 0, north: 0.01, east: 0.01)) == nil)
  }
}
