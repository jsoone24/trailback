import Foundation

/// A place the app proposes for the itinerary and the owner accepts or turns down (a 제안 행): a
/// landmark the photos were taken at, or the airport a flight left from or reached when the photos
/// before or after it were taken away from it. It is a guess until accepted: never a stop, never a line.
public struct RecallPlaceSuggestion: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// An unanswered landmark visit (`RecallLandmarkVisit`).
        case landmark(visitID: UUID)
        /// The airport of a flight's departure (`departure`) or arrival, from the trip's airport catalog.
        case airport(id: String, departure: Bool)
    }
    /// Stable for the same proposal, so a suggestion turned down stays down (`TripPlaceStop.suggestionKey`).
    public let id: String
    public let kind: Kind
    public let title: String
    public let latitude: Double, longitude: Double
    /// When the traveller was there: the visit's start, or the estimated time at the airport.
    public let time: Date
    /// The photos the suggestion is about (a landmark visit's), in time order.
    public let photoIDs: [UUID]
    /// The flight hop an airport is offered for, from the last photo on the ground to the first after it
    /// (`airportsAndFlights`); nil for a landmark or a boarding pass's airport.
    public var leg: DateInterval? = nil

    public var coordinate: GeoCoordinate? { try? GeoCoordinate(latitude: latitude, longitude: longitude) }
    public var isLandmark: Bool { if case .landmark = kind { true } else { false } }
}

public enum RecallPlaceSuggestions {
    /// The landmark visits still unanswered, as suggestions; an answered one is the itinerary's heading.
    public static func landmarks(_ set: RecallLandmarkVisitSet?) -> [RecallPlaceSuggestion] {
        (set?.visits ?? []).filter { !$0.isConfirmed }.map { visit in
            RecallPlaceSuggestion(id: "landmark:\(visit.id.uuidString)", kind: .landmark(visitID: visit.id), title: visit.title,
                latitude: visit.latitude, longitude: visit.longitude, time: visit.start, photoIDs: visit.memberPhotoIDs)
        }
    }

    /// How far the photo before or after a flight can be from its airport before the airport is
    /// worth a row of its own: beyond this the line would start or end in town.
    static let awayMeters = 1_000.0
    /// How far from that photo an airport is looked for.
    static let searchMeters = 80_000.0
    /// The ground pace and the least time at an airport an airport must allow for in the flight's time.
    static let groundMetersPerSecond = 20.0
    static let airportSeconds = 30 * 60.0

    /// The airports flights left from or reached, for each flight the map draws between `points`
    /// (`RecallConnectorBuilder.connectors`, the same rules): at a long hop's start, the airport the
    /// traveller most plausibly reached from the last photo in the flight's time; at its end, the one
    /// they came down at. Only where that photo was taken more than `awayMeters` from the airport,
    /// and only for airports the catalog knows by footprint or as a scheduled airport with a code. The
    /// same rules hold for every region: nothing names an airport here.
    /// - Parameters:
    ///   - points: the located photos and the trip's 위치, as the map links them.
    ///   - answered: suggestions already added or turned down (`TripPlaceStop.answeredSuggestionKeys`).
    public static func airports(points: [RecallConnectorBuilder.Point], catalog: AirportCatalog, flights: [DateInterval] = [],
                                infersFlights: Bool = true, grounded: [DateInterval] = [], answered: Set<String> = []) -> [RecallPlaceSuggestion] {
        airportsAndFlights(points: points, catalog: catalog, flights: flights, infersFlights: infersFlights, grounded: grounded,
                           answered: answered).suggestions
    }

    /// `airports`, with the flights' spans: from the last photo on the ground before each flight to the
    /// first after it. A 위치 put in one is offered the airports around it first.
    public static func airportsAndFlights(points: [RecallConnectorBuilder.Point], catalog: AirportCatalog, flights: [DateInterval] = [],
                                          infersFlights: Bool = true, grounded: [DateInterval] = [],
                                          answered: Set<String> = [], tickets: [PhotoFixFusion.TicketPhases] = []) -> (suggestions: [RecallPlaceSuggestion], flights: [DateInterval]) {
        let links = RecallConnectorBuilder.connectors(points: points, flights: flights, covered: [], infersFlights: infersFlights, grounded: grounded)
        var result: [RecallPlaceSuggestion] = [], seen = Set<String>(), spans: [DateInterval] = []
        // A boarding pass names both airports: each is offered at the moment the flight left or came down.
        var ticketed: [(airport: String, departure: Bool, time: Date)] = []
        for flight in tickets where infersFlights {
            spans.append(DateInterval(start: flight.tookOff, end: max(flight.tookOff, flight.landed)))
            for (code, departure, time) in [(flight.ticket.originCode, true, flight.tookOff), (flight.ticket.destinationCode, false, flight.landed)] {
                guard let airport = catalog.airport(iata: code) else { continue }
                let key = "airport:\(airport.id):\(departure ? "from" : "to"):ticket:\(Int(flight.ticket.departure.timeIntervalSince1970))"
                ticketed.append((airport.id, departure, time))
                guard !answered.contains(key), seen.insert(key).inserted else { continue }
                result.append(RecallPlaceSuggestion(id: key, kind: .airport(id: airport.id, departure: departure), title: airport.displayName,
                    latitude: airport.coordinate.latitude, longitude: airport.coordinate.longitude, time: time, photoIDs: []))
            }
        }
        for link in links where link.kind == .flight {
            for hop in link.waypoints.indices.dropLast() {
                let from = link.waypoints[hop], to = link.waypoints[hop + 1]
                let meters = GeoMath.distance(from.coordinate, to.coordinate)
                guard meters >= TaxiHops.shortestFlightMeters, to.time > from.time else { continue }
                spans.append(DateInterval(start: from.time, end: to.time))
                // The time the flight leaves beside its time in the air, for the trips to and from the airports.
                let slack = max(0, to.time.timeIntervalSince(from.time) - meters / RecallConnector.cruiseMetersPerSecond)
                for departure in [true, false] {
                    // A reading taken aboard is no airport the flight left from or came down at.
                    guard link.isOnGround(at: departure ? hop : hop + 1, flights: flights) else { continue }
                    let ground = departure ? from : to, other = departure ? to : from
                    guard let (airport, away) = airport(near: ground.coordinate, toward: other.coordinate, flightMeters: meters, slack: slack,
                                                        catalog: catalog),
                          away > awayMeters else { continue }
                    // ≈ the time there: the ground trip at its pace, never past the middle of the spare time.
                    let travel = min(max(away / groundMetersPerSecond, 10 * 60), max(60, slack / 2))
                    let time = departure ? ground.time.addingTimeInterval(travel) : ground.time.addingTimeInterval(-travel)
                    let key = "airport:\(airport.id):\(departure ? "from" : "to"):\(Int(ground.time.timeIntervalSince1970))"
                    // The ticket already offers this airport for this flight.
                    let ticketedHere = ticketed.contains { $0.airport == airport.id && $0.departure == departure && abs($0.time.timeIntervalSince(time)) < 6 * 3600 }
                    guard !ticketedHere, !answered.contains(key), seen.insert(key).inserted else { continue }
                    result.append(RecallPlaceSuggestion(id: key, kind: .airport(id: airport.id, departure: departure),
                        title: airport.displayName, latitude: airport.coordinate.latitude, longitude: airport.coordinate.longitude,
                        time: time, photoIDs: [], leg: DateInterval(start: from.time, end: to.time)))
                }
            }
        }
        return (result.sorted { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }, spans)
    }

    /// A run of flights that meet, as the map draws it: its time, and its first and last position on the ground.
    public struct FlownRun: Sendable {
        public let span: DateInterval
        public let from: GeoCoordinate
        public let to: GeoCoordinate
        public init(span: DateInterval, from: GeoCoordinate, to: GeoCoordinate) { self.span = span; self.from = from; self.to = to }
    }

    /// `suggestions` without the airports a run of flights that meet only flew over (`joined`, each run,
    /// which the map draws as one flight): a departure offered for a flight hop that left after the run did,
    /// or an arrival for one that came down before the run did, is a reading taken aboard, not a stop. Only
    /// the run's own ends are offered. Where no departure (arrival) offered in the run is at its start (end),
    /// as when the readings around landing were too close together to be a flight hop, the one nearest the
    /// run's first (last) position on the ground stays, unless a boarding pass offers that end already.
    /// Every other suggestion stays.
    /// How far from a joined run's first or last ground position an airport offered inside the run may
    /// stand and still be offered as the run's own departure or arrival.
    public static let flownRunEndMeters = 15_000.0
    public static func withoutFlownOver(_ suggestions: [RecallPlaceSuggestion], joined: [FlownRun]) -> [RecallPlaceSuggestion] {
        guard !joined.isEmpty else { return suggestions }
        // The same second's tolerance `AppleRecallDirections.joinedFlight(over:)` reads a run with.
        func atEnd(_ leg: DateInterval, departure: Bool, of run: DateInterval) -> Bool {
            departure ? leg.start <= run.start.addingTimeInterval(1) : leg.end >= run.end.addingTimeInterval(-1)
        }
        func overlaps(_ leg: DateInterval, _ run: DateInterval) -> Bool { leg.start < run.end && leg.end > run.start }
        var dropped = Set<String>()
        for run in joined {
            for departure in [true, false] {
                let offered = suggestions.filter { suggestion in
                    guard let leg = suggestion.leg, case .airport(_, let isDeparture) = suggestion.kind else { return false }
                    return isDeparture == departure && overlaps(leg, run.span)
                }
                let over = offered.filter { !atEnd($0.leg!, departure: departure, of: run.span) }
                guard !over.isEmpty else { continue }
                var drop = Set(over.map(\.id))
                // A boarding pass's airport for this end, in the window `airportsAndFlights` leaves a flight hop's
                // airport out for it.
                let edge = departure ? run.span.start : run.span.end
                let ticketed = suggestions.contains { suggestion in
                    guard suggestion.leg == nil, case .airport(_, let isDeparture) = suggestion.kind else { return false }
                    return isDeparture == departure && abs(suggestion.time.timeIntervalSince(edge)) < 6 * 3_600
                }
                if offered.count == over.count, !ticketed {
                    let ground = departure ? run.from : run.to
                    let nearest = over.min { first, second in
                        let a = first.coordinate.map { GeoMath.distance($0, ground) } ?? .infinity
                        let b = second.coordinate.map { GeoMath.distance($0, ground) } ?? .infinity
                        return a != b ? a < b : first.id < second.id
                    }
                    // Only an airport at the run's own end: the nearest one flown over is still flown over.
                    if let nearest, let at = nearest.coordinate, GeoMath.distance(at, ground) <= flownRunEndMeters { drop.remove(nearest.id) }
                }
                dropped.formUnion(drop)
            }
        }
        return suggestions.filter { !dropped.contains($0.id) }
    }

    /// The airport a traveller at `ground` most plausibly flew from (or came down at) toward `other`,
    /// with its distance from `ground` (to its footprint when it has one): of the coded airports within
    /// `searchMeters` that have scheduled flights or a footprint of at least `largeFieldSquareMetres`,
    /// those the ground trip and the time at an airport fit into `slack` (all, when none does); among
    /// them the one with the least ground trip and turn away from the destination. A large airport
    /// counts as nearer the longer the flight, and a scheduled one a little. Nil when there is none.
    static func airport(near ground: GeoCoordinate, toward other: GeoCoordinate, flightMeters: Double, slack: TimeInterval,
                        catalog: AirportCatalog) -> (AirportPlace, Double)? {
        guard let found = try? catalog.around(ground, pointRadius: searchMeters, footprintRadius: searchMeters) else { return nil }
        func area(_ airport: AirportPlace) -> Double { airport.footprint.map { OfflinePlaceGeometry.area($0) } ?? 0 }
        let coded = found.filter { $0.airport.iata != nil && ($0.airport.scheduledService || area($0.airport) >= largeFieldSquareMetres) }
        guard !coded.isEmpty else { return nil }
        let fits = coded.filter { $0.distanceMeters / groundMetersPerSecond + airportSeconds <= slack }
        let direct = GeoMath.distance(ground, other)
        func cost(_ near: AirportCatalog.Nearby) -> Double {
            let detour = max(0, near.distanceMeters + GeoMath.distance(near.airport.coordinate, other) - direct)
            let large = area(near.airport) >= 5_000_000 ? min(60_000, flightMeters / 50) : 0
            return near.distanceMeters + detour - large - (near.airport.scheduledService ? 5_000 : 0)
        }
        let best = (fits.isEmpty ? coded : fits).min { a, b in
            let ca = cost(a), cb = cost(b)
            return ca != cb ? ca < cb : a.airport.id < b.airport.id
        }
        return best.map { ($0.airport, $0.distanceMeters) }
    }
    /// An airport without scheduled flights in the catalog counts only when it is at least this large.
    static let largeFieldSquareMetres = 2_000_000.0
}
