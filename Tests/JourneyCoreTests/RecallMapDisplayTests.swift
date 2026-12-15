import Foundation
import Testing

@testable import JourneyCore

struct RecallMapDisplayTests {
  /// The marks of one plain line, as arrows.
  private func directions(
    _ id: String, _ geometry: [GeoCoordinate], center: GeoCoordinate, latitudeSpan: Double, longitudeSpan: Double,
    width: Double, height: Double, phase: Double = 0.5,
    minimumPoints: Double = RecallRouteDirection.arrowheadMinimumPoints
  ) throws -> [RecallRouteDirection] {
    try RecallRouteDirection.marks(
      id: id, parts: [.init(geometry: geometry)], center: center, latitudeSpan: latitudeSpan,
      longitudeSpan: longitudeSpan, width: width, height: height, phase: phase, minimumPoints: minimumPoints
    ).map(\.direction)
  }
  @Test func directionFollowsForwardGeometryIncludingDatelineAndNeverInventsAPath() throws {
    let origin = try GeoCoordinate(latitude: 0, longitude: 0)
    let east = try GeoCoordinate(latitude: 0, longitude: 0.01)
    let forward = try directions(
      "east", [origin, east], center: origin, latitudeSpan: 0.02, longitudeSpan: 0.03, width: 640, height: 300)
    let reverse = try directions(
      "west", [east, origin], center: origin, latitudeSpan: 0.02, longitudeSpan: 0.03, width: 640, height: 300)
    #expect(!forward.isEmpty && forward.allSatisfy { abs($0.heading - 90) < 0.01 })
    #expect(reverse.allSatisfy { abs($0.heading + 90) < 0.01 })
    #expect(forward.allSatisfy { $0.chevron.count == 4 && $0.chevron[1] == $0.coordinate })
    #expect(
      try directions("empty", [], center: origin, latitudeSpan: 1, longitudeSpan: 1, width: 400, height: 300).isEmpty)
    let a = try GeoCoordinate(latitude: 10, longitude: 179.9)
    let b = try GeoCoordinate(latitude: 10, longitude: -179.9)
    let wrapped = try directions("dateline", [a, b], center: a, latitudeSpan: 1, longitudeSpan: 1, width: 640, height: 300)
    #expect(!wrapped.isEmpty && wrapped.allSatisfy { (80...100).contains($0.heading) })
  }
  @Test func arrowsKeepAReadableSizeOnShortEdgesAndNeverReachPastTheLine() throws {
    // 300 points tall over 0.02° of latitude: about 7.4 m to a point.
    let metersPerPoint = 0.02 * .pi / 180 * 6_371_008.8 / 300
    let origin = try GeoCoordinate(latitude: 0, longitude: 0)
    func markers(_ geometry: [GeoCoordinate]) throws -> [RecallRouteDirection] {
      try directions("short", geometry, center: origin, latitudeSpan: 0.02, longitudeSpan: 0.03, width: 640, height: 300)
    }
    func wingPoints(_ arrow: RecallRouteDirection) -> [Double] {
      [arrow.chevron[0], arrow.chevron[2]].map { GeoMath.distance($0, arrow.coordinate) / metersPerPoint }
    }
    // An eastward line of 400 edges, each well under a point: every arrow keeps its full size and
    // points east, rather than shrinking with the edge it sits on.
    let east = try (0...400).map { try GeoCoordinate(latitude: 0, longitude: Double($0) * 0.00004) }
    let fine = try markers(east)
    #expect(!fine.isEmpty)
    for arrow in fine {
      #expect(wingPoints(arrow).allSatisfy { abs($0 - RecallRouteDirection.wingPoints) < 0.1 })
      #expect(abs(arrow.heading - 90) < 0.01)
      #expect(arrow.chevron[3].longitude < arrow.coordinate.longitude)
    }
    // A line a few arrows long: one full-size arrow whose wings stop inside the line and whose
    // point sits near the middle, away from the stops drawn at the line's end.
    let reach = RecallRouteDirection.reachPoints * metersPerPoint
    let end = try GeoCoordinate(latitude: 0, longitude: reach * 3.5 / 111_195)
    let short = try markers([origin, end])
    #expect(short.count == 1)
    if let arrow = short.first {
      #expect(wingPoints(arrow).allSatisfy { abs($0 - RecallRouteDirection.wingPoints) < 0.1 })
      #expect(arrow.chevron.allSatisfy { $0.longitude >= -1e-7 && $0.longitude <= end.longitude + 1e-7 })
      #expect(abs(arrow.coordinate.longitude - end.longitude / 2) < end.longitude * 0.05)
    }
    // A line shorter than that gets no arrowhead, which would cover most of it; asked for with no
    // minimum, it still gets its place and heading there.
    let near = try GeoCoordinate(latitude: 0, longitude: reach * 1.2 / 111_195)
    #expect(try markers([origin, near]).isEmpty)
    let tiny = try GeoCoordinate(latitude: 0, longitude: reach * 0.8 / 111_195)
    let icon = try directions(
      "icon", [origin, tiny], center: origin, latitudeSpan: 0.02, longitudeSpan: 0.03, width: 640, height: 300,
      minimumPoints: 0)
    #expect(icon.count == 1 && icon.allSatisfy { abs($0.heading - 90) < 0.01 })
    #expect(icon.allSatisfy { $0.coordinate.longitude > 0 && $0.coordinate.longitude <= tiny.longitude + 1e-9 })
  }
  @Test func arrowsFollowTheLineAtTheirPointAroundATurn() throws {
    // About 7.4 m to a point, as above; the region is wide enough to hold every arrow.
    let metersPerPoint = 0.02 * .pi / 180 * 6_371_008.8 / 300
    let degreesPerPoint = metersPerPoint / 111_195
    let center = try GeoCoordinate(latitude: 0, longitude: 0)
    func markers(_ geometry: [GeoCoordinate], phase: Double = 0.5) throws -> [RecallRouteDirection] {
      try directions("turn", geometry, center: center, latitudeSpan: 0.02, longitudeSpan: 0.4, width: 640, height: 300, phase: phase)
    }
    // Out 296 points east, then back west along the same street a third of a point to the north,
    // 1,600 points in all: marks 90 points apart from 30 points in, the fourth 4 points past the turn.
    let lift = degreesPerPoint / 3
    let out = try (0...296).map { try GeoCoordinate(latitude: 0, longitude: Double($0) * degreesPerPoint) }
    let back = try (0...1_304).map {
      try GeoCoordinate(latitude: lift, longitude: Double(296 - $0) * degreesPerPoint)
    }
    let arrows = try markers(out + back, phase: 1.0 / 3.0)
    #expect(arrows.count == 18)
    let returning = arrows.filter { $0.coordinate.latitude > lift / 2 }
    #expect(returning.count == 15)
    // Every arrow on the way back points west, the one just past the turn too.
    #expect(returning.allSatisfy { abs($0.heading + 90) < 10 })
    #expect(arrows.filter { $0.coordinate.latitude < lift / 2 }.allSatisfy { abs($0.heading - 90) < 10 })
    // A line that zigzags a quarter point either side while running east keeps pointing east.
    let zigzag = try (0...800).map {
      try GeoCoordinate(
        latitude: ($0 % 2 == 0 ? 0.25 : -0.25) * degreesPerPoint, longitude: Double($0) * 2 * degreesPerPoint)
    }
    let east = try markers(zigzag)
    #expect(!east.isEmpty && east.allSatisfy { abs($0.heading - 90) < 5 })
  }
  @Test func marksAreEvenlySpacedOnScreenAndOnlyInsideTheRegion() throws {
    // A 100 km line eastward, the map zoomed into its first kilometre: marks every 90 points of the
    // part in the region, none beyond it, each named by its place along the whole line.
    let start = try GeoCoordinate(latitude: 0, longitude: 0)
    let geometry = try [start, GeoCoordinate(latitude: 0, longitude: 0.9), GeoCoordinate(latitude: 0, longitude: 0.91)]
    let near = try directions(
      "long", geometry, center: try GeoCoordinate(latitude: 0, longitude: 0.005),
      latitudeSpan: 0.01, longitudeSpan: 0.01, width: 640, height: 400)
    let metersPerPoint = 0.01 * .pi / 180 * 6_371_008.8 / 400
    #expect(near.count >= 4 && near.allSatisfy { abs($0.heading - 90) < 0.01 })
    #expect(near.allSatisfy { abs($0.coordinate.longitude - 0.005) <= 0.006 })
    for (a, b) in zip(near, near.dropFirst()) {
      #expect(abs(GeoMath.distance(a.coordinate, b.coordinate) / metersPerPoint - 90) < 0.5)
    }
    #expect(near.first?.id == "long:0")
    // A line wholly off screen has none.
    let away = try directions(
      "long", geometry, center: try GeoCoordinate(latitude: 1, longitude: 0.005),
      latitudeSpan: 0.01, longitudeSpan: 0.01, width: 640, height: 400)
    #expect(away.isEmpty)
    // Further along the same line at the same zoom, a mark seen from both places is the same mark.
    let further = try directions(
      "long", geometry, center: try GeoCoordinate(latitude: 0, longitude: 0.009),
      latitudeSpan: 0.01, longitudeSpan: 0.01, width: 640, height: 400)
    let shared = Set(near.map(\.id)).intersection(further.map(\.id))
    #expect(shared.count >= 2)
    for id in shared { #expect(near.first { $0.id == id } == further.first { $0.id == id }) }
    // A 3,000 km straight connection seen up close costs only the marks in the region.
    let far = try [start, GeoCoordinate(latitude: 0, longitude: 27)]
    let close = try directions(
      "far", far, center: try GeoCoordinate(latitude: 0, longitude: 13.5),
      latitudeSpan: 0.001, longitudeSpan: 0.001, width: 640, height: 400)
    #expect(!close.isEmpty && close.count < 20)
  }
  @Test func theSpacingRunsOnAcrossARunsPartsAndEachMarkKeepsItsPartsMode() throws {
    // 7.4 m to a point: two parts of 100 points, a jump of 50 points between them that is not counted.
    let degreesPerPoint = 0.02 * .pi / 180 * 6_371_008.8 / 300 / 111_195
    let walk = try [GeoCoordinate(latitude: 0, longitude: 0), GeoCoordinate(latitude: 0, longitude: 100 * degreesPerPoint)]
    let ride = try [GeoCoordinate(latitude: 0, longitude: 150 * degreesPerPoint), GeoCoordinate(latitude: 0, longitude: 250 * degreesPerPoint)]
    let marks = try RecallRouteDirection.marks(
      id: "run", parts: [.init(geometry: walk, mode: .walking), .init(geometry: ride, mode: .road)],
      center: try GeoCoordinate(latitude: 0, longitude: 0), latitudeSpan: 0.02, longitudeSpan: 0.1, width: 640, height: 300)
    // At 45 and 135 points along the run: 45 into the walk, then 35 into the ride.
    #expect(marks.map(\.index) == [0, 1] && marks.map(\.mode) == [.walking, .road])
    #expect(abs(marks[1].direction.coordinate.longitude - 185 * degreesPerPoint) < degreesPerPoint)
    #expect(marks[0].look() == .chevron && marks[1].look() == .icon(.road))
    // A part of unknown mode keeps arrows, a "미확인" part faint arrows, whatever the place.
    let unknown = RecallRouteDirection.Mark(direction: marks[1].direction, index: 1, mode: nil, faint: false)
    let faint = RecallRouteDirection.Mark(direction: marks[1].direction, index: 1, mode: .walking, faint: true)
    #expect(unknown.look() == .chevron && faint.look() == .faint)
  }
  @Test func scopedDaysExcludeUnselectedDatesButRetainOverlappingMultiDayRoutes() throws {
    let trip = TravelTrip(
      id: UUID(), title: "Generated days", start: TripTests.start,
      end: TripTests.start.addingTimeInterval(3 * 86400 - 1), timeZoneID: "UTC", photoIDs: [],
      evidenceSourceIDs: [])
    let days = try TripRecallDay.days(for: trip)
    let scope = RecallMapDayScope(days: days, included: [days[1].id])
    #expect(!scope.contains(days[0].interval.start) && scope.contains(days[1].interval.start))
    #expect(!scope.contains(days[1].interval.end))
    #expect(scope.overlaps(start: days[0].interval.start, end: days[2].interval.end))
    let midnight = days[1].interval.start
    let gap = RecallMapSnapshot(layers: [], gapCount: 0, unknownPartCount: 2, multiDayRouteCount: 1, warnings: [],
      unknownSpans: [
        .init(start: midnight.addingTimeInterval(-60), end: midnight.addingTimeInterval(60), count: 1),
        .init(start: midnight, end: midnight, count: 1),
      ])
    #expect(gap.unknownCount(in: scope) == 2)
    #expect(gap.unknownCount(in: .init(days: days, included: [days[0].id])) == 1)
    #expect(gap.unknownCount(in: .init(days: days, included: [days[0].id, days[1].id])) == 2)
    #expect(gap.unknownCount(in: .init(days: days, included: [days[2].id])) == 0)
    #expect(!scope.overlaps(start: midnight.addingTimeInterval(60), end: midnight))
    #expect(!RecallMapDayScope(days: days, included: []).contains(days[1].interval.start))
  }
  @Test func namedMapGroupsRetainVisitsDaysAndNeverNameUnreviewedNearbyPhotos() throws {
    let point = try GeoCoordinate(latitude: 0, longitude: 0)
    let anchor = try ManualPhotoAnchor(
      placeName: "Generated landmark", coordinate: point, radiusMeters: 20,
      reason: "Generated human association", originalSHA256: nil)
    func photo(_ seconds: Double, _ named: Bool) -> TripPhotoMoment {
      .init(
        photoID: UUID(), time: TripTests.start.addingTimeInterval(seconds), coordinate: point,
        locationBasis: named ? .humanAnchor : .embedded, clockRevisionID: nil,
        locationRevisionID: nil, manualAnchor: named ? anchor : nil)
    }
    let photos = [photo(0, true), photo(60, true), photo(120, false), photo(86400, true)]
    let groups = try RecallMapPlaceGroup.groups(photos: photos, timeZoneID: "UTC", contexts: [])
    #expect(groups.count == 2 && groups.map { $0.photoGroup.photos.count } == [2, 1])
    #expect(groups.allSatisfy { $0.title == "Generated landmark" })
    #expect(!groups.flatMap { $0.photoGroup.photos }.contains { $0.id == photos[2].id })
    let pins = RecallMapPlacePin.groupVisits(groups)
    #expect(pins.count == 1)
    #expect(pins.first?.visits.map { $0.photoGroup.photos.map(\.id) } == [[photos[0].id, photos[1].id], [photos[3].id]])
  }

  @Test func equallyNamedPlacesAtDifferentCoordinatesStaySeparate() throws {
    func photo(latitude: Double, seconds: Double) throws -> TripPhotoMoment {
      let point = try GeoCoordinate(latitude: latitude, longitude: 0)
      let anchor = try ManualPhotoAnchor(placeName: "Generated station", coordinate: point, radiusMeters: 20,
        reason: "Generated human association", originalSHA256: nil)
      return .init(photoID: UUID(), time: TripTests.start.addingTimeInterval(seconds), coordinate: point,
        locationBasis: .humanAnchor, clockRevisionID: nil, locationRevisionID: nil, manualAnchor: anchor)
    }
    let photos = [try photo(latitude: 0, seconds: 0), try photo(latitude: 1, seconds: 86_400)]
    let visits = try RecallMapPlaceGroup.groups(photos: photos, timeZoneID: "UTC", contexts: [])
    let pins = RecallMapPlacePin.groupVisits(visits)
    #expect(pins.count == 2)
    #expect(pins.map(\.photoCount) == [1, 1])
    #expect(Set(pins.map(\.id)).count == 2)
  }

  @Test func reviewedRevisitsKeepTheirOwnEvidenceAndProviderCluesStayOffMap() throws {
    let point = try GeoCoordinate(latitude: 0, longitude: 0)
    func context(_ offset: Double, _ basis: RecallPhotoEpisodeContext.Basis, reason: String? = nil) -> RecallPhotoEpisodeContext {
      let start = TripTests.start.addingTimeInterval(offset)
      return .init(id: UUID(), sourceID: UUID(), reviewID: basis.isReviewed ? UUID() : nil,
        basis: basis, title: "Generated market", start: start, end: start.addingTimeInterval(600),
        coordinate: point, radiusMeters: 50, mode: .unknown, sourcePath: "synthetic/\(offset)", reviewReason: reason)
    }
    let breakfast = context(0, .reviewedVisit, reason: "Breakfast receipt")
    let lunch = context(86_400, .reviewedVisit, reason: "Met a friend for lunch")
    let provider = context(172_800, .timelineVisit)
    let photos = [breakfast, lunch, provider].map { context in
      TripPhotoMoment(photoID: UUID(), time: context.start.addingTimeInterval(60), coordinate: nil,
        locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil)
    }
    let contexts = [provider, lunch, breakfast]
    let timeline = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC", contexts: contexts)
    let pins = try RecallMapPlacePin.groupVisits(
      RecallMapPlaceGroup.groups(photos: photos, timeZoneID: "UTC", contexts: contexts))
    let pin = try #require(pins.first)
    #expect(pins.count == 1 && pin.visits.count == 2)
    #expect(pin.visits.map(\.context) == [breakfast, lunch])
    #expect(pin.visits.map(\.context) == timeline.prefix(2).map(\.context))
    #expect(pin.visits.map { $0.photoGroup.photos.map(\.id) } == [[photos[0].id], [photos[1].id]])
    #expect(pin.visits.flatMap(\.photoGroup.photos).allSatisfy { $0.coordinate == nil })
    #expect(timeline.last?.context == provider)
  }

  @Test func namedMapGroupsMatchTimelineAcrossLocalMidnightAndZoneChanges() throws {
    let airport = try GeoCoordinate(latitude: 10.77, longitude: 20.87)
    let nearAirport = try GeoCoordinate(latitude: 10.7701, longitude: 20.87)
    let anchor = try ManualPhotoAnchor(
      placeName: "Generated airport", coordinate: airport, radiusMeters: 20,
      reason: "Generated human association", originalSHA256: nil)
    let localMidnight = Date(timeIntervalSince1970: 15 * 3600)
    let transition = TripTimeZoneTransition(
      time: localMidnight.addingTimeInterval(600), fromTimeZoneID: "America/New_York",
      toTimeZoneID: "America/Chicago", observationIDs: [UUID()], method: "Generated")
    let day = TripRecallDay(
      id: "local", number: 1,
      interval: .init(start: localMidnight.addingTimeInterval(-1800), duration: 3600),
      localTimeZoneID: "America/New_York", transitions: [transition])
    func photo(_ offset: Double) -> TripPhotoMoment {
      .init(
        photoID: UUID(), time: localMidnight.addingTimeInterval(offset),
        coordinate: nearAirport, locationBasis: .humanAnchor, clockRevisionID: nil,
        locationRevisionID: nil, manualAnchor: anchor)
    }
    let photos = [photo(-60), photo(60), photo(600)]
    let timeline = try RecallPhotoEpisodes.groups(photos, timeZoneID: "Etc/GMT-9", days: [day])
    let map = try RecallMapPlaceGroup.groups(photos: photos, timeZoneID: "Etc/GMT-9", contexts: [], days: [day])
    #expect(timeline.map { $0.photos.map(\.id) } == [[photos[0].id, photos[1].id], [photos[2].id]])
    #expect(map.map { $0.photoGroup.photos.map(\.id) } == timeline.map { $0.photos.map(\.id) })
    #expect(map.allSatisfy { $0.photoGroup.coordinate == airport })
    #expect(photos.allSatisfy { $0.coordinate == nearAirport })
  }
}
