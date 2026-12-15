import Foundation
import Testing
@testable import JourneyCore

/// The saved road the map draws for a move the owner has not said how it was travelled: of the mode the
/// itinerary opens it with. Synthetic photos along the equator and synthetic road shapes only.
struct GuessedRoadModeTests {
    typealias Wiring = RouteFirstWiringTests

    /// A drive of 3.7 km in 129 s (faster than the roads allow), a 400 m jump in 20 s, and a 400 m walk in five minutes.
    static func hops() async throws -> (trip: Wiring.Trip, area: NetworkDataset, fast: MovementCandidate, jump: MovementCandidate,
                                        walk: MovementCandidate, ends: [UUID: [TrackObservation]]) {
        let trip = try await Wiring.trip([(0, 0.00018, 1.004), (129, 0.00018, 1.03769),
            (3_600, 0.00018, 1.050), (3_620, 0.00018, 1.0536), (7_200, 0.00018, 1.060), (7_500, 0.00018, 1.0636)])
        let area = try await trip.importArea(Wiring.osm(Wiring.road(from: 1.000, to: 1.070)), named: "Road.osm")
        let byID = Dictionary(uniqueKeysWithValues: try await trip.observations().map { ($0.id, $0) })
        let moves = trip.analysis.movements.filter { $0.kind == .movement && $0.pointIDs.count == 2 }.sorted { $0.start < $1.start }
        try #require(moves.count == 3)
        let ends = Dictionary(uniqueKeysWithValues: moves.map { move in
            (move.id, move.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp })
        })
        return (trip, area, moves[0], moves[1], moves[2], ends)
    }

    /// Out to a point north of the middle of the line between `points` and back, `ratio` times that line.
    static func detour(_ points: [TrackObservation], _ ratio: Double) throws -> [GeoCoordinate] {
        let a = points[0].coordinate, b = points[1].coordinate
        let north = RouteFirstRoads.straightMeters(points) / 2 * (ratio * ratio - 1).squareRoot() / (6_371_008.8 * Double.pi / 180)
        return [a, try GeoCoordinate(latitude: (a.latitude + b.latitude) / 2 + north, longitude: (a.longitude + b.longitude) / 2), b]
    }

    @Test func theFixtureIsGuessedAsTheItineraryOpensIt() async throws {
        let (trip, _, fast, jump, walk, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let byID = Dictionary(uniqueKeysWithValues: try await trip.observations().map { ($0.id, $0) })
        #expect(abs(RouteFirstRoads.straightMeters(ends[fast.id]!) - 3_746) < 5)
        #expect(LibrarySession.guessedRoadMode(for: fast, observations: byID, railLine: false, unused: []) == .driving)
        #expect(LibrarySession.guessedRoadMode(for: jump, observations: byID, railLine: false, unused: []) == .driving)
        #expect(LibrarySession.guessedRoadMode(for: walk, observations: byID, railLine: false, unused: []) == .walking)
        // A move the map draws as a train ride is not guessed onto a road, nor is an unknown interval.
        #expect(LibrarySession.guessedRoadMode(for: fast, observations: byID, railLine: true, unused: []) == nil)
        let gap = try #require(trip.analysis.movements.first { $0.kind == .gap })
        #expect(LibrarySession.guessedRoadMode(for: gap, observations: byID, railLine: false, unused: []) == nil)
    }

    /// The itinerary opens the fast move as a drive: when no road passes the strict tests, the drive's own
    /// road is drawn before a walk's, though the walk's comes first among the strict ones.
    @Test func theGuessedModesRoadIsDrawnBeforeAWalk() async throws {
        let (trip, area, fast, _, _, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let points = try #require(ends[fast.id])
        let walk = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.7), mode: .walking)
        let drive = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.8), mode: .driving)
        try trip.insert(walk); try trip.insert(drive)
        let drawn = try await trip.layers().filter { $0.movementID == fast.id }
        #expect(drawn.compactMap(\.roadProposalID) == [drive.id])
        #expect(drawn.first?.kind == .unreviewedHypothesis && drawn.first?.ownerChoseMode == false)
        // Without a road of the guessed mode to draw, another mode's still stands in.
        let (other, otherArea, otherFast, _, _, otherEnds) = try await Self.hops(); defer { other.fixture.clean() }
        let otherPoints = try #require(otherEnds[otherFast.id])
        let lone = Wiring.earlierRoad(other, movement: otherFast, points: otherPoints, area: otherArea, geometry: try Self.detour(otherPoints, 1.7), mode: .walking)
        try other.insert(lone)
        #expect(try await other.layers().compactMap(\.roadProposalID) == [lone.id])
    }

    /// The 3.7 km drive in 129 s has saved drive roads, none of which fits the time: the shortest within
    /// 1.5 times the line is drawn as the inferred drive, the road the owner's click on the drive draws.
    @Test func aDriveOfAKilometreOrMoreDrawsItsShortestRoadThoughItDoesNotFitTheTime() async throws {
        let (trip, area, fast, _, _, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let points = try #require(ends[fast.id])
        // Past 1.5 times the line: still straight.
        let long = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.6), mode: .driving, fits: false)
        try trip.insert(long)
        #expect(try await trip.layers().filter { $0.movementID == fast.id }.isEmpty)
        let road = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.23), mode: .driving, fits: false)
        let longer = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.28), mode: .driving, fits: false)
        // A walk that fits the time does not come before the guessed drive.
        let walk = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.7), mode: .walking)
        try trip.insert(longer); try trip.insert(road); try trip.insert(walk)
        let drawn = try await trip.layers().filter { $0.movementID == fast.id }
        #expect(drawn.compactMap(\.roadProposalID) == [road.id])
        let line = try #require(drawn.first)
        #expect(line.kind == .unreviewedHypothesis && !line.ownerChoseMode && line.roadMode == .driving)
        // The map the app shows carries it as the guessed drive's inferred road.
        let shown = try await trip.session.recallPresentation(tripID: trip.tripID).map.map.layers
        #expect(shown.contains { $0.roadProposalID == road.id && $0.kind == .unreviewedHypothesis && $0.roadMode == .driving })
        // Read as the roads were chosen before, and among the roads the owner compares, it is not offered.
        #expect(try await trip.layers(automatic: false).filter { $0.movementID == fast.id }.compactMap(\.roadProposalID) == [walk.id])
        let compared = try await trip.session.recallRoadModeAlternatives(tripID: trip.tripID, displayedProposalID: walk.id)
        #expect(!compared.contains { $0.roadProposalID == road.id || $0.roadProposalID == longer.id })
    }

    /// A move the owner said was a train ride, or a day the owner says had no drive, draws no drive road
    /// that does not fit the time: the owner's word overrides the guess.
    @Test func theOwnersModeOrADayWithoutDrivesLeavesTheUnfittingDriveOut() async throws {
        let (trip, area, fast, _, _, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let points = try #require(ends[fast.id])
        let road = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.23), mode: .driving, fits: false)
        try trip.insert(road)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [road.id])
        let byID = Dictionary(uniqueKeysWithValues: try await trip.observations().map { ($0.id, $0) })
        #expect(LibrarySession.guessedRoadMode(for: fast, observations: byID, railLine: false, unused: [.road]) == nil)
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: fast.id,
            decision: .accepted, title: "Synthetic", mode: .rail, reason: "Synthetic mode")
        #expect(try await trip.layers().filter { $0.movementID == fast.id }.isEmpty)
    }

    /// A jump of 400 m in 20 s is a position settling: its road, too slow for the time, is not drawn.
    @Test func aShortJumpKeepsItsStraightLine() async throws {
        let (trip, area, _, jump, _, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let points = try #require(ends[jump.id])
        #expect(RouteFirstRoads.straightMeters(points) < RouteFirstRoads.unfittingGuessMinimumMeters)
        let road = Wiring.earlierRoad(trip, movement: jump, points: points, area: area, geometry: try Self.detour(points, 1.2), mode: .driving, fits: false)
        try trip.insert(road)
        #expect(try await trip.layers().filter { $0.movementID == jump.id }.isEmpty)
    }

    /// A walk of 400 m whose road, 1.8 times the line and under a kilometre, turns sharply where no photo
    /// is stays straight in the looser pass too.
    @Test func aShortPivotingRoadIsNotDrawnInTheLooserPass() async throws {
        let (trip, area, _, _, walk, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let points = try #require(ends[walk.id])
        let geometry = try Self.detour(points, 1.8)
        #expect(Wiring.length(geometry) < 1_000 && RouteFirstRoads.isUnconfirmedPivot(geometry, photos: points.map(\.coordinate)))
        let road = Wiring.earlierRoad(trip, movement: walk, points: points, area: area, geometry: geometry, mode: .walking)
        try trip.insert(road)
        #expect(try await trip.layers().filter { $0.movementID == walk.id }.isEmpty)
        // The owner's walk draws it as it is.
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: walk.id,
            decision: .accepted, title: "Synthetic", mode: .walking, reason: "Synthetic mode")
        #expect(try await trip.layers().contains { $0.roadProposalID == road.id && $0.ownerChoseMode })
    }

    /// A day the owner says had no bicycle draws no ride road in the looser passes: a ride road 1.8 times
    /// the line that fits the time stands in for the guessed drive until the day is marked so.
    @Test func aDayWithoutRidesDrawsNoRideInTheLooserPasses() async throws {
        let (trip, area, fast, _, _, ends) = try await Self.hops(); defer { trip.fixture.clean() }
        let points = try #require(ends[fast.id])
        let ride = Wiring.earlierRoad(trip, movement: fast, points: points, area: area, geometry: try Self.detour(points, 1.8), mode: .cycling)
        try trip.insert(ride)
        #expect(try await trip.layers().filter { $0.movementID == fast.id }.compactMap(\.roadProposalID) == [ride.id])
        let midnight = points[0].timestamp.addingTimeInterval(-points[0].timestamp.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400))
        let day = TripRecallDay(id: "2026-06-14", number: 1, interval: DateInterval(start: midnight, duration: 86_400))
        _ = try #require(try await trip.session.saveDayUnusedMode(.cycling, unused: true, tripID: trip.tripID, day: day))
        #expect(try await trip.layers().filter { $0.movementID == fast.id }.isEmpty)
    }

    /// A position that jumps 1.6 km in 20 s, faster than any drive, is not a journey: its road is not drawn
    /// though it is over a kilometre and close to the line.
    @Test func aJumpFasterThanAnyDriveKeepsItsStraightLine() async throws {
        let trip = try await Wiring.trip([(0, 0.00018, 1.004), (20, 0.00018, 1.0184), (3_600, 0.00018, 1.030), (3_900, 0.00018, 1.0336)])
        defer { trip.fixture.clean() }
        let area = try await trip.importArea(Wiring.osm(Wiring.road(from: 1.000, to: 1.040)), named: "Road.osm")
        let byID = Dictionary(uniqueKeysWithValues: try await trip.observations().map { ($0.id, $0) })
        let jump = try #require(trip.analysis.movements.filter { $0.kind == .movement && $0.pointIDs.count == 2 }.min { $0.start < $1.start })
        let points = jump.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
        try #require(points.count == 2 && RouteFirstRoads.straightMeters(points) > RouteFirstRoads.unfittingGuessMinimumMeters)
        try #require(LibrarySession.guessedRoadMode(for: jump, observations: byID, railLine: false, unused: []) == .driving)
        let road = Wiring.earlierRoad(trip, movement: jump, points: points, area: area, geometry: try Self.detour(points, 1.2), mode: .driving, fits: false)
        try trip.insert(road)
        #expect(try await trip.layers().filter { $0.movementID == jump.id }.isEmpty)
    }
}
