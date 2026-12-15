import Foundation
import Testing

@testable import JourneyCore

/// A boarding pass the recogniser read one field to a line names the flight: its airports, day and departure.
/// A garbled code that is another airport's is told apart by the photo's own clock, and a flight no position
/// shows is drawn from the ticket alone.
struct FlightBoardingPassTests {
    private static func at(_ latitude: Double, _ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: latitude, longitude: longitude) }
    /// Made-up airports: Ardenvale on a UTC+9 clock, Brindlemoor and Cindral on UTC+8, Corvellan far away.
    private static let ardenvale = at(6.0, 138.7), brindlemoor = at(13.0, 116.0), cindral = at(17.0, 116.0), corvellan = at(30.0, -20.0)
    private static let catalog = AirportCatalog(airports: [
        AirportPlace(id: "ZZAA", iata: "AAC", name: "Ardenvale", coordinate: ardenvale, country: "ZZ", type: "large_airport", scheduledService: true),
        AirportPlace(id: "ZZBB", iata: "BBB", name: "Brindlemoor", coordinate: brindlemoor, country: "ZZ", type: "large_airport", scheduledService: true),
        AirportPlace(id: "ZZCC", iata: "AAG", name: "Cindral", coordinate: cindral, country: "ZZ", type: "small_airport", scheduledService: true),
        AirportPlace(id: "ZZDD", iata: "DDD", name: "Corvellan", coordinate: corvellan, country: "ZZ", type: "large_airport", scheduledService: true),
    ], sourceDigest: "test")

    /// A pass as the recogniser reads it: the origin's city code garbled into another airport's, the codes
    /// also printed alone, the boarding time before the departure, the departure's digits spaced out.
    private static let pass = ["Boarding Pass", "AIRLINES", "FLIGHT NO.", "XX123", "/14JUN26", "BOARDING TIME", "18:05",
                               "FROM X", "AAC", "GATE", "7", "BBB", "FLGHT XX123", "FROM ARDENVALE/AAG", "TO", "BRINDLEMOOR/BBB",
                               "DEP.TIME 1 8 : 35", "SEAT", "1A", "ETKT #"]

    private static func wall(day: Int, hour: Int, minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
    }

    @Test func aPassReadOneFieldToALineNamesTheFlight() throws {
        // Photographed mid-morning on the 14th by a camera on Ardenvale's clock (UTC+9).
        let wall = Self.wall(day: 14, hour: 9, minute: 15), photoTime = wall.addingTimeInterval(-9 * 3600)
        let leg = try #require(FlightTicketLeg.read(lines: Self.pass, photoID: UUID(), photoTime: photoTime, wall: wall, catalog: Self.catalog))
        #expect(leg.originCode == "AAC" && leg.destinationCode == "BBB")
        #expect(leg.departure == photoTime.addingTimeInterval(9 * 3600 + 20 * 60))
        // Without a printed day the photo's own day is the flight's.
        let undated = Self.pass.filter { $0 != "/14JUN26" }
        #expect(FlightTicketLeg.read(lines: undated, photoID: UUID(), photoTime: photoTime, wall: wall, catalog: Self.catalog)?.departure == leg.departure)
    }

    @Test func aPassPhotographedAwayFromItsFlightOrABoardIsNoTicket() throws {
        // Three days after the flight, on Brindlemoor's clock: the garbled code keeps that clock, but the pass is old.
        let late = Self.wall(day: 17, hour: 10, minute: 0)
        #expect(FlightTicketLeg.read(lines: Self.pass, photoID: UUID(), photoTime: late.addingTimeInterval(-8 * 3600), wall: late, catalog: Self.catalog) == nil)
        // On a clock no printed airport keeps, no code is the origin.
        let wall = Self.wall(day: 14, hour: 9, minute: 15)
        #expect(FlightTicketLeg.read(lines: Self.pass, photoID: UUID(), photoTime: wall.addingTimeInterval(2 * 3600), wall: wall, catalog: Self.catalog) == nil)
        // A departures board: rows of a time and a place, whatever codes and labels it shows.
        let board = ["DEPARTURES", "FLIGHT", "GATE", "BOARDING", "18:05 BRINDLEMOOR BBB", "18:35 CORVELLAN DDD", "18:50 CINDRAL AAG", "19:10 BRINDLEMOOR BBB", "AAC"]
        #expect(FlightTicketLeg.read(lines: board, photoID: UUID(), photoTime: wall.addingTimeInterval(-9 * 3600), wall: wall, catalog: Self.catalog) == nil)
        // Text with no ticket's labels.
        #expect(FlightTicketLeg.read(lines: ["AAC", "BBB", "18:35"], photoID: UUID(), photoTime: wall.addingTimeInterval(-9 * 3600), wall: wall,
                                     catalog: Self.catalog) == nil)
    }

    // MARK: The map's lines

    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static func hours(_ value: Double) -> Date { start.addingTimeInterval(value * 3600) }
    private static let ticket = FlightTicketLeg(photoID: UUID(), departure: hours(0), originCode: "AAC", destinationCode: "BBB",
                                                 origin: ardenvale, destination: brindlemoor)

    private func flights(_ points: [RecallConnectorBuilder.Point], tickets: [FlightTicketLeg], infersFlights: Bool = true) -> [RecallConnector] {
        RecallConnectorBuilder.connectors(points: points, covered: [], infersFlights: infersFlights, tickets: tickets).filter { $0.kind == .flight }
    }

    @Test func aFlightNoPositionShowsIsDrawnFromItsTicket() throws {
        // The first position is near Brindlemoor the next morning: nothing before it, and the day of the flight has none.
        let points = [RecallConnectorBuilder.Point(time: Self.hours(15), coordinate: Self.at(13.09, 115.97), observed: true)]
        #expect(flights(points, tickets: []).isEmpty)
        let drawn = flights(points, tickets: [Self.ticket])
        #expect(drawn.count == 1)
        #expect(drawn.first?.waypoints.first == .init(time: Self.hours(0), coordinate: Self.ardenvale))
        #expect(drawn.first?.waypoints.last?.coordinate == Self.brindlemoor)
        // Not on a trip the owner says had no flight.
        #expect(flights(points, tickets: [Self.ticket], infersFlights: false).isEmpty)
    }

    @Test func aTicketFlightGivesWayToThePositions() throws {
        // A position while the flight would be in the air, or the next position far from the destination soon
        // after: the ticket adds nothing, and the lines are those the positions draw.
        let cases = [
            [RecallConnectorBuilder.Point(time: Self.hours(2), coordinate: Self.ardenvale, observed: true)],
            [RecallConnectorBuilder.Point(time: Self.hours(20), coordinate: Self.corvellan, observed: true)],
            [RecallConnectorBuilder.Point(time: Self.hours(-5), coordinate: Self.corvellan, observed: true),
             RecallConnectorBuilder.Point(time: Self.hours(30), coordinate: Self.brindlemoor, observed: true)],
        ]
        for points in cases {
            #expect(RecallConnectorBuilder.connectors(points: points, covered: [], tickets: [Self.ticket]).map(\.waypoints)
                    == RecallConnectorBuilder.connectors(points: points, covered: []).map(\.waypoints))
        }
    }

    // MARK: The photos around it

    @Test func theScenesAroundATicketsFlightTellItsPhases() throws {
        // AAC -> BBB leaves at hour 0 and would come down at about 3.15 h. Before it: a street photo, then the
        // terminal and the gate. On board: cabin photos, one read as the ground mid-flight. Then two photos at
        // the airport at 2.9 h (it came down), a cabin photo while taxiing, the hall, and a taxi out.
        var times: [(String, Double, String?)] = [
            ("street", -1.8, "street"), ("terminal", -1.0, "airport"), ("gate", -0.3, "aircraft_on_ground"),
            ("cabin1", 1, "aircraft_cabin_in_flight"), ("stray", 2, "aircraft_on_ground"), ("unread", 2.5, nil),
            ("cabin2", 2.8, "aircraft_cabin_in_flight"), ("down1", 2.9, "aircraft_on_ground"), ("down2", 2.95, "airport"),
            ("taxiing", 3.0, "aircraft_cabin_in_flight"), ("hall", 3.3, "indoor"), ("taxi1", 3.6, "vehicle"), ("taxi2", 3.7, "street"),
        ]
        var ids: [String: UUID] = [:]
        var modes = PhotoFixFusion.FlightModes()
        modes.tickets = [Self.ticket]
        let photos = times.map { name, hour, scene -> (id: UUID, time: Date) in
            let id = UUID(); ids[name] = id
            if let scene { modes.scenes[id] = scene }
            if scene == "aircraft_cabin_in_flight" { modes.cabin.insert(id) } else if scene != nil { modes.seen.insert(id) }
            return (id, Self.hours(hour))
        }
        times.removeAll()
        let kept = [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(15), coordinate: Self.at(13.09, 115.97), camera: "A")]
        let flight = try #require(PhotoFixFusion.ticketPhases(photos: photos, kept: kept, modes: modes).first)
        #expect(flight.landed == Self.hours(2.9))
        func phase(_ name: String) -> PhotoFixFusion.TicketPhases.Phase? { flight.phases[ids[name]!] }
        #expect(phase("street") == nil && phase("terminal") == .origin && phase("gate") == .origin)
        #expect(["cabin1", "stray", "unread", "cabin2"].allSatisfy { phase($0) == .aloft })
        #expect(["down1", "down2", "taxiing", "hall"].allSatisfy { phase($0) == .destination })
        #expect(phase("taxi1") == nil && phase("taxi2") == nil)
        // Their places: the airports, and on the flight line in time order.
        let placed = PhotoFixFusion.ticketPlacements(unlocated: photos, kept: kept, modes: modes)
        #expect(placed[ids["gate"]!]?.coordinate == Self.ardenvale && placed[ids["hall"]!]?.coordinate == Self.brindlemoor)
        let first = try #require(placed[ids["cabin1"]!]), second = try #require(placed[ids["cabin2"]!])
        #expect(first.onFlightPath && second.onFlightPath && first.fraction < second.fraction)
        // No airport run: it came down at the usual flying time. No ticket, a position in the air, or a trip
        // without flights: nothing.
        var quiet = modes; quiet.scenes = [:]; quiet.cabin = []; quiet.seen = []
        #expect(PhotoFixFusion.ticketPhases(photos: photos, kept: kept, modes: quiet).first?.landed == Self.ticket.pacedArrival)
        var none = modes; none.tickets = []
        #expect(PhotoFixFusion.ticketPhases(photos: photos, kept: kept, modes: none).isEmpty)
        let seen = kept + [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(2), coordinate: Self.at(11.0, 123.0), camera: "A")]
        #expect(PhotoFixFusion.ticketPhases(photos: photos, kept: seen, modes: modes).isEmpty)
        // The owner said the day had no flight (비행이 아니에요): the ticket is not flown.
        var grounded = modes; grounded.grounded = [DateInterval(start: Self.hours(-5), end: Self.hours(19))]
        #expect(PhotoFixFusion.ticketPhases(photos: photos, kept: kept, modes: grounded).isEmpty)
        var flightless = modes; flightless.infersFlights = false
        #expect(PhotoFixFusion.ticketPlacements(unlocated: photos, kept: kept, modes: flightless).isEmpty)
    }

    @Test func aDelayedFlightsGatePhotosStayAtTheAirportItLeft() throws {
        // It left 40 minutes late: the two gate photos after the printed departure are at Ardenvale, and the
        // first cabin photo is where the flight starts.
        var modes = PhotoFixFusion.FlightModes()
        modes.tickets = [Self.ticket]
        let rows: [(Double, String)] = [(-0.5, "airport"), (0.2, "airport"), (0.6, "aircraft_on_ground"), (0.7, "aircraft_cabin_in_flight"), (1.5, "aircraft_cabin_in_flight")]
        let photos = rows.map { hour, scene -> (id: UUID, time: Date) in
            let id = UUID(); modes.scenes[id] = scene
            if scene == "aircraft_cabin_in_flight" { modes.cabin.insert(id) } else { modes.seen.insert(id) }
            return (id, Self.hours(hour))
        }
        let kept = [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(15), coordinate: Self.at(13.09, 115.97), camera: "A")]
        let flight = try #require(PhotoFixFusion.ticketPhases(photos: photos, kept: kept, modes: modes).first)
        #expect(photos.map { flight.phases[$0.id] } == [.origin, .origin, .origin, .aloft, .aloft])
        #expect(flight.tookOff == Self.hours(0.7))
        let placed = PhotoFixFusion.ticketPlacements(unlocated: photos, kept: kept, modes: modes)
        #expect(placed[photos[2].id]?.coordinate == Self.ardenvale && placed[photos[3].id]?.fraction == 0)
    }

    @Test func aFlightLongerThanItsUsualTimeKeepsItsCabinPhotosAboardAndIsOneGroup() throws {
        // AAC -> BBB usually takes about 3.15 h; this one was still in the air at 4 h (cabin photos), with two
        // hours between photos aboard, and came down after.
        var modes = PhotoFixFusion.FlightModes()
        modes.tickets = [Self.ticket]
        let rows: [(Double, String)] = [(-0.5, "airport"), (0.5, "aircraft_cabin_in_flight"), (2.6, "aircraft_cabin_in_flight"),
                                        (3.6, "aircraft_cabin_in_flight"), (4.0, "aircraft_cabin_in_flight"), (4.5, "indoor"), (4.6, "street"), (4.7, "street")]
        let photos = rows.map { hour, scene -> (id: UUID, time: Date) in
            let id = UUID(); modes.scenes[id] = scene
            if scene == "aircraft_cabin_in_flight" { modes.cabin.insert(id) } else { modes.seen.insert(id) }
            return (id, Self.hours(hour))
        }
        let kept = [PhotoFixFusion.Fix(id: UUID(), time: Self.hours(15), coordinate: Self.at(13.09, 115.97), camera: "A")]
        let flight = try #require(PhotoFixFusion.ticketPhases(photos: photos, kept: kept, modes: modes).first)
        #expect(photos.map { flight.phases[$0.id] } == [.origin, .aloft, .aloft, .aloft, .aloft, .destination, nil, nil])
        let moments = photos.map { TripPhotoMoment(photoID: $0.id, time: $0.time, coordinate: nil, locationBasis: .unknown,
                                                  clockRevisionID: nil, locationRevisionID: nil) }
        let times = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.time) })
        let contexts = RecallPhotoEpisodeContext.ticketFlights([flight], times: times) { $0 }
        let groups = try RecallPhotoEpisodes.groups(moments, timeZoneID: "Asia/Tokyo", contexts: contexts)
        #expect(groups.filter { $0.context?.mode == .flight }.map(\.photos.count) == [4])
    }

    @Test func aFlightThePhotosLandEarlyIsStillDrawnThroughItsOwnPlacedPhotos() throws {
        // It came down 40 minutes before the usual flying time. The photos the ticket placed at its airports
        // (the gate before it left, the hall since it came down) are the flight's ends on the map.
        var ticket = Self.ticket
        ticket.landing = ticket.pacedArrival.addingTimeInterval(-40 * 60)
        let points = [RecallConnectorBuilder.Point(time: Self.hours(-0.3), coordinate: Self.ardenvale),
                      RecallConnectorBuilder.Point(time: ticket.pacedArrival.addingTimeInterval(-30 * 60), coordinate: Self.brindlemoor),
                      RecallConnectorBuilder.Point(time: Self.hours(15), coordinate: Self.at(13.09, 115.97), observed: true)]
        let drawn = flights(points, tickets: [ticket])
        #expect(drawn.count == 1 && drawn.first?.waypoints.first?.coordinate == Self.ardenvale && drawn.first?.waypoints.last?.coordinate == Self.brindlemoor)
    }

    // MARK: The itinerary's groups

    @Test func aTicketsFlightIsThreeGroupsTheAirportItLeftTheFlightAndTheAirportItCameDownAt() throws {
        // Photos without positions, 24 to 60 minutes apart: without the ticket only the last two, under
        // 25 minutes apart, stay together; the ticket gathers each airport's photos and the flight's.
        let hours: [Double] = [-1, -0.4, 0.5, 1.5, 2.5, 3.2, 3.6]
        let moments = hours.map { TripPhotoMoment(photoID: UUID(), time: Self.hours($0), coordinate: nil, locationBasis: .unknown,
                                                  clockRevisionID: nil, locationRevisionID: nil) }
        #expect(try RecallPhotoEpisodes.groups(moments, timeZoneID: "Asia/Tokyo").map(\.photos.count) == [1, 1, 1, 1, 1, 2])
        let phases: [UUID: PhotoFixFusion.TicketPhases.Phase] = Dictionary(uniqueKeysWithValues: zip(moments.map(\.id),
            [.origin, .origin, .aloft, .aloft, .aloft, .destination, .destination]))
        let flight = PhotoFixFusion.TicketPhases(ticket: Self.ticket, landed: Self.hours(3.1), phases: phases)
        let times = Dictionary(uniqueKeysWithValues: moments.map { ($0.id, $0.time!) })
        let contexts = RecallPhotoEpisodeContext.ticketFlights([flight], times: times) { $0 == "AAC" ? "아든베일" : "브린들무어" }
        #expect(contexts.map(\.title) == ["아든베일 · 추정", "아든베일 → 브린들무어 비행 · 추정", "브린들무어 · 추정"])
        let groups = try RecallPhotoEpisodes.groups(moments, timeZoneID: "Asia/Tokyo", contexts: contexts)
        #expect(groups.map(\.photos.count) == [2, 3, 2])
        #expect(groups[1].context?.mode == .flight)
        // A photo the owner placed is never pulled into the flight.
        let anchored = TripPhotoMoment(photoID: moments[3].id, time: moments[3].time, coordinate: Self.brindlemoor, locationBasis: .humanAnchor,
            clockRevisionID: nil, locationRevisionID: nil, manualAnchor: try ManualPhotoAnchor(placeName: "Somewhere", coordinate: Self.brindlemoor, radiusMeters: 50, reason: "test", originalSHA256: nil))
        var owned = moments; owned[3] = anchored
        #expect(try RecallPhotoEpisodes.groups(owned, timeZoneID: "Asia/Tokyo", contexts: contexts).count > 3)
    }
}
