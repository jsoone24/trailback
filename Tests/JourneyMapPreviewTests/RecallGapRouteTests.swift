import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// 경로 in a gap of the itinerary: which photos a route drawn there runs between, and the line a route the
/// owner drew where the app found no move gets. Synthetic times and places only.
@Suite struct RecallGapRouteTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func at(_ hour: Double) -> Date { Self.start.addingTimeInterval(hour * 3_600) }
    private let ids = (0..<6).map { _ in UUID() }
    private func photo(_ index: Int, _ hour: Double, usable: Bool = true) -> RecallGapRoute.Photo {
        RecallGapRoute.Photo(id: ids[index], time: at(hour), usable: usable)
    }

    @Test func aGapRunsFromTheLastPhotoWithAPlaceBeforeItToTheFirstAfterIt() {
        let table = RecallGapRoute.Table([photo(0, 9), photo(1, 10, usable: false), photo(2, 11), photo(3, 12, usable: false), photo(4, 13)])
        // In front of a photo without a place, the route ends at the next one with a place.
        #expect(table.ends(before: ids[1]) == .init(start: ids[0], end: ids[2], span: DateInterval(start: at(9), end: at(11))))
        #expect(table.ends(before: ids[2]) == .init(start: ids[0], end: ids[2], span: DateInterval(start: at(9), end: at(11))))
        // Behind one, it starts at the last one with a place before it.
        #expect(table.ends(before: ids[3])?.start == ids[2] && table.ends(before: ids[3])?.end == ids[4])
        #expect(table.ends(before: ids[4])?.start == ids[2] && table.ends(before: ids[4])?.end == ids[4])
    }

    @Test func theDaysFirstAndLastGapsHaveNoRoute() {
        let table = RecallGapRoute.Table([photo(0, 9), photo(1, 10), photo(2, 11, usable: false)])
        // Nothing stands before the day's first photo, nor after its last one.
        #expect(table.ends(before: ids[0]) == nil)
        #expect(table.ends(before: nil) == nil)
        // Only a photo without a place follows this gap.
        #expect(table.ends(before: ids[2]) == nil)
        // A photo not of this day has no gap here.
        #expect(table.ends(before: UUID()) == nil)
    }

    @Test func theStartNeverFallsForwardToALaterPhoto() {
        // The day opens with photos that have no place: a gap after them has nothing to start from, though
        // photos with a place follow (a move's own ends would take the first of those).
        let table = RecallGapRoute.Table([photo(0, 9, usable: false), photo(1, 10), photo(2, 11)])
        #expect(table.ends(before: ids[1]) == nil)
        #expect(table.ends(before: ids[2])?.start == ids[1])
    }

    @Test func twoPhotosOfOneSecondMakeNoRoute() {
        let table = RecallGapRoute.Table([photo(0, 9), photo(1, 9)])
        #expect(table.ends(before: ids[1]) == nil)
    }

    @Test func aGapOnALineOfFlightsOffersNoRoute() {
        // The line of flights the owner joined draws no route of its own, so a gap on it draws none either.
        #expect(RecallGapRoute.action(.run(ground: false)) == nil)
        // A ride's gap draws over the ride's time; a move's its own; a drawn route opens again.
        #expect(RecallGapRoute.action(.run(ground: true)) == .drawRun)
        #expect(RecallGapRoute.action(.move(stageable: true)) == .drawMove)
        #expect(RecallGapRoute.action(.drawn) == .editDrawn)
        // With no line there, or one whose move takes no drawing, the route runs between the gap's photos.
        #expect(RecallGapRoute.action(nil) == .drawFree)
        #expect(RecallGapRoute.action(.move(stageable: false)) == .drawFree)
    }

    @Test func aGapOpensOnlyALineStandingBetweenItsPhotos() {
        let table = RecallGapRoute.Table([RecallGapRoute.Photo(id: ids[0], time: at(9), usable: true, row: 0),
                                          RecallGapRoute.Photo(id: ids[1], time: at(10), usable: true, row: 1),
                                          RecallGapRoute.Photo(id: ids[2], time: at(10.2), usable: false, row: 2),
                                          RecallGapRoute.Photo(id: ids[3], time: at(11), usable: true, row: 3)])
        // A move into row 1 reaches a few minutes past that group's first photo: it stands in front of row 1.
        let before = [1: ["into-1"], 3: ["into-3"]]
        let first = table.ends(before: ids[1]), second = table.ends(before: ids[2])
        #expect(first?.rows == 0...1 && second?.rows == 1...3)
        #expect(first.flatMap { RecallGapRoute.line(before: before, ends: $0, inside: nil) } == "into-1")
        // Behind row 1 the route runs on to row 3: the move standing in front of row 3 is between, the one
        // into row 1 is not, though its time reaches into the gap's.
        #expect(second.flatMap { RecallGapRoute.line(before: before, ends: $0, inside: nil) } == "into-3")
        #expect(second.flatMap { RecallGapRoute.line(before: [1: ["into-1"]], ends: $0, inside: nil) } == nil)
        // Inside a move's block with no line of its own between, the move is the line.
        #expect(second.flatMap { RecallGapRoute.line(before: [:], ends: $0, inside: "around") } == "around")
    }

    private func layer(_ route: UUID, _ from: Double, _ to: Double, mode: TravelMode? = .walking, unconfirmed: Bool = false,
                       kind: RecallMapLayer.Kind = .reviewedHypothesis, points: [GeoCoordinate]) -> RecallMapLayer {
        var layer = RecallMapLayer(id: UUID().uuidString, dayKey: nil, start: at(from), end: at(to), geometry: points, observationIDs: [],
                                   kind: kind, title: "fixture", attribution: "fixture", licenseURL: nil)
        layer.ownerRouteID = route; layer.manualMode = unconfirmed ? nil : mode; layer.isUnconfirmedLink = unconfirmed
        return layer
    }

    @Test func aDrawnRouteReadsItsLegsTogether() throws {
        let a = try GeoCoordinate(latitude: 10, longitude: 20), b = try GeoCoordinate(latitude: 10.01, longitude: 20)
        let c = try GeoCoordinate(latitude: 10.02, longitude: 20)
        let walked = UUID(), mixed = UUID()
        var automatic = layer(UUID(), 8, 9, points: [a, b])
        automatic.ownerRouteID = nil
        let lines = RecallDrawnRoute.lines([
            automatic,
            layer(mixed, 14, 15, points: [a, b]), layer(mixed, 14, 15, unconfirmed: true, kind: .unreviewedHypothesis, points: [b, c]),
            layer(walked, 10, 11, points: [a, b]), layer(walked, 10, 11, points: [b, c]),
        ])
        #expect(lines.map(\.routeID) == [walked, mixed])
        // Legs that agree say their mode and line, over the route's one time and its whole length.
        #expect(lines[0].mode == .walking && lines[0].look == .observed)
        #expect(lines[0].span == DateInterval(start: at(10), end: at(11)))
        #expect(abs(lines[0].meters - GeoMath.distance(a, c)) < 1)
        // A leg no road joined says no mode, and the route reads no surer than it.
        #expect(lines[1].mode == .unknown && lines[1].look == .unknown)
        // Legs with times of their own: the route runs from the first leg's start to the last one's end.
        let timed = RecallDrawnRoute.lines([layer(walked, 10.5, 11, points: [b, c]), layer(walked, 10, 10.5, points: [a, b])])
        #expect(timed.first?.span == DateInterval(start: at(10), end: at(11)))
    }

    @Test func aRouteDrawnOverAGapWithNoMoveIsOneLineHoldingThePhotosInItsTime() throws {
        let route = { (id: UUID, from: Double, to: Double) in
            RecallDrawnRoute(routeID: id, span: DateInterval(start: at(from), end: at(to)), mode: .walking, look: .observed, meters: 1_000)
        }
        let day = DateInterval(start: at(0), duration: 86_400)
        let gap = route(UUID(), 10, 11), overMove = route(UUID(), 13, 14), nextDay = route(UUID(), 30, 31)
        // A move's line speaks for the route drawn over it; a route on another day is that day's.
        let shown = RecallDrawnRoute.unclaimed([gap, overMove, nextDay], hops: [DateInterval(start: at(13.2), end: at(13.8))], day: day)
        #expect(shown == [gap])

        // A place, photos taken on the way without a place, then the place the route reaches.
        typealias Groups = RecallItineraryGroups
        let rows = [Groups.Row(start: at(9), end: at(10), isPhotos: true, place: "a", heading: true),
                    Groups.Row(start: at(10.3), end: at(10.6), isPhotos: true),
                    Groups.Row(start: at(11), end: at(12), isPhotos: true, place: "b", heading: true)]
        let placed = RecallHopPlacement.place(shown, groups: rows.enumerated().map { (index: $0.offset, start: $0.element.start, end: $0.element.end) },
                                              day: day, id: \.routeID.uuidString, start: \.span.start, end: \.span.end)
        #expect(placed.all.map(\.routeID) == [gap.routeID])
        let run = try #require(placed.before[2])
        #expect(run.from == 0)
        let key = gap.routeID.uuidString
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: key, start: gap.span.start, end: gap.span.end, before: 2, from: run.from)])
        // Its line stands in front of the photos taken on the way, which sit under it; both places stay places.
        #expect(layout.rows[.move(hop: key)] == 1...1)
        #expect(layout.moved == [key: 1])
        #expect(layout.head[0] == .place(row: 0) && layout.head[2] == .place(row: 2))
    }
}
