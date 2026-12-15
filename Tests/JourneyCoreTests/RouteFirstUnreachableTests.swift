import Foundation
import Testing
@testable import JourneyCore

/// A wrong reading on a ride that no road reaches in its time, and a movement cut across two stored
/// areas. Made-up roads on the flat grid of `RouteFirstTests`; nothing here is a real place.
extension RouteFirstTests {
    /// A main road east along north = 0, and a street beyond a river along north = 1,500 that the main
    /// road reaches only over a bridge at 3,500 m east.
    static func farBridgeRoads() -> Roads {
        var roads = Roads()
        roads.way(1, ["highway": "primary", "maxspeed": "60"], [(-2_000, 0), (6_000, 0)])
        roads.way(2, ["highway": "tertiary"], [(3_500, 0), (3_500, 1_500)])
        roads.way(3, ["highway": "residential"], [(0, 1_500), (3_500, 1_500)], every: 100)
        return roads
    }

    /// A drive west to east along the main road at 15 m/s, with a photo burst at 148 s recorded across
    /// the river (reachable by road only in 7.5 km, in 88 s), and the next photo back on the main road
    /// 3 km on from the one before the burst, 447 s after it.
    static func farReading(slow: Bool = false) -> (points: [TrackObservation], bad: TrackObservation) {
        let scale = slow ? 1 / 12.0 : 1.0
        let bad = photo(3, at: 148 / scale, 1_000, 1_500)
        let points = [photo(0, at: 0, -900, 2), photo(1, at: 30 / scale, -450, 2), photo(2, at: 60 / scale, 0, 2), bad,
                      photo(4, at: 151 / scale, 1_000, 1_500), photo(5, at: 507 / scale, 3_000, 2),
                      photo(6, at: 537 / scale, 3_450, 2), photo(7, at: 567 / scale, 3_900, 2)]
        return (points, bad)
    }

    static func devices(_ points: [TrackObservation], _ device: String = "Phone") -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: points.map { ($0.id, device) })
    }

    static func onlyJourney(_ points: [TrackObservation], devices: [UUID: String], parameters: RouteFirstParameters = .init()) throws -> RouteFirstJourney {
        let plan = RouteFirstJourneys.plan(observations: points, visits: [], devices: devices, parameters: parameters)
        return try #require(plan.journeys.count == 1 ? plan.journeys.first : nil)
    }

    @Test func aLoneReadingNoRoadReachesInItsTimeIsSetAsideAndPlacedByTime() throws {
        let (points, bad) = Self.farReading()
        let journey = try Self.onlyJourney(points, devices: Self.devices(points))
        #expect(journey.mode == .driving && journey.lonePositions.contains(bad.id))
        let index = try RouteFirstMatcher.index(network: Self.farBridgeRoads().network, mode: .driving)
        let result = try RouteFirstMatcher.match(journey, index: index)
        let route = try #require(result.isConfident ? result.route : nil)
        // The main road straight on, never over the bridge.
        #expect(!route.wayIDs.contains(2) && route.viaObservationIDs.isEmpty && abs(route.distanceMeters - 4_800) < 40)
        let placed = try #require(result.placements.first { $0.observationID == bad.id })
        #expect(placed.weakRule == .unreachable && placed.basis == .timeInterpolated && placed.recorded == bad.coordinate)
        // Where its time falls between the photos either side, on the main road.
        let place = try #require(placed.placed)
        #expect(abs(Self.north(place)) < 5 && (placed.movedMeters ?? 0) > 1_400)
        // The rest of its burst goes with it.
        let repeated = try #require(result.placements.first { $0.observationID == points[4].id })
        #expect(repeated.weakRule == .unreachable && repeated.basis == .timeInterpolated)
        // Without the rule, the same journey has no confident route: the photos disagree.
        var off = RouteFirstParameters(); off.setsAsideUnreachableFixes = false
        let refused = try RouteFirstMatcher.match(journey, index: index, parameters: off)
        #expect(refused.failure == .photosDisagree)
    }

    @Test func aReadingAnotherDeviceConfirmsOrAWalkKeepsItsDisagreement() throws {
        let index = try RouteFirstMatcher.index(network: Self.farBridgeRoads().network, mode: .driving)
        // A second device's photo at the same place a minute later: two people were there.
        let reading = Self.farReading()
        var points = reading.points
        let bad = reading.bad, witness = Self.photo(9, at: 200, 1_020, 1_490)
        points.insert(witness, at: 5)
        var devices = Self.devices(points); devices[witness.id] = "Tablet"
        let confirmed = try Self.onlyJourney(points, devices: devices)
        #expect(!confirmed.lonePositions.contains(bad.id))
        let disagreeing = try RouteFirstMatcher.match(confirmed, index: index)
        #expect(!disagreeing.isConfident)
        // Without a known device nothing is lone.
        let unknown = try Self.onlyJourney(Self.farReading().points, devices: [:])
        #expect(unknown.lonePositions.isEmpty)
        // The same shape at a walker's pace: the travel either side is not a ride.
        let walk = Self.farReading(slow: true)
        let walked = RouteFirstJourneys.lonePositions(RouteFirstJourneys.ordered(walk.points), firm: RouteFirstJourneys.ordered(walk.points),
            devices: Self.devices(walk.points), exempt: [], parameters: .init())
        #expect(!walked.contains(walk.bad.id))
        // A walking journey is never matched this way, whatever its positions.
        let (drive, far) = Self.farReading()
        let onFoot = try Self.onlyJourney(drive, devices: Self.devices(drive)).travelled(by: .walking)
        #expect(onFoot.lonePositions.contains(far.id))
        let walking = try RouteFirstMatcher.match(onFoot, index: RouteFirstMatcher.index(network: Self.farBridgeRoads().network, mode: .walking))
        #expect(!walking.isConfident && !walking.placements.contains { $0.weakRule == .unreachable })
    }

    @Test func aReadingNoRoadReachesIsShownAtItsPlaceHoweverFar() throws {
        let bad = Self.photo(3, at: 148, 1_000, 1_500), placed = Roads.coordinate(1_000, 0)
        let far = RoadPositionAdjustment(observationID: bad.id, recorded: bad.coordinate, placed: placed, basis: .timeInterpolated, reason: .unreachable)
        let snapped = RoadPositionAdjustment(observationID: bad.id, recorded: bad.coordinate, placed: placed, basis: .projected)
        // A firm reading moved 1.5 km keeps its record on the map; a reading no road reaches does not.
        #expect(RouteFirstRoads.isShown(far) && !RouteFirstRoads.isShown(snapped))
        let road = RecallPhotoDisplayPosition.DrawnRoad(movementID: UUID(), mode: .driving)
        let moves = RecallPhotoDisplayPosition.adjustments(drawn: [road], moves: [road.movementID: [.driving: [bad.id: placed]]],
            observations: [bad.id: bad], unreachable: [bad.id])
        let shown = try #require(bad.recallPhotoID.flatMap { moves[$0] })
        #expect(shown.placed == placed && shown.reason == .unreachable)
        // Earlier builds read the move without the new field.
        struct Earlier: Decodable { let observationID: UUID; let placed: GeoCoordinate }
        let decoded = try JSONDecoder().decode(Earlier.self, from: JSONEncoder().encode(far))
        #expect(decoded.placed == placed)
    }

    @Test func aMovementCutAcrossTwoAreasIsOneSliceWhenItsPartsMeet() throws {
        let points = Self.drive(count: 9)
        let whole = try Self.onlyJourney(points)
        let before = try #require(whole.between(points[0].id, points[4].id, id: 0))
        let after = try #require(whole.between(points[4].id, points[8].id, id: 1))
        let movement = Self.movement(Array(points[3...5]))
        func driven(_ second: RoadNetwork) throws -> RouteFirstDriver<String> {
            var driver = RouteFirstDriver<String>([before, after])
            let first = try RouteFirstMatcher.prepare(network: Self.motorway().network, mode: .driving)
            let other = try RouteFirstMatcher.prepare(network: second, mode: .driving)
            while !driver.isFinished {
                try driver.step(offered: { journey, _ in [journey.id == 0 ? "west" : "east"] }, prepared: { source, _ in source == "west" ? first : other })
            }
            return driver
        }
        // The second area holds its own copy of the same road: the two parts meet at the shared photo.
        let joined = try driven(Self.motorway().network)
        #expect(joined.sources == [0: "west", 1: "east"] && joined.results.values.allSatisfy { $0.isConfident })
        let piece = try #require(joined.slice(of: movement, firstPoint: points[3])?.piece)
        #expect(abs(piece.distanceMeters - 1_200) < 30 && piece.placements.count == 3)
        // The second area's road lies 40 m away: the parts do not meet, and the movement has no slice.
        var shifted = Roads()
        shifted.way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "110"], [(0, 40), (30_000, 40)])
        let apart = try driven(shifted.network)
        #expect(apart.results.values.allSatisfy { $0.isConfident })
        #expect(apart.slice(of: movement, firstPoint: points[3]) == nil || apart.slice(of: movement, firstPoint: points[3])?.piece == nil)
    }
    /// A journey as the plan would have made it with another mode, its lone positions kept as found.
    static func replanned(_ journey: RouteFirstJourney, mode: RouteFirstMode, alternate: RouteFirstMode?, compares: Bool) -> RouteFirstJourney {
        var other = RouteFirstJourney(id: journey.id, start: journey.start, end: journey.end, points: journey.points, weak: journey.weak,
            hardViaIDs: journey.hardViaIDs, mode: mode, modeIsOwners: false, alternateMode: alternate, comparesModes: compares)
        other.lonePositions = journey.lonePositions
        return other
    }

    /// A journey taken through the driver over one network, every mode it asks for prepared from it.
    static func throughDriver(_ journey: RouteFirstJourney, network: RoadNetwork) throws -> RouteFirstResult? {
        var driver = RouteFirstDriver<String>([journey])
        while !driver.isFinished {
            try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in try RouteFirstMatcher.prepare(network: network, mode: mode) })
        }
        return driver.results[journey.id]
    }

    @Test func aRideThroughTheDriverSetsItsLoneReadingAsideButAWalkOrAnOpenModeNeverDoes() throws {
        let (points, bad) = Self.farReading()
        let ride = try Self.onlyJourney(points, devices: Self.devices(points))
        #expect(ride.isPlannedRide && ride.lonePositions.contains(bad.id))
        let network = Self.farBridgeRoads().network
        let driven = try #require(try Self.throughDriver(ride, network: network))
        #expect(driven.isConfident && driven.placements.contains { $0.observationID == bad.id && $0.weakRule == .unreachable })
        // Planned as a walk, matched in its driving alternate as well: nothing is set aside in either mode.
        let walk = Self.replanned(ride, mode: .walking, alternate: .driving, compares: false)
        #expect(walk.travelled(by: .driving).lonePositions.isEmpty)
        let walked = try Self.throughDriver(walk, network: network)
        #expect(walked.map { !$0.placements.contains { $0.weakRule == .unreachable } } ?? true)
        #expect(walked.map { !($0.isConfident && $0.mode == .driving) } ?? true)
        // A slow stretch between two rides, planned as a drive whose photos may still choose a walk.
        let open = Self.replanned(ride, mode: .driving, alternate: .walking, compares: true)
        #expect(!open.isPlannedRide && open.travelled(by: .driving).lonePositions.isEmpty)
        let compared = try Self.throughDriver(open, network: network)
        #expect(compared.map { !$0.placements.contains { $0.weakRule == .unreachable } } ?? true)
        // Matched directly, a journey that compares modes is not matched this way either.
        let direct = try RouteFirstMatcher.match(open, index: RouteFirstMatcher.index(network: network, mode: .driving))
        #expect(!direct.placements.contains { $0.weakRule == .unreachable })
    }

    @Test func aRealDetourAStrayRideAndAUTurnKeepTheirReadingsWhenDevicesAreKnown() throws {
        // The viewpoint up its spur: one device's lone reading that a road reaches in its time.
        let viewpoint = [Self.photo(0, at: 0, 200, 2), Self.photo(1, at: 60, 1_200, 2), Self.photo(2, at: 180, 2_003, 590),
                         Self.photo(3, at: 330, 3_000, 2), Self.photo(4, at: 420, 3_998, -900)]
        let detour = try Self.onlyJourney(viewpoint, devices: Self.devices(viewpoint))
        #expect(detour.lonePositions.contains(viewpoint[2].id))
        let viewpointRoads = try RouteFirstMatcher.index(network: Self.viewpointRoads().network, mode: .driving)
        let toTheView = try RouteFirstMatcher.match(detour, index: viewpointRoads)
        let route = try #require(toTheView.isConfident ? toTheView.route : nil)
        #expect(route.viaObservationIDs == [viewpoint[2].id] && abs(route.distanceMeters - 5_880) < 60)
        #expect(!toTheView.placements.contains { $0.weakRule == .unreachable })
        // Past the turning and back: the two photos beyond it stay where they are.
        let uTurn = [Self.photo(0, at: 0, 200, 2), Self.photo(1, at: 90, 2_500, 2), Self.photo(2, at: 150, 4_090, 2),
                     Self.photo(3, at: 160, 4_120, 2), Self.photo(4, at: 300, 3_998, -900)]
        let turned = try RouteFirstMatcher.match(Self.onlyJourney(uTurn, devices: Self.devices(uTurn)), index: viewpointRoads)
        #expect(turned.isConfident && turned.route?.viaObservationIDs.count == 1 && !turned.placements.contains { $0.weakRule == .unreachable })
        // Two lone photos far from every road between rides along the motorway: no road reaches them at all,
        // so they are not set aside and the photos still disagree.
        let astray = [Self.photo(9, at: -100, 0, 3), Self.photo(0, at: 0, 1_000, 3), Self.photo(1, at: 100, 3_000, 400),
                      Self.photo(2, at: 200, 5_000, 420), Self.photo(3, at: 300, 7_000, 3), Self.photo(4, at: 400, 9_000, 3)]
        let stray = try Self.onlyJourney(astray, devices: Self.devices(astray))
        #expect(stray.lonePositions.isSuperset(of: [astray[2].id, astray[3].id]))
        let refused = try RouteFirstMatcher.match(stray, index: RouteFirstMatcher.index(network: Self.motorway().network, mode: .driving))
        #expect(refused.failure == .photosDisagree && !refused.placements.contains { $0.weakRule == .unreachable })
    }

    @Test func aSliceNamesEveryAreaItsLineComesFrom() throws {
        let points = Self.drive(count: 3)
        func row(_ others: [RoadRouteProposal.Area]?) -> RoadRouteProposal {
            var row = RoadRouteProposal(id: UUID(), tripID: Self.source, analysisID: Self.source, analysisSignature: "", movementID: Self.source,
                datasetID: Self.source, datasetDigest: "a", mode: .driving, maximumSnapDistance: 30, requestSignature: RouteFirstRoads.signaturePrefix,
                points: points, isPartial: false, options: [], unknownReason: nil, createdAt: Date())
            row.otherAreas = others
            return row
        }
        let other = RoadRouteProposal.Area(id: UUID(), digest: "b")
        // Another area changed under the same head area: the slice is written again.
        #expect(RouteFirstRoads.sameContent(row([other]), row([other])))
        #expect(!RouteFirstRoads.sameContent(row([other]), row([.init(id: other.id, digest: "c")])))
        #expect(!RouteFirstRoads.sameContent(row(nil), row([other])))
        // Rows saved before the field read without it.
        let decoded = try JSONDecoder().decode(RoadRouteProposal.self, from: JSONEncoder().encode(row(nil)))
        #expect(decoded.otherAreas == nil)
    }
}
