import Foundation
import Testing
@testable import JourneyCore

/// The route-first matcher's work shared out over threads gives what the one-at-a-time order gives.
/// Every position is a synthetic fixture on a flat grid; nothing here is a real place.
struct RouteFirstParallelTests {
    /// A repeatable stream of numbers, so the fixture is the same on every run.
    struct Numbers {
        var state: UInt64
        mutating func next(_ range: ClosedRange<Double>) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Double(state >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
        }
    }

    @Test func votersScannedOnEveryCoreFindThePlacesTheyFindOneAtATime() {
        var numbers = Numbers(state: 7)
        // A winding route of 600 points and 120 photos about it, some on it, some far off.
        var xy: [RouteFirstPlane.Point] = [], meters = [0.0], edges: [Double] = []
        var x = 0.0, y = 0.0
        for index in 0..<600 {
            if index > 0 {
                let step = RouteFirstPlane.Point(x: x + numbers.next(5...60), y: y + numbers.next(-40...40))
                edges.append(hypot(step.x - x, step.y - y)); meters.append(meters[index - 1] + edges[index - 1])
                x = step.x; y = step.y
            }
            xy.append(.init(x: x, y: y))
        }
        let voters = (0..<120).map { _ in
            let near = xy[Int(numbers.next(0...599))]
            return RouteFirstPlane.Point(x: near.x + numbers.next(-300...300), y: near.y + numbers.next(-300...300))
        }
        #expect(voters.count * xy.count >= RouteFirstMatcher.Evaluation.parallelScanPairs)
        let plain = RouteFirstMatcher.Evaluation.places(of: voters, on: xy, meters: meters, edgeMeters: edges, reach: 150, width: 1)
        let shared = RouteFirstMatcher.Evaluation.places(of: voters, on: xy, meters: meters, edgeMeters: edges, reach: 150, width: 8)
        #expect(plain.map(\.places) == shared.map(\.places) && plain.map(\.nearest) == shared.map(\.nearest))
        #expect(plain.contains { !$0.places.isEmpty } && plain.contains { $0.places.isEmpty })
        // A one-point route: every voter's distance is to that point.
        let single = RouteFirstMatcher.Evaluation.places(of: voters, on: [xy[0]], meters: [0], edgeMeters: [], reach: 150, width: 8)
        #expect(single.map(\.nearest) == voters.map { hypot($0.x - xy[0].x, $0.y - xy[0].y) })
    }

    typealias Roads = RouteFirstTests.Roads

    /// A main road east, a dead-end spur north to a viewpoint at 2,000 m and a side road south at 4,000 m,
    /// with a node every 10 m so that a route holds hundreds of points.
    static func denseViewpointRoads() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "secondary", "maxspeed": "80"], [(0, 0), (6_000, 0)], every: 10)
        roads.way(2, ["highway": "unclassified"], [(2_000, 0), (2_000, 600)], every: 10)
        roads.way(3, ["highway": "tertiary"], [(4_000, 0), (4_000, -1_500)], every: 10)
        return roads
    }

    /// A photo every 100 m along `path` at 12 m/s, each a few metres off the road.
    static func photos(along path: [(Double, Double)]) -> [TrackObservation] {
        var points: [TrackObservation] = [], travelled = 0.0, number = 0
        for (a, b) in zip(path, path.dropFirst()) {
            let length = hypot(b.0 - a.0, b.1 - a.1)
            var at = 0.0
            while at < length {
                let t = at / length
                points.append(RouteFirstTests.photo(number, at: (travelled + at) / 12, a.0 + t * (b.0 - a.0) + 2, a.1 + t * (b.1 - a.1) + 2))
                number += 1; at += 100
            }
            travelled += length
        }
        let end = path[path.count - 1]
        points.append(RouteFirstTests.photo(number, at: travelled / 12, end.0 + 2, end.1 + 2))
        return points
    }

    static func matched(_ journey: RouteFirstJourney, _ prepared: RouteFirstMatcher.Prepared, fixedStart: GeoCoordinate? = nil,
                        fixedEnd: GeoCoordinate? = nil, parameters: RouteFirstParameters = .init(), width: Int) throws -> RouteFirstResult {
        try RouteFirstMatcher.match(journey, prepared: prepared, parameters: parameters, fixedStart: fixedStart, fixedEnd: fixedEnd,
                                    settingAside: parameters.setsAsideUnreachableFixes, width: width)
    }

    @Test func routesWeighedSideBySideGiveTheRouteWeighedInTurn() throws {
        // Out along the main road, up to the viewpoint and back, on to the side road: both objectives'
        // routes, and both trial routes through the via point, are long enough to be weighed side by side.
        let points = Self.photos(along: [(200, 0), (2_000, 0), (2_000, 590), (2_000, 0), (4_000, 0), (4_000, -900)])
        let journey = try RouteFirstTests.onlyJourney(points)
        let prepared = try RouteFirstMatcher.prepare(network: Self.denseViewpointRoads().network, mode: .driving)
        #expect(journey.mode == .driving && points.count * 400 >= RouteFirstMatcher.Evaluation.parallelScanPairs)
        let plain = try Self.matched(journey, prepared, width: 1)
        let shared = try Self.matched(journey, prepared, width: 8)
        #expect(plain.isConfident && plain.route?.viaObservationIDs.isEmpty == false)
        #expect(plain.agrees(with: shared))

        // A slow street straight between the ends and a fast road beside it, 20 m to the north and a
        // little longer: the quickest and the shortest routes differ, so both are weighed from anchor to
        // anchor side by side; the photos between the two keep to either.
        var roads = Roads()
        roads.way(1, ["highway": "residential", "maxspeed": "20"], [(0, 0), (6_000, 0)], every: 10)
        roads.way(2, ["highway": "primary", "maxspeed": "110"], [(0, 0), (0, 60), (6_000, 60), (6_000, 0)], every: 10)
        let street = Self.photos(along: [(100, 0), (5_900, 0)])
        let streetJourney = try RouteFirstTests.onlyJourney(street)
        let streetPrepared = try RouteFirstMatcher.prepare(network: roads.network, mode: .driving)
        let streetPlain = try Self.matched(streetJourney, streetPrepared, width: 1)
        let streetShared = try Self.matched(streetJourney, streetPrepared, width: 8)
        #expect(streetPlain.candidatesScored >= 2 && streetPlain.agrees(with: streetShared))
    }

    @Test func anchorReachesClimbedTogetherSettleWhereTheyDoInTurn() throws {
        let roads = RouteFirstTests.viewpointRoads()
        let prepared = try RouteFirstMatcher.prepare(network: roads.network, mode: .driving)
        let points = [RouteFirstTests.photo(0, at: 0, 200, 2), RouteFirstTests.photo(1, at: 60, 1_200, 2), RouteFirstTests.photo(2, at: 180, 2_003, 590),
                      RouteFirstTests.photo(3, at: 330, 3_000, 2), RouteFirstTests.photo(4, at: 420, 3_998, -900)]
        let journey = try RouteFirstTests.onlyJourney(points)
        // The nearest reach settles it; the wider ones climbed ahead are let go of.
        let near = try Self.matched(journey, prepared, width: 1)
        #expect(near.isConfident)
        let nearShared = try Self.matched(journey, prepared, width: 8)
        #expect(near.agrees(with: nearShared))
        // Ends that the journeys either side put off every road: each ladder is climbed to its top
        // before the one without them settles it.
        let off = Roads.coordinate(200, 400), offLast = Roads.coordinate(3_998, -400)
        for (start, end) in [(off, offLast), (off, nil), (nil, offLast), (points[0].coordinate, offLast)] as [(GeoCoordinate?, GeoCoordinate?)] {
            let plain = try Self.matched(journey, prepared, fixedStart: start, fixedEnd: end, width: 1)
            let shared = try Self.matched(journey, prepared, fixedStart: start, fixedEnd: end, width: 8)
            #expect(plain.agrees(with: shared))
        }
        // Ends put on the road itself: the first ladder settles it and the others climbed ahead are let go of.
        let onRoad = (start: Roads.coordinate(200, 0), end: Roads.coordinate(4_000, -900))
        let fixedPlain = try Self.matched(journey, prepared, fixedStart: onRoad.start, fixedEnd: onRoad.end, width: 1)
        let fixedShared = try Self.matched(journey, prepared, fixedStart: onRoad.start, fixedEnd: onRoad.end, width: 8)
        #expect(fixedPlain.isConfident && fixedPlain.route?.geometry.first.map { RouteFirstTests.meters($0, onRoad.start) < 2 } == true)
        #expect(fixedPlain.agrees(with: fixedShared))
        // The start 180 m from the nearest road: only the wider reach finds it.
        let far = [RouteFirstTests.photo(10, at: 0, 200, 180)] + points.dropFirst()
        let wide = try RouteFirstTests.onlyJourney(far)
        let widePlain = try Self.matched(wide, prepared, width: 1)
        #expect(widePlain.isConfident)
        let wideShared = try Self.matched(wide, prepared, width: 8)
        #expect(widePlain.agrees(with: wideShared))
        var nearOnly = RouteFirstParameters(); nearOnly.anchorSnapRadii = [100]
        let nearFails = try Self.matched(wide, prepared, parameters: nearOnly, width: 1)
        #expect(nearFails.failure == .noNetworkNearAnchor)
        // No road within any reach: every rung fails, and the outcome is the one climbed in turn.
        let lost = try RouteFirstTests.onlyJourney([RouteFirstTests.photo(20, at: 0, 200, 2), RouteFirstTests.photo(21, at: 600, 9_000, 5_000)])
        let lostPlain = try Self.matched(lost, prepared, width: 1)
        let lostShared = try Self.matched(lost, prepared, width: 8)
        #expect(lostPlain.failure == .noNetworkNearAnchor && lostPlain.agrees(with: lostShared))
    }

    @Test func anchorReachesClimbedTogetherStopForACancelledTaskAsInTurn() async throws {
        let prepared = try RouteFirstMatcher.prepare(network: RouteFirstTests.viewpointRoads().network, mode: .driving)
        let points = [RouteFirstTests.photo(0, at: 0, 200, 2), RouteFirstTests.photo(1, at: 60, 1_200, 2), RouteFirstTests.photo(2, at: 180, 2_003, 590),
                      RouteFirstTests.photo(3, at: 330, 3_000, 2), RouteFirstTests.photo(4, at: 420, 3_998, -900)]
        let journey = try RouteFirstTests.onlyJourney(points)
        let lost = try RouteFirstTests.onlyJourney([RouteFirstTests.photo(20, at: 0, 200, 2), RouteFirstTests.photo(21, at: 600, 9_000, 5_000)])
        let off = Roads.coordinate(200, 400), offLast = Roads.coordinate(3_998, -400)
        // A task cancelled before it matches: a rung climbed on a helper thread stops in its splice as
        // the climb in turn does on the task's thread, also where no rung gets as far as a road search
        // (every reach finds no road near an end). A helper takes the first rung only now and then, so
        // the climb together is tried many times.
        let cases: [(RouteFirstJourney, GeoCoordinate?, GeoCoordinate?)] = [(journey, nil, nil), (journey, off, offLast), (journey, off, nil), (lost, nil, nil)]
        for (journey, start, end) in cases {
            let outcomes = await Task { () -> [String] in
                withUnsafeCurrentTask { $0?.cancel() }
                return ([1] + Array(repeating: 8, count: 2_000)).map { width in
                    do { return "\(try Self.matched(journey, prepared, fixedStart: start, fixedEnd: end, width: width).failure as Any)" }
                    catch is CancellationError { return "cancelled" }
                    catch { return "\(error)" }
                }
            }.value
            #expect(outcomes[0] == "cancelled")
            #expect(outcomes.allSatisfy { $0 == outcomes[0] })
        }
    }
}
