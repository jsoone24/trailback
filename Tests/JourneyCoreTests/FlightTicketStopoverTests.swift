import Foundation
import Testing

@testable import JourneyCore

/// A ticket names an airport and a time. A flight that left at it and runs on past its destination stopped
/// there, whatever the pins around would let one aircraft fly; a place the ticket rules out is no place on
/// the way, unless the device itself recorded it.
struct FlightTicketStopoverTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static func at(_ latitude: Double, _ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: latitude, longitude: longitude) }
    private static let ardenvale = at(-37.5, 66.5), brightwater = at(-24.5, -5.5), corrin = at(-40.5, -63.5)
    private static func hours(_ value: Double) -> Date { start.addingTimeInterval(value * 3600) }

    private static let catalog = AirportCatalog(airports: [
        AirportPlace(id: "XARD", iata: "ARD", name: "Ardenvale", coordinate: ardenvale, country: "XA", type: "large_airport", scheduledService: true),
        AirportPlace(id: "XBRW", iata: "BRW", name: "Brightwater", coordinate: brightwater, country: "XB", type: "large_airport", scheduledService: true),
        AirportPlace(id: "XCOR", iata: "COR", name: "Corrin", coordinate: corrin, country: "XC", type: "large_airport", scheduledService: true),
    ], sourceDigest: "test")

    /// ARD to BRW, leaving at hour 0.
    private static let ticket = FlightTicketLeg(photoID: UUID(), departure: hours(0), originCode: "ARD", destinationCode: "BRW",
                                                 origin: ardenvale, destination: brightwater)

    private func point(_ hour: Double, _ place: GeoCoordinate, observed: Bool = false, record: Bool = false) -> RecallConnectorBuilder.Point {
        .init(time: Self.hours(hour), coordinate: place, record: record, observed: observed)
    }

    private func flights(_ points: [RecallConnectorBuilder.Point], tickets: [FlightTicketLeg]) -> [RecallConnector] {
        RecallConnectorBuilder.connectors(points: points, covered: [], tickets: tickets).filter { $0.kind == .flight }
    }

    // MARK: Reading a ticket

    @Test func aTicketPhotoNamesTheAirportsAndWhenItLeft() throws {
        // The ticket photographed at 21:00 on the 20th (the camera's clock), printing 21 MAR 00:15.
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let wall = try #require(calendar.date(from: DateComponents(year: 2030, month: 3, day: 20, hour: 21)))
        let photoTime = Self.start
        let ticket = try #require(FlightTicketLeg.read(lines: ["ZZ 101", "ARD TO BRW", "21MAR 0015", "GATE 4"], photoID: UUID(), photoTime: photoTime,
                                                       wall: wall, catalog: Self.catalog))
        #expect(ticket.originCode == "ARD" && ticket.destinationCode == "BRW")
        #expect(ticket.origin == Self.ardenvale && ticket.destination == Self.brightwater)
        #expect(ticket.departure == photoTime.addingTimeInterval(3 * 3600 + 15 * 60))
        // A pair of codes the catalog does not know, or a ticket photographed days before it, is no ticket.
        #expect(FlightTicketLeg.read(lines: ["XXX TO YYY", "21MAR 0015"], photoID: UUID(), photoTime: photoTime, wall: wall, catalog: Self.catalog) == nil)
        let early = try #require(calendar.date(from: DateComponents(year: 2030, month: 3, day: 18, hour: 21)))
        #expect(FlightTicketLeg.read(lines: ["ARD TO BRW", "21MAR 0015"], photoID: UUID(), photoTime: photoTime, wall: early, catalog: Self.catalog) == nil)
    }

    // MARK: The map's lines

    @Test func aTicketSplitsAFlightThePinsWouldLetOneAircraftFly() throws {
        // Ardenvale at the ticket's departure, Corrin 15 hours on: one aircraft could do it (10 000 km), the
        // ticket says it stopped at Brightwater.
        let points = [point(0, Self.ardenvale), point(15, Self.corrin)]
        let before = flights(points, tickets: [])
        #expect(before.count == 1 && before[0].waypoints.map(\.coordinate) == [Self.ardenvale, Self.corrin])
        let after = flights(points, tickets: [Self.ticket])
        #expect(after.count == 2)
        guard after.count == 2 else { return }
        #expect(after[0].waypoints.first == points[0] && after[0].waypoints.last?.coordinate == Self.brightwater)
        #expect(after[1].waypoints.first?.coordinate == Self.brightwater && after[1].waypoints.last == points[1])
        #expect(after[0].end <= after[1].start && after[0].start == points[0].time && after[1].end == points[1].time)
    }

    @Test func aTicketThatIsNotThisFlightsLeavesItAlone() throws {
        // The flight left a day after the ticket's: it is another flight.
        let points = [point(30, Self.ardenvale), point(44, Self.corrin)]
        #expect(flights(points, tickets: [Self.ticket]).map(\.waypoints) == flights(points, tickets: []).map(\.waypoints))
        // A flight that ends at the ticket's destination is whole.
        let direct = [point(0, Self.ardenvale), point(9, Self.brightwater)]
        #expect(flights(direct, tickets: [Self.ticket]).map(\.waypoints) == flights(direct, tickets: []).map(\.waypoints))
    }

    @Test func aPinTheTicketRulesOutIsNoPlaceOnTheWayAndTheFlightRunsThroughTheDevicesPosition() throws {
        // A Corrin pin 11 hours after the ticket's departure (Brightwater first, then Corrin takes 13 hours
        // at the fastest) and a position the camera recorded at Brightwater an hour later.
        let pin = point(11, Self.corrin)
        let landed = point(12, Self.brightwater, observed: true)
        let points = [point(0, Self.ardenvale), pin, landed]
        #expect(flights(points, tickets: []).contains { $0.waypoints.contains(pin) })
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [], tickets: [Self.ticket])
        #expect(!lines.contains { $0.waypoints.contains(pin) })
        #expect(lines.contains { $0.kind == .flight && $0.waypoints.last == landed })
    }

    @Test func aTicketGivesWayToAPositionTheDeviceRecorded() throws {
        // The same Corrin position, but the camera recorded it (or a track did): the traveller was there, the
        // ticket does not say otherwise, and the flight is the one the readings draw.
        for (observed, record) in [(true, false), (false, true)] {
            let points = [point(0, Self.ardenvale), point(11, Self.corrin, observed: observed, record: record)]
            #expect(RecallConnectorBuilder.connectors(points: points, covered: [], tickets: [Self.ticket]).map(\.waypoints)
                    == RecallConnectorBuilder.connectors(points: points, covered: []).map(\.waypoints))
            #expect(flights(points, tickets: [Self.ticket]).count == 1)
        }
    }

    // MARK: The photos in the air

    @Test func photosInTheAirStandOnTheLineOfTheLegTheyWereTakenOn() throws {
        let fixes = [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(-0.3), coordinate: Self.ardenvale, camera: "A"),
                     PhotoFixFusion.Fix(id: UUID(), time: Self.hours(15), coordinate: Self.corrin, camera: "A")]
        let early = (id: UUID(), time: Self.hours(3)), late = (id: UUID(), time: Self.hours(11))
        // The owner's pin at Corrin when the aircraft could have been there: it stays a pin, and does not move the flight.
        let pins = [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(14.5), coordinate: Self.corrin, camera: "pin")]
        func place(_ tickets: [FlightTicketLeg]) -> [UUID: PhotoFixFusion.Placement] {
            var context = PhotoFixFusion.FlightContext(stamps: [early, late].map { .init(time: $0.time, camera: "", clock: nil) })
            context.pins = pins
            context.modes.tickets = tickets
            return PhotoFixFusion.timePlacements(unlocated: [early, late], trusted: fixes, context: context)
        }
        func detour(_ place: GeoCoordinate, _ from: GeoCoordinate, _ to: GeoCoordinate) -> Double {
            GeoMath.distance(from, place) + GeoMath.distance(place, to) - GeoMath.distance(from, to)
        }
        let old = place([])
        let wasOne = try #require(old[early.id])
        #expect(wasOne.onFlightPath && detour(wasOne.coordinate, Self.ardenvale, Self.corrin) < 20_000)
        let new = place([Self.ticket])
        let first = try #require(new[early.id]), second = try #require(new[late.id])
        #expect(first.onFlightPath && second.onFlightPath)
        #expect(detour(first.coordinate, Self.ardenvale, Self.brightwater) < 20_000)
        #expect(detour(second.coordinate, Self.brightwater, Self.corrin) < 20_000)
        // The ticket changes nothing the readings fix: every other input is as it was.
        #expect(pins.count == 1 && fixes.count == 2)
    }

    @Test func aTicketTheReadingsContradictSplitsNothing() throws {
        // A trusted position at Corrin 11 hours after the departure: the ticket cannot be right about it.
        let fixes = [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(-1), coordinate: Self.ardenvale, camera: "A"),
                     PhotoFixFusion.Fix(id: UUID(), time: Self.hours(11), coordinate: Self.corrin, camera: "A")]
        let photo = (id: UUID(), time: Self.hours(5))
        func place(_ tickets: [FlightTicketLeg]) -> PhotoFixFusion.Placement? {
            var context = PhotoFixFusion.FlightContext(stamps: [.init(time: photo.time, camera: "", clock: nil)])
            context.modes.tickets = tickets
            return PhotoFixFusion.timePlacements(unlocated: [photo], trusted: fixes, context: context)[photo.id]
        }
        #expect(place([Self.ticket]) == place([]) && place([]) != nil)
    }
}
