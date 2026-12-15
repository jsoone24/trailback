import Foundation
import Testing

@testable import JourneyCore

/// Synthetic coordinates only: an L-shaped street around a block at a made-up place.
struct RecallEstimateOnLineTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let base = try! GeoCoordinate(latitude: 10, longitude: 20)

    func offset(east: Double, north: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: base.latitude + north / 111_320,
                           longitude: base.longitude + east / (111_320 * cos(base.latitude * .pi / 180)))
    }
    func anchor(_ coordinate: GeoCoordinate, at seconds: TimeInterval) -> PhotoFixFusion.Anchor {
        PhotoFixFusion.Anchor(PhotoFixFusion.Fix(id: UUID(), time: t0.addingTimeInterval(seconds), coordinate: coordinate, camera: "A"))
    }
    func placement(_ from: PhotoFixFusion.Anchor, _ to: PhotoFixFusion.Anchor, fraction: Double) -> PhotoFixFusion.Placement {
        PhotoFixFusion.Placement(coordinate: GeoMath.interpolate(from.coordinate, to.coordinate, fraction: fraction)!,
                                 from: from, to: to, fraction: fraction)
    }

    /// A photo taken in the air was estimated on the straight way between the readings around it; the map
    /// draws the flight bending away from that way, so the pin stands on the drawn line at its nearest point.
    /// A photo no drawn flight covers keeps its estimate.
    @Test func aPhotoTakenInTheAirStandsOnTheDrawnFlight() throws {
        let inAir = UUID(), onGround = UUID()
        let estimate = offset(east: 50_000, north: 0)
        let drawn = [[offset(east: 0, north: 0), offset(east: 50_000, north: 8_000), offset(east: 100_000, north: 0)]]
        let flight = RecallEstimateOnLine.Flight(start: t0, end: t0.addingTimeInterval(3_600), parts: drawn)
        let result = RecallEstimateOnLine.onFlights([inAir: estimate, onGround: estimate],
                                                    flown: [inAir: t0.addingTimeInterval(1_800), onGround: t0.addingTimeInterval(7_200)],
                                                    flights: [flight])
        let stood = try #require(result[inAir])
        // On the drawn line: about 7.9 km north of the straight estimate, not on it.
        #expect(GeoMath.distance(stood, estimate) > 7_000)
        #expect(GeoMath.distance(stood, offset(east: 50_000, north: 8_000)) < 1_500)
        #expect(result[onGround] == estimate)
    }

    @Test func anEstimateBetweenTwoPhotosStandsOnTheDrawnStreetNotAcrossTheBlock() throws {
        // Photo A at the corner's west end, photo B 400 m north of the corner: the street goes east 400 m, then north.
        let a = offset(east: 0, north: 0), corner = offset(east: 400, north: 0), b = offset(east: 400, north: 400)
        let from = anchor(a, at: 0), to = anchor(b, at: 800)
        let id = UUID()
        let street = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(800), geometry: [a, corner, b])
        // Half the time: half of the 800 m along the street is the corner, not the middle of the block.
        let placed = RecallEstimateOnLine.placing([id: placement(from, to, fraction: 0.5)], moved: [:], along: [street])
        #expect(GeoMath.distance(try #require(placed[id]), corner) < 2)
        // A quarter of the time: 200 m east along the first street.
        let early = RecallEstimateOnLine.placing([id: placement(from, to, fraction: 0.25)], moved: [:], along: [street])
        #expect(GeoMath.distance(try #require(early[id]), offset(east: 200, north: 0)) < 2)
    }

    @Test func withNoDrawnLineBetweenTheReadingsTheStraightEstimateStays() throws {
        let a = offset(east: 0, north: 0), b = offset(east: 400, north: 400)
        let from = anchor(a, at: 0), to = anchor(b, at: 800)
        let id = UUID(), straight = placement(from, to, fraction: 0.5)
        // A line at another time, and one at the same time far from both readings.
        let earlier = RecallEstimateOnLine.Line(start: t0.addingTimeInterval(-3600), end: t0.addingTimeInterval(-1800),
                                                geometry: [a, offset(east: 400, north: 0), b])
        let elsewhere = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(800),
                                                  geometry: [offset(east: 0, north: 2000), offset(east: 400, north: 2000)])
        let placed = RecallEstimateOnLine.placing([id: straight], moved: [:], along: [earlier, elsewhere])
        #expect(placed[id] == straight.coordinate)
    }

    @Test func aWayFarLongerThanTheMoveIsNotUsed() throws {
        // Readings 100 m apart; a drawn line that wanders 10 km between them belongs to no such move.
        let a = offset(east: 0, north: 0), b = offset(east: 100, north: 0)
        let from = anchor(a, at: 0), to = anchor(b, at: 120)
        let id = UUID(), straight = placement(from, to, fraction: 0.5)
        let loop = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(120),
            geometry: [a, offset(east: 0, north: 5000), offset(east: 100, north: 5000), b])
        #expect(RecallEstimateOnLine.placing([id: straight], moved: [:], along: [loop])[id] == straight.coordinate)
    }

    @Test func onAnOutAndBackWalkTheEstimateStaysBetweenItsReadingsOnTheWayBack() throws {
        // The day's line goes 1 km east to a turnaround and back; the readings are both on the way back.
        let west = offset(east: 0, north: 0), turn = offset(east: 1000, north: 0)
        let walk = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(2000), geometry: [west, turn, west])
        let from = anchor(offset(east: 800, north: 0), at: 1200), to = anchor(offset(east: 200, north: 0), at: 1800)
        let id = UUID()
        let placed = RecallEstimateOnLine.placing([id: placement(from, to, fraction: 0.5)], moved: [:], along: [walk])
        #expect(GeoMath.distance(try #require(placed[id]), offset(east: 500, north: 0)) < 2)
    }

    @Test func photosAtOneStopKeepTheirStraightEstimate() throws {
        // Two readings 20 m apart at a cafe; a line passing it hours earlier and later is not their way.
        let cafe = offset(east: 0, north: 0)
        let from = anchor(cafe, at: 3600), to = anchor(offset(east: 20, north: 0), at: 6000)
        let id = UUID(), straight = placement(from, to, fraction: 0.5)
        let loop = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(10_000),
            geometry: [offset(east: -500, north: 0), cafe, offset(east: 400, north: 300), offset(east: 20, north: 1), offset(east: 600, north: 0)])
        #expect(RecallEstimateOnLine.placing([id: straight], moved: [:], along: [loop])[id] == straight.coordinate)
    }

    @Test func aStretchTheMapLeavesUndrawnCarriesNoPhoto() throws {
        // A walking route drawn in two parts with a 200 m gap: a moment in the gap keeps the straight estimate.
        let a = offset(east: 0, north: 0), b = offset(east: 600, north: 0)
        let parts = RecallEstimateOnLine.Line.parts([[a, offset(east: 200, north: 0)], [offset(east: 400, north: 0), b]],
                                                    start: t0, end: t0.addingTimeInterval(600))
        #expect(parts.count == 2)
        let from = anchor(a, at: 0), to = anchor(b, at: 600)
        let id = UUID(), middle = placement(from, to, fraction: 0.5)
        #expect(RecallEstimateOnLine.placing([id: middle], moved: [:], along: parts)[id] == middle.coordinate)
        let early = RecallEstimateOnLine.placing([id: placement(from, to, fraction: 0.1)], moved: [:], along: parts)
        #expect(GeoMath.distance(try #require(early[id]), offset(east: 60, north: 0)) < 2)
    }

    @Test func theEstimateFollowsReadingsADrawnRoadMovedAndTwoLinesInARowMakeOneWay() throws {
        // Readings recorded 30 m off the street; the drawn road stood them on it. Two drawn pieces in a row.
        let a = offset(east: 0, north: 0), corner = offset(east: 400, north: 0), b = offset(east: 400, north: 400)
        let from = anchor(offset(east: 0, north: -30), at: 0), to = anchor(offset(east: 430, north: 400), at: 800)
        let id = UUID()
        let first = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(400), geometry: [a, corner])
        let second = RecallEstimateOnLine.Line(start: t0.addingTimeInterval(400), end: t0.addingTimeInterval(800), geometry: [corner, b])
        let placed = RecallEstimateOnLine.placing([id: placement(from, to, fraction: 0.75)], moved: [from.id: a, to.id: b],
                                                  along: [second, first])
        #expect(GeoMath.distance(try #require(placed[id]), offset(east: 400, north: 200)) < 2)
    }

    // MARK: Walking paths between two readings

    /// A footpath round three sides of a made-up pond near (0, 0): from the west shore 445 m north, 667 m
    /// east and 445 m south to the east shore. Nothing is mapped across the pond. `far` moves the path 5 km
    /// north, out of reach of the readings.
    static func pondXML(far: Bool = false) -> String {
        let shift = far ? 0.045 : 0
        let corners = [(0.0, 0.0), (0.004, 0.0), (0.004, 0.006), (0.0, 0.006)]
        let nodes = corners.enumerated().map { "<node id='\($0.offset + 1)' lat='\($0.element.0 + shift)' lon='\($0.element.1)'/>" }.joined()
        return "<osm>" + nodes + "<way id='1'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><tag k='highway' v='footway'/></way></osm>"
    }
    func pondRouter(far: Bool = false) throws -> OwnerRouteLegRouter {
        let data = Data(Self.pondXML(far: far).utf8), network = try OSMNetworkParser.parse(data), id = UUID()
        let area = OwnerRouteArea(id: id, digest: "digest", extent: try NetworkCoverageExtent(network: network),
            nodeCount: network.nodes.count, includesTransportWays: false, attribution: "synthetic", licenseURL: nil)
        return OwnerRouteLegRouter(areas: [area]) { _ in data }
    }
    func shore(_ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: 0.00002, longitude: longitude) }

    @Test func aPhotoWithoutAPositionFollowsTheFootpathRoundAPondNotAcrossIt() async throws {
        let from = anchor(shore(0), at: 0), to = anchor(shore(0.006), at: 1_200)
        let id = UUID(), straight = placement(from, to, fraction: 0.5)
        let pairs = RecallEstimateOnLine.walkPairs([id: straight], moved: [:], along: [])
        #expect(pairs.count == 1)
        let lines = await RecallEstimateOnLine.walkLines(pairs, router: try pondRouter())
        #expect(lines.count == 1)
        // Halfway in time is halfway along the 1.56 km path: the middle of its far side, not the middle of the pond.
        let stood = try #require(RecallEstimateOnLine.placing([id: straight], moved: [:], along: lines)[id])
        #expect(GeoMath.distance(stood, try GeoCoordinate(latitude: 0.004, longitude: 0.003)) < 30)
        #expect(GeoMath.distance(stood, straight.coordinate) > 400)
    }

    /// A drawn line of the move before runs on five minutes into the walk and away from the far shore: it
    /// stands no photo of the walk, and the walking path round the pond still does.
    @Test func aDrawnLineOverlappingTheWalkDoesNotKeepItsPhotosOffTheWalkingPath() async throws {
        let from = anchor(shore(0), at: 0), to = anchor(shore(0.006), at: 1_200)
        let id = UUID(), straight = placement(from, to, fraction: 0.5)
        let before = RecallEstimateOnLine.Line(start: t0.addingTimeInterval(-600), end: t0.addingTimeInterval(300),
            geometry: [try GeoCoordinate(latitude: 0.00002, longitude: -0.005), shore(0), try GeoCoordinate(latitude: -0.002, longitude: 0)])
        let pairs = RecallEstimateOnLine.walkPairs([id: straight], moved: [:], along: [before])
        #expect(pairs.count == 1)
        let walks = await RecallEstimateOnLine.walkLines(pairs, router: try pondRouter())
        let stood = try #require(RecallEstimateOnLine.placing([id: straight], moved: [:], along: [before], walks: walks)[id])
        #expect(GeoMath.distance(stood, try GeoCoordinate(latitude: 0.004, longitude: 0.003)) < 30)
    }

    @Test func theLibraryFindsTheWalkRoundThePondOnItsOwnWalkingGraphAndNeverAlongAMotorway() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)].map { ($0.0, $0.1, $0.2, [(String, String)]()) }
        // A motorway straight across the pond as well: no walk may take it.
        _ = try await OwnerRoadGapTests.area(f, s, "Pond", nodes: corners,
            ways: [(1, [("highway", "footway")], [1, 2, 3, 4]), (2, [("highway", "motorway")], [1, 4])])
        let path = try #require(try await s.estimateWalkPath(from: shore(0), to: shore(0.006)))
        let meters = zip(path, path.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
        #expect(meters > 1_500)
        #expect(path.contains { $0.latitude > 0.003 })
    }

    /// A denser area of streets 450 m south of the pond comes within the margin an area may hold a reading
    /// by, but holds neither shore: the walk is looked for in the pond's own area first, and found there.
    @Test func theWalkIsLookedForInTheAreaHoldingBothReadingsBeforeADenserOneNextDoor() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)].map { ($0.0, $0.1, $0.2, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Pond", nodes: corners, ways: [(1, [("highway", "footway")], [1, 2, 3, 4])])
        let streets = (0..<8).map { (100 + $0, $0.isMultiple(of: 2) ? -0.0045 : -0.004, Double($0 / 2) * 0.002, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Streets", nodes: streets,
            ways: [(10, [("highway", "footway")], streets.map(\.0))])
        let areas = try await s.ownerRouteAreas()
        let first = try #require(OwnerRouteLegRouter.candidates(areas, from: shore(0), to: shore(0.006), mode: .walking).first)
        #expect(first.nodeCount == streets.count)
        let path = try #require(try await s.estimateWalkPath(from: shore(0), to: shore(0.006)))
        #expect(path.contains { $0.latitude > 0.003 })
    }

    /// The footpath round the pond is 1.56 km, too far to walk in the less than seven minutes between the shore
    /// readings: no line for the photos, but the straight line across the pond is not where anyone walked.
    /// A photo it would put in the pond, off every way, stands at the nearer reading by time.
    @Test func aPhotoTheStraightLineWouldPutOffEveryWayStandsAtTheNearerReading() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)].map { ($0.0, $0.1, $0.2, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Pond", nodes: corners, ways: [(1, [("highway", "footway")], [1, 2, 3, 4])])
        let from = anchor(shore(0), at: 0), to = anchor(shore(0.006), at: 400)
        let early = UUID(), late = UUID()
        let placements = [early: placement(from, to, fraction: 0.3), late: placement(from, to, fraction: 0.8)]
        let pair = try #require(RecallEstimateOnLine.walkPairs(placements, moved: [:], along: []).first)
        let search = try await s.estimateWalk(pair)
        let path = try #require(search.path)
        #expect(RecallEstimateOnLine.walkLine(pair, path: path) == nil)
        // Near either shore the straight line is on the footpath; across the middle of the pond it is off every way.
        #expect(search.offWays.first == false && search.offWays.last == false)
        #expect(search.offWays[search.offWays.count / 2])
        let misfit = try #require(RecallEstimateOnLine.misfit(pair, search: search))
        let placed = RecallEstimateOnLine.placing(placements, moved: [:], along: [], misfits: [pair: misfit])
        #expect(placed[early] == from.coordinate)
        #expect(placed[late] == to.coordinate)
        // A path that fits its time is a line, not a misfit, and its ground is not judged.
        let slow = RecallEstimateOnLine.WalkPair(from: pair.from, to: pair.to, start: pair.start, end: pair.start.addingTimeInterval(1_200))
        let walked = try await s.estimateWalk(slow)
        #expect(walked.offWays.isEmpty)
        #expect(RecallEstimateOnLine.misfit(slow, search: walked) == nil)
    }

    /// A ride across a grid of streets 100 m apart, between readings at two opposite corners: the way along the
    /// streets is too long to have been walked in the time, but the straight line between the readings never
    /// lies farther than half a block from a street. Its photos keep their estimates along the line, not a pile
    /// at either end.
    @Test func aRideAcrossAStreetGridKeepsItsPhotosSpreadAlongTheStraightLine() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic rides")
        let step = 100 / 111_320.0
        var nodes: [(Int, Double, Double, [(String, String)])] = [], ways: [(Int, [(String, String)], [Int])] = []
        for row in 0...6 { for column in 0...6 { nodes.append((row * 7 + column + 1, Double(row) * step, Double(column) * step, [])) } }
        for line in 0...6 {
            ways.append((100 + line, [("highway", "residential")], (0...6).map { line * 7 + $0 + 1 }))
            ways.append((200 + line, [("highway", "residential")], (0...6).map { $0 * 7 + line + 1 }))
        }
        _ = try await OwnerRoadGapTests.area(f, s, "Grid", nodes: nodes, ways: ways)
        let corner = try GeoCoordinate(latitude: 0, longitude: 0), opposite = try GeoCoordinate(latitude: 6 * step, longitude: 6 * step)
        // 849 m in 500 s along the straight line; 1.2 km along the streets is too fast for a walk.
        let from = anchor(corner, at: 0), to = anchor(opposite, at: 500)
        let ids = (0..<4).map { _ in UUID() }
        let placements = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, placement(from, to, fraction: 0.2 + 0.2 * Double($0.offset))) })
        let pair = try #require(RecallEstimateOnLine.walkPairs(placements, moved: [:], along: []).first)
        let search = try await s.estimateWalk(pair)
        let path = try #require(search.path)
        #expect(RecallEstimateOnLine.walkLine(pair, path: path) == nil)
        #expect(!search.offWays.isEmpty && !search.offWays.contains(true))
        #expect(RecallEstimateOnLine.misfit(pair, search: search) == nil)
        let placed = RecallEstimateOnLine.placing(placements, moved: [:], along: [], misfits: [:])
        for id in ids { #expect(placed[id] == placements[id]?.coordinate) }
    }

    /// A footpath along each shore of a made-up pond and none joining them: no walk is found between the
    /// shore readings, and the straight line across the middle of the pond is off every way. A photo it
    /// would put in the pond stands at the nearer reading by time.
    @Test func withNoWalkBetweenTheReadingsAPhotoTheStraightLinePutsOffEveryWayStandsAtTheNearerReading() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)].map { ($0.0, $0.1, $0.2, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Shores", nodes: corners,
            ways: [(1, [("highway", "footway")], [1, 2]), (2, [("highway", "footway")], [3, 4])])
        let from = anchor(shore(0), at: 0), to = anchor(shore(0.006), at: 1_200)
        let early = UUID(), late = UUID()
        let placements = [early: placement(from, to, fraction: 0.4), late: placement(from, to, fraction: 0.75)]
        let pair = try #require(RecallEstimateOnLine.walkPairs(placements, moved: [:], along: []).first)
        let search = try await s.estimateWalk(pair)
        #expect(search.path == nil)
        let misfit = try #require(RecallEstimateOnLine.misfit(pair, search: search))
        let placed = RecallEstimateOnLine.placing(placements, moved: [:], along: [], misfits: [pair: misfit])
        #expect(placed[early] == from.coordinate)
        #expect(placed[late] == to.coordinate)
    }

    /// Two readings in a square no way of the area crosses, each farther than a way's reach from every way:
    /// nothing speaks for the ground between them, which is not judged, and the photos keep their estimates.
    @Test func readingsOffEveryWayLeaveTheGroundBetweenThemUnjudged() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)].map { ($0.0, $0.1, $0.2, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Square", nodes: corners, ways: [(1, [("highway", "footway")], [1, 2, 3, 4])])
        let from = anchor(try GeoCoordinate(latitude: 0.002, longitude: 0.0015), at: 0)
        let to = anchor(try GeoCoordinate(latitude: 0.002, longitude: 0.0045), at: 1_200)
        let id = UUID(), placements = [id: placement(from, to, fraction: 0.4)]
        let pair = try #require(RecallEstimateOnLine.walkPairs(placements, moved: [:], along: []).first)
        let search = try await s.estimateWalk(pair)
        #expect(search.offWays.isEmpty)
        #expect(RecallEstimateOnLine.misfit(pair, search: search) == nil)
        #expect(RecallEstimateOnLine.placing(placements, moved: [:], along: [], misfits: [:])[id] == placements[id]?.coordinate)
    }

    /// Pairs in two areas, taken together and in turns between the areas, give what each gives alone.
    @Test func pairsTakenAreaByAreaGiveWhatEachGivesAlone() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)]
        _ = try await OwnerRoadGapTests.area(f, s, "West pond", nodes: corners.map { ($0.0, $0.1, $0.2, []) },
            ways: [(1, [("highway", "footway")], [1, 2, 3, 4])])
        _ = try await OwnerRoadGapTests.area(f, s, "East pond", nodes: corners.map { ($0.0 + 10, $0.1, $0.2 + 1, []) },
            ways: [(11, [("highway", "footway")], [11, 12, 13, 14])])
        func pair(_ east: Double, seconds: TimeInterval) throws -> RecallEstimateOnLine.WalkPair {
            RecallEstimateOnLine.WalkPair(from: try GeoCoordinate(latitude: 0.00002, longitude: east),
                to: try GeoCoordinate(latitude: 0.00002, longitude: east + 0.006), start: t0, end: t0.addingTimeInterval(seconds))
        }
        let pairs = [try pair(0, seconds: 400), try pair(1, seconds: 1_200), try pair(0, seconds: 1_200), try pair(1, seconds: 400)]
        let together = try await s.estimateWalks(pairs)
        #expect(together.count == 4)
        for pair in pairs {
            let alone = try await s.estimateWalk(pair)
            #expect(together[pair] == alone)
            #expect(alone.path != nil)
            #expect(alone.offWays.isEmpty == (pair.end.timeIntervalSince(pair.start) > 1_000))
        }
    }

    /// Two areas over one pond: a denser one with a footpath along each shore and none joining them, and a
    /// sparser one with the path round the pond. In one call, the walk between the shores is found in the
    /// second area after the first gives none, and a walk along one shore in the first.
    @Test func aPairWithNoWalkInItsFirstAreaIsLookedForInTheSecondInTheSameCall() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        let corners = [(1, 0.0, 0.0), (2, 0.004, 0.0), (3, 0.004, 0.006), (4, 0.0, 0.006)].map { ($0.0, $0.1, $0.2, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Round", nodes: corners, ways: [(1, [("highway", "footway")], [1, 2, 3, 4])])
        let west = (0...8).map { (100 + $0, Double($0) * 0.0005, 0.0, [(String, String)]()) }
        let east = (0...8).map { (200 + $0, Double($0) * 0.0005, 0.006, [(String, String)]()) }
        _ = try await OwnerRoadGapTests.area(f, s, "Shores", nodes: west + east,
            ways: [(10, [("highway", "footway")], west.map(\.0)), (20, [("highway", "footway")], east.map(\.0))])
        let areas = try await s.ownerRouteAreas()
        let first = try #require(OwnerRouteLegRouter.candidates(areas, from: shore(0), to: shore(0.006), mode: .walking).first)
        #expect(first.nodeCount == west.count + east.count)
        let across = RecallEstimateOnLine.WalkPair(from: shore(0), to: shore(0.006), start: t0, end: t0.addingTimeInterval(1_200))
        let along = RecallEstimateOnLine.WalkPair(from: try GeoCoordinate(latitude: 0.0005, longitude: 0),
            to: try GeoCoordinate(latitude: 0.0035, longitude: 0), start: t0, end: t0.addingTimeInterval(600))
        let found = try await s.estimateWalks([across, along])
        #expect(try #require(found[across]?.path).contains { $0.latitude > 0.003 && $0.longitude > 0.002 })
        #expect(found[along]?.path != nil)
        #expect(found[across] == (try await s.estimateWalk(across)))
        #expect(found[along] == (try await s.estimateWalk(along)))
    }

    @Test func theLibraryFindsNoWalkWhereOnlyAMotorwayJoinsTheReadings() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Synthetic walks")
        _ = try await OwnerRoadGapTests.area(f, s, "Motorway", nodes: [(1, 0.0, 0.0, []), (4, 0.0, 0.006, [])],
            ways: [(2, [("highway", "motorway")], [1, 4])])
        #expect(try await s.estimateWalkPath(from: shore(0), to: shore(0.006)) == nil)
    }

    @Test func withNoFootpathWithinReachTheStraightEstimateStays() async throws {
        let from = anchor(shore(0), at: 0), to = anchor(shore(0.006), at: 1_200)
        let id = UUID(), straight = placement(from, to, fraction: 0.5)
        let pairs = RecallEstimateOnLine.walkPairs([id: straight], moved: [:], along: [])
        let lines = await RecallEstimateOnLine.walkLines(pairs, router: try pondRouter(far: true))
        #expect(lines.isEmpty)
        #expect(RecallEstimateOnLine.placing([id: straight], moved: [:], along: lines)[id] == straight.coordinate)
    }

    @Test func noWalkIsLookedForOverWaterARideOneStopOrADrawnLine() throws {
        let a = offset(east: 0, north: 0), b = offset(east: 700, north: 0)
        func pairs(_ from: PhotoFixFusion.Anchor, _ to: PhotoFixFusion.Anchor, lines: [RecallEstimateOnLine.Line] = [],
                   water: [DateInterval] = []) -> [RecallEstimateOnLine.WalkPair] {
            RecallEstimateOnLine.walkPairs([UUID(): placement(from, to, fraction: 0.5)], moved: [:], along: lines, water: water)
        }
        let from = anchor(a, at: 0), to = anchor(b, at: 1_200)
        #expect(pairs(from, to).count == 1)
        // A crossing by boat over that time.
        #expect(pairs(from, to, water: [DateInterval(start: t0.addingTimeInterval(-60), end: t0.addingTimeInterval(1_300))]).isEmpty)
        // 3 km in ten minutes was ridden.
        #expect(pairs(from, anchor(offset(east: 3_000, north: 0), at: 600)).isEmpty)
        // A boat trip out from a pier and back to it: both readings at the pier, nothing to walk between.
        #expect(pairs(from, anchor(offset(east: 30, north: 0), at: 3_000)).isEmpty)
        // A drawn street already joins the readings.
        let street = RecallEstimateOnLine.Line(start: t0, end: t0.addingTimeInterval(1_200), geometry: [a, offset(east: 350, north: 100), b])
        #expect(pairs(from, to, lines: [street]).isEmpty)
        // A path that could not be walked in the time is no line for the photos.
        let pair = try #require(pairs(from, to).first)
        #expect(RecallEstimateOnLine.walkLine(pair, path: [a, offset(east: 350, north: 1_200), b]) == nil)
        #expect(RecallEstimateOnLine.walkLine(pair, path: [a, offset(east: 350, north: 200), b]) != nil)
    }
}
