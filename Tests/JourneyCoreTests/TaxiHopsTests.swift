import Foundation
import Testing

@testable import JourneyCore

struct TaxiHopsTests {
    private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
        .init(time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }

    @Test func gatePhotosWhileTaxiingStartTheFlightLine() throws {
        // At the gate, two photos rolling to the runway, then the cabin 1,250 km away two hours later.
        let gate = try point(0, 10.0000, 20.0000)
        let points = [gate, try point(10, 9.9900, 20.0000), try point(15, 9.9800, 19.9960), try point(135, 11.00000, 9.00000)]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.count == 1)
        let flight = try #require(lines.first)
        #expect(flight.kind == .flight && flight.start == gate.time && flight.end == points[3].time)
        #expect(flight.parts.first?.first == gate.coordinate && flight.parts.last?.last == points[3].coordinate)
    }

    @Test func taxiAfterLandingEndsTheFlightAndTheDriveIntoTownStaysOnTheGround() throws {
        let points = [try point(0, 10.0000, 20.0000), try point(120, 11.00000, 9.00000),
                      try point(125, 10.99581, 9.00498), try point(132, 10.99163, 9.00996), try point(240, 11.18, 9.50)]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.map(\.kind) == [.flight, .photoOrder])
        #expect(lines[0].start == points[0].time && lines[0].end == points[3].time)
        #expect(lines[1].start == points[3].time && lines[1].parts == [[points[3].coordinate, points[4].coordinate]])
    }

    @Test func aDriveToTheAirportIsNotTaxiing() throws {
        // From 4.6 km out, shortly before take-off: too far from the runway to be the aircraft.
        let late = [try point(-25, 9.9585, 20.0000), try point(-15, 10.0000, 20.0000), try point(105, 11.00000, 9.00000)]
        // Arriving near the terminal more than an hour before take-off: a walk, too slow and early to be the aircraft.
        let early = [try point(-80, 9.9650, 20.0000), try point(-15, 10.0000, 20.0000), try point(105, 11.00000, 9.00000)]
        for points in [late, early] {
            let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
            #expect(lines.map(\.kind) == [.photoOrder, .flight])
            #expect(lines[1].start == points[1].time)
        }
    }

    @Test func taxiingMovementsBesideAFlightAreFoundAndDrivesAreNot() throws {
        let taxi = UUID(), flight = UUID(), arrival = UUID(), drive = UUID(), home = UUID()
        let found = TaxiHops.movements([
            (home, [try point(-240, 9.90, 19.57), try point(-200, 9.96, 19.79)]),
            (drive, [try point(-200, 9.96, 19.79), try point(-150, 10.01, 19.99)]),
            (taxi, [try point(-5, 10.0000, 20.0000), try point(0, 9.9900, 20.0000), try point(4, 9.9800, 19.9960)]),
            (flight, [try point(4, 9.9800, 19.9960), try point(124, 11.00000, 9.00000)]),
            (arrival, [try point(124, 11.00000, 9.00000), try point(131, 10.99163, 9.00996)]),
        ])
        #expect(found == [taxi, arrival])
        // Without a flight beside them the same photos are an ordinary ground movement.
        #expect(TaxiHops.movements([(taxi, [try point(-5, 10.0000, 20.0000), try point(4, 9.9800, 19.9960)])]).isEmpty)
    }

    @Test func roadRoutingSkipsTheTaxiButStillRoutesADriveToTheAirport() async throws {
        for (start, isTaxi) in [(0.0, true), (-0.06, false)] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let helper = PhotoGPSEvidenceTests()
            _ = try helper.photo(fixture, "A.jpg", time: "2026:06:14 00:00:00", coordinate: (0, start))
            _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:04:00", coordinate: (0, (start + 0.02) / 2))
            _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 00:08:00", coordinate: (0, 0.02))
            _ = try helper.photo(fixture, "D.jpg", time: "2026:06:14 00:40:00", coordinate: (0, 2.0))
            let (library, trip) = try await helper.trip(fixture)
            _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
            let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
            let analysis = try #require(workspace.analysis)
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            let ground = try #require(analysis.movements.first { movement in
                movement.pointIDs.compactMap { byID[$0] }.allSatisfy { $0.coordinate.longitude <= 0.02 + 1e-9 } && movement.pointIDs.count >= 2
            })
            let plan = try RecallRoadRoutingPlan(workspace: workspace)
            #expect(plan.tasks.contains { $0.movementID == ground.id } == !isTaxi)
            #expect(plan.skipped.contains { $0.movementID == ground.id && $0.reason == .nonRoadOnly } == isTaxi)
        }
    }

    @Test func aRideAfterWaitingAtTheTerminalIsRoutedNotTaxied() async throws {
        // Landing photo, a photo at the baggage claim six minutes later, then a 3 km ride to a hotel.
        let landing = [try point(0, 10.0000, 20.0000), try point(120, 11.00000, 9.00000)]
        let claim = try point(126, 10.99994, 8.99967), hotel = try point(132, 10.99515, 8.97320)
        let lines = RecallConnectorBuilder.connectors(points: landing + [claim, hotel], covered: [])
        #expect(lines.map(\.kind) == [.flight, .photoOrder])
        #expect(TaxiHops.movements([(UUID(), landing), (UUID(), [claim, hotel])]).isEmpty)

        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", time: "2026:06:14 00:00:00", coordinate: (0, -2.0))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:30:00", coordinate: (0, 0.00002))
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 00:36:00", coordinate: (0, 0.0004))
        _ = try helper.photo(fixture, "D.jpg", time: "2026:06:14 00:42:00", coordinate: (0, 0.027))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let analysis = try #require(workspace.analysis)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let ride = try #require(analysis.movements.first { movement in
            movement.pointIDs.compactMap { byID[$0] }.contains { $0.coordinate.longitude > 0.02 }
        })
        #expect(TaxiHops.movementIDs(analysis.movements, observations: byID).isEmpty)
        let plan = try RecallRoadRoutingPlan(workspace: workspace)
        #expect(plan.tasks.contains { $0.movementID == ride.id && $0.mode == .driving })
    }
}
