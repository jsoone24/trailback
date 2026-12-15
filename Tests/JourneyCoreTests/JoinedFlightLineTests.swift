import Foundation
import Testing

@testable import JourneyCore

/// A flight's line through the readings an airliner could have flown through, and a flight from one airport
/// to another whose single hops are too short to be one. Invented airports and readings near the equator.
struct JoinedFlightLineTests {
    private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double, pinned: Bool = false) throws -> RecallConnectorBuilder.Point {
        .init(time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude),
            pinned: pinned)
    }
    private func airport(_ id: String, _ latitude: Double, _ longitude: Double) throws -> AirportPlace {
        AirportPlace(id: id, iata: id, name: "Airport \(id)", coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude),
            country: "XX", type: "large_airport", scheduledService: true)
    }
    private func near(_ line: [GeoCoordinate], _ point: RecallConnectorBuilder.Point, within meters: Double = 1_000) -> Bool {
        line.contains { GeoMath.distance($0, point.coordinate) <= meters }
    }

    /// A flight of about 650 km in 90 minutes: an old fix 25 km from the departure 45 minutes after take-off,
    /// from which the next reading is 320 km off 18 seconds later, and one reading far ahead of the aircraft,
    /// are left off; the readings in the air between stay on the line.
    @Test func aFlightLineSkipsReadingsNoAirlinerReachesInTime() throws {
        let gate = try point(0, 0, 0), arrival = try point(90, 0, 5.85)
        let climb = try point(10, 0.02, 0.7)
        let stale = try point(45, 0.2, 0.1)
        let cruise = [try point(45.3, 0.03, 3.0), try point(50, 0.05, 3.3)]
        let ahead = try point(52, 0.4, 5.0)
        let descent = try point(80, 0.01, 5.2)
        let points = [gate, climb, stale] + cruise + [ahead, descent, arrival]
        let kept = try #require(RecallConnectorBuilder.airlinerChain(points)).map { points[$0] }
        #expect(kept == [gate, climb] + cruise + [descent, arrival])
        let line = RecallConnectorBuilder.flightGeometry(through: points.shuffled())
        #expect(line.first == gate.coordinate && line.last == arrival.coordinate)
        #expect(near(line, climb) && cruise.allSatisfy { near(line, $0) } && near(line, descent))
        #expect(!near(line, stale, within: 10_000) && !near(line, ahead, within: 10_000))
        // Ends no airliner can fly between in the time are joined alone.
        let late = try point(12, 0, 5.85)
        #expect(RecallConnectorBuilder.airlinerChain([gate, climb, late]) == nil)
        #expect(RecallConnectorBuilder.flightGeometry(through: [gate, climb, late]) == RecallConnectorBuilder.path(gate.coordinate, late.coordinate))
    }

    /// A fix the phone repeated for half an hour counts once: the readings that moved win over it.
    @Test func aRepeatedFixDoesNotOutweighTheReadingsThatMoved() throws {
        let gate = try point(0, 0, 0), arrival = try point(120, 0, 9)
        // Stuck near the departure from minute 20 to 48; the aircraft was flying meanwhile.
        let stuck = try (0..<8).map { try point(20 + Double($0) * 4, 0.1, 0.4) }
        let moving = [try point(22, 0, 1.6), try point(26, 0, 2.0), try point(30, 0, 2.6), try point(40, 0, 3.4)]
        let points = ([gate] + stuck + moving + [arrival]).sorted { $0.time < $1.time }
        let kept = try #require(RecallConnectorBuilder.airlinerChain(points)).map { points[$0] }
        #expect(moving.allSatisfy(kept.contains))
        #expect(!stuck.contains(where: kept.contains))
    }

    /// From the last reading at one airport to the first at another, 730 km in 67 minutes, every hop under
    /// 100 km and one reading 95 km off in four seconds: one flight that skips that reading, not grey pieces.
    @Test func readingsFromOneAirportToAnotherAtAnAirlinersPaceAreOneFlight() throws {
        let known = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 6.57)], sourceDigest: "test").flightAirports
        let takeOff = try point(0, 0, 0.002), landing = try point(67, 0, 6.568)
        let stale = try point(0.07, 0.3, 0.8)
        let air = try (1...8).map { try point(Double($0) * 7.4, 0, 0.73 * Double($0)) }
        let points = [try point(-10, 0, 0.001), takeOff, stale] + air + [landing, try point(80, 0, 6.569)]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [], airports: known)
        let flight = try #require(lines.first { $0.kind == .flight })
        #expect(flight.start == takeOff.time && flight.end == landing.time)
        #expect(!flight.waypoints.contains(stale))
        #expect(air.allSatisfy(flight.waypoints.contains))
        #expect(!lines.contains { $0.kind == .unknown && $0.end > takeOff.time && $0.start < landing.time })
        // Without the airports the same readings are not one flight from airport to airport.
        let plain = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(!plain.contains { $0.kind == .flight && $0.start == takeOff.time && $0.end == landing.time })
        // A trip the owner says had no flight draws none.
        #expect(!RecallConnectorBuilder.connectors(points: points, covered: [], infersFlights: false, airports: known).contains { $0.kind == .flight })
    }

    /// The phone repeats the departure airport's fix until a burst of readings 200 km out arrives four seconds
    /// later, then holds one fix for half an hour, then the arrival: one flight between the two airports. No
    /// airliner reaches the burst from the airport in time, so the line passes the held fix alone.
    @Test func aBurstNoAirlinerReachesFromTheAirportIsLeftOffTheFlight() throws {
        let known = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 6.57)], sourceDigest: "test").flightAirports
        let held = try (0..<4).map { try point(-0.4 + Double($0) * 0.1, 0, 0.002) }
        let burst = try (0..<20).map { try point(0.07 + Double($0) * 0.25, 0.1, 1.8 + Double($0) * 0.01) }
        let stuck = try (0..<10).map { try point(20 + Double($0) * 3, 0.05, 3.2) }
        let landing = try point(67, 0, 6.568)
        let points = held + burst + stuck + [landing]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [], airports: known)
        let flight = try #require(lines.first { $0.kind == .flight })
        #expect(flight.start == held[3].time && flight.end == landing.time)
        #expect(!burst.contains(where: flight.waypoints.contains))
        #expect(flight.waypoints.contains(stuck[0]))
        #expect(!lines.contains { $0.kind == .unknown && $0.end > held[3].time && $0.start < landing.time })
    }

    /// A line already drawn over part of the time (a route or a chosen mode) keeps the hops as they were: the
    /// flight from airport to airport is not read over it, and nothing is drawn across the drawn line.
    @Test func aDrawnLineInsideTheRunKeepsItsHops() throws {
        let known = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 6.57)], sourceDigest: "test").flightAirports
        let takeOff = try point(0, 0, 0.002), landing = try point(67, 0, 6.568)
        let air = try (1...8).map { try point(Double($0) * 7.4, 0, 0.73 * Double($0)) }
        let points = [takeOff, try point(0.07, 0.3, 0.8)] + air + [landing]
        let drawn = DateInterval(start: air[2].time, end: air[3].time)
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [drawn], airports: known)
        #expect(!lines.contains { $0.start < drawn.end && $0.end > drawn.start })
        #expect(!lines.contains { $0.kind == .flight && $0.start == takeOff.time && $0.end == landing.time })
    }

    /// A drive between two airports 110 km apart over three hours, with one position that jumped and came
    /// back, is no flight: it stays the ground hops it was.
    @Test func aGroundJourneyBetweenTwoAirportsStaysUnconfirmed() throws {
        let known = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 1.0)], sourceDigest: "test").flightAirports
        var points = [try point(0, 0, 0.002)]
        points += try (1...11).map { try point(Double($0) * 15, 0, 0.083 * Double($0)) }
        points.insert(try point(46, 0.4, 0.25), at: 4)
        points.append(try point(180, 0, 0.998))
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [], airports: known)
        #expect(!lines.contains { $0.kind == .flight })
        #expect(RecallConnectorBuilder.airportFlightRuns(points, airports: known).isEmpty)
        // A long gap between two airports far apart at no airliner's pace stays unknown.
        let slow = [try point(0, 0, 0.002), try point(300, 0, 3.0), try point(301, 0.9, 3.0), try point(1_200, 0, 6.568)]
        let wide = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 6.57)], sourceDigest: "wide").flightAirports
        #expect(RecallConnectorBuilder.airportFlightRuns(slow, airports: wide).isEmpty)
        #expect(RecallConnectorBuilder.connectors(points: slow, covered: [], airports: wide).contains { $0.kind == .unknown })
    }

    /// A high-speed train between two airport stations 530 km apart in two hours, a reading every ten minutes
    /// at about 265 km/h: fast enough to be a jump, but no hop is past any train, so it is no flight.
    @Test func aFastTrainBetweenTwoAirportStationsIsNoFlight() throws {
        let known = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 4.802)], sourceDigest: "train").flightAirports
        let points = try [try point(-10, 0, 0.001)] + (0...12).map { try point(Double($0) * 10, 0, 0.002 + 0.4 * Double($0)) }
        #expect(RecallConnectorBuilder.airportFlightRuns(points, airports: known).isEmpty)
    }
}
