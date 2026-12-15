import Foundation

/// Photos from the window of an aircraft rolling between the gate and the runway move at ground
/// speed, but they are the flight, not a drive. Same rule for every airport: no airport data,
/// only how close the photos are, in place and time, to where the flight leaves the ground.
public enum TaxiHops {
    public typealias Point = RecallConnectorBuilder.Point
    /// A large airport's gate-to-runway-end distance; a drive to the airport starts farther out.
    public static let radiusMeters = 4_000.0
    /// Boarding to take-off, or landing to the gate. A drive is rarely this close to the flight.
    public static let window: TimeInterval = 3600
    /// Taxiing speed in km/h: faster than walking between gates on a stopover, slower than any
    /// take-off roll. A wait at the gate or a walk through the terminal stays a ground hop.
    public static let speeds = 5.0...90.0

    /// Whether the hop is the aircraft taxiing at the end of a flight that is on the ground at `groundEnd`.
    public static func isTaxi(from: Point, to: Point, groundEnd: Point) -> Bool {
        let seconds = to.time.timeIntervalSince(from.time)
        guard seconds > 0 else { return false }
        return speeds.contains(GeoMath.distance(from.coordinate, to.coordinate) / seconds * 3.6)
            && near(from, groundEnd) && near(to, groundEnd)
    }

    /// The shortest hop read as a flight for its speed alone. Scheduled flights are rarely shorter,
    /// and a late or wrong position rarely jumps this far.
    public static let shortestFlightMeters = 100_000.0
    /// A flight on its own: a jump too long and fast for anything on the ground (the connector's
    /// rule), or at least `shortestFlightMeters` at an aircraft's speed, no slower than 350 km/h
    /// and no faster than an airliner flies. Speed alone is not one: a single late or wrong position
    /// makes twenty kilometres in five seconds, far from any airport and faster than any aircraft.
    /// With `airports`, also a short flight between two of them (`isAirportFlight`).
    public static func isFlight(from: Point, to: Point, airports: FlightAirports? = nil) -> Bool {
        let distance = GeoMath.distance(from.coordinate, to.coordinate), seconds = to.time.timeIntervalSince(from.time)
        guard seconds > 0 else { return false }
        if RecallConnectorBuilder.kind(distance: distance, seconds: seconds) == .flight { return true }
        if distance >= shortestFlightMeters && distance / seconds * 3.6 >= 350
            && distance / seconds <= PhotoFixFusion.aircraftMetersPerSecond { return true }
        return isAirportFlight(from: from, to: to, airports: airports)
    }

    /// Names the rules that read a short hop between two airports as a flight, and a fix held aboard
    /// between two flights as that flight (`heldAboard`); part of the route-first inputs, so trips
    /// matched before them are matched again.
    static let airportFlightRules = "airport-flights-v3"
    /// The shortest hop between two airports read as a flight. Nearer airports are a drive or a ride apart.
    public static let shortestAirportFlightMeters = 50_000.0
    /// A flight too short or slow to be one for its speed alone: its two ends are at two different
    /// airports, they are at least `shortestAirportFlightMeters` apart, no road joins them in the time
    /// between (`RecallRoadRoutingPlan.roadIsTooSlow`, the bound that leaves the hop off the roads) and
    /// it is no faster than an airliner. The same rule for every region; what the photos show is not needed.
    public static func isAirportFlight(from: Point, to: Point, airports: FlightAirports?) -> Bool {
        guard let airports else { return false }
        let distance = GeoMath.distance(from.coordinate, to.coordinate), seconds = to.time.timeIntervalSince(from.time)
        guard seconds > 0, distance >= shortestAirportFlightMeters, distance <= PhotoFixFusion.aircraftMetersPerSecond * seconds,
              RecallRoadRoutingPlan.roadIsTooSlow(meters: distance, seconds: seconds),
              let departure = airports.at(from.coordinate), let arrival = airports.at(to.coordinate) else { return false }
        return departure.id != arrival.id
    }

    /// At least an aircraft's slowest cruise, 350 km/h: faster than any train, over any distance.
    static func isAircraftPace(from: Point, to: Point) -> Bool {
        let seconds = to.time.timeIntervalSince(from.time)
        return seconds > 0 && GeoMath.distance(from.coordinate, to.coordinate) / seconds * 3.6 >= 350
    }

    /// A sample along a flight, between two photos from the cabin: aircraft speed over a real
    /// distance. It counts only joined to a flight (`flying`), never alone.
    public static func isCabinStep(from: Point, to: Point) -> Bool {
        let distance = GeoMath.distance(from.coordinate, to.coordinate), seconds = to.time.timeIntervalSince(from.time)
        return seconds > 0 && distance >= 5_000 && distance / seconds * 3.6 >= 350
    }

    /// The longest leg read as part of a flight for its pace alone (see `isFlightLeg`).
    public static let longestFlightLegMeters = 800_000.0
    /// A leg of a flight that is too slow or too short to be one alone: the climb out of the airfield or the
    /// descent into it, or the stretch from the gate to the first photo in the air, at a pace no road holds.
    /// It counts only where it joins a flight (the connector builder and `flying` decide that), never alone.
    /// A step of 0.5-5 km at 250 km/h or more is aircraft timing seconds apart; a longer one is at least
    /// 150 km/h (the pace of the fastest trains, which join no flight in the air), no faster than an
    /// airliner flies and under `longestFlightLegMeters`. The same rule in every region.
    public static func isFlightLeg(from: Point, to: Point) -> Bool {
        let distance = GeoMath.distance(from.coordinate, to.coordinate), seconds = to.time.timeIntervalSince(from.time)
        guard seconds > 0 else { return false }
        let kmh = distance / seconds * 3.6
        if distance >= 500 && distance < 5_000 { return kmh >= 250 }
        return distance >= 5_000 && distance <= longestFlightLegMeters && kmh >= 150 && distance / seconds <= PhotoFixFusion.aircraftMetersPerSecond
    }

    /// Hops in time order that are flights: each hop that is a flight on its own, and the cabin
    /// samples that belong to one. Samples are a run of hops joined end to end at aircraft speed;
    /// two photos taken seconds apart make a hop too short to be a sample alone, and it stays in the
    /// run when a sample follows it on both sides. A run is a flight when one of its hops is, or
    /// when its two ends are (a short flight photographed every few minutes has no long hop) and no
    /// sample in it is faster than an airliner. A sample or a run that is neither stays what it was.
    /// `joined[i]`, when given, says whether hop `i` leaves the stop where hop `i - 1` arrived;
    /// otherwise a hop joins the one before when it starts at the point that one ended at.
    static func flightSamples(_ hops: [(from: Point, to: Point)], joined: [Bool]? = nil, airports: FlightAirports? = nil) -> [Bool] {
        func joins(_ index: Int) -> Bool { joined?[index] ?? (hops[index].from == hops[index - 1].to) }
        let flight = hops.map { isFlight(from: $0.from, to: $0.to, airports: airports) }
        let sample = hops.indices.map { flight[$0] || isCabinStep(from: hops[$0].from, to: hops[$0].to) }
        func fast(_ index: Int) -> Bool { isAircraftPace(from: hops[index].from, to: hops[index].to) }
        var result = flight
        var index = 0
        while index < hops.count {
            guard sample[index] else { index += 1; continue }
            var end = index
            while end + 1 < hops.count, joins(end + 1) {
                // The next sample, across any hops too short to be one.
                var next = end + 1
                while next < hops.count, !sample[next], fast(next), next + 1 < hops.count, joins(next + 1) { next += 1 }
                guard next < hops.count, sample[next] else { break }
                end = next
            }
            let run = index...end
            let airliner = run.allSatisfy { step in
                !sample[step] || flight[step] || GeoMath.distance(hops[step].from.coordinate, hops[step].to.coordinate)
                    <= PhotoFixFusion.aircraftMetersPerSecond * hops[step].to.time.timeIntervalSince(hops[step].from.time)
            }
            if run.contains(where: { flight[$0] }) || (airliner && isFlight(from: hops[index].from, to: hops[end].to, airports: airports)) {
                for step in run { result[step] = true }
            }
            index = end + 1
        }
        return result
    }

    /// Whether every step of the movement is the aircraft taxiing at the flight's ground end, by pace and
    /// place alone (`isTaxi`; a step under the connector's stationary distance is no hop and breaks it).
    static func taxiSteps(_ points: [Point], ground: Point) -> Bool {
        points.count >= 2 && zip(points, points.dropFirst()).allSatisfy { taxiStep(from: $0, to: $1, ground: ground) }
    }

    private static func taxiStep(from: Point, to: Point, ground: Point) -> Bool {
        GeoMath.distance(from.coordinate, to.coordinate) >= RecallConnectorBuilder.stationaryMeters && isTaxi(from: from, to: to, groundEnd: ground)
    }

    /// Movements the map draws as a flight: one whose two ends or one of whose steps is a flight on
    /// its own, and movements of cabin samples joined to one end to end, on either side.
    /// `ordered` are movements with their points in time order, sorted by start.
    static func flying(_ ordered: [(UUID, [Point])], airports: FlightAirports? = nil) -> [Bool] {
        var flying = ordered.map { _, points in
            isFlight(from: points[0], to: points[points.count - 1], airports: airports)
                || zip(points, points.dropFirst()).contains { isFlight(from: $0, to: $1, airports: airports) }
        }
        func cabin(_ points: [Point]) -> Bool {
            isCabinStep(from: points[0], to: points[points.count - 1]) || zip(points, points.dropFirst()).contains { isCabinStep(from: $0, to: $1) }
        }
        // A flight's own legs at its ends: slower than a cabin sample but no pace for the ground (`isFlightLeg`),
        // and so only where the movement leaves the flight's end without a stop between.
        func leg(_ points: [Point]) -> Bool { isFlightLeg(from: points[0], to: points[points.count - 1]) }
        // Movements join where one's last position is the next one's first, or the next photo is at that
        // stop (within the connector's stationary distance, minutes later): the cabin photos of one flight.
        func joins(_ earlier: [Point], _ later: [Point]) -> Bool {
            guard let last = earlier.last, let first = later.first else { return false }
            return last == first || (GeoMath.distance(last.coordinate, first.coordinate) < RecallConnectorBuilder.stationaryMeters
                && (0...600).contains(first.time.timeIntervalSince(last.time)))
        }
        // A pause between two samples of one flight: photos in the cabin that stay at one place (the connector's
        // stationary distance) for a few minutes. It is the flight where samples lie beyond it, never at the end of a run.
        func pause(_ points: [Point]) -> Bool {
            guard let first = points.first, let last = points.last else { return false }
            return GeoMath.distance(first.coordinate, last.coordinate) < RecallConnectorBuilder.stationaryMeters
                && last.time.timeIntervalSince(first.time) <= 20 * 60
        }
        for index in ordered.indices where flying[index] {
            var pauses: [Int] = []
            // A taxi step (`movements`) between the flight and a leg is passed through, never taken itself: the aircraft
            // rolls a kilometre between the stub and the climb, and the stub is the flight though the roll is no sample.
            // It is taxiing at the end of the flight as far as it is taken (the flight's own first or last position, then
            // that of the last leg taken), so a run of taxi-paced moves never drifts away from the airfield.
            var anchor = ordered[index].1[0]
            var before = index - 1
            while before >= 0, !flying[before], joins(ordered[before].1, ordered[before + 1].1) {
                if cabin(ordered[before].1) || leg(ordered[before].1) {
                    for step in pauses + [before] { flying[step] = true }
                    pauses = []; anchor = ordered[before].1[0]
                } else if pause(ordered[before].1) { pauses.append(before) }
                else if !taxiSteps(ordered[before].1, ground: anchor) { break }
                before -= 1
            }
            pauses = []
            anchor = ordered[index].1[ordered[index].1.count - 1]
            var after = index + 1
            while after < ordered.count, !flying[after], joins(ordered[after - 1].1, ordered[after].1) {
                if cabin(ordered[after].1) || leg(ordered[after].1) {
                    for step in pauses + [after] { flying[step] = true }
                    pauses = []; anchor = ordered[after].1[ordered[after].1.count - 1]
                } else if pause(ordered[after].1) { pauses.append(after) }
                else if !taxiSteps(ordered[after].1, ground: anchor) { break }
                after += 1
            }
        }
        // A phone that stops updating its position in the air: the photos repeat the last fix for as long as
        // the flight lasts, then the next fix jumps on far faster than any aircraft. The moves held at that
        // fix between two flights joined end to end are the same flight, never a walk or stay at the fix.
        // Only moves that stay at the fix (`heldMeters`) for no longer than a flight lasts (`heldSeconds`):
        // a stay or ride anywhere else, or days apart, is on the ground whatever follows it.
        var index = 1
        while index < ordered.count {
            guard flying[index - 1], !flying[index], joins(ordered[index - 1].1, ordered[index].1) else { index += 1; continue }
            var end = index
            while end + 1 < ordered.count, !flying[end + 1], joins(ordered[end].1, ordered[end + 1].1) { end += 1 }
            if end + 1 < ordered.count, flying[end + 1], joins(ordered[end].1, ordered[end + 1].1), let fix = ordered[end + 1].1.first,
               heldAboard(ordered[end + 1].1),
               ordered[index...end].allSatisfy({ $0.1.allSatisfy { GeoMath.distance($0.coordinate, fix.coordinate) <= heldMeters } }),
               fix.time.timeIntervalSince(ordered[index].1[0].time) <= heldSeconds {
                for step in index...end { flying[step] = true }
            }
            index = end + 1
        }
        return flying
    }

    /// How far a held fix's photos lie from one another: one position repeated, with the drift of a coarse reading.
    static let heldMeters = 5_000.0
    /// The longest a phone is read as holding one fix aboard: a long-haul flight.
    static let heldSeconds = 20 * 3600.0
    /// How much faster than any aircraft a flight must leave its first position for that position to be a held
    /// fix: a phone that resumes jumps hundreds of kilometres in seconds, while a photo whose clock is off by an
    /// hour or two only makes a flight look somewhat too fast.
    static let heldJumpFactor = 3.0

    /// Whether a flight leaves its first position far faster than any aircraft (`heldJumpFactor`) over at least
    /// `shortestFlightMeters`: that position is a fix the phone held, not a place the aircraft stood.
    static func heldAboard(_ points: [Point]) -> Bool {
        guard let first = points.first,
              let next = points.dropFirst().first(where: { GeoMath.distance(first.coordinate, $0.coordinate) >= shortestFlightMeters }) else { return false }
        let seconds = next.time.timeIntervalSince(first.time)
        return seconds > 0 && GeoMath.distance(first.coordinate, next.coordinate) > heldJumpFactor * PhotoFixFusion.aircraftMetersPerSecond * seconds
    }

    /// Whether a hop read as a flight covered `meters` in `seconds` as a fix the phone held aboard does: no
    /// farther than a held fix drifts (`heldMeters`) over at least `heldInAirSeconds`. An aircraft in that time
    /// is far away, so how far it flew is not in those positions.
    public static func heldInAir(meters: Double, seconds: TimeInterval) -> Bool {
        meters <= heldMeters && seconds >= heldInAirSeconds
    }
    /// Longer than any taxi to or from a runway that stays within `heldMeters`.
    static let heldInAirSeconds: TimeInterval = 30 * 60

    /// The same, for an analysis's movements and the workspace observations they point to.
    public static func flyingMovementIDs(_ movements: [MovementCandidate], observations: [UUID: TrackObservation],
                                         airports: FlightAirports? = nil) -> Set<UUID> {
        var ordered: [(UUID, [Point])] = []
        for movement in movements {
            let points: [Point] = movement.pointIDs.compactMap { observations[$0] }.filter { !$0.coordinate.isNullIsland }
                .map { Point(time: $0.timestamp, coordinate: $0.coordinate) }.sorted { $0.time < $1.time }
            if points.count >= 2 { ordered.append((movement.id, points)) }
        }
        ordered.sort { $0.1[0].time < $1.1[0].time }
        let flags = flying(ordered, airports: airports)
        return Set(ordered.indices.filter { flags[$0] }.map { ordered[$0].0 })
    }

    /// Movements (each with its points) that are the aircraft taxiing just before or after an
    /// adjacent flight-speed movement. They are part of that flight: no road or rail route is
    /// looked up for them. The rule is the one that draws the line: the movement must join the
    /// flight end to end (no stay or other photo between them) and every step must be a taxi hop,
    /// so a movement skipped here is always drawn as the flight, never as an unrouted straight line.
    /// `groundScenes` are the capture times of photos the local model read as an aircraft on the
    /// ground (runway, taxiway, apron). A step between two such photos near the flight's ground end
    /// is the aircraft taxiing whatever its pace, so a stop on the taxiway does not break the chain.
    public static func movements(_ movements: [(id: UUID, points: [Point])], groundScenes: [Date] = [],
                                 airports: FlightAirports? = nil) -> Set<UUID> {
        let ordered = movements.map { ($0.id, $0.points.sorted { $0.time < $1.time }) }.filter { $0.1.count >= 2 }
            .sorted { $0.1[0].time < $1.1[0].time }
        let flying = Self.flying(ordered, airports: airports)
        // A step under the connector's stationary distance is no hop there: it breaks the chain.
        func onAirfield(_ point: Point) -> Bool {
            groundScenes.contains { abs($0.timeIntervalSince(point.time)) <= 60 }
        }
        func taxiing(_ points: [Point], ground: Point) -> Bool {
            zip(points, points.dropFirst()).allSatisfy { from, to in
                taxiStep(from: from, to: to, ground: ground) || (onAirfield(from) && onAirfield(to) && near(from, ground) && near(to, ground))
            }
        }
        var result = Set<UUID>()
        for (index, flight) in ordered.enumerated() where flying[index] {
            let takeOff = flight.1[0], landing = flight.1[flight.1.count - 1]
            var joint = takeOff, before = index - 1
            while before >= 0, !flying[before], ordered[before].1.last == joint, taxiing(ordered[before].1, ground: takeOff) {
                result.insert(ordered[before].0); joint = ordered[before].1[0]; before -= 1
            }
            joint = landing
            var after = index + 1
            while after < ordered.count, !flying[after], ordered[after].1.first == joint, taxiing(ordered[after].1, ground: landing) {
                result.insert(ordered[after].0); joint = ordered[after].1[ordered[after].1.count - 1]; after += 1
            }
        }
        return result
    }

    /// The same, for an analysis's movements and the workspace observations they point to.
    public static func movementIDs(_ movements: [MovementCandidate], observations: [UUID: TrackObservation],
        groundScenes: [Date] = [], airports: FlightAirports? = nil) -> Set<UUID> {
        Self.movements(movements.map { movement in
            (movement.id, movement.pointIDs.compactMap { observations[$0] }.map { Point(time: $0.timestamp, coordinate: $0.coordinate) })
        }, groundScenes: groundScenes, airports: airports)
    }

    static func near(_ point: Point, _ groundEnd: Point) -> Bool {
        GeoMath.distance(point.coordinate, groundEnd.coordinate) <= radiusMeters && abs(point.time.timeIntervalSince(groundEnd.time)) <= window
    }
}
