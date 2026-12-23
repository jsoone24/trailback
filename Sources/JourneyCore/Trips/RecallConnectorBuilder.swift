import Foundation

/// A display-only link between consecutive located records that no route line covers.
/// It never claims a traveled path: `photoOrder` and `flight` are inferences, `unknown` is a gap.
public struct RecallConnector: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case photoOrder, flight, unknown }
    public let id: String
    public let kind: Kind
    public let start: Date
    public let end: Date
    /// Drawable parts. A line crossing the antimeridian is split so it never wraps around the globe.
    public let parts: [[GeoCoordinate]]
    /// The records the line passes, in time order. Looking back by time redraws it up to the last one reached.
    public let waypoints: [RecallConnectorBuilder.Point]
    /// Drawn as straight edges between its waypoints, never bowed along the great circle or rounded like a
    /// flight: a move the owner gave a ground, rail or ferry mode that no line of that mode covers.
    public var straight = false

    /// The line as far as it had come at `time`: nothing until its second record is reached. A day's
    /// piece keeps its id and the start that put it on its day (`dayPieces`).
    public func reached(by time: Date) -> RecallConnector? {
        guard end > time else { return self }
        let passed = Array(waypoints.prefix { $0.time <= time })
        guard passed.count >= 2 else { return nil }
        let line = RecallConnectorBuilder.connector(kind: kind, through: passed, straight: straight)
        return .init(id: "\(id)@\(line.end.timeIntervalSince1970)", kind: kind, start: max(start, line.start), end: line.end,
            parts: line.parts, waypoints: passed, straight: straight)
    }

    /// The line's stretches from one photo to the next, each with its own time; the raw records between
    /// two photos shape their stretch. The first starts no earlier than the line (a flight leaves at
    /// its departure, `dayPieces`).
    public var pieces: [RecallLinePiece] {
        guard waypoints.count >= 2 else { return [] }
        var result: [RecallLinePiece] = []
        var current = [waypoints[0]]
        for (index, point) in waypoints.enumerated().dropFirst() {
            current.append(point)
            guard !point.record || index == waypoints.count - 1 else { continue }
            let geometry = zip(current, current.dropFirst()).enumerated().flatMap { offset, hop in
                let line = straight ? [hop.0.coordinate, hop.1.coordinate] : RecallConnectorBuilder.path(hop.0.coordinate, hop.1.coordinate)
                return offset == 0 ? line : Array(line.dropFirst())
            }
            result.append(.init(start: min(point.time, max(start, current[0].time)), end: point.time, geometry: geometry))
            current = [point]
        }
        return result
    }
}

extension RecallConnector {
    /// The pace a departure is measured by: below an airliner's cruise, so a flight's photo-free stretch
    /// is long enough with margin (`PhotoFixFusion.aircraftMetersPerSecond` is the fastest one).
    static let cruiseMetersPerSecond = 250.0
    /// Time beyond cruise time that two flight hops must hold between them for the record they meet at
    /// to be on the ground: a stopover, not a photo from the cabin.
    static let stopoverSeconds = 3 * 3600.0
    /// A hop shorter than a stop that lasts this long across midnight is a night at one place.
    static let nightSeconds = 2 * 3600.0
    /// A hop shorter than a stop that lasts this long is two photos at one place on the ground: no
    /// aircraft holds still for ten minutes.
    static let stillSeconds = 10 * 60.0

    /// The line drawn day by day, the way a recorded track is (`RecallMapLayer.dayParts`). Each hop
    /// between two records belongs to the local day it left on, and the line is cut where that day
    /// changes, but only at a record on the ground: every record of a walk, drive or unknown gap; in a
    /// flight, a record beside a hop shorter than a stop that lasted minutes (two photos at the
    /// stopover), or one between two hops of at least `TaxiHops.shortestFlightMeters` (or saved as
    /// flights) when the time between them is hours beyond their cruise time.
    /// Cabin photos of one flight across midnight stay one piece, on the day it left.
    ///
    /// A flight hop leaves at the last trip photo, located or not, before the last photo-free stretch
    /// in it that is long enough to fly the hop; with none, at its first record. That sets the piece's
    /// day and start, never its geometry: a stay at an airport photographed only without positions is
    /// still drawn from where the line arrived. A hop shorter than a stop that spans midnight and
    /// hours is the night at one place, in a walk or at a stopover between two flights: the pieces end
    /// and start at its two records and it is drawn on neither day.
    /// - Parameters:
    ///   - days: the trip's days in time order.
    ///   - photoTimes: the capture times of the trip's photos, with or without a position, in time order.
    ///   - flights: the times the owner saved as flights; a hop inside one is a flight whatever its length.
    /// - Returns: pieces with the id `<id>:<day id>`; a hop outside every day has no day.
    public func dayPieces(_ days: [TripRecallDay], photoTimes: [Date] = [], flights: [DateInterval] = []) -> [RecallConnector] {
        let points = waypoints
        guard points.count >= 2, !days.isEmpty else { return [self] }
        let hops = points.count - 1
        let departures = (0..<hops).map { departure(of: $0, photoTimes: photoTimes) }
        func dayIndex(_ time: Date) -> Int? {
            var low = 0, high = days.count
            while low < high {
                let middle = (low + high) / 2
                if days[middle].interval.end <= time { low = middle + 1 } else { high = middle }
            }
            return low < days.count && days[low].contains(time) ? low : nil
        }
        let hopDays = departures.map(dayIndex)
        func meters(_ hop: Int) -> Double { GeoMath.distance(points[hop].coordinate, points[hop + 1].coordinate) }
        func seconds(_ hop: Int) -> TimeInterval { points[hop + 1].time.timeIntervalSince(points[hop].time) }
        func flown(_ hop: Int) -> Bool {
            meters(hop) >= TaxiHops.shortestFlightMeters
                || flights.contains { $0.start <= points[hop].time && $0.end >= points[hop + 1].time }
        }
        func onGround(_ record: Int) -> Bool { isOnGround(at: record, flights: flights) }
        func isNight(_ hop: Int) -> Bool {
            meters(hop) < RecallConnectorBuilder.stationaryMeters && seconds(hop) >= Self.nightSeconds
                && hopDays[hop] != dayIndex(points[hop + 1].time)
        }
        var ranges: [(day: Int?, first: Int, last: Int)] = []
        var open: (day: Int?, first: Int)?
        for hop in 0..<hops {
            if hops > 1, isNight(hop) {
                if let piece = open { ranges.append((piece.day, piece.first, hop - 1)) }
                open = nil
                continue
            }
            if let piece = open {
                guard piece.day != hopDays[hop], onGround(hop) else { continue }
                ranges.append((piece.day, piece.first, hop - 1))
            }
            open = (hopDays[hop], hop)
        }
        if let piece = open { ranges.append((piece.day, piece.first, hops - 1)) }
        if ranges.isEmpty { ranges = [(hopDays[0], 0, hops - 1)] }
        return ranges.enumerated().map { index, range in
            let key = range.day.map { days[$0].id } ?? "outside\(index)"
            let start = departures[range.first]
            if range.first == 0, range.last == hops - 1 {
                return .init(id: "\(id):\(key)", kind: kind, start: start, end: end, parts: parts, waypoints: points, straight: straight)
            }
            let line = RecallConnectorBuilder.connector(kind: kind, through: Array(points[range.first...(range.last + 1)]), straight: straight)
            return .init(id: "\(id):\(key)", kind: kind, start: start, end: line.end, parts: line.parts, waypoints: line.waypoints, straight: straight)
        }
    }

    /// Hop `hop` is two photos at one place: shorter than a stop, and minutes long.
/// Whether waypoint `record` stood on the ground: a line's two ends and every record of a walk, drive or
    /// gap; in a flight, a record beside a hop shorter than a stop that lasted minutes, or one between two
    /// hops of at least `TaxiHops.shortestFlightMeters` (or inside `flights`) with a stopover's time beyond
    /// their cruise time. Any other record of a flight is a reading taken aboard.
    public func isOnGround(at record: Int, flights: [DateInterval] = []) -> Bool {
        guard kind == .flight, record > 0, record < waypoints.count - 1 else { return true }
        let points = waypoints
        func meters(_ hop: Int) -> Double { GeoMath.distance(points[hop].coordinate, points[hop + 1].coordinate) }
        func seconds(_ hop: Int) -> TimeInterval { points[hop + 1].time.timeIntervalSince(points[hop].time) }
        func flown(_ hop: Int) -> Bool {
            meters(hop) >= TaxiHops.shortestFlightMeters
                || flights.contains { $0.start <= points[hop].time && $0.end >= points[hop + 1].time }
        }
        let before = record - 1, after = record
        if isStill(before) || isStill(after) { return true }
        guard flown(before), flown(after) else { return false }
        let cruise = (meters(before) + meters(after)) / Self.cruiseMetersPerSecond
        return seconds(before) + seconds(after) - cruise >= Self.stopoverSeconds
    }

        func isStill(_ hop: Int) -> Bool {
        let from = waypoints[hop], to = waypoints[hop + 1]
        return GeoMath.distance(from.coordinate, to.coordinate) < RecallConnectorBuilder.stationaryMeters
            && to.time.timeIntervalSince(from.time) >= Self.stillSeconds
    }

    /// When hop `hop` left: for a flight, the last photo before the last photo-free stretch in it
    /// long enough to fly it at `cruiseMetersPerSecond`; otherwise, with no such stretch, or for two
    /// photos at one place (`isStill`), its first record.
    func departure(of hop: Int, photoTimes: [Date]) -> Date {
        let from = waypoints[hop], to = waypoints[hop + 1]
        guard kind == .flight, to.time > from.time, !isStill(hop) else { return from.time }
        let needed = GeoMath.distance(from.coordinate, to.coordinate) / Self.cruiseMetersPerSecond
        var low = 0, high = photoTimes.count
        while low < high {
            let middle = (low + high) / 2
            if photoTimes[middle] <= from.time { low = middle + 1 } else { high = middle }
        }
        var later = to.time
        var index = low
        // Walk the photos inside the hop from its end back, so the last long stretch is the one found.
        var inside: [Date] = []
        while index < photoTimes.count, photoTimes[index] < to.time { inside.append(photoTimes[index]); index += 1 }
        for time in inside.reversed() {
            if later.timeIntervalSince(time) >= needed { return time }
            later = time
        }
        return from.time
    }
}

extension RecallConnectorBuilder {
    /// Every connector cut into its day pieces (`RecallConnector.dayPieces`), in any order of days and photo times.
    /// Each connector is cut on its own: runs of connectors side by side, joined in order. One run of
    /// 64 connectors or fewer is cut on the calling thread.
    public static func dayPieces(_ connectors: [RecallConnector], days: [TripRecallDay], photoTimes: [Date],
                                 flights: [DateInterval] = [], width: Int = RoutingTuning.workers) -> [RecallConnector] {
        let days = days.sorted { $0.interval.start < $1.interval.start }, times = photoTimes.sorted()
        let part = max(64, connectors.count / (max(1, width) * 4) + 1)
        return ParallelWork.mapInOrder(Array(stride(from: 0, to: connectors.count, by: part)), width: width) { first in
            connectors[first..<min(first + part, connectors.count)].flatMap { $0.dayPieces(days, photoTimes: times, flights: flights) }
        }.flatMap { $0 }
    }
}

public enum RecallConnectorBuilder {
    public struct Point: Equatable, Sendable {
        public let time: Date
        public let coordinate: GeoCoordinate
        /// The owner confirmed this position: it stays on the route even if it looks impossible.
        public let pinned: Bool
        /// A raw location record rather than a photo. A hop to or from one that breaks the gap or
        /// speed rule is drawn as unknown.
        public let record: Bool
        /// A position the device itself recorded for the photo (its GPS), not one the owner pinned or the map
        /// placed. A ticket never overrides it (`FlightTicketLeg.contradicts`).
        public let observed: Bool
        public init(time: Date, coordinate: GeoCoordinate, pinned: Bool = false, record: Bool = false, observed: Bool = false) {
            self.time = time; self.coordinate = coordinate; self.pinned = pinned; self.record = record; self.observed = observed
        }
    }

    /// Same rules for every region: no network, timetable or country-specific data.
    /// - Parameters:
    ///   - points: located photos and location records, in any order.
    ///   - covered: time ranges that already have a drawn route line.
    /// A drawn line that stands for a stretch of time: where it starts and ends on the map.
    public struct Cover: Sendable {
        public let start: Date, end: Date
        public let first: GeoCoordinate, last: GeoCoordinate
        public init(start: Date, end: Date, first: GeoCoordinate, last: GeoCoordinate) {
            self.start = start; self.end = end; self.first = first; self.last = last
        }
        /// One number for a set of covers: their times and ends, in order. Two days whose drawn routes
        /// differ have different keys however many routes each has, so their links are never shared.
        public static func key(_ covers: [Cover]) -> Int {
            var hasher = Hasher()
            hasher.combine(covers.count)
            for cover in covers {
                hasher.combine(cover.start); hasher.combine(cover.end)
                hasher.combine(cover.first.latitude); hasher.combine(cover.first.longitude)
                hasher.combine(cover.last.latitude); hasher.combine(cover.last.longitude)
            }
            return hasher.finalize()
        }
    }

    /// Connectors for the time no drawn line covers. With `covers`, a drawn line whose ends lie
    /// away from the photos taken as it starts and ends is joined to them by a short straight line,
    /// so the journey on the map never breaks between a photo and a route.
    public static func connectors(points: [Point], flights: [DateInterval] = [], unconfirmed: [DateInterval] = [],
                                  ground: [DateInterval] = [], covers: [Cover],
                                  infersFlights: Bool = true, grounded: [DateInterval] = [], airports: FlightAirports? = nil,
                                  tickets: [FlightTicketLeg] = [], width: Int = RoutingTuning.workers) -> [RecallConnector] {
        let ordered = withoutImpossibleExcursions(withoutTicketContradictions(points.sorted { $0.time < $1.time }, tickets))
        var joins: [RecallConnector] = []
        for cover in covers where cover.end > cover.start {
            // The photo a line is joined to at each end is the one taken nearest in time to that end.
            // One taken up to a minute into the line may still start it, and one up to a minute before
            // its end may still end it, but never one nearer the line's other end: on a hop of a few
            // seconds that is the photo of the other end, and a photo taken on the way is not an end
            // while another was taken at it. A join to either would run back beside the line.
            let reach = min(60, cover.end.timeIntervalSince(cover.start) / 2)
            let before = nearest(to: cover.start,
                ordered.last { $0.time <= cover.start && $0.time >= cover.start.addingTimeInterval(-6 * 3600) },
                ordered.first { $0.time > cover.start && $0.time <= cover.start.addingTimeInterval(reach) })
            let after = nearest(to: cover.end,
                ordered.first { $0.time >= cover.end && $0.time <= cover.end.addingTimeInterval(6 * 3600) },
                ordered.last { $0.time < cover.end && $0.time >= cover.end.addingTimeInterval(-reach) })
            for (point, end, leaving) in [(before, cover.first, true), (after, cover.last, false)] {
                guard let point, !point.coordinate.isNullIsland else { continue }
                let gap = GeoMath.distance(point.coordinate, end)
                guard gap > 25, gap < 50_000 else { continue }
                let line = leaving ? [point.coordinate, end] : [end, point.coordinate]
                let start = leaving ? point.time : cover.end, finish = leaving ? cover.start : point.time
                let from = min(start, finish), to = max(start, finish)
                // A short join is the snap of a photo to its line. A longer one to a photo taken as the line
                // starts or ends there is a stretch the line says nothing about (a route that begins away
                // from its anchor): an unconfirmed connection, never drawn as part of the inferred way. A
                // photo taken well before or after is a hop in time like any other between two positions.
                let together = abs(point.time.timeIntervalSince(leaving ? cover.start : cover.end)) <= 60
                joins.append(.init(id: "join:\(leaving ? "in" : "out"):\(cover.start.timeIntervalSince1970):\(cover.end.timeIntervalSince1970)",
                    kind: gap > longJoinMeters && together ? .unknown : .photoOrder, start: from, end: to, parts: [line],
                    waypoints: [.init(time: from, coordinate: line[0]), .init(time: to, coordinate: line[1])]))
            }
        }
        return connectors(points: points, flights: flights, unconfirmed: unconfirmed, ground: ground,
            covered: covers.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }, infersFlights: infersFlights, grounded: grounded,
            airports: airports, tickets: tickets, width: width) + joins
    }

    /// The longest join from a line's end to the photo taken there that is still drawn as inferred: the
    /// farthest a road match puts a firm photo from its road (`RouteFirstParameters.maximumPlacementMeters`, and the
    /// snap distance of a movement's own road).
    static let longJoinMeters = 100.0

    /// Of the photo outside a line's time and the one inside it, the one taken nearer in time to the
    /// line's end at `time`; the one outside when they are as near.
    private static func nearest(to time: Date, _ outside: Point?, _ inside: Point?) -> Point? {
        guard let outside, let inside else { return outside ?? inside }
        return abs(outside.time.timeIntervalSince(time)) <= abs(inside.time.timeIntervalSince(time)) ? outside : inside
    }

    /// - Parameter unconfirmed: hops the owner saved as a train or ferry ride whose line has no geometry
    ///   here (no track was found for it). They are drawn as unknown, never as another mode's line, and
    ///   straight: one edge from photo to photo, never bowed along the great circle. Inside one such move
    ///   the line passes only the positions that are evidence (a GPS reading, a position the owner pinned,
    ///   a track record); a position the map placed came from a line that does not exist, so the line runs
    ///   past it. A stretch of a recorded track inside such a move is no unknown: its steps keep their
    ///   line through the records.
    /// - Parameter ground: hops the owner saved as a walk, a drive, a cycle or a 기타 move of their own
    ///   that no line covers (no road was found for it). They are straight in the same way, and each
    ///   keeps the kind it has with no saved mode (in photo order when short, unknown from 100 km or four
    ///   hours), so the owner's choice never makes a line fainter; none is read as a flight or as the
    ///   ground leg to a flight's airport. A stretch of a recorded track keeps its line here too.
    /// - Parameter infersFlights: false on a trip the owner says had no flight: no hop is read as
    ///   one for its length or speed (it is unknown instead); a hop saved as a flight still is.
    /// - Parameter grounded: the days the owner says had no flight (`TripWorkspace.flightlessDays`): a hop
    ///   whose middle falls in one is treated as on a trip without flights.
    /// - Parameter airports: the trip's airports. A short hop between two of them that no road explains in
    ///   its time is a flight (`TaxiHops.isAirportFlight`), and a flight that leaves from or comes down at a
    ///   position away from any airport is drawn from or to its airport, with the ground leg beside it
    ///   (`airportLegs`).
    public static func connectors(points: [Point], flights: [DateInterval] = [], unconfirmed: [DateInterval] = [],
                                  ground: [DateInterval] = [],
                                  covered: [DateInterval], infersFlights: Bool = true, grounded: [DateInterval] = [],
                                  airports: FlightAirports? = nil, tickets: [FlightTicketLeg] = [], width: Int = RoutingTuning.workers) -> [RecallConnector] {
        var ordered = withoutImpossibleExcursions(withoutTicketContradictions(points.sorted { $0.time < $1.time }, tickets))
        if infersFlights { ordered = withTicketFlights(ordered, tickets) }
        let spans = covered.sorted { $0.start < $1.start }
        // `joined`: the hop leaves the stop where the hop before it arrived. That is not always the
        // photo it arrived at: a photo placed by its time at the arrival and one taken there later
        // are two points at one stop, and the line leaves from the later one.
        var hops: [Hop] = []
        // `anchor` is where the line last arrived; `previous` is the latest photo taken around it.
        var anchor: Point?
        var previous: Point?
        var arrived = false
        var spanIndex = 0
        // A hop on a day the owner says had no flight is read as on a trip without flights, the way
        // `TripWorkspace.unusedModes(from:to:)` reads a move: by the day its middle falls in. So is a hop
        // inside a move the owner saved on the ground.
        func isGrounded(_ from: Point, _ to: Point) -> Bool {
            if ground.contains(where: { $0.start <= from.time && $0.end >= to.time }) { return true }
            guard !grounded.isEmpty else { return false }
            let middle = from.time.addingTimeInterval(max(0, to.time.timeIntervalSince(from.time)) / 2)
            return grounded.contains { $0.start <= middle && middle < $0.end }
        }
        func append(_ from: Point, _ to: Point, joined: Bool) -> Bool {
            while spanIndex < spans.count, spans[spanIndex].end <= from.time { spanIndex += 1 }
            if spans[spanIndex...].prefix(while: { $0.start < to.time }).contains(where: { $0.end > from.time }) { return false }
            let distance = GeoMath.distance(from.coordinate, to.coordinate), seconds = to.time.timeIntervalSince(from.time)
            var hopKind = kind(distance: distance, seconds: seconds)
            if hopKind == .flight, !infersFlights || isGrounded(from, to) { hopKind = .unknown }
            // Between location records the gap and speed rules decide the style: a gap over ten
            // minutes or a step faster than 70 m/s is not a recorded way, so it is unknown.
            if hopKind == .photoOrder, from.record || to.record, seconds > 600 || distance > 70 * max(1, seconds) { hopKind = .unknown }
            hops.append((hopKind, from, to, joined))
            return true
        }
        // Readings from one airport to another at an airliner's pace overall are one flight, however short
        // each hop between them; the readings no airliner reaches in time are stale and the line skips them.
        var airportFlights: [DateInterval] = []
        if infersFlights, let airports {
            var skipped = Set<Int>()
            for run in airportFlightRuns(ordered, airports: airports) {
                let from = ordered[run.first], to = ordered[run.last]
                // A day the owner says had no flight, a move the owner saved as a train, a ferry or on the ground,
                // or a line already drawn over part of it, keeps its hops as they were.
                guard !isGrounded(from, to), !(unconfirmed + ground).contains(where: { $0.start < to.time && $0.end > from.time }),
                      !spans.contains(where: { $0.start < to.time && $0.end > from.time }) else { continue }
                airportFlights.append(DateInterval(start: from.time, end: to.time))
                skipped.formUnion(Set(run.first...run.last).subtracting(run.kept))
            }
            if !skipped.isEmpty { ordered = ordered.enumerated().filter { !skipped.contains($0.offset) }.map(\.element) }
        }
        for point in ordered {
            guard let stop = anchor, let last = previous else { anchor = point; previous = point; continue }
            guard point.time > last.time else { continue }
            // Photos within a few steps of where the line arrived are the same stop. Distance is
            // measured from that arrival, not from the photo before, so a slow walk of short steps
            // still leaves the stop and is drawn instead of being dropped step by step.
            guard GeoMath.distance(stop.coordinate, point.coordinate) >= stationaryMeters else { previous = point; continue }
            // The line leaves from the last photo at the stop; a short link from the arrival to
            // that photo keeps it unbroken. Under the link's length the stop is still one place, so
            // the hop leaving it joins the one that arrived.
            var joined = arrived && hops.last?.to == stop
            if arrived, last.time > stop.time, GeoMath.distance(stop.coordinate, last.coordinate) > 25 {
                joined = append(stop, last, joined: joined)
            }
            arrived = append(last, point, joined: joined)
            anchor = point; previous = point
        }
        // A flight is one movement. Photos taken from the cabin are samples along it, and the leg
        // from the last of them down to the first photo on the ground is still the flight; without
        // this the approach is drawn as sharp ground hops between cabin photos.
        // A short hop at aircraft speed is such a sample only when it joins a hop that is a flight on
        // its own (long and fast), or a run of samples whose two ends are one. Alone it is what one
        // late or wrong position produces: 20 km in five seconds is not an aircraft, and it is drawn
        // as unknown, never as a flight.
        // Two cabin photos seconds apart make a hop too short to be a sample; between two samples it
        // is still the flight. A flight photographed every few minutes has no hop long enough to be
        // one alone: its samples are a flight when their two ends are (`TaxiHops.flightSamples`).
        if infersFlights {
            let flown = TaxiHops.flightSamples(hops.map { ($0.from, $0.to) }, joined: hops.map(\.joined), airports: airports)
            for index in hops.indices where flown[index] && !isGrounded(hops[index].from, hops[index].to) { hops[index].kind = .flight }
        }
        // A hop faster than an aircraft's slowest cruise that is no part of a flight is what a late
        // or wrong position produces. Under that pace it may be a fast train between two window
        // photos, so it stays a line in photo order.
        for index in hops.indices where hops[index].kind == .photoOrder && isJump(hops[index].from, hops[index].to)
            && TaxiHops.isAircraftPace(from: hops[index].from, to: hops[index].to) {
            hops[index].kind = .unknown
        }
        // A hop marked unknown for its speed may still be the approach or climb beside a flight (below).
        let airborne = hops.map { $0.kind == .flight }
        for index in hops.indices where !airborne[index] {
            let hop = hops[index]
            let distance = GeoMath.distance(hop.from.coordinate, hop.to.coordinate)
            guard (5_000...150_000).contains(distance), hop.to.time.timeIntervalSince(hop.from.time) <= 90 * 60,
                  !isGrounded(hop.from, hop.to) else { continue }
            // Joined within minutes: a wait at the airport between them is a ground stop, and the ride before it a ride.
            let afterFlight = index > 0 && airborne[index - 1] && hop.joined && hop.from.time.timeIntervalSince(hops[index - 1].to.time) <= legDwell
            let beforeFlight = index + 1 < hops.count && airborne[index + 1] && hops[index + 1].joined
                && hops[index + 1].from.time.timeIntervalSince(hop.to.time) <= legDwell
            if afterFlight || beforeFlight { hops[index].kind = .flight }
        }
        // A hop the owner saved as a flight is a flight, whatever its speed.
        let saved = hops.map { hop in flights.contains { $0.start <= hop.from.time && $0.end >= hop.to.time } }
        for index in hops.indices where saved[index] { hops[index].kind = .flight }
        // So is every hop of a flight from one airport to another (above).
        for index in hops.indices where airportFlights.contains(where: { $0.start <= hops[index].from.time && $0.end >= hops[index].to.time }) {
            hops[index].kind = .flight
        }
        // Several cabin photos taken seconds apart are short hops between two flight hops. At
        // aircraft speed they are the same flight, so the line from departure to arrival stays one.
        var index = 0
        while index < hops.count {
            guard hops[index].kind != .flight else { index += 1; continue }
            var end = index
            while end + 1 < hops.count, hops[end + 1].kind != .flight, hops[end + 1].joined { end += 1 }
            let bounded = index > 0 && hops[index - 1].kind == .flight && hops[index].joined
                && end + 1 < hops.count && hops[end + 1].kind == .flight && hops[end + 1].joined
            let seconds = hops[end].to.time.timeIntervalSince(hops[index].from.time)
            let meters = hops[index...end].reduce(0.0) { $0 + GeoMath.distance($1.from.coordinate, $1.to.coordinate) }
            if bounded, seconds <= 2 * 3600, meters / max(1, seconds) * 3.6 >= 150,
               !hops[index...end].contains(where: { isGrounded($0.from, $0.to) }) {
                for inner in index...end { hops[inner].kind = .flight }
            }
            index = end + 1
        }
        // Photos from the window while the aircraft taxis, before take-off or after landing, are
        // slow hops on the airfield. They are the flight, so its line runs from the gate into the air.
        // On a day without flights only a saved flight taxis.
        let flown = hops.map { $0.kind == .flight }
        for index in hops.indices where flown[index] {
            func taxis(_ hop: Int) -> Bool { saved[index] || !isGrounded(hops[hop].from, hops[hop].to) }
            if index == 0 || !flown[index - 1] {
                let ground = hops[index].from
                var taxi = index - 1
                while taxi >= 0, !flown[taxi], hops[taxi + 1].joined, taxis(taxi),
                      TaxiHops.isTaxi(from: hops[taxi].from, to: hops[taxi].to, groundEnd: ground) { hops[taxi].kind = .flight; taxi -= 1 }
            }
            if index == hops.count - 1 || !flown[index + 1] {
                let ground = hops[index].to
                var taxi = index + 1
                while taxi < hops.count, !flown[taxi], hops[taxi].joined, taxis(taxi),
                      TaxiHops.isTaxi(from: hops[taxi].from, to: hops[taxi].to, groundEnd: ground) { hops[taxi].kind = .flight; taxi += 1 }
            }
        }
        // The legs a flight has at its ends beyond that: a stub of a few kilometres at aircraft timing, or a
        // long first leg too slow for `kind` (430 km in under two hours is 230 km/h). Pace alone is not
        // enough, for a fast train runs as fast: the leg must leave the flight's end within minutes, never
        // after a wait, which is a ground stop (`TaxiHops.isFlightLeg`). Taken outward, so a leg beside one
        // just taken is a leg too.
        if infersFlights {
            var grew = true
            while grew {
                grew = false
                for index in hops.indices {
                    guard hops[index].kind != .flight, TaxiHops.isFlightLeg(from: hops[index].from, to: hops[index].to),
                          !isGrounded(hops[index].from, hops[index].to) else { continue }
                    let waiting = legDwell
                    let after = index > 0 && hops[index - 1].kind == .flight && hops[index].joined
                        && hops[index].from.time.timeIntervalSince(hops[index - 1].to.time) <= waiting
                    let before = index + 1 < hops.count && hops[index + 1].kind == .flight && hops[index + 1].joined
                        && hops[index + 1].from.time.timeIntervalSince(hops[index].to.time) <= waiting
                    if after || before { hops[index].kind = .flight; grew = true }
                }
            }
        }
        // A hop of a saved train or ferry ride is unknown, except a step of a recorded track: a hop to or
        // from a location record that kept the gap and speed rules (`append`) is the way the device
        // recorded, whatever the mode, and keeps its line through the records. A hop of a move saved on the
        // ground keeps its kind; one read as a flight all the same (the taxi beside a flight the owner
        // saved) gets the kind its length and time give it, and never a flight's: unknown to or from a
        // location record that breaks the gap or speed rule, as in `append`.
        for index in hops.indices {
            let hop = hops[index]
            func holds(_ move: DateInterval) -> Bool { move.start <= hop.from.time && move.end >= hop.to.time }
            if unconfirmed.contains(where: holds) {
                if hop.kind == .photoOrder, hop.from.record || hop.to.record { continue }
                hops[index].kind = .unknown
            } else if hop.kind == .flight, ground.contains(where: holds) {
                let distance = GeoMath.distance(hop.from.coordinate, hop.to.coordinate), seconds = hop.to.time.timeIntervalSince(hop.from.time)
                let recorded = hop.from.record || hop.to.record
                let plain = kind(distance: distance, seconds: seconds)
                hops[index].kind = plain == .flight || recorded && (seconds > 600 || distance > 70 * max(1, seconds)) ? .unknown : plain
            }
        }
        if let airports {
            hops = airportLegs(hops, points: ordered, airports: airports) { hop in
                isGrounded(hop.from, hop.to) || unconfirmed.contains { $0.start <= hop.from.time && $0.end >= hop.to.time }
            }
        }
        hops = straightened(hops, unconfirmed: unconfirmed, ground: ground)
        let straight = hops.map { straightMove($0, unconfirmed: unconfirmed, ground: ground) }
        // Join adjacent hops of one kind so a walk through many photos is one line. An unknown hop is
        // a line of its own, and the straight hops of one saved move share a line only with each other, so
        // a straight one never shares a line with one that is not.
        var lines: [(kind: RecallConnector.Kind, through: [Point], straight: Bool)] = []
        var run: [Hop] = []
        var runMove: Int?
        func flush() {
            guard let first = run.first else { return }
            // A hop that leaves its stop from another photo than the one it arrived at passes both.
            let through = run.dropFirst().reduce(into: [first.from, first.to]) { points, hop in
                if hop.from != points[points.count - 1] { points.append(hop.from) }
                points.append(hop.to)
            }
            lines.append((first.kind, through, runMove != nil))
            run = []
        }
        for (hop, move) in zip(hops, straight) {
            if let last = run.last, last.kind != hop.kind || !hop.joined || hop.kind == .unknown || runMove != move { flush() }
            run.append(hop); runMove = move
        }
        flush()
        // Each line's geometry is its own points' alone: runs of lines side by side, joined in order.
        // One run of 64 lines or fewer is drawn on the calling thread.
        let part = max(64, lines.count / (max(1, width) * 4) + 1)
        let result = ParallelWork.mapInOrder(Array(stride(from: 0, to: lines.count, by: part)), width: width) { first in
            lines[first..<min(first + part, lines.count)].map { connector(kind: $0.kind, through: $0.through, straight: $0.straight) }
        }.flatMap { $0 }
        return infersFlights ? splitAtStopovers(result, tickets: tickets) : result
    }

    /// The saved move whose straight edge `hop` is, by its place in `unconfirmed + ground`; nil for a hop
    /// drawn as any other. In a train or ferry ride without its line (`unconfirmed`) that is every unknown
    /// hop. In a move saved on the ground without its line (`ground`) it is every hop but a step of a
    /// recorded track (in photo order to or from a location record), which keeps its line through the records.
    static func straightMove(_ hop: Hop, unconfirmed: [DateInterval], ground: [DateInterval]) -> Int? {
        func holds(_ move: DateInterval) -> Bool { move.start <= hop.from.time && move.end >= hop.to.time }
        switch hop.kind {
        case .flight: return nil
        case .unknown: return unconfirmed.firstIndex(where: holds) ?? ground.firstIndex(where: holds).map { unconfirmed.count + $0 }
        case .photoOrder:
            guard !hop.from.record, !hop.to.record else { return nil }
            return ground.firstIndex(where: holds).map { unconfirmed.count + $0 }
        }
    }

    /// The straight hops of one saved move (`straightMove`) joined into one where they meet at a stop that
    /// is no evidence (photos the map placed, neither GPS, pinned nor a track record): the move's line is
    /// one straight edge between the positions that are. Where a stop holds both a placed photo and one
    /// that is evidence, the edges meet at the one that is evidence. Hops of two moves are never joined.
    /// Two hops joined into one edge are in photo order only when both were; with an unknown one the edge
    /// is unknown.
    static func straightened(_ hops: [Hop], unconfirmed: [DateInterval], ground: [DateInterval] = []) -> [Hop] {
        let moves = unconfirmed + ground
        guard !moves.isEmpty else { return hops }
        func move(_ hop: Hop) -> Int? { straightMove(hop, unconfirmed: unconfirmed, ground: ground) }
        func evidence(_ point: Point) -> Bool { point.observed || point.pinned || point.record }
        var result: [Hop] = []
        for hop in hops {
            // `joined`: the hop leaves the stop the one before arrived at, from that photo or one taken there later.
            guard let last = result.last, let span = move(last), hop.joined, move(hop) != nil,
                  moves[span].start <= hop.from.time && moves[span].end >= hop.to.time else { result.append(hop); continue }
            switch (evidence(last.to), evidence(hop.from)) {
            case (false, false):
                result[result.count - 1] = (last.kind == .photoOrder && hop.kind == .photoOrder ? .photoOrder : .unknown, last.from, hop.to, last.joined)
            case (false, true): result[result.count - 1] = (last.kind, last.from, hop.from, last.joined); result.append(hop)
            case (true, false): result.append((hop.kind, last.to, hop.to, true))
            case (true, true): result.append(hop)
            }
        }
        return result
    }

    /// The points a ticket does not rule out: a position the traveller's ticket proves they were not at
    /// (`FlightTicketLeg.contradicts`) is no place the route runs to. Its pin stays where it is on the map.
    /// A position the device recorded (GPS, a track) or the owner confirmed stays, whatever a ticket says.
    static func withoutTicketContradictions(_ ordered: [Point], _ tickets: [FlightTicketLeg]) -> [Point] {
        guard !tickets.isEmpty else { return ordered }
        return ordered.filter { $0.observed || $0.record || $0.pinned || !FlightTicketLeg.contradicted(tickets, at: $0.coordinate, time: $0.time) }
    }

    /// A ticket's flight that no positions show: its airports at the times it left and came down, so the
    /// map draws the flight where the photos say nothing (a day spent at the airport with no position, a
    /// trip whose first position is at the destination). Only where no position falls while it was in the
    /// air, and where the positions around it agree: the last one before it left within an airport's reach
    /// of the origin, and the first after it landed within reach of the destination, when either lies
    /// within two days. The airports are inferred points, never observed ones.
    static func withTicketFlights(_ ordered: [Point], _ tickets: [FlightTicketLeg]) -> [Point] {
        guard !tickets.isEmpty else { return ordered }
        var added: [Point] = []
        // Photos the ticket's own scenes placed at its airports are positions like any other: with them the
        // flight is drawn between them (`isUnseen` reads the usual flying time, not the photos' landing).
        let positions = ordered.map { (time: $0.time, coordinate: $0.coordinate) }
        for ticket in tickets {
            guard ticket.isUnseen(by: positions) else { continue }
            added += [Point(time: ticket.departure, coordinate: ticket.origin), Point(time: ticket.arrival, coordinate: ticket.destination)]
        }
        guard !added.isEmpty else { return ordered }
        return (ordered + added).sorted { $0.time < $1.time }
    }

    /// A flight that left from a ticket's origin and runs on past the ticket's destination stopped there: it
    /// is two flights, the first down at the destination and the second leaving it, with the flight's own
    /// positions on the leg they fall on. The destination's times are what an aircraft could have flown
    /// (`FlightTicketLeg.stopover`); where it could not have flown both legs in the time, the flight stays one.
    static func splitAtStopovers(_ lines: [RecallConnector], tickets: [FlightTicketLeg]) -> [RecallConnector] {
        guard !tickets.isEmpty else { return lines }
        var lines = lines
        for ticket in tickets {
            lines = lines.flatMap { line -> [RecallConnector] in
                guard line.kind == .flight, let first = line.waypoints.first, let last = line.waypoints.last,
                      first.time <= ticket.departure.addingTimeInterval(3600), ticket.departure < last.time,
                      ticket.isStopover(from: first.coordinate, to: last.coordinate),
                      !ticket.contradicts(at: last.coordinate, time: last.time),
                      let stop = ticket.stopover(reaching: last.coordinate, at: last.time) else { return [line] }
                let between = line.waypoints.dropFirst().dropLast()
                let down = Point(time: stop.landed, coordinate: ticket.destination), up = Point(time: stop.left, coordinate: ticket.destination)
                return [connector(kind: .flight, through: [first] + between.filter { $0.time < stop.landed } + [down]),
                        connector(kind: .flight, through: [up] + between.filter { $0.time >= stop.left } + [last])]
            }
        }
        return lines
    }

    /// Faster than any train in service (about 350 km/h at most): a hop past it was not made on rails.
    static let trainMetersPerSecond = 100.0

    /// The longest stretch read as one flight from one airport to another.
    static let airportFlightSeconds: TimeInterval = 24 * 3600

    /// Flights from one airport to another that no single hop shows: the last reading at one airport, the
    /// first later reading at another, and readings between them at no airport, at least one hop of them
    /// faster than anything on the ground (`isJump`). The two ends must be a flight apart on their own
    /// (`TaxiHops.isFlight`: long and fast enough, or two airports no road joins in the time) with less than
    /// `RecallConnector.stopoverSeconds` beyond the time to fly between them at cruise, and the
    /// readings that hold together at an airliner's pace (`airlinerChain`) must not include a leg of five
    /// kilometres or more at a ground pace between two readings in the air: that is a ground journey
    /// between two airports, which stays what its hops say. `kept` are the indexes of the readings the
    /// flight passes, the two ends among them. The same rule in every region; `ordered` is in time order.
    static func airportFlightRuns(_ ordered: [Point], airports: FlightAirports) -> [(first: Int, last: Int, kept: [Int])] {
        var known: [Int: AirportPlace?] = [:]
        func airport(_ index: Int) -> AirportPlace? {
            if let found = known[index] { return found }
            let found = airports.at(ordered[index].coordinate)
            known[index] = found
            return found
        }
        var result: [(first: Int, last: Int, kept: [Int])] = [], seen = Set<Int>()
        for hop in ordered.indices.dropLast() where isJump(ordered[hop], ordered[hop + 1]) {
            // The last reading at an airport before the jump, and the first at one after it, within a day.
            var first = hop
            while first >= 0, airport(first) == nil,
                  ordered[hop].time.timeIntervalSince(ordered[first].time) <= airportFlightSeconds { first -= 1 }
            var last = hop + 1
            while last < ordered.count, airport(last) == nil,
                  ordered[last].time.timeIntervalSince(ordered[hop + 1].time) <= airportFlightSeconds { last += 1 }
            guard first >= 0, last < ordered.count, last - first >= 2, !seen.contains(first),
                  let departure = airport(first), let arrival = airport(last), departure.id != arrival.id else { continue }
            let from = ordered[first], to = ordered[last]
            let seconds = to.time.timeIntervalSince(from.time)
            // Hours beyond the time to fly it are a stop on the ground between two flights (`RecallConnector.dayPieces`).
            let spare = seconds - GeoMath.distance(from.coordinate, to.coordinate) / RecallConnector.cruiseMetersPerSecond
            guard seconds <= airportFlightSeconds, spare < RecallConnector.stopoverSeconds,
                  TaxiHops.isFlight(from: from, to: to, airports: airports),
                  let chain = airlinerChain(Array(ordered[first...last])) else { continue }
            let kept = chain.map { first + $0 }
            let grounded = zip(kept.dropFirst(), kept.dropFirst(2)).contains { a, b in
                let meters = GeoMath.distance(ordered[a].coordinate, ordered[b].coordinate)
                let seconds = ordered[b].time.timeIntervalSince(ordered[a].time)
                return b != last && meters >= 5_000 && meters / max(1, seconds) * 3.6 < 150
            }
            // A high-speed train between two airport stations keeps under `trainMetersPerSecond`; only a hop
            // no train makes, between two readings the flight passes, reads the stretch as a flight.
            let flown = zip(kept, kept.dropFirst()).contains { a, b in
                let meters = GeoMath.distance(ordered[a].coordinate, ordered[b].coordinate)
                return meters >= 1_000 && meters / max(1, ordered[b].time.timeIntervalSince(ordered[a].time)) > trainMetersPerSecond
            }
            guard !grounded, flown else { continue }
            seen.insert(first)
            result.append((first, last, kept))
        }
        return result
    }

    /// A hop between two points: its kind, and whether it leaves the stop where the hop before it arrived.
    typealias Hop = (kind: RecallConnector.Kind, from: Point, to: Point, joined: Bool)

    /// How far from an airport a flight's first or last position on the ground may lie for the flight to be
    /// drawn from or to that airport: a city's airports are rarely farther out.
    static let airportLegMeters = 100_000.0
    /// The fastest the ground leg to or from the airport is taken to go, for which airports the flight's
    /// time leaves room for, and the pace its line is drawn at.
    static let airportLegMetersPerSecond = 100 / 3.6
    /// A photo this soon before a flight's first position away from the airport, or this soon after its
    /// last, taken at an airport: that position was taken in the air, climbing or coming in to land
    /// (boarding to take-off, or landing to the gate, `TaxiHops.window`).
    static let airborneSeconds = TaxiHops.window
    /// A flight at least this long leaves from and comes down at a large airport when the photos do not say which.
    static let longFlightMeters = 1_000_000.0
    /// Between two flights this close, a stop away from any airport is a change of aircraft whose positions
    /// are wrong, or the aircraft's own stale position: no ground leg is drawn to it.
    static let layoverSeconds: TimeInterval = 6 * 3600
    /// Photos at an airport this close in time to a flight's end on the ground say it is the flight's
    /// airport. Older ones (the trip's arrival days before, through another of the city's airports) say
    /// nothing of this flight.
    static let airportPhotoSeconds: TimeInterval = 6 * 3600

    /// The flights of `hops` with the airport at each end. A flight is drawn from where it left the ground
    /// to where it came down:
    /// - A flight whose first position is away from any airport, with photos at an airport up to an hour
    ///   before it, left from there: that position was taken in the air, and the hops from the airport to it
    ///   are the flight. The same after the last position of a flight, before photos at its arrival airport.
    /// - Otherwise a flight whose first position is away from any airport (the last photo in town before it)
    ///   starts at its departure airport, and the town photo is joined to it by a ground leg in photo order;
    ///   the same at the arrival. The airport is one near the position that the flight's time leaves room to
    ///   reach and to fly on from, not merely the nearest: of those, the one where the trip's photos were
    ///   taken nearest in time to the flight, up to `airportPhotoSeconds` from it, else, for a long flight,
    ///   the nearest large airport, then one with scheduled flights, else the nearest. The leg ends where in the airport those photos were
    ///   taken (their middle, so one wrong fix there does not move it), or at the airport's reference point
    ///   when none were. It is reached at the leg's pace, within the flight's time; positions of the flight
    ///   taken while the leg was still being driven are left off the flight's line.
    /// A flight that already starts or ends at an airport, or with no airport near, is left as it is, and so
    /// is an end at a stop away from any airport between two flights less than `layoverSeconds` apart.
    /// `kept(hop)` is true for a hop the owner's choices keep as it is (a saved mode, a day without flights).
    static func airportLegs(_ hops: [Hop], points: [Point], airports: FlightAirports, kept: (Hop) -> Bool) -> [Hop] {
        var hops = hops
        // The climb and the approach: hops to a position in the air from photos at the airport just before.
        var index = 0
        while index < hops.count {
            guard hops[index].kind == .flight else { index += 1; continue }
            var end = index
            while end + 1 < hops.count, hops[end + 1].kind == .flight, hops[end + 1].joined { end += 1 }
            let takeOff = hops[index].from, landing = hops[end].to
            let arrival = airports.at(landing.coordinate)
            if airports.at(takeOff.coordinate) == nil,
               let ground = points.last(where: { $0.time < takeOff.time && $0.time >= takeOff.time.addingTimeInterval(-airborneSeconds)
                   && airports.at($0.coordinate).map { $0.id != arrival?.id } == true }) {
                var first = index
                while first > 0, hops[first - 1].kind != .flight, hops[first - 1].from.time >= ground.time, hops[first].joined,
                      !kept(hops[first - 1]) { first -= 1 }
                if first < index, hops[first].from.time == ground.time || airports.at(hops[first].from.coordinate) != nil {
                    for step in first..<index { hops[step].kind = .flight }
                }
            }
            if arrival == nil,
               let ground = points.first(where: { $0.time > landing.time && $0.time <= landing.time.addingTimeInterval(airborneSeconds)
                   && airports.at($0.coordinate) != nil }) {
                var last = end
                while last + 1 < hops.count, hops[last + 1].kind != .flight, hops[last + 1].to.time <= ground.time, hops[last + 1].joined,
                      !kept(hops[last + 1]) { last += 1 }
                if last > end, hops[last].to.time == ground.time || airports.at(hops[last].to.coordinate) != nil {
                    for step in (end + 1)...last { hops[step].kind = .flight }
                }
                end = last
            }
            index = end + 1
        }
        // The ground legs to and from the airports.
        var result: [Hop] = []
        index = 0
        while index < hops.count {
            guard hops[index].kind == .flight else { result.append(hops[index]); index += 1; continue }
            var end = index
            while end + 1 < hops.count, hops[end + 1].kind == .flight, hops[end + 1].joined { end += 1 }
            var run = Array(hops[index...end])
            let takeOff = run[0].from, landing = run[run.count - 1].to
            var departure = airports.at(takeOff.coordinate)
            let arrival = airports.at(landing.coordinate)
            // A stop away from any airport between this flight and another close in time.
            let before = hops[..<index].last { $0.kind == .flight }?.to, next = hops[(end + 1)...].first { $0.kind == .flight }?.from
            let layoverBefore = before.map { takeOff.time.timeIntervalSince($0.time) <= layoverSeconds && airports.at($0.coordinate) == nil } ?? false
            let layoverAfter = next.map { $0.time.timeIntervalSince(landing.time) <= layoverSeconds && airports.at($0.coordinate) == nil } ?? false
            if departure == nil, !layoverBefore,
               let (gate, airport) = gate(near: takeOff, flyingTo: landing, other: arrival, points: points, airports: airports) {
                result.append((.photoOrder, takeOff, gate, run[0].joined))
                // The flight leaves from the gate; a position of it taken before then was on the way there.
                let first = run.firstIndex { $0.to.time > gate.time } ?? run.count - 1
                run = [(.flight, gate, run[first].to, true)] + run[(first + 1)...]
                departure = airport
            }
            var after: Hop?
            if arrival == nil, !layoverAfter,
               let (gate, _) = gate(near: landing, flyingTo: run[0].from, other: departure, points: points, airports: airports) {
                let last = run.lastIndex { $0.from.time < gate.time } ?? 0
                run = Array(run[..<last]) + [(.flight, run[last].from, gate, run[last].joined)]
                after = (.photoOrder, gate, landing, true)
            }
            result += run
            if let after { result.append(after) }
            index = end + 1
        }
        return result
    }

    /// Where in its airport a flight leaves from or comes down, and when, for a flight whose position on the
    /// ground at that end is `ground` and whose other end is `far`; nil when no airport fits. `other` is the
    /// airport at the flight's other end, never this one.
    static func gate(near ground: Point, flyingTo far: Point, other: AirportPlace?, points: [Point],
                     airports: FlightAirports) -> (Point, AirportPlace)? {
        let leaving = far.time > ground.time
        let seconds = abs(far.time.timeIntervalSince(ground.time)), across = GeoMath.distance(ground.coordinate, far.coordinate)
        let long = across >= longFlightMeters
        // Photo times that put the flight faster than an airliner (a camera clock off by hours) say nothing
        // of how long the ground leg could take beside it.
        let timed = across <= PhotoFixFusion.aircraftMetersPerSecond * seconds
        var best: (airport: AirportPlace, photos: [Point], apart: TimeInterval, small: Bool, unscheduled: Bool, meters: Double)?
        // An airport with scheduled flights, or one the place store maps as a large aerodrome.
        for airport in airports.near(ground.coordinate, airportLegMeters)
            where airport.id != other?.id && (airport.scheduledService || airport.footprint != nil) {
            let meters = GeoMath.distance(ground.coordinate, airport.coordinate)
            // The flight's time leaves room to reach the airport and fly on from it no faster than an airliner.
            let flying = seconds - meters / airportLegMetersPerSecond
            guard flying > 0, !timed || GeoMath.distance(airport.coordinate, far.coordinate) <= PhotoFixFusion.aircraftMetersPerSecond * flying
            else { continue }
            let photos = points.filter { abs($0.time.timeIntervalSince(ground.time)) <= airportPhotoSeconds && holds(airport, $0.coordinate) }
            let apart = photos.map { abs($0.time.timeIntervalSince(ground.time)) }.min() ?? .infinity
            let small = long && airport.type != "large_airport"
            // An airfield with no scheduled flights (a city's business or military field) is where an
            // airliner leaves from only when no airport with scheduled flights fits, as the itinerary's
            // airport suggestion has it (`RecallPlaceSuggestions.airport`).
            let unscheduled = !airport.scheduledService
            if let current = best {
                if current.apart != apart { if current.apart < apart { continue } }
                else if current.small != small { if !current.small { continue } }
                else if current.unscheduled != unscheduled { if !current.unscheduled { continue } }
                else if current.meters <= meters { continue }
            }
            best = (airport, photos, apart, small, unscheduled, meters)
        }
        guard let best else { return nil }
        var coordinate = best.airport.coordinate
        if let nearest = best.photos.min(by: { abs($0.time.timeIntervalSince(ground.time)) < abs($1.time.timeIntervalSince(ground.time)) }) {
            let together = best.photos.filter { abs($0.time.timeIntervalSince(nearest.time)) <= TaxiHops.window }
                .sorted { abs($0.time.timeIntervalSince(nearest.time)) < abs($1.time.timeIntervalSince(nearest.time)) }
                .prefix(200).map(\.coordinate)
            coordinate = together.min { a, b in
                together.reduce(0.0) { $0 + GeoMath.distance(a, $1) } < together.reduce(0.0) { $0 + GeoMath.distance(b, $1) }
            } ?? nearest.coordinate
        }
        guard GeoMath.distance(coordinate, ground.coordinate) > stationaryMeters else { return nil }
        // Reached at the ground leg's pace, within the first half of the flight's time.
        let lead = min(GeoMath.distance(coordinate, ground.coordinate) / airportLegMetersPerSecond, seconds / 2)
        return (Point(time: ground.time.addingTimeInterval(leaving ? lead : -lead), coordinate: coordinate), best.airport)
    }

    /// How near its reference point a photo was taken at an airport known by that point alone: a large
    /// airport's terminals, not the town beside a small one.
    static let airportPhotoMeters = 3_000.0
    /// Whether a photo was taken at this airport: inside or near its footprint, else near its reference point.
    static func holds(_ airport: AirportPlace, _ coordinate: GeoCoordinate) -> Bool {
        guard GeoMath.distance(airport.coordinate, coordinate) <= 30_000 else { return false }
        if let footprint = airport.footprint {
            return OfflinePlaceGeometry.distance(from: E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude), to: footprint)
                <= AirportCatalog.footprintReach
        }
        return GeoMath.distance(airport.coordinate, coordinate) <= airportPhotoMeters
    }

    /// One line through `points`, which are in time order and at least two; `straight`, as straight edges
    /// between them (`RecallConnector.straight`).
    static func connector(kind: RecallConnector.Kind, through points: [Point], straight: Bool = false) -> RecallConnector {
        let line = geometry(kind: kind, through: points, straight: straight)
        let start = points[0].time, end = points[points.count - 1].time
        return .init(id: "\(kind.rawValue):\(start.timeIntervalSince1970):\(end.timeIntervalSince1970)",
            kind: kind, start: start, end: end, parts: splitAtAntimeridian(line), waypoints: points, straight: straight)
    }

    /// The line through `points` (in time order, at least two) before it is cut at the antimeridian.
    /// `straight`: the points alone, joined by the straight edges the map draws between them.
    static func geometry(kind: RecallConnector.Kind, through points: [Point], straight: Bool = false) -> [GeoCoordinate] {
        if straight { return points.map(\.coordinate) }
        let geometry = zip(points, points.dropFirst()).enumerated().flatMap { index, hop in
            let line = path(hop.0.coordinate, hop.1.coordinate)
            return index == 0 ? line : Array(line.dropFirst())
        }
        // An aircraft turns; it does not pivot on a photo. Round the corners of a sampled flight.
        return kind == .flight && points.count > 2 ? smoothed(geometry) : geometry
    }

    /// One flight's line from its first point on the ground to its last, through the readings between that
    /// an airliner could have flown through (`airlinerChain`), as one smoothed great-circle curve. A
    /// reading no airliner reaches in time (a jump of hundreds of kilometres in seconds, or an old fix near
    /// the airport long after take-off) is left off the line. When not even the two ends can be flown
    /// between at that pace the line joins them alone. `points` need not be in time order.
    public static func flightGeometry(through points: [Point]) -> [GeoCoordinate] {
        let ordered = points.sorted { $0.time < $1.time }
        guard let first = ordered.first, let last = ordered.last, ordered.count >= 2 else { return ordered.map(\.coordinate) }
        let kept = airlinerChain(ordered).map { indices in indices.map { ordered[$0] } } ?? [first, last]
        return geometry(kind: .flight, through: kept)
    }

    /// How many earlier readings a reading of a flight is checked against: a flight's records are thousands
    /// at most, and a stale fix lasts far fewer readings than this.
    static let airlinerLookback = 256

    /// The readings of one flight that hold together at an airliner's pace, by their indexes in `ordered`
    /// (time order): the first and last (where the flight was on the ground) and every pinned one always,
    /// and between them the longest run in which each reading is reached from the one before it no faster
    /// than `PhotoFixFusion.aircraftMetersPerSecond`. Readings at one place count once, so a fix the phone
    /// repeated for half an hour does not outweigh the readings that moved; of two runs as long, the shorter
    /// way wins. Nil when the kept readings
    /// cannot be joined at that pace.
    static func airlinerChain(_ ordered: [Point]) -> [Int]? {
        guard ordered.count >= 2 else { return nil }
        let anchors = [0] + ordered.indices.dropFirst().dropLast().filter { ordered[$0].pinned } + [ordered.count - 1]
        var result = [0]
        for (from, to) in zip(anchors, anchors.dropFirst()) {
            // Longest chain from `from` to `to`: the most distinct places reached, then the shortest way
            // through them (a stale fix that the aircraft would have to fly back to is a detour).
            var score = [(places: Int, meters: Double)?](repeating: nil, count: to - from + 1)
            var previous = [Int](repeating: -1, count: to - from + 1)
            score[0] = (0, 0)
            for j in 1...(to - from) {
                for i in stride(from: j - 1, through: max(0, j - airlinerLookback), by: -1) {
                    guard let base = score[i], !outpacesAircraft(ordered[from + i], ordered[from + j]) else { continue }
                    let meters = GeoMath.distance(ordered[from + i].coordinate, ordered[from + j].coordinate)
                    let next = (places: base.places + (meters > 1 ? 1 : 0), meters: base.meters + meters)
                    if let current = score[j], current.places > next.places || (current.places == next.places && current.meters <= next.meters) {
                        continue
                    }
                    score[j] = next; previous[j] = i
                }
            }
            guard score[to - from] != nil else { return nil }
            var chain: [Int] = [], step = to - from
            while step > 0 { chain.append(from + step); step = previous[step] }
            result += chain.reversed()
        }
        return result
    }

    /// Photos from somewhere far away that sit between two photos of the same place, too close
    /// in time for anyone to have gone there and come back, were not taken on this journey:
    /// a shared album or a picture saved from someone else. They stay in the trip's photos but
    /// no route is drawn to them. The test is physical, not regional: an airliner's speed.
    static func withoutImpossibleExcursions(_ ordered: [Point]) -> [Point] {
        let removed = Set(impossibleExcursions(ordered).map(\.index).filter { !ordered[$0].pinned })
        return ordered.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
    }

    /// Faster than anything on the ground, in m/s (the same bound a recorded track's step must keep).
    static let groundMetersPerSecond = 70.0
    /// A real distance for that bound to mean anything: under it, a second's rounding of two
    /// capture times is enough to look fast.
    static let jumpMeters = 1_000.0
    /// A hop no ground vehicle makes: at least a kilometre, faster than `groundMetersPerSecond`.
    static func isJump(_ from: Point, _ to: Point) -> Bool {
        let distance = GeoMath.distance(from.coordinate, to.coordinate)
        let seconds = to.time.timeIntervalSince(from.time)
        // Two records of the same second say nothing about speed: which came first is not known.
        return seconds > 0 && distance >= jumpMeters && distance > groundMetersPerSecond * seconds
    }
    /// Long and fast enough to be a flight on its own, and no faster than an airliner.
    static func isPlausibleFlight(_ from: Point, _ to: Point) -> Bool {
        let distance = GeoMath.distance(from.coordinate, to.coordinate), seconds = to.time.timeIntervalSince(from.time)
        return TaxiHops.isFlight(from: from, to: to) && distance <= PhotoFixFusion.aircraftMetersPerSecond * max(1, seconds)
    }

    /// A lone position that jumps away and comes back: the records before and after it are at one
    /// place, and it lies at least a kilometre from both, reached and left faster than anything on
    /// the ground. It is one position (or one burst: the same spot within two minutes), so it is
    /// the suspect, not the two that agree. No travel is drawn to it; the route runs on between its
    /// neighbours. Two real flights, there and back, are not such a jump, and neither is a position
    /// the owner confirmed. `ordered` must be sorted by time.
    public static func loneJumps(_ ordered: [Point]) -> [Excursion] {
        var result: [Excursion] = []
        var before = 0, index = 1
        while index < ordered.count - 1 {
            guard isJump(ordered[before], ordered[index]) else { before = index; index += 1; continue }
            var end = index
            while end + 1 < ordered.count - 1,
                  GeoMath.distance(ordered[index].coordinate, ordered[end + 1].coordinate) <= stationaryMeters,
                  ordered[end + 1].time.timeIntervalSince(ordered[index].time) <= 120 { end += 1 }
            let after = end + 1
            let out = GeoMath.distance(ordered[before].coordinate, ordered[index].coordinate)
            let back = GeoMath.distance(ordered[end].coordinate, ordered[after].coordinate)
            // When the record after the return jumps straight back to the far place, the journey
            // carries on there: the return is the suspect, and the next round finds it.
            let carriesOn = after + 1 < ordered.count && isJump(ordered[after], ordered[after + 1])
                && GeoMath.distance(ordered[end].coordinate, ordered[after + 1].coordinate) <= max(500, 0.3 * back)
            // Farther than this is `farExcursions`' to judge, which follows the trip over hours.
            guard out < 300_000, !carriesOn, isJump(ordered[end], ordered[after]),
                  GeoMath.distance(ordered[before].coordinate, ordered[after].coordinate) <= max(500, 0.3 * min(out, back)),
                  !(isPlausibleFlight(ordered[before], ordered[index]) && isPlausibleFlight(ordered[end], ordered[after])),
                  !ordered[index...end].contains(where: \.pinned) else { before = index; index += 1; continue }
            for suspect in index...end {
                result.append(.init(index: suspect, before: before, after: after,
                    meters: GeoMath.distance(ordered[before].coordinate, ordered[suspect].coordinate)))
            }
            before = after; index = after + 1
        }
        return result
    }

    /// One far-away record and the two nearby records, before and after it, that rule it out.
    public struct Excursion: Equatable, Sendable {
        public let index: Int, before: Int, after: Int
        public let meters: Double
    }

    /// `ordered` must be sorted by time. Indexes refer to that array. Far excursions nobody could
    /// have returned from in time, and lone positions that jump away and back (`loneJumps`).
    public static func impossibleExcursions(_ ordered: [Point]) -> [Excursion] {
        let far = farExcursions(ordered)
        let found = Set(far.map(\.index))
        return (far + loneJumps(ordered).filter { !found.contains($0.index) }).sorted { $0.index < $1.index }
    }

    /// Farther apart than an airliner covers in the time between them.
    static func outpacesAircraft(_ from: Point, _ to: Point) -> Bool {
        GeoMath.distance(from.coordinate, to.coordinate)
            > PhotoFixFusion.aircraftMetersPerSecond * max(1, to.time.timeIntervalSince(from.time))
    }

    static func farExcursions(_ ordered: [Point]) -> [Excursion] {
        var result: [Excursion] = []
        var anchorIndex: Int?
        var index = 0
        while index < ordered.count {
            guard let anchor = anchorIndex else { anchorIndex = index; index += 1; continue }
            let away = GeoMath.distance(ordered[anchor].coordinate, ordered[index].coordinate)
            guard away >= 300_000 else { anchorIndex = index; index += 1; continue }
            // Fastest conceivable there-and-back: 900 km/h each way plus an hour on the ground.
            let fastest = 2 * away / 250 + 3600
            var back = index + 1
            while back < ordered.count, ordered[back].time.timeIntervalSince(ordered[anchor].time) < fastest,
                  GeoMath.distance(ordered[anchor].coordinate, ordered[back].coordinate) > 150_000 { back += 1 }
            if back < ordered.count, ordered[back].time.timeIntervalSince(ordered[anchor].time) < fastest {
                // Two places disagree; which one is wrong? Follow the trip. If, after the records
                // back near the old place, the journey carries on at the far place, the traveller
                // really went there and the "return" is a stale fix (a phone still reporting the
                // departure airport after landing). Otherwise the far records are the odd ones out.
                var resume = back
                while resume < ordered.count, GeoMath.distance(ordered[anchor].coordinate, ordered[resume].coordinate) <= 150_000 { resume += 1 }
                let arrived = back - 1
                // A stale fix is brief: a few records within a few hours, and then clearly more
                // of the journey at the far place than there were of them.
                var onward = resume
                while onward < ordered.count, GeoMath.distance(ordered[arrived].coordinate, ordered[onward].coordinate) <= 150_000 { onward += 1 }
                let staleCount = resume - back
                let brief = staleCount <= 3 && ordered[resume - 1].time.timeIntervalSince(ordered[back].time) <= 3 * 3600
                let carriesOn = resume < ordered.count && onward - resume >= 3 && onward - resume > staleCount
                    && GeoMath.distance(ordered[arrived].coordinate, ordered[resume].coordinate) <= 150_000
                // Or the journey flies on to a third place: from the "return" nobody could have reached
                // it in time, while from the far place it is an ordinary flight. A stopover, with the
                // phone repeating the departure position in the air. It holds together only as one
                // journey: the far place was itself a flight from the departure, and the third place is
                // a stay of its own that the next record can be reached from, not one more jump away
                // and back (another camera's photos from elsewhere mixed into the trip). A return the owner
                // confirmed stands.
                var stay = resume
                while stay + 1 < ordered.count, GeoMath.distance(ordered[resume].coordinate, ordered[stay + 1].coordinate) <= 150_000 { stay += 1 }
                let fliesOn = resume < ordered.count && !ordered[back..<resume].contains(where: \.pinned)
                    && outpacesAircraft(ordered[resume - 1], ordered[resume])
                    && isPlausibleFlight(ordered[anchor], ordered[index]) && isPlausibleFlight(ordered[arrived], ordered[resume])
                    && (stay + 1 >= ordered.count || !outpacesAircraft(ordered[stay], ordered[stay + 1]))
                if brief, carriesOn || fliesOn {
                    for stale in back..<resume {
                        result.append(.init(index: stale, before: arrived, after: resume,
                            meters: GeoMath.distance(ordered[arrived].coordinate, ordered[stale].coordinate)))
                    }
                    anchorIndex = resume; index = resume + 1
                } else {
                    for excluded in index..<back {
                        result.append(.init(index: excluded, before: anchor, after: back,
                            meters: GeoMath.distance(ordered[anchor].coordinate, ordered[excluded].coordinate)))
                    }
                    anchorIndex = back; index = back + 1
                }
            } else {
                anchorIndex = index; index += 1
            }
        }
        return result
    }

    /// A raw location record offered as a waypoint between two photos.
    public struct TrackSample: Sendable {
        public let time: Date
        public let coordinate: GeoCoordinate
        public let accuracyMeters: Double?
        public init(time: Date, coordinate: GeoCoordinate, accuracyMeters: Double?) {
            self.time = time; self.coordinate = coordinate; self.accuracyMeters = accuracyMeters
        }
    }

    /// The raw records that may shape the line between consecutive photos. Between two photos the
    /// records count only when they start within 120 s and 200 m of the first photo, end within
    /// 120 s and 200 m of the second, have no gap over ten minutes, no accuracy worse than 200 m
    /// and no step faster than 70 m/s. Otherwise the photos are linked directly.
    ///
    /// Records that are not between-photo fill are a recorded stretch of their own, so a sparse
    /// track is still drawn: those before the first photo or after the last (all of them on a trip
    /// with fewer than two located photos), and a run between two photos that stays more than ten
    /// minutes away from both, such as a day without located photos. In such a stretch every record
    /// with accuracy within 200 m is kept except a jump: one whose every neighbour within ten
    /// minutes is reached faster than 70 m/s. Hops that break the gap or speed rule are drawn as
    /// unknown by `connectors`, so a stretch of records 15 minutes apart is a faint line, not none.
    public static func trackWaypoints(photos: [Point], track: [TrackSample]) -> [Point] {
        let photos = photos.sorted { $0.time < $1.time }
        let track = track.filter { !$0.coordinate.isNullIsland }.sorted { $0.time < $1.time }
        guard !track.isEmpty else { return [] }
        let usable = track.filter { ($0.accuracyMeters ?? 0) <= 200 }
        guard let earliest = photos.first, let latest = photos.last else { return joined(usable) }
        var result = joined(usable.filter { $0.time < earliest.time }) + joined(usable.filter { $0.time > latest.time })
        var lower = 0
        for (a, b) in zip(photos, photos.dropFirst()) where b.time > a.time {
            while lower < track.count, track[lower].time < a.time.addingTimeInterval(-120) { lower += 1 }
            var upper = lower
            while upper < track.count, track[upper].time <= b.time.addingTimeInterval(120) { upper += 1 }
            let slice = track[lower..<upper]
            let inside = slice.filter { $0.time > a.time && $0.time < b.time }
            if let first = inside.first, let last = inside.last,
               first.time.timeIntervalSince(a.time) > 600, b.time.timeIntervalSince(last.time) > 600 {
                result += joined(inside.filter { ($0.accuracyMeters ?? 0) <= 200 })
                continue
            }
            guard let first = slice.first, let last = slice.last, slice.count >= 2,
                  abs(first.time.timeIntervalSince(a.time)) <= 120, abs(last.time.timeIntervalSince(b.time)) <= 120,
                  GeoMath.distance(first.coordinate, a.coordinate) <= 200, GeoMath.distance(last.coordinate, b.coordinate) <= 200,
                  slice.allSatisfy({ ($0.accuracyMeters ?? 0) <= 200 }),
                  zip(slice, slice.dropFirst()).allSatisfy({ step($0, $1) }) else { continue }
            result += inside.map { Point(time: $0.time, coordinate: $0.coordinate, record: true) }
        }
        return result
    }

    /// One step of a recorded track that may be drawn: within ten minutes and no faster than 70 m/s.
    static func step(_ from: TrackSample, _ to: TrackSample) -> Bool {
        let elapsed = to.time.timeIntervalSince(from.time)
        return elapsed <= 600 && GeoMath.distance(from.coordinate, to.coordinate) <= 70 * max(1, elapsed)
    }

    /// The records of a time-ordered stretch without jumps: a record is left out only when it has a
    /// neighbour within ten minutes and reaches every such neighbour faster than 70 m/s.
    static func joined(_ stretch: [TrackSample]) -> [Point] {
        stretch.indices.filter { (index: Int) -> Bool in
            let sides: [Int] = [index - 1, index + 1].filter { stretch.indices.contains($0) }
            let pairs: [(TrackSample, TrackSample)] = sides.map { (side: Int) -> (TrackSample, TrackSample) in
                side < index ? (stretch[side], stretch[index]) : (stretch[index], stretch[side])
            }
            let near = pairs.filter { (pair: (TrackSample, TrackSample)) -> Bool in pair.1.time.timeIntervalSince(pair.0.time) <= 600 }
            return near.isEmpty || near.contains { step($0.0, $0.1) }
        }.map { Point(time: stretch[$0].time, coordinate: stretch[$0].coordinate, record: true) }
    }

    static let stationaryMeters = 150.0
    /// The longest wait between a flight's end and the leg that leaves it for the leg to be the flight's own.
    static let legDwell: TimeInterval = 10 * 60

    static func kind(distance: Double, seconds: TimeInterval) -> RecallConnector.Kind {
        let speed = distance / max(1, seconds) * 3.6
        // Faster than any ground link over that distance, including waiting time at both ends.
        if (distance >= 300_000 && speed >= 250) || (distance >= 1_500_000 && speed >= 120) { return .flight }
        if seconds >= 4 * 3600 || distance >= 100_000 { return .unknown }
        return .photoOrder
    }

    /// Short hops are straight; long ones follow the great circle so they read correctly on a world map.
    public static func path(_ a: GeoCoordinate, _ b: GeoCoordinate) -> [GeoCoordinate] {
        let distance = GeoMath.distance(a, b)
        guard distance >= 200_000 else { return [a, b] }
        let steps = min(128, max(8, Int(distance / 100_000)))
        let inner = (1..<steps).compactMap { GeoMath.interpolate(a, b, fraction: Double($0) / Double(steps)) }
        // Keep the recorded endpoints exact; only the points between them are computed.
        return inner.count == steps - 1 ? [a] + inner + [b] : [a, b]
    }

    /// A smooth curve through every recorded point, keeping both ends.
    /// The line still passes each cabin photo, but turns there the way an aircraft does instead
    /// of pivoting on it. Longitudes are unwrapped first so a line across the antimeridian is
    /// one curve.
    static func smoothed(_ line: [GeoCoordinate]) -> [GeoCoordinate] {
        guard line.count >= 3 else { return line }
        var points: [(lat: Double, lon: Double)] = []
        for coordinate in line {
            var lon = coordinate.longitude
            if let last = points.last {
                while lon - last.lon > 180 { lon -= 360 }
                while lon - last.lon < -180 { lon += 360 }
                if abs(lon - last.lon) < 1e-9, abs(coordinate.latitude - last.lat) < 1e-9 { continue }
            }
            points.append((coordinate.latitude, lon))
        }
        guard points.count >= 3 else { return line }
        // Heading at each point is shared by the piece before and the piece after, so a reversal
        // between two legs becomes a U through the photo. Each piece is a Hermite curve whose tangents are as
        // long as the piece itself, which keeps short pieces next to long ones from overshooting.
        func heading(_ index: Int) -> (x: Double, y: Double) {
            let scale = cos(points[index].lat * .pi / 180)
            func unit(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> (x: Double, y: Double) {
                let x = (b.lon - a.lon) * scale, y = b.lat - a.lat
                let length = max(1e-12, hypot(x, y))
                return (x / length, y / length)
            }
            guard index > 0 else { return unit(points[0], points[1]) }
            guard index < points.count - 1 else { return unit(points[index - 1], points[index]) }
            // The mean of the way in and the way out. For an out-and-back it is the crosswise
            // direction at the far end: the aircraft passes the photo midway through its turn.
            let into = unit(points[index - 1], points[index]), out = unit(points[index], points[index + 1])
            let x = into.x + out.x, y = into.y + out.y
            let length = hypot(x, y)
            return length > 1e-6 ? (x / length, y / length) : (-into.y, into.x)
        }
        let steps = points.count > 400 ? 2 : 12
        var curve: [(lat: Double, lon: Double)] = [points[0]]
        for index in 0..<(points.count - 1) {
            let p1 = points[index], p2 = points[index + 1]
            let scale = max(0.01, cos((p1.lat + p2.lat) / 2 * .pi / 180))
            let dx = (p2.lon - p1.lon) * scale, dy = p2.lat - p1.lat
            let length = hypot(dx, dy)
            let h1 = heading(index), h2 = heading(index + 1)
            for step in 1...steps {
                if step == steps { curve.append(p2); break }
                let t = Double(step) / Double(steps), t2 = t * t, t3 = t2 * t
                let a = 2 * t3 - 3 * t2 + 1, b = t3 - 2 * t2 + t, c = -2 * t3 + 3 * t2, d = t3 - t2
                let x = c * dx + (b * h1.x + d * h2.x) * length
                let y = a * 0 + c * dy + (b * h1.y + d * h2.y) * length
                curve.append((p1.lat + y, p1.lon + x / scale))
            }
        }
        var result = curve.compactMap { point -> GeoCoordinate? in
            var lon = point.lon.truncatingRemainder(dividingBy: 360)
            if lon > 180 { lon -= 360 }
            if lon < -180 { lon += 360 }
            return try? GeoCoordinate(latitude: min(90, max(-90, point.lat)), longitude: lon)
        }
        // The recorded ends stay exactly as recorded.
        if let first = line.first, let last = line.last, result.count >= 2 { result[0] = first; result[result.count - 1] = last }
        return result
    }

    static func splitAtAntimeridian(_ line: [GeoCoordinate]) -> [[GeoCoordinate]] {
        var parts: [[GeoCoordinate]] = []
        var current: [GeoCoordinate] = []
        for point in line {
            if let last = current.last, abs(point.longitude - last.longitude) > 180 {
                let eastward = last.longitude > 0
                let unwrapped = point.longitude + (eastward ? 360 : -360)
                let edge = eastward ? 180.0 : -180.0
                let span = unwrapped - last.longitude
                let fraction = span == 0 ? 0 : (edge - last.longitude) / span
                let latitude = last.latitude + (point.latitude - last.latitude) * fraction
                if let exit = try? GeoCoordinate(latitude: latitude, longitude: edge),
                   let entry = try? GeoCoordinate(latitude: latitude, longitude: -edge) {
                    current.append(exit)
                    parts.append(current)
                    current = [entry]
                } else {
                    parts.append(current)
                    current = []
                }
            }
            current.append(point)
        }
        parts.append(current)
        return parts.filter { $0.count >= 2 }
    }
}

public enum LongitudeWindow {
    /// The narrowest east-going window that holds every longitude: it starts just after
    /// the widest empty gap. A Pacific crossing and a trip around most of the globe both
    /// get one continuous window instead of whichever side the first photo happens to be on.
    public static func enclosing(_ longitudes: [Double]) -> (west: Double, span: Double)? {
        let sorted = longitudes.filter { $0.isFinite }.map { value -> Double in
            var x = value.truncatingRemainder(dividingBy: 360)
            if x >= 180 { x -= 360 }
            if x < -180 { x += 360 }
            return x
        }.sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        var west = first, widestGap = first + 360 - last
        for (a, b) in zip(sorted, sorted.dropFirst()) where b - a > widestGap {
            widestGap = b - a; west = b
        }
        return (west, 360 - widestGap)
    }

    /// A flat map cannot zoom out past a certain width. When the enclosing window is wider
    /// than `limit`, show the `limit`-wide part around the median longitude, which is where
    /// most of the trip's photos are, kept inside the enclosing window.
    public static func visible(_ longitudes: [Double], limit: Double) -> (west: Double, span: Double)? {
        guard let full = enclosing(longitudes) else { return nil }
        guard limit > 0, full.span > limit else { return full }
        let offsets = longitudes.filter { $0.isFinite }.map { value -> Double in
            var delta = (value - full.west).truncatingRemainder(dividingBy: 360)
            if delta < 0 { delta += 360 }
            return delta
        }.sorted()
        let median = offsets[offsets.count / 2]
        let start = min(full.span - limit, max(0, median - limit / 2))
        var west = full.west + start
        if west >= 180 { west -= 360 }
        return (west, limit)
    }
}

extension GeoCoordinate {
    /// Exactly 0°, 0° is what software writes when it has no fix: a point in the Gulf of
    /// Guinea, not a place a photo was taken. The stored metadata keeps the raw value;
    /// the trip map does not frame itself around it or draw a route to it.
    public var isNullIsland: Bool { abs(latitude) < 0.000_01 && abs(longitude) < 0.000_01 }
}

extension RecallMapLayer {
    /// An unreviewed stored line that moves at aircraft speed. It is the straight joins between
    /// cabin photos; the connector builder draws the whole flight as one curve instead, so the
    /// map does not show a flight in two pieces with a pivot at a photo. A road of the mode the owner
    /// chose for the move is never one: it stays drawn however fast the photo times make it.
    public var isUnreviewedFlightHop: Bool {
        guard kind == .unreviewedHypothesis, !ownerChoseMode, end > start, geometry.count >= 2 else { return false }
        let meters = zip(geometry, geometry.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
        return meters >= 5_000 && meters / end.timeIntervalSince(start) * 3.6 >= 350
    }
}

public enum GeoClusters {
    /// The group with the most points, when points fall into groups more than `gapMeters` apart
    /// (a day that starts on one continent and ends on another). A day map opens on where most of the
    /// day happened; the flight stays drawn and is one zoom away.
    public static func largest(_ points: [GeoCoordinate], gapMeters: Double = 1_000_000) -> [GeoCoordinate] {
        largest(photos: points, others: [], gapMeters: gapMeters)
    }

    /// The place with the most photos, plus the other records there (track points, route
    /// vertices). Groups are counted by photos only: a long recorded flight path must not
    /// outweigh the city where the day's pictures were taken.
    public static func largest(photos: [GeoCoordinate], others: [GeoCoordinate], gapMeters: Double = 1_000_000) -> [GeoCoordinate] {
        guard !photos.isEmpty else { return others.isEmpty ? [] : largest(photos: others, others: [], gapMeters: gapMeters) }
        var groups: [(anchor: GeoCoordinate, members: [GeoCoordinate])] = []
        for point in photos {
            if let index = groups.firstIndex(where: { GeoMath.distance($0.anchor, point) <= gapMeters }) {
                groups[index].members.append(point)
            } else {
                groups.append((point, [point]))
            }
        }
        guard groups.count > 1, let main = groups.max(by: { $0.members.count < $1.members.count }) else { return photos + others }
        return main.members + others.filter { GeoMath.distance(main.anchor, $0) <= gapMeters }
    }
}
