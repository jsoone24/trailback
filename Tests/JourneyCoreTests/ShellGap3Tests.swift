import Foundation
import Testing
@testable import JourneyCore

struct ShellGap3Tests {
  private func moment(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> TripPhotoMoment {
    TripPhotoMoment(photoID: UUID(), time: Date(timeIntervalSince1970: 1_668_550_400 + minutes * 60),
      coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), locationBasis: .embedded,
      clockRevisionID: nil, locationRevisionID: nil)
  }
  private func route(_ startMinutes: Double, _ endMinutes: Double, _ parts: [JournalRoutePart]) -> JournalRouteSource {
    JournalRouteSource(kind: .road, proposalID: UUID(), reviewID: UUID(), analysisID: UUID(), title: "경로",
      start: Date(timeIntervalSince1970: 1_668_550_400 + startMinutes * 60), end: Date(timeIntervalSince1970: 1_668_550_400 + endMinutes * 60),
      parts: parts, sourceDigests: [:], observationIDs: [], attribution: "© OpenStreetMap contributors", licenseURL: nil, reason: "", notes: [])
  }

  @Test func theBookFigureDrawsTheAppLadderInTheAppsThreeLineStyles() throws {
    // A walk in one city, a flight, a long gap, and an evening the owner saved a route for.
    let walkStart = try moment(0, 10.0000, 20.0000), walkEnd = try moment(30, 10.0035, 20.0070)
    let landed = try moment(240, 15.0000, 30.0000), evening = try moment(600, 15.0088, 30.0129)
    let later = try moment(720, 15.0188, 30.0329)
    let saved = try route(630, 690, [JournalRoutePart(mode: "driving",
      geometry: [GeoCoordinate(latitude: 15.0088, longitude: 30.0129), GeoCoordinate(latitude: 15.0188, longitude: 30.0329)], state: .inferred, notes: [])])
    let lines = BookRouteFigure.lines(routes: [saved], photos: [walkStart, walkEnd, landed, evening, later])
    // The saved route is the owner's choice; the rest is joined automatically, without review.
    #expect(lines.map(\.stroke) == [.confirmed, .inferred, .inferred, .unknown])
    #expect(lines[1].points.first == walkStart.coordinate && lines[1].points.last == walkEnd.coordinate)
    // The flight is an arc away from the straight line between the two airports.
    let flight = lines[2].points
    #expect(flight.count > 10 && flight.first == walkEnd.coordinate && flight.last == landed.coordinate)
    let middle = flight[flight.count / 2]
    #expect(abs(middle.latitude - (walkEnd.coordinate!.latitude + landed.coordinate!.latitude) / 2) > 0.5)
    #expect(lines[3].points == [landed.coordinate!, evening.coordinate!])
    // The time the saved route covers is not joined again.
    #expect(!lines.contains { $0.stroke != .confirmed && $0.points.last == later.coordinate })
  }

  @Test func theBookUsesTheAppMapDashesAndKeepsUnknownStretchesStraight() throws {
    #expect(BookRouteFigure.Stroke.confirmed.dash.isEmpty)
    #expect(BookRouteFigure.Stroke.inferred.dash == [4, 4])
    #expect(BookRouteFigure.Stroke.unknown.dash == [1, 6])
    let a = try GeoCoordinate(latitude: 10.0, longitude: 20.0), b = try GeoCoordinate(latitude: 10.1, longitude: 20.1)
    let c = try GeoCoordinate(latitude: 15.0, longitude: 30.0)
    let unknownPart = route(0, 60, [JournalRoutePart(mode: "driving", geometry: [a, b, c], state: .unknown, notes: []),
      JournalRoutePart(mode: "driving", geometry: nil, state: .unknown, notes: [])])
    #expect(BookRouteFigure.lines(routes: [unknownPart], photos: []) == [.init(stroke: .unknown, points: [a, c])])
    // One photo, or photos at one spot, make no line at all.
    #expect(BookRouteFigure.lines(routes: [], photos: [try moment(0, 10.0, 20.0)]).isEmpty)
    #expect(BookRouteFigure.lines(routes: [], photos: [try moment(0, 10.0, 20.0), try moment(10, 10.0, 20.0)]).isEmpty)
    #expect(BookRouteFigure.needsOSMCredit(["© openstreetmap contributors · ODbL"]) && !BookRouteFigure.needsOSMCredit(["Apple 지도"]))
    #expect(BookRouteFigure.osmCredit == "© OpenStreetMap contributors, ODbL" && BookMapPlan.legend.map(\.title) == ["확인한 경로", "추정한 경로", "미확인 구간"])
  }

  private func revision(routeIDs: [UUID]?, routes: [JournalRouteSource], photos: [TripPhotoMoment]) -> JournalRevision {
    JournalRevision(id: UUID(), journalID: UUID(), title: "하루", narrative: "", photoIDs: photos.map(\.id), knowledgeIDs: [], visitIDs: [],
      routeIDs: routeIDs, sources: JournalSources(version: "v2", tripRevisionID: UUID(), tripTitle: "여행", photos: photos, knowledge: [], visits: [], routes: routes),
      sourceSignature: nil, aiReferences: nil, cells: nil, origin: .starter, createdAt: Date(), supersedesID: nil, restoredFromID: nil)
  }

  @Test func aBookDraftDrawsTheDaysReviewedRoutesAsConfirmed() throws {
    // A book draft links no routes explicitly; the day's reviewed route is still the owner's choice.
    let a = try moment(0, 10.0000, 20.0000), b = try moment(60, 10.0335, 20.0720)
    let saved = try route(5, 55, [JournalRoutePart(mode: "driving",
      geometry: [a.coordinate!, GeoCoordinate(latitude: 10.0135, longitude: 20.0420), b.coordinate!], state: .inferred, notes: [])])
    let draft = revision(routeIDs: nil, routes: [saved], photos: [a, b])
    #expect(BookRouteFigure.routes(of: draft).map(\.id) == [saved.id])
    let lines = BookRouteFigure.lines(routes: BookRouteFigure.routes(of: draft), photos: [a, b])
    #expect(lines.map(\.stroke) == [.confirmed])
    // A saved record that linked no routes keeps that choice.
    #expect(BookRouteFigure.routes(of: revision(routeIDs: [], routes: [saved], photos: [a, b])).isEmpty)
  }

  @Test func aRecordedTrackPrintsAsConfirmedAndMeetsThePhotosAroundIt() throws {
    // A track recorded from 10 to 50 minutes; photos at 0 and 60 minutes stand a few hundred metres off its ends.
    let a = try moment(0, 10.0000, 20.0000), b = try moment(60, 10.0500, 20.0724)
    let start = Date(timeIntervalSince1970: 1_668_550_400 + 600), end = Date(timeIntervalSince1970: 1_668_550_400 + 3000)
    let trace = BookRouteFigure.Recorded.Trace(start: start, end: end, geometry: [
      try GeoCoordinate(latitude: 10.0050, longitude: 20.0040), try GeoCoordinate(latitude: 10.0300, longitude: 20.0402),
      try GeoCoordinate(latitude: 10.0450, longitude: 20.0684)])
    let lines = BookRouteFigure.lines(routes: [], photos: [a, b], recorded: .init(traces: [trace]))
    #expect(lines.first == .init(stroke: .confirmed, points: trace.geometry))
    // The photo-order line does not cross the recorded time; short joins link each photo to the track.
    let joins = lines.dropFirst()
    #expect(joins.count == 2 && joins.allSatisfy { $0.stroke == .inferred && $0.points.count == 2 })
    #expect(joins.contains { $0.points == [a.coordinate!, trace.geometry[0]] })
    #expect(joins.contains { $0.points == [trace.geometry[2], b.coordinate!] })
    // A slow hop the owner saved as a flight is an arc, whatever its speed.
    let c = try moment(120, 10.2000, 20.2000), d = try moment(600, 6.0000, 19.5000)
    let flown = BookRouteFigure.lines(routes: [], photos: [c, d], recorded: .init(flights: [DateInterval(start: c.time!, end: d.time!)]))
    #expect(flown.count == 1 && flown[0].stroke == .inferred && flown[0].points.count > 10)
    #expect(BookRouteFigure.thinned(Array(repeating: a.coordinate!, count: 5000), limit: 100).count == 100)
  }
}
