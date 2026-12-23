import Foundation
import Testing
#if canImport(MapKit)
import MapKit
#endif
@testable import Journey
@testable import JourneyCore

/// Moves the owner set to 비행기 one after another are one flight on the map. Invented readings near the equator.
struct JoinedChosenFlightTests {
    private static let origin = Date(timeIntervalSince1970: 2_000_000)
    private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
        .init(time: Self.origin.addingTimeInterval(minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    /// The line the directions draw for one chosen flight: the great circle between its two ends.
    private func line(_ id: String, _ mode: TravelMode, _ points: [RecallConnectorBuilder.Point]) -> AppleRecallRouteLine {
        let geometry = RecallConnectorBuilder.path(points[0].coordinate, points[points.count - 1].coordinate)
        let coordinates = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        return AppleRecallRouteLine(id: id, requestID: id, movementID: UUID(), mode: mode, start: points[0].time, end: points[points.count - 1].time,
            geometry: geometry, polyline: MKPolyline(coordinates: coordinates, count: coordinates.count), expectedTravelTime: 0)
    }

    /// A flight the app guessed for one move is left to the links, which draw the whole flight as one
    /// curve: a short hop's own curve would cover part of that time and cut the flight in pieces. A flight
    /// the owner chose, and any other mode, is drawn.
    @Test func aGuessedFlightOverOneMoveIsLeftToTheLinks() throws {
        let hop = line("hop", .flight, [try point(0, 0, 0), try point(2, 0, 0.06)])
        let drive = line("drive", .road, [try point(10, 0, 0.1), try point(30, 0, 0.3)])
        #expect(AppleRecallRouteLine.leftToLinks(hop, chosen: false))
        #expect(!AppleRecallRouteLine.leftToLinks(hop, chosen: true))
        #expect(!AppleRecallRouteLine.leftToLinks(drive, chosen: false))
    }

    /// Four chosen flight moves: the gate to an old fix 25 km out an hour after take-off, then (after a move of
    /// 30 seconds the owner left alone, with a jump of 300 km in 30 seconds) the readings in the air down to the
    /// arrival. One dashed flight from the gate to the arrival through the readings in the air, the old fix
    /// left off; a flight hours later and a drive stay their own lines.
    @MainActor @Test func adjacentChosenFlightsAreOneFlightThatSkipsTheStaleFix() throws {
        let gate = try point(0, 0, 0), stale = try point(60, 0.1, 0.2)
        let air = [try point(60.5, 0, 3.0), try point(68, 0, 3.6), try point(81, 0, 4.4)]
        let arrival = try point(92, 0, 5.0)
        let readings: [String: [RecallConnectorBuilder.Point]] = [
            "taxi": [try point(-30, 0, -0.01), try point(-12, 0, -0.005)],
            "out": [gate, stale],
            "cruise": [air[0], air[1]],
            "down": [air[1], air[2], arrival],
            "later": [try point(400, 0, 5.0), try point(500, 0, 10.0)],
            "drive": [try point(95, 0, 5.0), try point(130, 0, 5.4)],
        ]
        let lines = [line("out", .flight, readings["out"]!), line("cruise", .flight, readings["cruise"]!),
                     line("down", .flight, readings["down"]!), line("taxi", .flight, readings["taxi"]!),
                     line("later", .flight, readings["later"]!), line("drive", .road, readings["drive"]!)]
        // The taxi ended twelve minutes before the next move: more than a flight's own wait, so it is apart.
        #expect(AppleRecallDirections.flightRuns(lines).map { $0.map(\.id) } == [["taxi"], ["out", "cruise", "down"], ["later"]])
        let drawn = AppleRecallDirections.joiningFlights(lines) { readings[$0.requestID] ?? [] }
        // A flight the app guessed is never joined to one the owner chose.
        #expect(!AppleRecallDirections.flightRuns(lines, chosen: { $0.id != "cruise" }).joined().contains { $0.id == "cruise" })
        #expect(drawn.map(\.id) == ["taxi", "out+down", "drive", "later"])
        let flight = try #require(drawn.first { $0.id == "out+down" })
        #expect(flight.mode == .flight && flight.provider == nil)
        #expect(flight.start == gate.time && flight.end == arrival.time)
        #expect(flight.geometry.first == gate.coordinate && flight.geometry.last == arrival.coordinate)
        #expect(air.allSatisfy { reading in flight.geometry.contains { GeoMath.distance($0, reading.coordinate) < 1_000 } })
        #expect(!flight.geometry.contains { GeoMath.distance($0, stale.coordinate) < 10_000 })
        #expect(flight.polyline.pointCount == flight.geometry.count)
        // The itinerary reads the same flight: the move between two chosen flights lies in it, with the
        // flight's own ends, and its "?" gives way to it; the drive after it does not.
        let spans = AppleRecallDirections.joinedFlightSpans(lines)
        // Its first flight's line stands for it in the itinerary.
        #expect(spans == [.init(start: gate.time, end: arrival.time, from: gate.coordinate, to: arrival.coordinate, firstRequestID: "out")])
        let between = RecallUnknownHops.Candidate(id: "unrouted:between", movementID: UUID(), requestID: nil, start: stale.time, end: air[0].time,
            from: stale.coordinate, to: air[0].coordinate, reason: .tooManyWaypoints, acceptsMode: true)
        let after = RecallUnknownHops.Candidate(id: "unrouted:after", movementID: UUID(), requestID: nil, start: readings["drive"]![0].time,
            end: readings["drive"]![1].time, from: readings["drive"]![0].coordinate, to: readings["drive"]![1].coordinate, reason: .tooManyWaypoints, acceptsMode: true)
        #expect(RecallUnknownHops.table(candidates: [between, after], covers: []).hops.count == 2)
        #expect(RecallUnknownHops.table(candidates: [between, after], covers: spans.map { ($0.start, $0.end) }).hops.map(\.id) == ["unrouted:after"])
        // A single chosen flight is drawn as it was.
        #expect(AppleRecallDirections.joiningFlights([lines[4]]) { readings[$0.requestID] ?? [] }.map(\.geometry) == [lines[4].geometry])
    }
}
