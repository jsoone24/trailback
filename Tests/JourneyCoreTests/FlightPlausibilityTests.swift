import Foundation
import Testing

@testable import JourneyCore

/// A flight is long, fast and no faster than an aircraft; a lone position that jumps away and back
/// is a suspect position, not travel.
struct FlightPlausibilityTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private func point(_ seconds: Double, _ latitude: Double, _ longitude: Double, pinned: Bool = false) throws -> RecallConnectorBuilder.Point {
        .init(time: Self.start.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), pinned: pinned)
    }

    @Test func aJumpOfTwentyKilometresInFiveSecondsIsNotAFlight() throws {
        // A walk, then a position 22 km away five seconds after the last photo, and the walk goes on there.
        let points = [try point(0, 0, 0), try point(300, 0, 0.002), try point(305, 0, 0.2), try point(600, 0, 0.202), try point(900, 0, 0.204)]
        #expect(!TaxiHops.isFlight(from: points[1], to: points[2]))
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(!lines.contains { $0.kind == .flight })
        // The jump is an unknown link, not a line of travel; the walks on either side stay inferred.
        #expect(lines.map(\.kind) == [.photoOrder, .unknown, .photoOrder])
        #expect(lines[1].start == points[1].time && lines[1].end == points[2].time)
    }

    @Test func aFlightNeedsDistanceAndAnAircraftsSpeed() throws {
        // 222 km in 32 minutes: a short flight. 111 km in 20 seconds: faster than any aircraft.
        #expect(TaxiHops.isFlight(from: try point(0, 0, 0), to: try point(32 * 60, 0, 2)))
        #expect(!TaxiHops.isFlight(from: try point(0, 0, 0), to: try point(20, 0, 1)))
        // 55 km in five minutes is an aircraft's speed over too short a way to be a flight alone.
        #expect(!TaxiHops.isFlight(from: try point(0, 0, 0), to: try point(300, 0, 0.5)))
        #expect(TaxiHops.isCabinStep(from: try point(0, 0, 0), to: try point(300, 0, 0.5)))
        // A long flight stays one whatever the clocks make of its speed.
        #expect(TaxiHops.isFlight(from: try point(0, 0, 0), to: try point(3 * 3600, 0, 60)))
    }

    @Test func cabinSamplesCountOnlyJoinedToAFlight() throws {
        let ground = UUID(), flight = UUID(), cabin = UUID(), lone = UUID()
        let observations: [(UUID, [RecallConnectorBuilder.Point])] = [
            (ground, [try point(0, 0, 0), try point(600, 0, 0.05)]),
            (flight, [try point(600, 0, 0.05), try point(3 * 3600, 0, 20)]),
            (cabin, [try point(3 * 3600, 0, 20), try point(3 * 3600 + 300, 0, 20.5)]),
            (lone, [try point(9 * 3600, 0, 21), try point(9 * 3600 + 300, 0, 21.5)]),
        ]
        #expect(TaxiHops.flying(observations) == [false, true, true, false])
    }

    @Test func aLonePositionThatJumpsAwayAndBackIsSetAsideAndTheRouteRunsOn() throws {
        // A walk east; one photo 30 km north in its middle, ten seconds after and before its neighbours.
        let points = [try point(0, 0, 0), try point(120, 0, 0.002), try point(130, 0.27, 0.002), try point(140, 0, 0.0021),
                      try point(300, 0, 0.004)]
        let jumps = RecallConnectorBuilder.loneJumps(points)
        #expect(jumps.map(\.index) == [2] && jumps.first?.before == 1 && jumps.first?.after == 3)
        #expect(RecallConnectorBuilder.impossibleExcursions(points).map(\.index) == [2])
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(!lines.isEmpty && lines.allSatisfy { $0.kind == .photoOrder && !$0.waypoints.contains(points[2]) })
        #expect(lines.first?.start == points[0].time && lines.last?.end == points[4].time)
        // A position the owner confirmed stays on the route.
        var pinned = points
        pinned[2] = try point(130, 0.27, 0.002, pinned: true)
        #expect(RecallConnectorBuilder.loneJumps(pinned).isEmpty)
    }

    @Test func aBurstAtTheFarPlaceIsOneSuspectAndAStaleReturnIsTheOddOneOut() throws {
        // Three photos of one burst at the far place.
        let burst = [try point(0, 0, 0), try point(60, 0, 0.001), try point(70, 0.2, 0), try point(70, 0.2, 0), try point(71, 0.2, 0.0001),
                     try point(80, 0, 0.0012), try point(200, 0, 0.002)]
        #expect(RecallConnectorBuilder.loneJumps(burst).map(\.index) == [2, 3, 4])
        // Arrived at a new place, one photo still stamped with the old one, then the trip goes on at the new place.
        let stale = [try point(0, 0, 0), try point(60, 0, 0.001), try point(70, 0.2, 0), try point(80, 0, 0.001),
                     try point(90, 0.2, 0.0001), try point(300, 0.2, 0.002), try point(600, 0.2, 0.004)]
        #expect(RecallConnectorBuilder.loneJumps(stale).map(\.index) == [3])
    }

    @Test func aSlowDetourAndTwoRealFlightsAreNotJumps() throws {
        // Twenty minutes each way to a place 20 km off: a drive, not a jump.
        let detour = [try point(0, 0, 0), try point(1_200, 0.18, 0), try point(2_400, 0, 0.001)]
        #expect(RecallConnectorBuilder.loneJumps(detour).isEmpty)
        // 222 km there and back at an aircraft's speed, one photo at the far end.
        let flights = [try point(0, 0, 0), try point(1_900, 0, 2), try point(3_800, 0, 0.001)]
        #expect(RecallConnectorBuilder.loneJumps(flights).isEmpty)
    }

    @Test func theAnalysisLeavesALoneJumpOutOfTheChainAndCallsNoFastStepAFlight() throws {
        let source = UUID()
        func photo(_ seconds: Double, _ latitude: Double, _ longitude: Double) throws -> TrackObservation {
            TrackObservation(sourceID: source, segmentID: "camera", timestamp: Self.start.addingTimeInterval(seconds),
                coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), accuracyMeters: 5, origin: .photoGPS, sourcePath: "p\(seconds)")
        }
        let points = [try photo(0, 0, 0), try photo(120, 0, 0.004), try photo(130, 0.27, 0.004), try photo(140, 0, 0.0041), try photo(260, 0, 0.008)]
        let trip = TravelTrip(id: UUID(), title: "Jump", start: Self.start, end: Self.start.addingTimeInterval(86_400), timeZoneID: "UTC",
            photoIDs: [], evidenceSourceIDs: [source])
        let analysis = try TripAnalyzer.analyze(revision: TripRevision(id: UUID(), trip: trip, createdAt: Self.start, supersedesID: nil),
            points: points, photos: [])
        #expect(!analysis.movements.contains { $0.kind == .gap })
        #expect(!analysis.movements.flatMap(\.pointIDs).contains(points[2].id))
        #expect(analysis.movements.allSatisfy { !$0.modeAlternatives.contains(.flight) })
        #expect(analysis.movements.first?.start == points[0].timestamp && analysis.movements.last?.end == points[4].timestamp)
        #expect(analysis.warnings.contains { $0.contains("의심 위치") })
        #expect(TripAnalyzer.modes(speed: 120) == [.unknown])
    }

    @Test func aCabinLabelAloneDoesNotOpenAFlight() {
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, flying: false, scenes: ["aircraft_cabin_in_flight"],
            meters: 30_000, seconds: 600, walkable: false, gap: false) == .road)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, flying: true, scenes: [],
            meters: 300_000, seconds: 3_000, walkable: false, gap: false) == .flight)
    }

    @Test func cabinPhotosSecondsApartDoNotEndTheFlight() throws {
        // A walk, a climb, 150 km of cruise, then photos on the way down every two minutes, two of
        // them fifteen seconds (3.7 km) apart, the landing and a walk.
        let points = [try point(0, 0, 0), try point(600, 0, 0.003), try point(1_500, 0, 1), try point(2_100, 0, 2.35),
                      try point(2_220, 0, 2.62), try point(2_235, 0, 2.6535), try point(2_355, 0, 2.92), try point(2_475, 0, 3.19),
                      try point(3_000, 0, 3.5), try point(3_600, 0, 3.503)]
        #expect(!TaxiHops.isCabinStep(from: points[4], to: points[5]))
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.map(\.kind) == [.photoOrder, .flight, .photoOrder])
        #expect(lines[1].start == points[1].time && lines[1].end == points[8].time)
        // On a trip without flights none of it is read as one.
        #expect(!RecallConnectorBuilder.connectors(points: points, covered: [], infersFlights: false).contains { $0.kind == .flight })
    }

    @Test func aShortFlightPhotographedEveryFewMinutesIsAFlightByItsTwoEnds() throws {
        // No hop reaches 100 km: 60 km every four minutes, 180 km from the first cabin photo to the last.
        let points = [try point(0, 0, 0), try point(600, 0, 0.003), try point(1_200, 0, 0.4), try point(1_440, 0, 0.94),
                      try point(1_680, 0, 1.48), try point(1_920, 0, 2.02), try point(2_500, 0, 2.3), try point(3_100, 0, 2.303)]
        #expect(!zip(points, points.dropFirst()).contains { TaxiHops.isFlight(from: $0, to: $1) })
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.map(\.kind) == [.photoOrder, .flight, .photoOrder])
        #expect(lines[1].start == points[1].time && lines[1].end == points[6].time)
        // The same samples with one step no aircraft makes (40 km in ten seconds) are not a flight.
        let wrong = [try point(0, 0, 0), try point(300, 0, 0.002), try point(540, 0, 0.54), try point(780, 0, 1.08),
                     try point(790, 0, 1.44), try point(1_090, 0, 1.442)]
        #expect(TaxiHops.isFlight(from: wrong[1], to: wrong[4]))
        #expect(!RecallConnectorBuilder.connectors(points: wrong, covered: []).contains { $0.kind == .flight })
    }

    @Test func twoWindowPhotosOnAFastTrainStayALineInPhotoOrder() throws {
        // 5 km in a minute, 300 km/h: faster than a recorded track's step may be, slower than any aircraft.
        let train = [try point(0, 0, 0), try point(60, 0, 0.045)]
        #expect(RecallConnectorBuilder.isJump(train[0], train[1]) && !TaxiHops.isAircraftPace(from: train[0], to: train[1]))
        #expect(RecallConnectorBuilder.connectors(points: train, covered: []).map(\.kind) == [.photoOrder])
        // At an aircraft's pace, joined to no flight, the same distance is an unknown link.
        let jump = [try point(0, 0, 0), try point(30, 0, 0.045)]
        #expect(RecallConnectorBuilder.connectors(points: jump, covered: []).map(\.kind) == [.unknown])
    }
}
