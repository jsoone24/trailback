import Foundation

/// One flight a ticket names: the airports it runs between and the moment it left. The map reads it
/// two ways, both from the ticket alone and for any region:
/// - a flight that began at the ticket's origin and ends beyond its destination stopped there
///   (`isStopover`): it is two flights, and the photos taken in the air stand on the line of the one
///   they were taken on;
/// - a place the traveller could not have reached from the ticket's route in the time since it left
///   (`contradicts`) is no place on the way, so no line runs to it. Where a reading of the device itself
///   (a position the camera recorded, a track) says otherwise, the reading counts and the ticket does not.
public struct FlightTicketLeg: Hashable, Sendable {
    public let photoID: UUID
    /// When the ticket's flight left, as a moment: the printed local time taken to the photo's own clock.
    public let departure: Date
    public let originCode: String, destinationCode: String
    public let origin: GeoCoordinate, destination: GeoCoordinate
    /// When the photos say it came down (`PhotoFixFusion.ticketPhases`); nil until they are read.
    public var landing: Date?

    public init(photoID: UUID, departure: Date, originCode: String, destinationCode: String, origin: GeoCoordinate, destination: GeoCoordinate) {
        self.photoID = photoID; self.departure = departure
        self.originCode = originCode; self.destinationCode = destinationCode
        self.origin = origin; self.destination = destination
    }

    // MARK: Reading a ticket

    /// The ticket's departure as a moment. A ticket prints its local time at the airport it leaves from,
    /// and a photo of it taken there shows the same clock: the printed time less the photo's wall clock,
    /// added to the photo's moment, is the departure, with no table of zones. Nil when the photo is not
    /// a day or so before the printed time (a ticket photographed at home says nothing of the origin's clock).
    static func departure(printed: Date, photoTime: Date, wall: Date) -> Date? {
        let lead = printed.timeIntervalSince(wall)
        guard (-2 * 3600...24 * 3600).contains(lead) else { return nil }
        return photoTime.addingTimeInterval(lead)
    }

    /// The airports and departure a ticket photo's recognised lines print: a pair of codes the catalog
    /// knows ("OSL TO LIS", "OSL → LIS") and a line with a day of month and a time ("21MAR 0940"). The
    /// month is not read (the recogniser garbles it); the day of month is taken as the nearest such day
    /// from the photo's own date on.
    /// - Parameter wall: the photo's recorded wall clock, read as if it were UTC (`FlightScreenText.wallClock`).
    public static func read(lines: [String], photoID: UUID, photoTime: Date, wall: Date?, catalog: AirportCatalog) -> FlightTicketLeg? {
        guard let wall else { return nil }
        var pair: (String, String)?
        var printed: (day: Int, seconds: Int)?
        for line in lines.prefix(NativeOCRConfiguration.maximumObservations) where line.utf8.count <= 2048 {
            let text = line.uppercased()
            if pair == nil, let match = text.firstMatch(of: /\b([A-Z]{3})\s*(?:TO|→|->|–|—|-)\s*([A-Z]{3})\b/),
               match.1 != match.2, catalog.iataCodes.contains(String(match.1)), catalog.iataCodes.contains(String(match.2)) {
                pair = (String(match.1), String(match.2))
            }
            if printed == nil, let match = text.firstMatch(of: /\b(\d{1,2})\s*([A-Z0-9]{3})\s+([01]\d|2[0-3]):?([0-5]\d)\b/),
               match.2.contains(where: \.isLetter), let day = Int(match.1), (1...31).contains(day),
               let hour = Int(match.3), let minute = Int(match.4) {
                printed = (day, hour * 3600 + minute * 60)
            }
        }
        guard let pair, let printed, let day = nearest(day: printed.day, from: wall) else {
            return boardingPass(lines: lines, photoID: photoID, photoTime: photoTime, wall: wall, catalog: catalog)
        }
        return leg(photoID: photoID, photoTime: photoTime, wall: wall, printed: day.addingTimeInterval(Double(printed.seconds)),
                   origin: pair.0, destination: pair.1, catalog: catalog)
    }

    /// A boarding pass whose fields the recogniser read one to a line: the airports printed alone or after
    /// their city ("OSL", "LISBON/LIS"), the date ("/21MAR30") and the departure ("DEP.TIME 09 : 40"),
    /// with the boarding time beside it. The recogniser garbles letters (a printed "OSL" read as "OSI" is
    /// another airport's code), so a code counts as the origin only where the photo's own clock shows that
    /// airport's time: a pass is photographed where the flight leaves from, before it leaves
    /// (`departure(printed:photoTime:wall:)`). The destination is the next other code the pass prints.
    /// A departures board (many rows of a time and a place) is no pass.
    static func boardingPass(lines: [String], photoID: UUID, photoTime: Date, wall: Date, catalog: AirportCatalog) -> FlightTicketLeg? {
        let texts = lines.prefix(NativeOCRConfiguration.maximumObservations).filter { $0.utf8.count <= 2048 }.map { $0.uppercased() }
        let labels: [Regex<Substring>] = [/BOARD/, /PASS\b/, /\bGATE/, /\bSEAT/, /ETKT/, /\bFROM\b/, /\bDEP/, /AIRLINE/, /\bF[LU]?[IU]?GHT/]
        let joined = texts.joined(separator: "\n")
        guard labels.filter({ joined.contains($0) }).count >= 3 else { return nil }
        let rows = texts.filter { $0.contains(/^\s*([01]\d|2[0-3]):?[0-5]\d\s+[A-Z]/) }
        guard rows.count < 4 else { return nil }
        // The codes in the order printed, each once.
        var codes: [String] = []
        func add(_ code: Substring) {
            let code = String(code)
            if catalog.iataCodes.contains(code), !codes.contains(code) { codes.append(code) }
        }
        for text in texts {
            let line = text.trimmingCharacters(in: .whitespaces)
            if let match = line.wholeMatch(of: /([A-Z]{3})/) { add(match.1) }
            for match in line.matches(of: /[A-Z]{3,}\s*\/\s*([A-Z]{3})(?![A-Z0-9])/) { add(match.1) }
            for match in line.matches(of: /\(([A-Z]{3})\)/) { add(match.1) }
        }
        // The photo's clock: its wall time less its moment, to the quarter hour a zone keeps.
        let clock = Int((wall.timeIntervalSince(photoTime) / 900).rounded()) * 900
        func keepsClock(_ code: String) -> Bool {
            guard let airport = catalog.airport(iata: code), let zone = LocationTimeZone.identifier(near: airport.coordinate).flatMap(TimeZone.init(identifier:))
            else { return false }
            return zone.secondsFromGMT(for: photoTime) == clock
        }
        guard let first = codes.firstIndex(where: keepsClock),
              let destination = codes[(first + 1)...].first(where: { code in
                  guard let from = catalog.airport(iata: codes[first]), let to = catalog.airport(iata: code) else { return false }
                  return GeoMath.distance(from.coordinate, to.coordinate) > RecallConnectorBuilder.airportLegMeters
              }) else { return nil }
        // The departure: the time on a line that names it, else the latest printed (boarding comes first).
        let time = /(?:^|[^0-9])([01]\s?\d|2\s?[0-3])\s*[:.]\s*([0-5]\s?\d)(?![0-9])/
        func seconds(_ text: String) -> Int? {
            guard let match = text.firstMatch(of: time) else { return nil }
            let digits = { (part: Substring) in Int(part.filter(\.isNumber)) }
            guard let hour = digits(match.1), let minute = digits(match.2), hour < 24, minute < 60 else { return nil }
            return hour * 3600 + minute * 60
        }
        let named = texts.first { $0.contains(/D\W?E\W?P|\bT[I1]?ME\b|TME/) && seconds($0) != nil }
        guard let printedSeconds = named.flatMap(seconds) ?? texts.compactMap(seconds).max() else { return nil }
        // The day: a printed day and month ("21MAR30"), else the photo's own date.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var day = calendar.startOfDay(for: wall), dated = false
        if let match = joined.firstMatch(of: /(?:^|[^0-9])([0-3]?\d)(JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC)/),
           let printed = Int(match.1), (1...31).contains(printed), let found = nearest(day: printed, from: wall) { day = found; dated = true }
        var printed = day.addingTimeInterval(Double(printedSeconds))
        // A departure the photo's own day has already passed is the next day's.
        if !dated, printed < wall.addingTimeInterval(-2 * 3600) { printed = printed.addingTimeInterval(86_400) }
        return leg(photoID: photoID, photoTime: photoTime, wall: wall, printed: printed, origin: codes[first], destination: destination, catalog: catalog)
    }

    /// The flight an owner's note of a ticket names (`FlightTicketFacts`), when it gives a local departure.
    public static func read(note: FlightTicketNote, photoTime: Date, wall: Date?, catalog: AirportCatalog) -> FlightTicketLeg? {
        guard let wall, let text = note.facts.scheduledDepartureLocal else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt; formatter.dateFormat = "yyyy-MM-dd HH:mm"
        guard let printed = formatter.date(from: text) else { return nil }
        return leg(photoID: note.photoID, photoTime: photoTime, wall: wall, printed: printed,
                   origin: note.facts.origin, destination: note.facts.destination, catalog: catalog)
    }

    private static func leg(photoID: UUID, photoTime: Date, wall: Date, printed: Date, origin: String, destination: String,
                            catalog: AirportCatalog) -> FlightTicketLeg? {
        guard let from = catalog.airport(iata: origin), let to = catalog.airport(iata: destination),
              let departure = departure(printed: printed, photoTime: photoTime, wall: wall) else { return nil }
        return .init(photoID: photoID, departure: departure, originCode: origin, destinationCode: destination,
                     origin: from.coordinate, destination: to.coordinate)
    }

    /// Midnight (UTC, as the wall clock is read) of the first date from the day before `wall` on whose day of month is `day`.
    private static func nearest(day: Int, from wall: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let start = calendar.startOfDay(for: wall).addingTimeInterval(-86_400)
        return (0...32).lazy.compactMap { offset -> Date? in
            let date = start.addingTimeInterval(Double(offset) * 86_400)
            return calendar.component(.day, from: date) == day ? date : nil
        }.first
    }

    // MARK: Using it

    /// Whether no position shows this flight, and the positions around it agree with it: none while it
    /// was in the air, the last before it left within an airport's reach of the origin and the first after
    /// it landed within reach of the destination, when either lies within two days. `positions` in time order.
    func isUnseen(by positions: [(time: Date, coordinate: GeoCoordinate)]) -> Bool {
        let reach = RecallConnectorBuilder.airportLegMeters, window: TimeInterval = 2 * 86_400, landed = pacedArrival
        if positions.contains(where: { $0.time >= departure && $0.time <= landed }) { return false }
        if let before = positions.last(where: { $0.time < departure }), departure.timeIntervalSince(before.time) <= window,
           GeoMath.distance(before.coordinate, origin) > reach { return false }
        if let after = positions.first(where: { $0.time > landed }), after.time.timeIntervalSince(landed) <= window,
           GeoMath.distance(after.coordinate, destination) > reach { return false }
        return true
    }

    /// When the flight came down, at an airliner's usual pace from the ticket's departure.
    public var pacedArrival: Date { departure.addingTimeInterval(GeoMath.distance(origin, destination) / PhotoFixFusion.flightMetersPerSecond) }
    /// When the flight came down: the landing the photos tell (`PhotoFixFusion.TicketPhases.landed`), else `pacedArrival`.
    public var arrival: Date { landing ?? pacedArrival }

    /// Whether a flight from `start` to `end` is this ticket's flight with a stopover at its destination: it
    /// began at the ticket's origin, and the destination is a place of its own (an airport's reach from
    /// neither end) that lies short of the far end.
    func isStopover(from start: GeoCoordinate, to end: GeoCoordinate) -> Bool {
        let reach = RecallConnectorBuilder.airportLegMeters
        let whole = GeoMath.distance(start, end), first = GeoMath.distance(start, destination)
        return GeoMath.distance(start, origin) <= reach && GeoMath.distance(destination, end) > reach
            && first > reach && first < whole - reach
    }

    /// When the flight came down at the destination and left it for `end`, reached at `arrival`, or nil
    /// when no aircraft could have flown both legs in the time (the reading at `arrival` then stands, and
    /// the ticket does not split the flight). The first leg is flown at an airliner's pace, taken to the
    /// pace the second needs when the time is short; the second leaves when it must to arrive in time.
    func stopover(reaching end: GeoCoordinate, at arrival: Date) -> (landed: Date, left: Date)? {
        let first = GeoMath.distance(origin, destination), second = GeoMath.distance(destination, end)
        let fastest = PhotoFixFusion.aircraftMetersPerSecond, usual = PhotoFixFusion.flightMetersPerSecond
        guard departure.addingTimeInterval((first + second) / fastest) <= arrival else { return nil }
        let landed = min(departure.addingTimeInterval(first / usual), arrival.addingTimeInterval(-second / fastest))
        return (landed, max(landed, arrival.addingTimeInterval(-second / usual)))
    }

    /// Whether the traveller could not have been at `point` at `time` after the ticket's flight left:
    /// the point is off the ticket's route (not at either airport, nor on the way between them), and
    /// getting there through the destination takes longer than the time since, at the fastest an airliner
    /// usually flies. A photo's pin there stays where it is; the route just does not run to it.
    func contradicts(at point: GeoCoordinate, time: Date) -> Bool {
        let reach = RecallConnectorBuilder.airportLegMeters
        let elapsed = time.timeIntervalSince(departure)
        guard elapsed > 0 else { return false }
        let fromOrigin = GeoMath.distance(origin, point), fromDestination = GeoMath.distance(destination, point)
        let direct = GeoMath.distance(origin, destination)
        guard fromOrigin > reach, fromDestination > reach, fromOrigin + fromDestination > direct + 2 * reach else { return false }
        return elapsed < (direct + fromDestination) / PhotoFixFusion.usualFastestMetersPerSecond
    }

    /// Whether any of `tickets` rules `point` out as a place the traveller was at `time`.
    static func contradicted(_ tickets: [FlightTicketLeg], at point: GeoCoordinate, time: Date) -> Bool {
        tickets.contains { $0.contradicts(at: point, time: time) }
    }

    /// Ids for the two readings a ticket adds to a flight's places, the same every time (`PhotoFixFusion.timePlacements`).
    public func readingID(_ slot: UInt8) -> UUID {
        var bytes = photoID.uuid
        bytes.15 ^= slot &+ 1
        return UUID(uuid: bytes)
    }
}

extension AirportCatalog {
    /// The airport with this IATA code, the one with scheduled service when a code is shared.
    public func airport(iata: String) -> AirportPlace? {
        guard iataCodes.contains(iata) else { return nil }
        let matches = airports.filter { $0.iata == iata }
        return matches.first { $0.scheduledService } ?? matches.first
    }
}
