import Testing
import Foundation
import SwiftUI
#if canImport(MapKit)
import MapKit
#endif
@testable import Journey
@testable import JourneyCore

/// The three line styles of the one legend, and which "?" a day map shows.
@MainActor
struct RecallMapLineStyleTests {
    @Test func confirmedLinesAreSolidAndTheOthersDashed() {
        // A recorded track and a route the owner confirmed are solid; inferences short dashes;
        // unknown connections dots. Every line stays thin.
        #expect(RecallMapStyle.confirmed().dash.isEmpty && RecallMapStyle.confirmed(selected: false).dash.isEmpty)
        #expect(RecallMapStyle.stroke(for: .sampleTrace, selected: false).dash.isEmpty)
        #expect(RecallMapStyle.stroke(for: .reviewedHypothesis, selected: true).dash.isEmpty)
        #expect(RecallMapStyle.stroke(for: .unreviewedHypothesis, selected: false).dash == RecallMapStyle.inferredDash)
        #expect(RecallMapStyle.stroke(for: .photoOrder).dash == RecallMapStyle.inferredDash)
        #expect(RecallMapStyle.stroke(for: .flight).dash == RecallMapStyle.inferredDash)
        #expect(RecallMapStyle.stroke(for: .unknown).dash == RecallMapStyle.unknownDash)
        #expect(RecallMapStyle.inferredDash[0] > RecallMapStyle.unknownDash[0])
        // Inferred dashes are dense: their gap is well under the unknown line's, and square-ended so
        // the gap stays open over a solid track; unknown dots keep their round caps.
        #expect(RecallMapStyle.inferredDash[1] < RecallMapStyle.unknownDash[1])
        #expect(RecallMapStyle.inferred().lineCap == .butt && RecallMapStyle.unknown.lineCap == .round)
        // An inferred route that is not selected is never drawn heavier than a recorded track beside it.
        #expect(RecallMapStyle.stroke(for: .unreviewedHypothesis, selected: false).lineWidth
                <= RecallMapStyle.stroke(for: .sampleTrace, selected: false).lineWidth)
        #expect(RecallMapStyle.stroke(for: .unreviewedHypothesis, selected: true).lineWidth
                <= RecallMapStyle.stroke(for: .sampleTrace, selected: true).lineWidth)
        // An unknown connection is never drawn wider than a route that is not selected.
        #expect(RecallMapStyle.unknown.lineWidth <= RecallMapStyle.unselectedLineWidth)
        for style in [RecallMapStyle.confirmed(), RecallMapStyle.confirmed(selected: false), RecallMapStyle.inferred(), RecallMapStyle.unknown] {
            #expect(style.lineWidth <= 2.5)
        }
        #expect(RecallTripMapView.legendHelp.hasPrefix("실선 확인 · 짧은 점선 추정 · 흐린 점선 미확인"))
        #expect(!RecallTripMapView.legendHelp.contains("긴 점선"))
        // The book's figure draws the same three styles.
        #expect(BookRouteFigure.Stroke.confirmed.dash.isEmpty && !BookRouteFigure.Stroke.inferred.dash.isEmpty)
        #expect(BookMapPlan.legend.map(\.stroke) == [.confirmed, .inferred, .unknown])
    }

    @Test func anUnchangedLineKeepsItsPointsAndItsDayColorAcrossRedraws() throws {
        // The map keeps an overlay whose points and style equal the last ones; a line handed over
        // anew (another color object, other points for the same shape) is restyled or replaced.
        let presentation = RecallMapPresentation()
        let line = try (0..<50).map { try GeoCoordinate(latitude: 48 + Double($0) * 0.001, longitude: 2 + Double($0 % 7) * 0.0003) }
        let first = presentation.mapLine(key: "run", geometry: line, generation: 1)
        #expect(first.count == line.count)
        // A data refresh that leaves the line as it was hands over equal points.
        let refreshed = presentation.mapLine(key: "run", geometry: line, generation: 2)
        #expect(zip(first, refreshed).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude } && first.count == refreshed.count)
        // The whole-trip map's simplified points stay the same while a zoom step leaves the shape alone.
        let coarse = presentation.mapLine(key: "trip", geometry: line, generation: 2, tolerance: 500)
        let again = presentation.mapLine(key: "trip", geometry: line, generation: 3, tolerance: 500)
        #expect(coarse.count < line.count && coarse.count == again.count)
        #expect(RecallMapStyle.color(day: 3) == RecallMapStyle.color(day: 3))
        #expect(RecallMapStyle.color(day: 3) != RecallMapStyle.color(day: 4))
        // The satellite map keeps its own colour for each day, made once like the standard one.
        #expect(RecallMapStyle.color(day: 3, satellite: true) == RecallMapStyle.color(day: 3, satellite: true))
        #expect(RecallMapStyle.color(day: 3, satellite: true) != RecallMapStyle.color(day: 3))
        #expect(RecallMapStyle.color(day: nil, satellite: true) != RecallMapStyle.color(day: nil))
    }

    @Test func onTheSatelliteMapTheChosenDaysLinesGetADarkEdgeOfTheirOwnDashes() throws {
        let points = [CLLocationCoordinate2D(latitude: 10, longitude: 20), CLLocationCoordinate2D(latitude: 10.01, longitude: 20.01)]
        let sources: [RecallMapLineContent.Source] = [
            .init(id: "track", points: points, dayNumber: 2, dayKey: "d2", look: .route(.sampleTrace)),
            .init(id: "road", points: points, dayNumber: 2, dayKey: "d2", look: .roadMatched),
            .init(id: "gap", points: points, dayNumber: 2, dayKey: "d2", look: .link(.unknown)),
            .init(id: "other", points: points, dayNumber: 3, dayKey: "d3", look: .roadMatched),
        ]
        let standard = RecallMapLineContent(sources, overview: false, shownDay: "d2")
        let satellite = RecallMapLineContent(sources, overview: false, shownDay: "d2", satellite: true)
        // The standard map has no edges; on a satellite photo only the chosen day's lines that are not
        // unconfirmed connections have one, and the lines take the satellite tone.
        #expect(standard.lines.allSatisfy { !$0.cased })
        #expect(satellite.lines.filter(\.cased).map(\.id) == ["track", "road"])
        #expect(standard != satellite)
        #expect(satellite.lines[1].color == RecallMapStyle.color(day: 2, satellite: true))
        #expect(satellite.lines[2].color == RecallMapStyle.unknownLine(satellite: true))
        // An inferred line's edge keeps its dashes, so the pair still reads as broken, never solid.
        let road = satellite.lines[1].style, edge = RecallMapLineContent.casing(road)
        #expect(edge.dash == road.dash && !edge.dash.isEmpty && edge.lineCap == road.lineCap)
        #expect(edge.lineWidth == road.lineWidth + RecallMapStyle.satelliteCasingExtraWidth)
    }

    @Test func aDayMapShowsOnlyTheHopsUnderThePointer() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        let a = try GeoCoordinate(latitude: 10.40, longitude: 20.40)
        let b = try GeoCoordinate(latitude: 10.45, longitude: 20.50)
        let c = try GeoCoordinate(latitude: 10.50, longitude: 20.60)
        let links = [
            RecallUnknownHops.Link(start: at(0), end: at(30), from: a, to: b),
            RecallUnknownHops.Link(start: at(60), end: at(90), from: b, to: c),
        ]
        let badges = RecallUnknownHops.badges(hops: [], links: links, movements: [])
        #expect(badges.count == 2)

        // Nothing under the pointer: no "?" at all.
        #expect(RecallMapHover.hopBadges(badges, hovered: nil, pointed: nil).isEmpty)
        // The hovered line's own hop only, not its neighbour that merely touches it.
        let first = RecallMapHover.hopBadges(badges, hovered: DateInterval(start: at(0), end: at(30)), pointed: nil)
        #expect(first.map(\.id) == [badges[0].id])
        #expect(RecallMapHover.hopBadges(badges, hovered: DateInterval(start: at(30), end: at(60)), pointed: nil).isEmpty)
        // A run that spans both hops shows both.
        #expect(RecallMapHover.hopBadges(badges, hovered: DateInterval(start: at(10), end: at(70)), pointed: nil).count == 2)
        // A line drawn at one instant names the hop it lies in.
        #expect(RecallMapHover.hopBadges(badges, hovered: DateInterval(start: at(75), duration: 0), pointed: nil).map(\.id) == [badges[1].id])
        // The "?" the pointer rests on stays after the pointer leaves its line.
        #expect(RecallMapHover.hopBadges(badges, hovered: nil, pointed: badges[1].id).map(\.id) == [badges[1].id])
    }
}

/// The hover object names the "?" hops under the pointer itself, so the day map redraws only when
/// the pointer reaches another hop, not on every photo link it crosses.
@MainActor
struct RecallMapHoverHopTests {
    @Test func theHoverNamesOnlyTheHopsOfTheLineOrRunUnderThePointer() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        func point(_ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 10.4, longitude: longitude) }
        let hops = RecallUnknownHops.badges(hops: [], links: [
            RecallUnknownHops.Link(start: at(0), end: at(30), from: try point(20.40), to: try point(20.50)),
            RecallUnknownHops.Link(start: at(200), end: at(230), from: try point(21.40), to: try point(21.50)),
        ], movements: [])
        let targets = [
            // The faint link of the first hop, and a photo link of no run far from any hop.
            RecallMapHover.Target(id: "unknown", dayNumber: 1, geometry: [try point(20.40), try point(20.50)], span: DateInterval(start: at(0), end: at(30))),
            RecallMapHover.Target(id: "photo", dayNumber: 1, geometry: [try point(20.80), try point(20.90)], span: DateInterval(start: at(100), end: at(110))),
            // Two lines of one run; together they reach the second hop's time.
            RecallMapHover.Target(id: "run-a", dayNumber: 1, geometry: [try point(21.00), try point(21.10)], run: ("run", "차량"), span: DateInterval(start: at(150), end: at(160))),
            RecallMapHover.Target(id: "run-b", dayNumber: 1, geometry: [try point(21.20), try point(21.30)], run: ("run", "차량"), span: DateInterval(start: at(190), end: at(210))),
        ]
        let hover = RecallMapHover()
        // A resting mouse with no button down, whatever the real one does while the tests run.
        hover.mouse = { (false, CGPoint(x: 500, y: 500)) }
        await hover.rebuild(targets)
        hover.showHops(hops)
        // One view point a thousandth of a degree of longitude, the lines' latitude at y = 0.
        // What the hover names once it has looked: at least 150 ms, then until it names `expected`
        // (at most 5 s, for a machine busy with other tests).
        func pointer(on longitude: Double, expecting expected: [String]) async throws -> [String] {
            hover.move(to: CGPoint(x: (longitude - 20) * 1000, y: 0)) { at in
                RecallMapScreenPlacement(at: at, step: 8, here: try! point(20 + at.x / 1000),
                    right: try! point(20 + (at.x + 8) / 1000), below: try! GeoCoordinate(latitude: 10.4 - 0.008, longitude: 20 + at.x / 1000))
            }
            try await Task.sleep(for: .milliseconds(150))
            let deadline = ContinuousClock.now + .seconds(5)
            while hover.hoveredHops != expected, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            return hover.hoveredHops
        }
        #expect(try await pointer(on: 20.45, expecting: [hops[0].id]) == [hops[0].id])
        #expect(try await pointer(on: 20.85, expecting: []).isEmpty)
        // The run's first line names the hop its later line covers: the hop is the run's.
        #expect(try await pointer(on: 21.05, expecting: [hops[1].id]) == [hops[1].id])
        hover.end()
        #expect(hover.hoveredHops.isEmpty)
        // The whole-trip map gives no hops, so nothing is ever named there.
        hover.showHops([])
        #expect(try await pointer(on: 20.45, expecting: []).isEmpty)
    }

    // MARK: Lines worked on side by side

    static let sideBySideStart = Date(timeIntervalSince1970: 1_700_000_000)
    static var sideBySideDays: [TripRecallDay] {
        (0..<5).map { TripRecallDay(id: "d\($0)", number: $0 + 1, interval: DateInterval(start: sideBySideStart.addingTimeInterval(Double($0) * 86_400), duration: 86_400)) }
    }
    /// Routes and recorded tracks over five days, some of them across midnight, enough of them to be
    /// worked on in several runs.
    static func sideBySideLayers(_ count: Int) throws -> [RecallMapLayer] {
        try (0..<count).map { index in
            let start = sideBySideStart.addingTimeInterval(Double(index) * 3_301)
            let points = 3 + index % 7
            let geometry = try (0..<points).map { try GeoCoordinate(latitude: 37 + Double(index) * 0.001 + Double($0) * 0.0007, longitude: 127 + Double($0) * 0.0009) }
            let span = Double(index % 4 == 0 ? 40_000 : 1_800)
            let traced = index % 3 == 0
            return RecallMapLayer(id: "L\(index)", dayKey: nil, start: start, end: start.addingTimeInterval(span), geometry: geometry,
                observationIDs: (0..<points).map { _ in UUID() }, kind: traced ? .sampleTrace : (index % 2 == 0 ? .unreviewedHypothesis : .reviewedHypothesis),
                title: "", attribution: "", licenseURL: nil,
                pointTimes: index % 5 == 1 ? nil : (0..<points).map { start.addingTimeInterval(span * Double($0) / Double(points - 1)) })
        }
    }
    static func described(_ layers: [RecallMapLayer]) -> [String] {
        layers.map { "\($0.id)|\($0.dayKey ?? "-")|\($0.start.timeIntervalSince1970)|\($0.end.timeIntervalSince1970)|\($0.geometry)|\($0.observationIDs)|\($0.pointTimes ?? [])" }
    }

    @Test func layersSplitByDayAreTheSameOnOneWorkerAndOnFour() throws {
        let layers = try Self.sideBySideLayers(300)
        let days = Self.sideBySideDays
        let scope = RecallMapDayScope(days: days, included: ["d1", "d2", "d4"])
        let one = RecallTripMapView.splitByDay(layers, days: days, scope: scope, width: 1)
        let four = RecallTripMapView.splitByDay(layers, days: days, scope: scope, width: 4, minimum: 8)
        #expect(one.count > layers.count)
        #expect(Self.described(one) == Self.described(four))
    }

    @Test func estimateLinesAreTheSameOnOneWorkerAndOnFour() throws {
        let layers = try Self.sideBySideLayers(300)
        let riding = [DateInterval(start: Self.sideBySideStart.addingTimeInterval(20_000), duration: 30_000)]
        let one = RecallTripMapView.estimateRouteLines(layers, riding: riding, width: 1)
        let four = RecallTripMapView.estimateRouteLines(layers, riding: riding, width: 4, minimum: 8)
        #expect(one.count > 100)
        #expect(one == four)
    }

    @Test func lanedGlowPartsAreTheSameOnOneWorkerAndOnFour() throws {
        let layers = try Self.sideBySideLayers(120)
        // Every third line has a lane beside it; the parts are those lines, a few cut short, and others.
        let laned = layers.enumerated().filter { $0.offset % 3 != 2 }.map { index, layer in
            (start: layer.start, end: layer.end, original: layer.geometry,
             lane: layer.geometry.map { try! GeoCoordinate(latitude: $0.latitude + 0.0001 * Double(index % 4), longitude: $0.longitude) })
        }
        let parts = layers.enumerated().map { $0.offset % 5 == 0 ? Array($0.element.geometry.prefix(2)) : $0.element.geometry }
        let from = Self.sideBySideStart.addingTimeInterval(30_000), to = Self.sideBySideStart.addingTimeInterval(200_000)
        let one = RecallTripMapView.lanedParts(parts, laned: laned, from: from, to: to, width: 1)
        let four = RecallTripMapView.lanedParts(parts, laned: laned, from: from, to: to, width: 4, minimum: 4)
        #expect(one.count > 10)
        #expect(one == four)
    }

    @Test func playbackLinesAreTheSameOnOneWorkerAndOnFour() throws {
        let layers = try Self.sideBySideLayers(200)
        var observations: [UUID: TrackObservation] = [:]
        for layer in layers where layer.kind == .sampleTrace {
            for (index, (id, coordinate)) in zip(layer.observationIDs, layer.geometry).enumerated() where !(layer.id.hasSuffix("9") && index == 1) {
                observations[id] = TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: layer.start.addingTimeInterval(Double(index) * 60),
                    coordinate: coordinate, accuracyMeters: 10, origin: .recordedTrack, sourcePath: "fixture", id: id)
            }
        }
        let asOf = Self.sideBySideStart.addingTimeInterval(300_000)
        func drawn(_ lines: [(geometry: [GeoCoordinate], points: [CLLocationCoordinate2D])?]) -> [String] {
            lines.map { $0.map { "\($0.geometry)|\($0.points.map { [$0.latitude, $0.longitude] })" } ?? "-" }
        }
        let one = RecallTripMapView.playbackLines(layers, asOf: asOf, observations: observations, width: 1)
        let four = RecallTripMapView.playbackLines(layers, asOf: asOf, observations: observations, width: 4, minimum: 8)
        #expect(one.count == layers.count && one.contains { $0 != nil })
        #expect(drawn(one) == drawn(four))
    }
}
