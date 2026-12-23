#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
import Foundation
@testable import Journey
@testable import JourneyCore

/// The rows the hover label and the click menu list where one road was gone along more than once.
/// Synthetic coordinates only.
@MainActor
struct RecallMapPassRowsTests {
    private func road(north: Double, reversed: Bool = false) throws -> [GeoCoordinate] {
        let points = try (0...20).map { try GeoCoordinate(latitude: 10 + north, longitude: 20 + Double($0) * 0.0005) }
        return reversed ? points.reversed() : points
    }
    private let morning = Date(timeIntervalSince1970: 1_700_000_000)
    /// Mercator units per screen point for the queries: about one ground metre per point here.
    private let point = 1 / 40_075_016.686 / cos(10 * Double.pi / 180)
    /// Degrees of latitude per screen point at that scale.
    private let pointNorth = 1 / 110_600.0

    private func target(_ id: String, day: Int = 3, _ geometry: [GeoCoordinate], run: (id: String, detail: String)? = nil,
        start: Double, minutes: Double, mode: String? = nil) -> RecallMapHover.Target {
        RecallMapHover.Target(id: id, dayNumber: day, geometry: geometry, run: run,
            span: DateInterval(start: morning.addingTimeInterval(start), duration: minutes * 60), mode: mode, zoneID: "UTC")
    }
    private func passes(_ targets: [RecallMapHover.Target], at pointer: GeoCoordinate) throws -> [RecallMapHover.Pass] {
        let index = try RecallLineHitIndex(lines: targets.map { .init(id: $0.id, dayNumber: $0.dayNumber, geometry: $0.geometry) })
        return RecallMapHover.passes(index.hits(near: pointer, radius: 8 * point), lines: RecallMapHover.tables(targets), pointSize: point)
    }

    @Test func everyPassUnderThePointerIsARowInTimeOrderWithItsWay() throws {
        let bus = (id: "bus", detail: "버스 · 10:20–10:45 · 3.2 km"), walk = (id: "walk", detail: "도보 · 15:00–15:40 · 2.9 km")
        let targets = [
            target("later", try road(north: 2 * pointNorth, reversed: true), run: walk, start: 16_000, minutes: 40),
            target("earlier", try road(north: 0), run: bus, start: 0, minutes: 12),
            target("earlier-next", try road(north: pointNorth), run: bus, start: 720, minutes: 13),
            // The next line begins just past the pointer: a handover, not another pass.
            target("next", [try GeoCoordinate(latitude: 10, longitude: 20.0052), try GeoCoordinate(latitude: 10, longitude: 20.01)], start: 1_500, minutes: 5),
            // A road across: not a pass of this one.
            target("across", [try GeoCoordinate(latitude: 9.99, longitude: 20.0051), try GeoCoordinate(latitude: 10.01, longitude: 20.0051)], start: 2_000, minutes: 5),
        ]
        let passes = try passes(targets, at: GeoCoordinate(latitude: 10 + pointNorth, longitude: 20.005))
        // Two lines of one run going the same way under the pointer are one pass.
        #expect(passes.count == 2)
        #expect(!passes.contains { $0.line == "next" || $0.line == "across" })
        let rows = RecallMapHover.inTimeOrder(passes)
        #expect(rows.map(\.run) == ["bus", "walk"])
        #expect(rows[0].row.hasPrefix("버스 · 10:20–10:45"))
        // The walk went back the other way.
        #expect(rows.filter(\.forward).count == 1)
    }

    @Test func aWalkThereAndBackIsTwoRowsOfTheirOwnTimes() throws {
        // One walking run of two lines, out along the road and back a little beside it.
        let walk = (id: "walk", detail: "도보 · 10:00–11:30 · 4 km")
        let targets = [
            target("back", try road(north: 3 * pointNorth, reversed: true), run: walk, start: 3_600, minutes: 30, mode: "도보"),
            target("out", try road(north: 0), run: walk, start: 0, minutes: 40, mode: "도보"),
        ]
        let rows = RecallMapHover.inTimeOrder(try passes(targets, at: GeoCoordinate(latitude: 10 + pointNorth, longitude: 20.005)))
        #expect(rows.map(\.line) == ["out", "back"])
        // Each row tells its own time, and a highlight shows that pass only, not the whole walk.
        #expect(rows.map(\.text) != [walk.detail, walk.detail])
        #expect(rows[0].text.hasPrefix("3일차 22:13–22:53 · 도보"))
        #expect(rows.allSatisfy { $0.run == nil })

        // One recorded line out and back: two rows, each its part of the line and of its time.
        let loop = try road(north: 0) + road(north: 3 * pointNorth, reversed: true)
        let once = target("loop", loop, start: 0, minutes: 60)
        let halves = RecallMapHover.inTimeOrder(try passes([once], at: GeoCoordinate(latitude: 10 + pointNorth, longitude: 20.005)))
        #expect(halves.count == 2)
        let first = try #require(halves.first?.span), second = try #require(halves.last?.span)
        #expect(first.end <= second.start)
        #expect(abs(first.duration - 1_800) < 120 && abs(second.duration - 1_800) < 120)
        #expect(halves[0].portion?.upperBound == halves[1].portion?.lowerBound)
        // A line of no run says its day and time: "3일차 22:13–22:43 · 1.1 km".
        #expect(halves[0].text.hasPrefix("3일차 22:13–22:4"))
    }

    /// A joined line out along a road and back, laid in two lanes: a click on either lane opens the
    /// piece of that lane, though both pieces lie on the one road.
    @Test func aClickOnALaneOpensThePieceOfThatLane() throws {
        let out = UUID(), back = UUID()
        let drawn = try road(north: 0) + road(north: 3 * pointNorth, reversed: true)
        let loop = target("loop", drawn, start: 0, minutes: 60)
        let span = try #require(loop.span)
        let pieces = try [RecallLinePiece(start: span.start, end: span.start.addingTimeInterval(1_800), movementID: out, geometry: road(north: 0)),
                          RecallLinePiece(start: span.start.addingTimeInterval(1_800), end: span.end, movementID: back, geometry: road(north: 0, reversed: true))]
        func opened(north: Double) throws -> UUID? {
            let pointer = try GeoCoordinate(latitude: 10 + north, longitude: 20.005)
            let pass = try #require(try passes([loop], at: pointer).first)
            return RecallMapHover.piece(of: pass, pieces: pieces, geometry: drawn, at: (pointer, RecallMapHover.sharedGap * point))?.movementID
        }
        #expect(try opened(north: 3 * pointNorth) == back)
        #expect(try opened(north: 0) == out)
    }

    /// Out on foot for an hour and back by bus in ten minutes along the same road: the return lane still
    /// opens the ride back, though most of the line's time was spent going out.
    @Test func aLaneOpensItsPieceWhateverTheSpeedOfEachLeg() throws {
        let out = UUID(), back = UUID()
        let drawn = try road(north: 0) + road(north: 3 * pointNorth, reversed: true)
        let loop = target("loop", drawn, start: 0, minutes: 70)
        let span = try #require(loop.span)
        let turn = span.start.addingTimeInterval(3_600)
        let pieces = try [RecallLinePiece(start: span.start, end: turn, movementID: out, geometry: road(north: 0)),
                          RecallLinePiece(start: turn, end: span.end, movementID: back, geometry: road(north: 0, reversed: true))]
        func opened(north: Double) throws -> UUID? {
            let pointer = try GeoCoordinate(latitude: 10 + north, longitude: 20.005)
            let pass = try #require(try passes([loop], at: pointer).first)
            return RecallMapHover.piece(of: pass, pieces: pieces, geometry: drawn, at: (pointer, RecallMapHover.sharedGap * point))?.movementID
        }
        #expect(try opened(north: 3 * pointNorth) == back)
        #expect(try opened(north: 0) == out)
    }

    /// The icon of a photo stands on its coordinate: a click just above the point is on the icon, a
    /// click just below it is on the line there.
    @Test func aPhotoIconCoversWhereItIsDrawnNotAroundItsPoint() {
        let point = CGPoint(x: 100, y: 100)
        #expect(RecallPhotoMarkerArea.covers(CGPoint(x: 100, y: 88), markerAt: point, thumbnails: false))
        #expect(!RecallPhotoMarkerArea.covers(CGPoint(x: 100, y: 108), markerAt: point, thumbnails: false))
        #expect(!RecallPhotoMarkerArea.covers(CGPoint(x: 116, y: 87), markerAt: point, thumbnails: false))
        #expect(RecallPhotoMarkerArea.covers(CGPoint(x: 130, y: 40), markerAt: point, thumbnails: true, named: true))
        #expect(!RecallPhotoMarkerArea.covers(CGPoint(x: 100, y: 106), markerAt: point, thumbnails: true))
        // A card with no place name is only its photo wide: a click beside it is on the line there.
        #expect(RecallPhotoMarkerArea.covers(CGPoint(x: 130, y: 40), markerAt: point, thumbnails: true))
        #expect(!RecallPhotoMarkerArea.covers(CGPoint(x: 150, y: 40), markerAt: point, thumbnails: true))
        #expect(RecallPhotoMarkerArea.covers(CGPoint(x: 150, y: 40), markerAt: point, thumbnails: true, named: true))
    }

    @Test func aRoadBesideThisOneIsNotAnotherPass() throws {
        // Six points apart: a street beside this one, not a lane of it.
        let targets = [target("street", try road(north: 0), start: 0, minutes: 20),
                       target("avenue", try road(north: 6 * pointNorth), start: 3_600, minutes: 20)]
        #expect(try passes(targets, at: GeoCoordinate(latitude: 10 + 2.5 * pointNorth, longitude: 20.005)).count == 1)
        // Lanes a spacing apart are passes of one road.
        let lanes = [target("street", try road(north: 0), start: 0, minutes: 20),
                     target("again", try road(north: 3.8 * pointNorth, reversed: true), start: 3_600, minutes: 20)]
        #expect(try passes(lanes, at: GeoCoordinate(latitude: 10 + 2 * pointNorth, longitude: 20.005)).count == 2)
    }

    @Test func aTrackAndItsRouteAreOnePass() throws {
        // The recorded track of a movement and the road route drawn for it cover the same time.
        let targets = [target("track", try road(north: pointNorth), start: 0, minutes: 30),
                       target("route", try road(north: 0), start: 60, minutes: 28)]
        #expect(try passes(targets, at: GeoCoordinate(latitude: 10 + 0.5 * pointNorth, longitude: 20.005)).count == 1)
    }
}
