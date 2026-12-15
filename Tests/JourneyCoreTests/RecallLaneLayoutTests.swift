import Foundation
import Testing
@testable import JourneyCore

struct RecallLaneLayoutTests {
    let latitude = 37.5, longitude = 20.0
    /// About two ground metres per screen point at this latitude.
    var unit: Double { unit(metresPerPoint: 2) }
    func unit(metresPerPoint: Double) -> Double { metresPerPoint / (40_075_016.686 * cos(latitude * .pi / 180)) }
    let ten = Date(timeIntervalSince1970: 1_700_000_000)

    /// A point `east` and `north` metres from the origin.
    func at(east: Double, north: Double = 0) throws -> GeoCoordinate {
        try GeoCoordinate(latitude: latitude + north / 110_540, longitude: longitude + east / (111_320 * cos(latitude * .pi / 180)))
    }
    /// A straight road east, one point every 25 m.
    func road(from: Double, to: Double, north: Double = 0) throws -> [GeoCoordinate] {
        let steps = Int(abs(to - from) / 25)
        return try (0...steps).map { try at(east: from + (to - from) * Double($0) / Double(steps), north: north) }
    }
    func line(_ id: String, hours: Double, _ geometry: [GeoCoordinate]) -> RecallLaneLayout.Line {
        RecallLaneLayout.Line(id: id, start: ten.addingTimeInterval(hours * 3_600), end: ten.addingTimeInterval(hours * 3_600 + 1_200), geometry: geometry)
    }
    /// How far north of the road a drawn point lies, in screen points of the zoom step.
    func sideways(_ point: GeoCoordinate) throws -> Double {
        let road = RecallLineHitIndex.mercator(try at(east: 0)).y, here = RecallLineHitIndex.mercator(point).y
        return (road - here) / unit
    }
    /// The drawn point nearest `east` metres along.
    func point(_ geometry: [GeoCoordinate], east: Double) throws -> GeoCoordinate {
        let target = try at(east: east).longitude
        return geometry.min { abs($0.longitude - target) < abs($1.longitude - target) }!
    }

    @Test func twoPassesOnOneStraightRoadGetTwoParallelLanes() throws {
        let out = line("out", hours: 0, try road(from: 0, to: 1_000))
        let back = line("back", hours: 2, try road(from: 1_000, to: 0))
        let lanes = RecallLaneLayout.lanes([out, back], unit: unit)
        let a = try #require(lanes["out"]), b = try #require(lanes["back"])
        let spacing = RecallLaneLayout.Settings().spacing
        // Along the middle of the road the two lanes keep one spacing apart, on either side of it.
        for east in stride(from: 200.0, through: 800, by: 100) {
            let left = try sideways(point(a, east: east)), right = try sideways(point(b, east: east))
            #expect(abs(left - right) > spacing * 0.95 && abs(left - right) < spacing * 1.05)
            #expect(abs(left + right) < 0.05)
        }
        // The same way twice: still two lanes, the earlier pass on the same side as before.
        let again = line("again", hours: 2, try road(from: 0, to: 1_000))
        let same = RecallLaneLayout.lanes([out, again], unit: unit)
        let first = try sideways(point(#require(same["out"]), east: 500)), second = try sideways(point(#require(same["again"]), east: 500))
        #expect(first * second < 0)
        #expect((first > 0) == (try sideways(point(a, east: 500)) > 0))
    }

    @Test func twoPassesALittleApartEndUpOneLaneApart() throws {
        let spacing = RecallLaneLayout.Settings().spacing
        // Two and a half points apart (five metres here), the later pass on either side of the earlier,
        // either way along the road: the drawn lanes are one spacing apart, not a spacing plus the gap.
        for north in [5.0, -5.0] {
            for back in [false, true] {
                let out = line("out", hours: 0, try road(from: 0, to: 1_000))
                let later = line("later", hours: 2, try back ? road(from: 1_000, to: 0, north: north) : road(from: 0, to: 1_000, north: north))
                let lanes = RecallLaneLayout.lanes([out, later], unit: unit)
                let a = try #require(lanes["out"]), b = try #require(lanes["later"])
                for east in stride(from: 200.0, through: 800, by: 150) {
                    let gap = abs(try sideways(point(a, east: east)) - sideways(point(b, east: east)))
                    #expect(abs(gap - spacing) < 0.2, "north \(north) back \(back) east \(east): \(gap)")
                }
            }
        }
    }

    @Test func aTrackAndARouteOfTheSameTimeGetNoLanes() throws {
        // One movement drawn twice (its recorded track and the road route for it) is not two passes.
        let track = RecallLaneLayout.Line(id: "track", start: ten, end: ten.addingTimeInterval(1_800), geometry: try road(from: 0, to: 1_000, north: 2))
        let route = RecallLaneLayout.Line(id: "route", start: ten.addingTimeInterval(60), end: ten.addingTimeInterval(1_700), geometry: try road(from: 0, to: 1_000))
        #expect(RecallLaneLayout.lanes([track, route], unit: unit).isEmpty)
        // A recorded track that went out and came back is still two passes of its road.
        let loop = RecallLaneLayout.Line(id: "loop", start: ten, end: ten.addingTimeInterval(3_600),
            geometry: try road(from: 0, to: 1_000) + road(from: 1_000, to: 0).dropFirst())
        #expect(RecallLaneLayout.lanes([loop], unit: unit)["loop"] != nil)
    }

    @Test func aCrossingGetsNoLanes() throws {
        let east = line("east", hours: 0, try road(from: -500, to: 500))
        let north = line("north", hours: 1, try (0...40).map { try at(east: 0, north: -500 + Double($0) * 25) })
        #expect(RecallLaneLayout.lanes([east, north], unit: unit).isEmpty)
    }

    @Test func aPassThatSharesOnlyThirtyMetresDoesNotShift() throws {
        let main = line("main", hours: 0, try road(from: 0, to: 1_000))
        // Up from the south, thirty metres along the road, and on north.
        let touch = line("touch", hours: 1, try [at(east: 500, north: -400), at(east: 500, north: 0), at(east: 530, north: 0), at(east: 530, north: 400)])
        #expect(RecallLaneLayout.lanes([main, touch], unit: unit).isEmpty)
        // Zoomed to the street, where thirty metres are sixty points, the ground floor still holds.
        #expect(RecallLaneLayout.lanes([main, touch], unit: unit(metresPerPoint: 0.5)).isEmpty)
        // A shared stretch past it does get lanes at that zoom.
        let longer = line("longer", hours: 1, try [at(east: 400, north: -400), at(east: 400, north: 0), at(east: 600, north: 0), at(east: 600, north: 400)])
        #expect(!RecallLaneLayout.lanes([main, longer], unit: unit(metresPerPoint: 0.5)).isEmpty)
    }

    @Test func onlyTheSharedStretchMovesAndTheRestIsDrawnAsItWas() throws {
        let long = try road(from: 0, to: 2_000)
        let main = line("main", hours: 0, long)
        // Along the first kilometre, then away north.
        let partly = line("partly", hours: 1, try road(from: 0, to: 1_000) + [at(east: 1_000, north: 800)])
        let drawn = try #require(RecallLaneLayout.lanes([main, partly], unit: unit)["main"])
        #expect(abs(try sideways(point(drawn, east: 500))) > 1)
        // Past the shared stretch and its short ease, the line is its own points.
        #expect(abs(try sideways(point(drawn, east: 1_300))) == 0)
        #expect(drawn.last == long.last)
        // The ease is short and smooth: no step jumps more than a lane between neighbouring points.
        let offsets = try drawn.map(sideways)
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { abs($0 - $1) <= RecallLaneLayout.Settings().spacing })
    }

    @Test func aLineThatComesBackAlongItselfIsTwoPasses() throws {
        let geometry = try road(from: 0, to: 1_000) + road(from: 1_000, to: 0).dropFirst()
        let lanes = RecallLaneLayout.lanes([line("loop", hours: 0, geometry)], unit: unit)
        let drawn = try #require(lanes["loop"])
        let half = drawn.count / 2
        let outward = try sideways(point(Array(drawn[..<half]), east: 400)), homeward = try sideways(point(Array(drawn[half...]), east: 400))
        #expect(outward * homeward < 0)
        #expect(abs(outward - homeward) > RecallLaneLayout.Settings().spacing * 0.9)
    }

    @Test func lanesStayPutWhilePanningWithinAZoomStep() throws {
        let here = try #require(RecallMapProjection.make(latitude: latitude, longitude: longitude, latitudeSpan: 0.02, longitudeSpan: 0.025, width: 900, height: 600))
        // MapKit reports a slightly different span after a pan; the zoom step holds.
        let panned = try #require(RecallMapProjection.make(latitude: latitude + 0.004, longitude: longitude + 0.006, latitudeSpan: 0.0201, longitudeSpan: 0.0251,
            width: 900, height: 600, previous: here))
        let unit = try #require(RecallLaneLayout.unit(here))
        #expect(RecallLaneLayout.unit(panned) == unit)
        let lines = [line("out", hours: 0, try road(from: 0, to: 1_000)), line("back", hours: 2, try road(from: 1_000, to: 0))]
        let first = RecallLaneLayout.lanes(lines, unit: unit), second = RecallLaneLayout.lanes(lines, unit: try #require(RecallLaneLayout.unit(panned)))
        #expect(!first.isEmpty && first == second)
        // Zoomed in a step, the lanes are laid out again, the same few points apart on the new scale.
        let closer = try #require(RecallMapProjection.make(latitude: latitude, longitude: longitude, latitudeSpan: 0.005, longitudeSpan: 0.00625, width: 900, height: 600))
        #expect(try #require(RecallLaneLayout.unit(closer)) < unit / 2)
    }

    @Test func aPartOfALineByLengthEndsOnTheLine() throws {
        // A lane cut to part of its time (a chosen pass's glow): its ends lie on the line.
        let line = try road(from: 0, to: 1_000)
        let part = GeoMath.portion(line, from: 0.25, to: 0.5)
        #expect(abs(GeoMath.distance(try #require(part.first), try at(east: 250))) < 1)
        #expect(abs(GeoMath.distance(try #require(part.last), try at(east: 500))) < 1)
        #expect(part.count == 12)
        #expect(GeoMath.portion(line, from: 0.6, to: 0.4).isEmpty)
    }

    @Test func theHitIndexListsEveryPassNearThePointer() throws {
        let out = try road(from: 0, to: 1_000), back = try road(from: 1_000, to: 0, north: 3)
        let loop = try road(from: 0, to: 1_000, north: 300) + road(from: 1_000, to: 0, north: 303).dropFirst()
        let index = try RecallLineHitIndex(lines: [.init(id: "out", dayNumber: 1, geometry: out), .init(id: "back", dayNumber: 1, geometry: back),
            .init(id: "loop", dayNumber: 2, geometry: loop)])
        let radius = 10 * unit
        let pair = index.hits(near: try at(east: 500, north: 1), radius: radius)
        #expect(Set(pair.map(\.id)) == ["out", "back"])
        #expect(pair[0].sameWay(as: pair[1]) == false)
        // One line along a road and back: two passes of it.
        let twice = index.hits(near: try at(east: 500, north: 301), radius: radius)
        #expect(twice.map(\.id) == ["loop", "loop"])
        #expect(index.hits(near: try at(east: 500, north: 150), radius: radius).isEmpty)
    }

    // MARK: - Several days over one road

    /// Ground metres east and north of the origin, for measuring against a road in points.
    func local(_ c: GeoCoordinate) -> (east: Double, north: Double) {
        ((c.longitude - longitude) * 111_320 * cos(latitude * .pi / 180), (c.latitude - latitude) * 110_540)
    }
    /// The drawn line as points every `step` metres along it, in local metres.
    func dense(_ geometry: [GeoCoordinate], step: Double = 5) -> [(east: Double, north: Double)] {
        let p = geometry.map(local)
        var out: [(east: Double, north: Double)] = []
        for (a, b) in zip(p, p.dropFirst()) {
            let length = ((b.east - a.east) * (b.east - a.east) + (b.north - a.north) * (b.north - a.north)).squareRoot()
            let n = max(1, Int((length / step).rounded(.up)))
            for k in 0..<n { let t = Double(k) / Double(n); out.append((a.east + (b.east - a.east) * t, a.north + (b.north - a.north) * t)) }
        }
        if let last = p.last { out.append(last) }
        return out
    }
    /// How many screen points to the left of a road that goes east `east` metres and then north `north`
    /// metres (north 0: a straight road east) a point lies, and how far along the road its nearest place is.
    func offsetAndAlong(_ point: (east: Double, north: Double), east: Double, north: Double) -> (offset: Double, along: Double) {
        let legs: [((Double, Double), (Double, Double))] = north > 0 ? [((0, 0), (east, 0)), ((east, 0), (east, north))] : [((0, 0), (east, 0))]
        var best: (distance: Double, offset: Double, along: Double)?
        var travelled = 0.0
        for (a, b) in legs {
            let d = (b.0 - a.0, b.1 - a.1), length = (d.0 * d.0 + d.1 * d.1).squareRoot()
            let t = max(0, min(1, ((point.east - a.0) * d.0 + (point.north - a.1) * d.1) / (length * length)))
            let q = (a.0 + d.0 * t, a.1 + d.1 * t)
            let r = (point.east - q.0, point.north - q.1)
            let distance = (r.0 * r.0 + r.1 * r.1).squareRoot()
            // Left of the way travelled: the cross product of the leg's direction with the offset.
            let side = (d.0 * r.1 - d.1 * r.0) >= 0 ? 1.0 : -1.0
            if best == nil || distance < best!.distance { best = (distance, side * distance, travelled + t * length) }
            travelled += length
        }
        return (best!.offset / 2, best!.along)
    }
    /// A drawn line's offset from the road (points to the left) at each `along` metres.
    func offsets(_ drawn: [GeoCoordinate], alongs: [Double], east: Double, north: Double = 0) -> [Double] {
        let samples = dense(drawn).map { offsetAndAlong($0, east: east, north: north) }
        return alongs.map { target in samples.min { abs($0.along - target) < abs($1.along - target) }!.offset }
    }
    func corner(_ from: Double, _ to: Double, east: Double = 1_000, north: Double = 1_000, reverse: Bool = false) throws -> [GeoCoordinate] {
        let legEast = try road(from: 0, to: east), legNorth = try (0...Int(north / 25)).map { try at(east: east, north: Double($0) * 25) }
        let way = legEast + legNorth.dropFirst()
        return reverse ? way.reversed() : way
    }

    @Test func threeDaysOverOneRoadKeepTheirOwnLanes() throws {
        let spacing = RecallLaneLayout.Settings().spacing
        let lines = try (0..<3).map { line("day\($0 + 1)", hours: Double($0) * 24, try road(from: 0, to: 2_000)) }
        let lanes = RecallLaneLayout.lanes(lines, unit: unit)
        let drawn = (1...3).map { lanes["day\($0)"] ?? lines[$0 - 1].geometry }
        let alongs = Array(stride(from: 200.0, through: 1_800, by: 100))
        let o = drawn.map { offsets($0, alongs: alongs, east: 2_000) }
        for k in alongs.indices {
            // The earliest day on the right, the latest on the left, one lane width apart, the middle one on the road.
            #expect(o[0][k] < o[1][k] && o[1][k] < o[2][k], "along \(alongs[k]): \(o.map { $0[k] })")
            #expect(o[1][k] - o[0][k] >= spacing * 0.95 && o[2][k] - o[1][k] >= spacing * 0.95, "along \(alongs[k]): \(o.map { $0[k] })")
            #expect(abs(o[1][k]) < 0.2)
        }
        // Leaving a day out does not move the others to the other side: day 1 stays right of day 3.
        let two = RecallLaneLayout.lanes([lines[0], lines[2]], unit: unit)
        let a = offsets(two["day1"] ?? lines[0].geometry, alongs: [1_000], east: 2_000)[0], b = offsets(two["day3"] ?? lines[2].geometry, alongs: [1_000], east: 2_000)[0]
        #expect(a < b && b - a >= spacing * 0.95)
    }

    @Test func threeDaysNeverCrossAtABend() throws {
        let spacing = RecallLaneLayout.Settings().spacing
        let lines = try (0..<3).map { line("day\($0 + 1)", hours: Double($0) * 24, try corner(0, 1)) }
        let lanes = RecallLaneLayout.lanes(lines, unit: unit)
        let drawn = (1...3).map { lanes["day\($0)"] ?? lines[$0 - 1].geometry }
        let alongs = Array(stride(from: 150.0, through: 1_850, by: 25))
        let o = drawn.map { offsets($0, alongs: alongs, east: 1_000, north: 1_000) }
        for k in alongs.indices {
            #expect(o[0][k] < o[1][k] && o[1][k] < o[2][k], "along \(alongs[k]): \(o.map { $0[k] })")
            // Past the corner's mitre the lanes are as far apart as on the straight (a little less is the corner's inside).
            #expect(o[1][k] - o[0][k] >= spacing * 0.8 && o[2][k] - o[1][k] >= spacing * 0.8, "along \(alongs[k]): \(o.map { $0[k] })")
        }
    }

    @Test func aDayThatLeavesTheRoadTapersBackToItsOwnLine() throws {
        let spacing = RecallLaneLayout.Settings().spacing
        let long = line("long", hours: 0, try road(from: 0, to: 2_000))
        let partly = line("partly", hours: 24, try road(from: 0, to: 1_000) + [at(east: 1_000, north: 800)])
        let lanes = RecallLaneLayout.lanes([long, partly], unit: unit)
        let a = try #require(lanes["long"]), b = try #require(lanes["partly"])
        let alongs = Array(stride(from: 200.0, through: 800, by: 100))
        let oa = offsets(a, alongs: alongs, east: 2_000), ob = offsets(b, alongs: alongs, east: 2_000)
        for k in alongs.indices { #expect(ob[k] - oa[k] >= spacing * 0.95, "along \(alongs[k])") }
        // Past the end of the shared stretch the long day is back on its road, never pushed away for good.
        #expect(abs(offsets(a, alongs: [1_500], east: 2_000)[0]) < 0.05)
        // And neither line jumps more than a lane between neighbouring points.
        for drawn in [a, b] {
            let sideways = try drawn.map(sideways)
            #expect(zip(sideways, sideways.dropFirst()).allSatisfy { abs($0 - $1) <= spacing * 1.01 || abs($0) > 100 || abs($1) > 100 })
        }
    }

    @Test func twoDaysMatchedSeparatelyAlongOneRoadAreStillALaneApart() throws {
        // Each day's road match wobbles a few metres either side of the road, differently.
        let spacing = RecallLaneLayout.Settings().spacing
        func wobble(_ phase: Double, amplitude: Double) throws -> [GeoCoordinate] {
            try (0...80).map { try at(east: Double($0) * 25, north: amplitude * sin(Double($0) / 3 + phase)) }
        }
        let day1 = line("day1", hours: 0, try wobble(0, amplitude: 3)), day2 = line("day2", hours: 24, try wobble(2, amplitude: 3))
        let lanes = RecallLaneLayout.lanes([day1, day2], unit: unit)
        let a = try #require(lanes["day1"]), b = try #require(lanes["day2"])
        // However the two wander, every place along the shared stretch has them at least ~3 points apart.
        let alongs = Array(stride(from: 150.0, through: 1_850, by: 25))
        let oa = offsets(a, alongs: alongs, east: 2_000), ob = offsets(b, alongs: alongs, east: 2_000)
        for k in alongs.indices { #expect(abs(oa[k] - ob[k]) >= 3.0, "along \(alongs[k]): \(oa[k]) \(ob[k]) spacing \(spacing)") }
    }

    @Test func outAndBackOnOneDayAndAnotherDayLaterAreThreeLanes() throws {
        let spacing = RecallLaneLayout.Settings().spacing
        let loop = line("loop", hours: 0, try road(from: 0, to: 1_000) + road(from: 1_000, to: 0).dropFirst())
        let later = line("later", hours: 30, try road(from: 0, to: 1_000))
        let lanes = RecallLaneLayout.lanes([loop, later], unit: unit)
        let drawn = try #require(lanes["loop"]), other = try #require(lanes["later"])
        let half = drawn.count / 2
        let alongs = Array(stride(from: 200.0, through: 800, by: 100))
        let out = offsets(Array(drawn[..<half]), alongs: alongs, east: 1_000), back = offsets(Array(drawn[half...]), alongs: alongs, east: 1_000)
        let third = offsets(other, alongs: alongs, east: 1_000)
        for k in alongs.indices {
            let values = [out[k], back[k], third[k]].sorted()
            #expect(values[1] - values[0] >= spacing * 0.95 && values[2] - values[1] >= spacing * 0.95, "along \(alongs[k]): \([out[k], back[k], third[k]])")
        }
    }

    /// A trip's lines at a street's zoom are far more than can be compared; the window the camera sits in
    /// keeps the comparison to what is near it, so the road in view still gets its lanes.
    @Test func aWindowKeepsTheLayoutToWhatIsNearTheCamera() throws {
        let spacing = RecallLaneLayout.Settings().spacing
        var lines = [line("day1", hours: 0, try road(from: 0, to: 1_000)), line("day2", hours: 24, try road(from: 0, to: 1_000)),
                     line("day3", hours: 48, try road(from: 1_000, to: 0))]
        // Sixty long straight lines elsewhere: 600 thousand cell pieces at two metres a point.
        for k in 0..<60 {
            lines.append(line("far\(k)", hours: 100 + Double(k), [try at(east: -250_000, north: 20_000 + Double(k) * 2_000), try at(east: 250_000, north: 20_000 + Double(k) * 2_000)]))
        }
        #expect(RecallLaneLayout.lanes(lines, unit: unit).isEmpty, "without a window the layout gives up")
        let window = RecallMapWindow(latitude: latitude, longitude: longitude, latitudeSpan: 0.03, longitudeSpan: 0.04)
        let lanes = RecallLaneLayout.lanes(lines, unit: unit, window: window)
        // The middle lane stays on the road itself and is left out.
        let a = try #require(lanes["day1"]), b = try lanes["day2"] ?? road(from: 0, to: 1_000), c = try #require(lanes["day3"])
        for east in stride(from: 200.0, through: 800, by: 200) {
            let values = try [sideways(point(a, east: east)), sideways(point(b, east: east)), sideways(point(c, east: east))].sorted()
            #expect(values[1] - values[0] >= spacing * 0.95 && values[2] - values[1] >= spacing * 0.95, "east \(east): \(values)")
        }
        #expect(lanes.keys.allSatisfy { $0.hasPrefix("day") }, "lines away from the window are left as they are")
        // The same window and lines always give the same lanes, and another window with the road well
        // inside it gives the same points for it.
        #expect(RecallLaneLayout.lanes(lines, unit: unit, window: window) == lanes)
        let shifted = RecallMapWindow(latitude: latitude + 0.002, longitude: longitude + 0.004, latitudeSpan: 0.05, longitudeSpan: 0.06)
        let other = RecallLaneLayout.lanes(lines, unit: unit, window: shifted)
        for id in ["day1", "day3"] { #expect(other[id] == lanes[id], "\(id) is laid out the same in either window") }
    }

    /// A road shared past the window's edge is laid out as far as the window reaches and is drawn as it was
    /// beyond: lanes ease back to the line itself, they do not carry on across the map.
    @Test func aLineThatLeavesTheWindowIsBackOnItsOwnRoadPastTheEdge() throws {
        // A gently bending road 25 km long, a vertex every 500 m (a straight one would be two points).
        func bend() throws -> [GeoCoordinate] {
            try stride(from: -5_000.0, through: 20_000, by: 500).map { try at(east: $0, north: 1_500 * sin($0 / 4_000)) }
        }
        let day1 = line("day1", hours: 0, try bend()), day2 = line("day2", hours: 24, try bend())
        // 400 points either side of the middle (800 m at two metres a point), and the window's 32-point margin.
        let halfMetres = 800.0, spanDegrees = 2 * halfMetres / (111_320 * cos(latitude * .pi / 180))
        let window = RecallMapWindow(latitude: latitude, longitude: longitude, latitudeSpan: 0.02, longitudeSpan: spanDegrees)
        let lanes = RecallLaneLayout.lanes([day1, day2], unit: unit, window: window)
        let a = try #require(lanes["day1"]), b = try #require(lanes["day2"])
        // Where a drawn point is not one of the line's own, it has been moved sideways.
        func moved(_ drawn: [GeoCoordinate], of line: RecallLaneLayout.Line) -> [Double] {
            drawn.filter { point in !line.geometry.contains(point) }.map { local($0).east }
        }
        let movedA = moved(a, of: day1), movedB = moved(b, of: day2)
        #expect(!movedA.isEmpty && !movedB.isEmpty, "the road in the window gets lanes")
        #expect(movedA.contains { abs($0) < 600 }, "A moved at \(movedA)")
        #expect(movedB.contains { abs($0) < 600 }, "B moved at \(movedB)")
        // Past the box's edge (the window and its 32-point margin), the one 500 m piece that straddles it and
        // the 12 points (24 m) of the ease, both lines are their own points again, on either side.
        let edge = halfMetres + 32 * 2, clear = edge + 500 + 12 * 2 + 10
        #expect((movedA + movedB).allSatisfy { abs($0) <= clear }, "moved out to \((movedA + movedB).map { abs($0) }.max() ?? 0) m, edge \(edge) m")
        // Nothing is cut off: the lines still run the whole 25 km.
        let first = try at(east: -5_000, north: 1_500 * sin(-5_000 / 4_000.0)), last = try at(east: 20_000, north: 1_500 * sin(20_000 / 4_000.0))
        #expect(abs(GeoMath.distance(try #require(a.first), first)) < 1)
        #expect(abs(GeoMath.distance(try #require(a.last), last)) < 1)
    }

    /// Stretches that are only a few lane widths long still get lanes at a zoom where a whole trip is
    /// on the screen, and not at the street, where a shared crossing is much longer in points but short.
    @Test func aSharedStretchOfAFewLaneWidthsGetsLanesAtAnyZoom() throws {
        let coarse = unit(metresPerPoint: 8)
        let main = line("main", hours: 0, try road(from: 0, to: 1_000))
        func across(_ shared: Double) throws -> RecallLaneLayout.Line {
            line("across", hours: 24, try [at(east: 400, north: -400), at(east: 400, north: 0), at(east: 400 + shared, north: 0), at(east: 400 + shared, north: 400)])
        }
        // 150 m is 19 points at 8 m a point: past the 16-point floor, and past the ground floor of 60 m.
        #expect(!RecallLaneLayout.lanes([main, try across(150)], unit: coarse).isEmpty)
        // 100 m is 12 points: three lane widths is not yet a road.
        #expect(RecallLaneLayout.lanes([main, try across(100)], unit: coarse).isEmpty)
        // At 0.5 m a point the ground floor rules: 50 m (100 points) shares nothing, 80 m (160 points) does.
        #expect(RecallLaneLayout.lanes([main, try across(50)], unit: unit(metresPerPoint: 0.5)).isEmpty)
        #expect(!RecallLaneLayout.lanes([main, try across(80)], unit: unit(metresPerPoint: 0.5)).isEmpty)
    }

    @Test func aWindowOnlyClipsWhenItIsNarrowerThanTheWorld() throws {
        #expect(RecallLaneLayout.clips(RecallMapWindow(latitude: 37, longitude: 20, latitudeSpan: 0.02, longitudeSpan: 0.03)))
        #expect(!RecallLaneLayout.clips(RecallMapWindow(latitude: 37, longitude: 20, latitudeSpan: 120, longitudeSpan: 360)))
        #expect(!RecallLaneLayout.clips(RecallMapWindow(latitude: 37, longitude: 20, latitudeSpan: 0, longitudeSpan: 0.03)))
        // A window as wide as the world lays out the same lines the same way as none at all.
        let lines = [line("out", hours: 0, (try road(from: 0, to: 1_000))), line("back", hours: 2, (try road(from: 1_000, to: 0)))]
        let world = RecallMapWindow(latitude: 0, longitude: 0, latitudeSpan: 150, longitudeSpan: 360)
        #expect(RecallLaneLayout.lanes(lines, unit: unit, window: world) == RecallLaneLayout.lanes(lines, unit: unit))
    }

    /// A line about half a world from the map's first line is one line on screen, not cut at the far side.
    @Test func aLongLineAcrossTheFarSideFromTheFirstLineKeepsItsShape() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let arc = RecallConnectorBuilder.path(try GeoCoordinate(latitude: 46, longitude: 10), try GeoCoordinate(latitude: 41, longitude: -70))
        let first = RecallLaneLayout.Line(id: "first", start: t0 - 86_400, end: t0 - 86_000,
            geometry: [try GeoCoordinate(latitude: -25, longitude: 125), try GeoCoordinate(latitude: -24.99, longitude: 125.01)])
        let out = RecallLaneLayout.Line(id: "out", start: t0, end: t0 + 21_600, geometry: arc)
        let back = RecallLaneLayout.Line(id: "back", start: t0 + 864_000, end: t0 + 885_600, geometry: arc.reversed())
        func widest(_ line: [GeoCoordinate]?) -> Double {
            guard let line else { return 0 }
            return zip(line, line.dropFirst()).map { abs($0.longitude - $1.longitude) }.max() ?? 0
        }
        for unit in [1.0 / 1_000, 1.0 / 4_000, 1.0 / 20_000] {
            #expect(widest(RecallLaneLayout.lanes([first, out], unit: unit)["out"]) < 15, "unit \(unit)")
            let both = RecallLaneLayout.lanes([first, out, back], unit: unit)
            #expect(both["out"] != nil && both["back"] != nil, "unit \(unit)")
            #expect(widest(both["out"]) < 15, "unit \(unit)")
            #expect(widest(both["back"]) < 15, "unit \(unit)")
        }
    }
}
