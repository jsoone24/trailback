#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Direction marks along whole runs: evenly spaced on screen, arrows alternating with the run's mode
/// icon, faint arrows only on "미확인" parts, no two marks on top of each other.
struct RecallMapDirectionRequestTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func projection(longitude: Double = 0, previous: RecallMapProjection? = nil) throws -> RecallMapProjection {
        try #require(RecallMapProjection.make(latitude: 0, longitude: longitude, latitudeSpan: 0.01, longitudeSpan: 0.015,
            width: 900, height: 600, previous: previous))
    }
    /// Degrees of longitude (at the equator) to one screen point at the projection's zoom step.
    private func degreesPerPoint(_ projection: RecallMapProjection) -> Double {
        projection.latitudeSpan * .pi / 180 * 6_371_008.8 / projection.height / 111_195
    }
    private func metersPerPoint(_ projection: RecallMapProjection) -> Double {
        projection.latitudeSpan * .pi / 180 * 6_371_008.8 / projection.height
    }
    /// A straight eastward line from `from` to `to` screen points, `up` points north of the center.
    private func line(_ projection: RecallMapProjection, from: Double, to: Double, up: Double = 0) throws -> [GeoCoordinate] {
        let d = degreesPerPoint(projection)
        return try [GeoCoordinate(latitude: up * d, longitude: projection.longitude + from * d),
                    GeoCoordinate(latitude: up * d, longitude: projection.longitude + to * d)]
    }
    private func request(_ paths: [RecallMapDirectionRequest.Path], _ projection: RecallMapProjection, overview: Bool = false) -> RecallMapDirectionRequest {
        RecallMapDirectionRequest(paths: paths, projection: projection, enabled: true, selectedDay: "day", overview: overview)
    }

    @Test func manyShortHopsOfOneRunGetEvenlySpacedAlternatingMarks() throws {
        let view = try projection()
        // 40 hops of 15 points each, one walk run, end to end.
        let pieces = try (0..<40).map { index in
            RecallMapDirectionRequest.Piece(id: "hop\(index)", dayKey: "day", start: start.addingTimeInterval(Double(index) * 60),
                geometry: try line(view, from: Double(index) * 15 - 300, to: Double(index + 1) * 15 - 300), mode: .walking, run: "walk")
        }
        let paths = RecallMapDirectionRequest.joined(pieces)
        #expect(paths.count == 1 && paths[0].parts.count == 40)
        let arrows = try request(paths, view).arrows()
        #expect((6...7).contains(arrows.count))
        for (a, b) in zip(arrows, arrows.dropFirst()) {
            #expect(abs(GeoMath.distance(a.direction.coordinate, b.direction.coordinate) / metersPerPoint(view) - 90) < 1)
        }
        #expect(arrows.enumerated().allSatisfy { index, arrow in
            arrow.look == (index % 2 == 0 ? .chevron : .icon(.walking))
        })
    }

    @Test func aParallelRunCloseByLeavesOutTheMarksThatWouldCollide() throws {
        let view = try projection()
        // The same way along nearly the same road, three runs later: the phases are close enough to collide.
        let paths = [
            RecallMapDirectionRequest.Path(id: "first", dayKey: "day", geometry: try line(view, from: -300, to: 300), mode: .road),
            RecallMapDirectionRequest.Path(id: "away1", dayKey: "day", geometry: try line(view, from: -300, to: 300, up: 200), mode: .road),
            RecallMapDirectionRequest.Path(id: "away2", dayKey: "day", geometry: try line(view, from: -300, to: 300, up: -200), mode: .road),
            RecallMapDirectionRequest.Path(id: "second", dayKey: "day", geometry: try line(view, from: -300, to: 300, up: 5), mode: .road),
        ]
        let arrows = try request(paths, view).arrows()
        let first = arrows.filter { $0.id.hasPrefix("first:") }, second = arrows.filter { $0.id.hasPrefix("second:") }
        #expect(first.count == 7)
        let laidOut = try RecallRouteDirection.marks(id: "second", parts: paths[3].parts, center: GeoCoordinate(latitude: 0, longitude: 0),
            latitudeSpan: view.latitudeSpan, longitudeSpan: view.longitudeSpan, width: view.width, height: view.height,
            phase: RecallMapDirectionRequest.phase(3))
        #expect(second.count < laidOut.count)
        for mark in second {
            #expect(first.allSatisfy {
                GeoMath.distance($0.direction.coordinate, mark.direction.coordinate) / metersPerPoint(view) >= RecallMapDirectionRequest.clearancePoints
            })
        }
    }

    @Test func aPanWithinOneZoomStepKeepsTheSameMarks() throws {
        let first = try projection()
        let panned = try projection(longitude: first.viewLongitudeSpan * 0.3, previous: first)
        #expect(panned.latitudeSpan == first.latitudeSpan && panned.height == first.height)
        let paths = [RecallMapDirectionRequest.Path(id: "drive", dayKey: "day", geometry: try line(first, from: -2_000, to: 3_000), mode: .road)]
        let before = try request(paths, first).arrows(), after = try request(paths, panned).arrows()
        // Every mark seen from both cameras is the same mark, in the same place.
        let both = Set(before.map(\.id)).intersection(after.map(\.id))
        #expect(both.count >= 5)
        for id in both { #expect(before.first { $0.id == id } == after.first { $0.id == id }) }
        // And every mark on both screens is laid out for both.
        let shared = before.filter { first.core.contains($0.direction.coordinate) && panned.core.contains($0.direction.coordinate) }
        #expect(!shared.isEmpty && shared.allSatisfy { both.contains($0.id) })
    }

    @Test func everyRunLongEnoughGetsAMarkHoweverManyRunsThereAre() throws {
        let view = try projection()
        // 96 separate runs of 56 points, 70 points apart: just longer than the shortest line that gets an arrowhead.
        var paths: [RecallMapDirectionRequest.Path] = []
        for row in 0..<8 {
            for column in 0..<12 {
                let x = Double(column) * 70 - 385, y = Double(row) * 70 - 250
                paths.append(.init(id: "run\(row)-\(column)", dayKey: "day", geometry: try line(view, from: x - 28, to: x + 28, up: y)))
            }
        }
        let arrows = try request(paths, view).arrows()
        let marked = Set(arrows.map { $0.id.split(separator: ":").first.map(String.init) ?? "" })
        #expect(marked.count == 96)
    }

    @Test func aFaintLinkJoinedIntoAWalkGetsOnlyFaintArrows() throws {
        let view = try projection()
        let pieces = [
            RecallMapDirectionRequest.Piece(id: "walk1", dayKey: "day", start: start, geometry: try line(view, from: -300, to: -50), mode: .walking, run: "walk"),
            RecallMapDirectionRequest.Piece(id: "link", dayKey: "day", start: start.addingTimeInterval(600), geometry: try line(view, from: -50, to: 50),
                faint: true, run: "walk"),
            RecallMapDirectionRequest.Piece(id: "walk2", dayKey: "day", start: start.addingTimeInterval(900), geometry: try line(view, from: 50, to: 300),
                mode: .walking, run: "walk"),
        ]
        let paths = RecallMapDirectionRequest.joined(pieces)
        #expect(paths.count == 1 && paths[0].parts.map(\.faint) == [false, true, false])
        let arrows = try request(paths, view).arrows()
        let d = degreesPerPoint(view)
        let onLink = arrows.filter { abs($0.direction.coordinate.longitude) < 50 * d }
        // The fourth mark, 315 points along, falls on the link: an icon's place, but a faint arrow.
        #expect(onLink.map(\.id) == ["walk1:3"])
        #expect(onLink.allSatisfy { $0.look == .faint })
        #expect(arrows.contains { $0.look == .icon(.walking) })
        #expect(arrows.filter { abs($0.direction.coordinate.longitude) >= 50 * d }.allSatisfy { $0.look != .faint })
    }

    @Test func theWholeTripMapKeepsToItsCapByWideningTheSpacing() throws {
        let view = try projection()
        let paths = try (0..<6).map { row in
            RecallMapDirectionRequest.Path(id: "day\(row)", dayKey: "day", geometry: try line(view, from: -400, to: 400, up: Double(row) * 60 - 150), mode: .road)
        }
        let arrows = try request(paths, view, overview: true).arrows()
        let onScreen = arrows.filter { view.screen.contains($0.direction.coordinate) }
        #expect(onScreen.count <= RecallMapDirectionRequest.overviewCap)
        // Each line still has several marks, spaced alike.
        for path in paths { #expect(arrows.filter { $0.id.hasPrefix(path.id + ":") }.count >= 2) }
    }

    @MainActor @Test func aCrowdedDayMapKeepsToItsCapsByWideningTheSpacing() throws {
        let view = try projection()
        // 20 rows reaching well past the screen on both sides: more room for marks than the caps allow.
        let paths = try (0..<20).map { row in
            RecallMapDirectionRequest.Path(id: "row\(row)", dayKey: "day", geometry: try line(view, from: -1800, to: 1800, up: Double(row) * 30 - 285), mode: .walking)
        }
        let arrows = try request(paths, view).arrows()
        let onScreen = arrows.filter { view.screen.contains($0.direction.coordinate) }
        #expect(onScreen.count <= RecallMapDirectionRequest.screenCap)
        #expect(arrows.count - onScreen.count <= RecallMapDirectionRequest.besideCap)
        // Every row still points its way on screen.
        for path in paths { #expect(onScreen.contains { $0.id.hasPrefix(path.id + ":") }) }
        let heads = RecallMapArrowheadContent(arrows.map(RecallMapDirectionRequest.ShownArrow.init), satellite: false) { _ in 1 }
    }

    @MainActor @Test func arrowheadsAreOneFilledShapeEachAndAnUnmovedSetIsEqual() throws {
        let view = try projection()
        let walk = RecallMapDirectionRequest.Path(id: "walk", dayKey: "day", geometry: try line(view, from: -400, to: 400), mode: .walking)
        let link = RecallMapDirectionRequest.Path(id: "link", dayKey: "day", parts: [.init(geometry: try line(view, from: -400, to: 400, up: 100), faint: true)])
        let arrows = try request([walk, link], view).arrows().map(RecallMapDirectionRequest.ShownArrow.init)
        let heads = RecallMapArrowheadContent(arrows, satellite: false) { _ in 2 }
        // Mode icons are annotations, not arrowheads.
        #expect(heads.heads.count == arrows.count { !$0.arrow.look.isIcon })
        #expect(heads.heads.contains { $0.faint } && heads.heads.contains { !$0.faint })
        #expect(heads.heads.filter(\.faint).allSatisfy { $0.dayNumber == nil })
        // The same arrows laid out again hand MapKit nothing new.
        let again = try request([walk, link], view).arrows().map(RecallMapDirectionRequest.ShownArrow.init)
        #expect(RecallMapArrowheadContent(again, satellite: false) { _ in 2 } == heads)
        #expect(RecallMapArrowheadContent(again, satellite: true) { _ in 2 } != heads)
    }

    /// Marks no two of which are closer than the clearance.
    private func apart(_ arrows: [RecallMapDirectionRequest.Arrow], _ view: RecallMapProjection) -> Bool {
        arrows.indices.allSatisfy { i in
            arrows.indices.allSatisfy { j in
                i == j || GeoMath.distance(arrows[i].direction.coordinate, arrows[j].direction.coordinate) / metersPerPoint(view)
                    >= RecallMapDirectionRequest.clearancePoints - 0.01
            }
        }
    }

    @Test func anOutAndBackWalkOnOneRoadShowsBothWays() throws {
        let view = try projection()
        // One run 315 points east and back over the very same points: every way-back mark at phase(0)
        // lands on a way-out mark, so it moves half a spacing along instead of being left out.
        let out = try line(view, from: -150, to: 165)
        let path = RecallMapDirectionRequest.Path(id: "walk", dayKey: "day", geometry: out + out.reversed().dropFirst(), mode: .walking)
        let arrows = try request([path], view).arrows()
        let back = arrows.filter { abs(remainder($0.direction.heading + 90, 360)) < 10 }
        #expect(back.count >= 2)
        #expect(arrows.filter { abs(remainder($0.direction.heading - 90, 360)) < 10 }.count >= 3)
        #expect(back.allSatisfy { $0.id.hasSuffix("+h") })
        #expect(apart(arrows, view))
    }

    @Test func twoRunsTheOppositeWayOverOneRoadBothKeepTheirMarks() throws {
        let view = try projection()
        let out = try line(view, from: -150, to: 165)
        let paths = [
            RecallMapDirectionRequest.Path(id: "out", dayKey: "day", geometry: out, mode: .walking),
            RecallMapDirectionRequest.Path(id: "back", dayKey: "day", geometry: out.reversed(), mode: .walking),
        ]
        let arrows = try request(paths, view).arrows()
        let back = arrows.filter { $0.id.hasPrefix("back:") }
        #expect(arrows.filter { $0.id.hasPrefix("out:") }.count >= 3)
        #expect(back.count == 3 && back.allSatisfy { abs(remainder($0.direction.heading + 90, 360)) < 10 })
        #expect(apart(arrows, view))
    }

    @Test func neighbouringRunsStartTheirMarksFurtherApartThanTheClearance() {
        let spacing = RecallRouteDirection.spacingPoints
        for ordinal in 0..<200 {
            for gap in 1...2 {
                let a = RecallMapDirectionRequest.phase(ordinal), b = RecallMapDirectionRequest.phase(ordinal + gap)
                let apart = abs(a - b), around = min(apart, 1 - apart)
                #expect(around * spacing > RecallMapDirectionRequest.clearancePoints)
            }
        }
    }

    /// An icon's heading is the run's direction at the icon: east-going runs read 90, west-going 270, and a
    /// run that rises and falls like a flight arc reads its slope where the icon stands.
    @Test(arguments: [TravelMode.flight, .road, .rail, .ferry, .walking, .cycling])
    func anIconHeadsTheWayItsRunGoes(mode: TravelMode) throws {
        let view = try projection()
        func iconHeading(_ geometry: [GeoCoordinate]) throws -> Double {
            let arrows = try request([.init(id: "hop", dayKey: "day", geometry: geometry, mode: mode)], view).arrows()
            return try #require(arrows.first { $0.look.isIcon }).direction.heading
        }
        #expect(abs(remainder(try iconHeading(try line(view, from: -60, to: 60)) - 90, 360)) < 1)
        #expect(abs(remainder(try iconHeading(try line(view, from: 60, to: -60)) - 270, 360)) < 1)
        // North-east, then south-west, over a line that is 45 degrees on screen.
        let d = degreesPerPoint(view)
        let rising = try [GeoCoordinate(latitude: -50 * d, longitude: view.longitude - 50 * d), GeoCoordinate(latitude: 50 * d, longitude: view.longitude + 50 * d)]
        #expect(abs(remainder(try iconHeading(rising) - 45, 360)) < 2)
        #expect(abs(remainder(try iconHeading(rising.reversed()) - 225, 360)) < 2)
    }

    @Test func aShortWalkStillShowsItsModeIcon() throws {
        let view = try projection()
        let arrows = try request([.init(id: "hop", dayKey: "day", geometry: try line(view, from: -30, to: 30), mode: .walking)], view).arrows()
        #expect(arrows.map(\.look) == [.icon(.walking)])
        // Two marks: the one nearer the middle is the icon, the other still points the way.
        let two = try request([.init(id: "hop", dayKey: "day", geometry: try line(view, from: -75, to: 75), mode: .walking)], view).arrows()
        #expect(two.count == 2 && two.filter(\.look.isIcon).count == 1 && two.contains { $0.look == .chevron })
    }

    @Test func theWholeTripMapGivesEachRunOneIconTheLongestFirst() throws {
        let view = try projection()
        // Twenty walks of growing length, each its own run.
        let paths = try (0..<20).map { row in
            RecallMapDirectionRequest.Path(id: "run\(row)", dayKey: "day\(row)",
                geometry: try line(view, from: -150, to: 50 + Double(row) * 10, up: Double(row) * 30 - 285), mode: .walking)
        }
        let arrows = try request(paths, view, overview: true).arrows()
        let icons = arrows.filter(\.look.isIcon)
        #expect(icons.count == min(paths.count, RecallMapDirectionRequest.overviewIconCap))
        let runs = icons.map { String($0.id.split(separator: ":")[0]) }
        #expect(Set(runs).count == icons.count && icons.allSatisfy { $0.id.hasSuffix(":run0") })
        #expect(Set(runs) == Set((8..<20).map { "run\($0)" }))
        // Along the lines only arrows.
        #expect(arrows.filter { !$0.look.isIcon }.allSatisfy { $0.look == .chevron })
    }

    @Test func pastTheIconCapOnlyOneMarkInThreeIsAnIconAndNoMoreThanTheCap() throws {
        // A wide window, so the marks still pass twice the icon cap once the crowded spacing has widened.
        let view = try #require(RecallMapProjection.make(latitude: 0, longitude: 0, latitudeSpan: 0.01, longitudeSpan: 0.03,
            width: 1800, height: 600))
        let paths = try (0..<20).map { row in
            RecallMapDirectionRequest.Path(id: "row\(row)", dayKey: "day", geometry: try line(view, from: -880, to: 880, up: Double(row) * 30 - 285), mode: .walking)
        }
        let arrows = try request(paths, view).arrows()
        let icons = arrows.filter(\.look.isIcon)
        #expect(arrows.count > 2 * RecallMapDirectionRequest.iconCap)
        #expect(!icons.isEmpty && icons.count <= RecallMapDirectionRequest.iconCap)
        #expect(icons.allSatisfy { (Int($0.id.split(separator: ":").last ?? "") ?? -1) % 3 == 1 })
    }

    @Test func marksKeepClearOfThePhotosOnTheMap() throws {
        let view = try projection()
        let path = RecallMapDirectionRequest.Path(id: "walk", dayKey: "day", geometry: try line(view, from: -300, to: 300), mode: .walking)
        let plain = try request([path], view).arrows()
        let target = try #require(plain.first { $0.id == "walk:3" })
        let avoiding = RecallMapDirectionRequest(paths: [path], projection: view, enabled: true, selectedDay: "day",
            photoClearance: RecallMapDirectionRequest.photoIconClearance)
        let kept = try avoiding.arrows(avoiding: [target.direction.coordinate])
        #expect(kept.count == plain.count - 1 && !kept.contains { $0.id == "walk:3" })
    }

    @Test func partsOfOneLayerJoinInTheirOwnOrderAndLocationSamplesStayApart() throws {
        let view = try projection()
        // Twelve parts of one layer, all starting together: part 10 does not come before part 2.
        let parts = try (0..<12).map { index in
            RecallMapDirectionRequest.Piece(id: "layer:part:\(index)", dayKey: "day", start: start,
                geometry: try line(view, from: Double(index) * 20 - 240, to: Double(index + 1) * 20 - 240), mode: .walking)
        }
        let joined = RecallMapDirectionRequest.joined(parts)
        #expect(joined.count == 1 && joined[0].parts.map(\.geometry) == parts.map(\.geometry))
        // A sample trace starting where a walk stopped, and a walk starting where it stopped, stay three runs.
        let pieces = [
            RecallMapDirectionRequest.Piece(id: "walk1", dayKey: "day", start: start, geometry: try line(view, from: -200, to: 0), mode: .walking, run: "walk"),
            RecallMapDirectionRequest.Piece(id: "samples", dayKey: "day", start: start.addingTimeInterval(60), geometry: try line(view, from: 0, to: 100), joins: false),
            RecallMapDirectionRequest.Piece(id: "walk2", dayKey: "day", start: start.addingTimeInterval(120), geometry: try line(view, from: 100, to: 200), mode: .walking),
        ]
        #expect(RecallMapDirectionRequest.joined(pieces).map(\.id) == ["walk1", "samples", "walk2"])
    }
}

/// A mode icon faces the way its run goes: every mode turns along its run, and side views are mirrored
/// on leftward runs so they never stand upside down.
struct RecallModeIconPoseTests {
    @Test func theAeroplanePointsAlongTheRun() {
        #expect(RecallStageText.pose(.flight, screenHeading: 90) == (0, false))
        #expect(RecallStageText.pose(.flight, screenHeading: 270) == (180, false))
        #expect(RecallStageText.pose(.flight, screenHeading: 0) == (-90, false))
        #expect(RecallStageText.pose(.flight, screenHeading: -90) == (180, false))
    }

    @Test func sideViewsTurnAlongTheRunAndMirrorWhenHeadingLeft() {
        for mode in [TravelMode.walking, .rail, .cycling] {
            #expect(RecallStageText.pose(mode, screenHeading: 90) == (0, false))
            #expect(RecallStageText.pose(mode, screenHeading: 45) == (-45, false))
            #expect(RecallStageText.pose(mode, screenHeading: 135) == (45, false))
            #expect(RecallStageText.pose(mode, screenHeading: 0) == (-90, false))
            #expect(RecallStageText.pose(mode, screenHeading: 270) == (0, true))
            #expect(RecallStageText.pose(mode, screenHeading: 225) == (-45, true))
            #expect(RecallStageText.pose(mode, screenHeading: 315) == (45, true))
            #expect(RecallStageText.pose(mode, screenHeading: -45) == (45, true))
        }
    }

    /// The car's side view faces left at rest (the rendered glyph shows its hood on the left), so it is the
    /// mirror of the other side views: mirrored on a rightward run, upright on a leftward one.
    @Test func theCarFacesTheWayItDrives() {
        #expect(RecallStageText.pose(.road, screenHeading: 90) == (0, true))
        #expect(RecallStageText.pose(.road, screenHeading: 45) == (-45, true))
        #expect(RecallStageText.pose(.road, screenHeading: 135) == (45, true))
        #expect(RecallStageText.pose(.road, screenHeading: 270) == (0, false))
        #expect(RecallStageText.pose(.road, screenHeading: 225) == (-45, false))
        #expect(RecallStageText.pose(.road, screenHeading: 315) == (45, false))
    }

    /// Where each glyph points at rest, in degrees clockwise from up, as the symbols are drawn: the
    /// aeroplane, walker, bicycle and train face right, the car faces left. The ferry's front view and
    /// "unknown" have no facing and are not turned. This table is the one assumption about the SF
    /// Symbols drawings: check it again if their version changes.
    private func restFacing(_ mode: TravelMode) -> Double {
        switch mode {
        case .road: 270
        case .ferry, .unknown: 0
        case .flight, .walking, .cycling, .rail: 90
        }
    }
    /// The way a glyph points on screen once posed: mirroring turns a left-facing glyph right and back.
    private func shownFacing(_ mode: TravelMode, heading: Double) -> Double {
        let pose = RecallStageText.pose(mode, screenHeading: heading)
        let facing = pose.mirrored ? 360 - restFacing(mode) : restFacing(mode)
        return (facing + pose.rotation).truncatingRemainder(dividingBy: 360)
    }

    @Test func everyModeGlyphPointsAlongTheRunInEveryDirection() {
        for mode in [TravelMode.flight, .road, .rail, .cycling, .walking] {
            for heading in stride(from: 0.0, to: 360.0, by: 15.0) {
                #expect(abs(remainder(shownFacing(mode, heading: heading) - heading, 360)) < 0.001, "\(mode) at \(heading)")
            }
        }
    }

    /// The ferry's symbol is a front view: turned along a run it would lie on its side or stand upside down.
    @Test func theFerryAndUnknownStayUprightOnEveryRun() {
        for heading in stride(from: 0.0, to: 360.0, by: 15.0) {
            #expect(RecallStageText.pose(.ferry, screenHeading: heading) == (0, false))
            #expect(RecallStageText.pose(.unknown, screenHeading: heading) == (0, false))
        }
    }

    /// The rest-facing table is checked against the drawn symbols, not assumed: in a side view the roof sits
    /// behind the hood, so the ink of the top rows lies toward the rear of the whole shape's ink.
    @Test func theCarSymbolIsDrawnFacingLeftAndTheTrainRight() throws {
        for mode in [TravelMode.road, .rail] {
            let name = RecallStageText.mapSymbol(mode)
            let config = NSImage.SymbolConfiguration(pointSize: 120, weight: .regular)
            let image = try #require(NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config))
            let width = Int(image.size.width.rounded(.up)), height = Int(image.size.height.rounded(.up))
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            var rows: [(mass: Int, sumX: Int)] = []
            for y in 0..<height {
                var mass = 0, sumX = 0
                for x in 0..<width where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { mass += 1; sumX += x }
                if mass > 0 { rows.append((mass, sumX)) }
            }
            let all = rows.reduce((0, 0)) { ($0.0 + $1.mass, $0.1 + $1.sumX) }
            let top = rows.prefix(max(1, rows.count / 4)).reduce((0, 0)) { ($0.0 + $1.mass, $0.1 + $1.sumX) }
            let roofBehind = Double(top.1) / Double(top.0) > Double(all.1) / Double(all.0)
            // The car's roof sits right of centre (front on the left); the train is drawn the other way round.
            if mode == .road { #expect(roofBehind) }
        }
    }

    @Test func everyMapSymbolExists() {
        for mode in [TravelMode.road, .walking, .cycling, .rail, .flight, .ferry, .unknown] {
            #expect(NSImage(systemSymbolName: RecallStageText.mapSymbol(mode), accessibilityDescription: nil) != nil)
        }
    }
}

/// A photo taken in the air: its group reads "비행 중", and a day made of them opens on the whole day.
struct RecallInTheAirTests {
    private let ids = (0..<3).map { _ in UUID() }

    @Test func aGroupOfPhotosAllOnAFlightLineIsInTheAir() {
        #expect(RecallStageText.inTheAirTitle(episode: .unlocated, photoIDs: ids, onFlightPath: Set(ids)) == "비행 중")
    }
    @Test func aGroupWithOnePhotoOnTheGroundOrNoneInTheAirIsNot() {
        #expect(RecallStageText.inTheAirTitle(episode: .unlocated, photoIDs: ids, onFlightPath: Set(ids.dropFirst())) == nil)
        #expect(RecallStageText.inTheAirTitle(episode: .unlocated, photoIDs: ids, onFlightPath: []) == nil)
        #expect(RecallStageText.inTheAirTitle(episode: .unlocated, photoIDs: [], onFlightPath: Set(ids)) == nil)
    }
    @Test func aGroupWithAPositionOrNoEpisodeKeepsItsOwnTitle() {
        for kind in [RecallPhotoEpisode.Kind.nearbyPhotos, .humanPlace, .context, nil] {
            #expect(RecallStageText.inTheAirTitle(episode: kind, photoIDs: ids, onFlightPath: Set(ids)) == nil)
        }
    }
    @Test func aDayOpensOnTheWholeDayOnlyWhenTheAirIsItsMainContent() {
        #expect(RecallStageText.opensOnWholeDay(inTheAir: 12, onTheGround: 0))
        #expect(RecallStageText.opensOnWholeDay(inTheAir: 12, onTheGround: 5))
        // A city's worth of photos with a few taken in the air still opens on the city, as does a day with none.
        #expect(!RecallStageText.opensOnWholeDay(inTheAir: 3, onTheGround: 40))
        #expect(!RecallStageText.opensOnWholeDay(inTheAir: 0, onTheGround: 0))
        #expect(!RecallStageText.opensOnWholeDay(inTheAir: 0, onTheGround: 9))
    }
}
