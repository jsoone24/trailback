import Foundation

/// Names the bus or trolleybus line of a road hop, conservatively: only when something says the hop
/// was a bus ride (`BusLineMatcher.Evidence`), only over a road path matched on this Mac from
/// OpenStreetMap ways, and only when one line runs along most of that path with stops near both ends
/// in the order it runs. The line drawn stays the road path; only its words change. The same rules for
/// every region; nothing here knows a particular city, line or operator.
public enum BusLineMatcher {
    public static let version = 1
    /// The share of the path's length one line must run along.
    static let coverage = 0.7
    /// How far from each end of the path a stop of the line may be.
    static let stopMetres = 250.0
    /// What a bus averages between the two photos, waiting included, in metres a second.
    static let speeds = 3.0...15.0
    /// A stop's name may come from a named stop of the same line this close (a platform beside an unnamed stop position).
    static let namingMetres = 60.0
    /// The shortest path, and the least distance between the two stops, that make a ride: a few steps
    /// along a street served by buses are not one.
    static let shortestMetres = 500.0, stopsApartMetres = 300.0

    /// What says a road hop was a bus ride.
    public enum Evidence: Equatable, Sendable {
        /// A Google Timeline segment `IN_BUS` / `IN_TROLLEYBUS` over most of the hop.
        case timeline
    }

    /// The road path drawn for a hop and the time it took.
    public struct Ride: Sendable {
        public var geometry: [GeoCoordinate]
        /// The OpenStreetMap way of each edge of `geometry`; a path from Apple has none.
        public var wayIDs: [Int64]
        public var departure: Date, arrival: Date
        public init(geometry: [GeoCoordinate], wayIDs: [Int64], departure: Date, arrival: Date) {
            self.geometry = geometry; self.wayIDs = wayIDs; self.departure = departure; self.arrival = arrival
        }
        var seconds: Double { arrival.timeIntervalSince(departure) }
        /// Each edge's length, when every edge has its way.
        var edges: [(way: Int64, metres: Double)]? {
            guard !wayIDs.isEmpty, geometry.count == wayIDs.count + 1 else { return nil }
            return wayIDs.indices.map { (wayIDs[$0], GeoMath.distance(geometry[$0], geometry[$0 + 1])) }
        }
    }

    enum Outcome: Equatable { case matched(TransitLineLabel), ambiguous, unmatched }

    // MARK: Evidence

    /// Whether the hop between `start` and `end` was a bus ride by what the library holds: a Timeline
    /// bus segment over at least half of it that the owner has not dismissed or reviewed as another mode.
    /// Nothing when the owner saved the hop as anything but a road vehicle.
    static func evidence(start: Date, end: Date, intervals: [SemanticInterval], reviews: [UUID: TripReviewRevision],
                         ownerMode: TravelMode?) -> Evidence? {
        if let ownerMode, ownerMode != .road { return nil }
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return nil }
        for interval in intervals where interval.kind == .activity && ["IN_BUS", "IN_TROLLEYBUS"].contains(interval.providerType?.uppercased() ?? "") {
            if let review = reviews[interval.id], review.decision == .dismissed || (review.decision == .accepted && review.mode != .road) { continue }
            let overlap = min(end, interval.end).timeIntervalSince(max(start, interval.start))
            if overlap >= span * 0.5 { return .timeline }
        }
        return nil
    }

    // MARK: Matching

    struct Option {
        let line: OfflineLine
        let share: Double
        let board: OfflineLineStop, alight: OfflineLineStop
        let walk: Double
        static func before(_ a: Option, _ b: Option) -> Bool {
            if a.share != b.share { return a.share > b.share }
            if a.walk != b.walk { return a.walk < b.walk }
            return a.line.id < b.line.id
        }
    }

    /// The share of the ride's path each line runs along, by the ways it shares with it.
    static func shares(_ ride: Ride, lineWays: [Int64: Set<Int64>]) -> [Int64: Double] {
        guard let edges = ride.edges else { return [:] }
        let total = edges.reduce(0) { $0 + $1.metres }
        guard total > 0 else { return [:] }
        return lineWays.mapValues { ways in edges.reduce(0) { $0 + (ways.contains($1.way) ? $1.metres : 0) } / total }
    }

    /// The stops a ride can board or leave at: `stop*` members, or `platform*` ones on a line without any.
    static func usable(_ line: OfflineLine) -> [OfflineLineStop] {
        let stops = line.stops.filter { !$0.isPlatform }
        return stops.isEmpty ? line.stops : stops
    }

    /// The stop's station or own name, else a named stop of the same line beside it.
    static func name(_ stop: OfflineStop, on line: OfflineLine, stations: [Int64: OfflineStop], languages: [String]) -> String? {
        if let name = TransitLineMatcher.stationName(stop, stations: stations, languages: languages) { return name }
        return line.stops.map(\.stop).filter { $0.id != stop.id && OfflinePlaceGeometry.metres($0.point, stop.point) <= namingMetres }
            .sorted { OfflinePlaceGeometry.metres($0.point, stop.point) < OfflinePlaceGeometry.metres($1.point, stop.point) }
            .lazy.compactMap { TransitLineMatcher.stationName($0, stations: stations, languages: languages) }.first
    }

    /// "버스 7" from the line's ref, else its name as a train's would be read.
    static func display(_ line: OfflineLine, languages: [String]) -> String? {
        if let ref = line.ref?.trimmingCharacters(in: .whitespaces), !ref.isEmpty { return "\(TransitLineMatcher.modeWord(line.mode)) \(ref)" }
        return TransitLineMatcher.display(line, languages: languages)
    }

    /// The bus line of the ride among `lines` (with their stops), given the ways of the ride's path
    /// each runs on. One service is named; two that both fit are named together ("버스 7·12"); more
    /// leave only the stops named when they agree on them, else nothing.
    static func outcome(_ ride: Ride, lines: [OfflineLine], lineWays: [Int64: Set<Int64>], stations: [Int64: OfflineStop],
                        storeBuildID: String, languages: [String] = ["ko", "en"]) -> Outcome {
        guard ride.seconds > 0, let edges = ride.edges, let first = ride.geometry.first, let last = ride.geometry.last else { return .unmatched }
        let metres = edges.reduce(0) { $0 + $1.metres }
        guard metres >= shortestMetres, speeds.contains(metres / ride.seconds) else { return .unmatched }
        let shares = shares(ride, lineWays: lineWays)
        let start = TransitLineMatcher.point(first), end = TransitLineMatcher.point(last)
        var options: [Option] = []
        for line in lines where TransitModeSet.road.contains(line.mode.set) {
            guard let share = shares[line.id], share >= coverage else { continue }
            let stops = usable(line)
            var best: Option?
            for board in stops {
                let a = OfflinePlaceGeometry.metres(board.stop.point, start)
                guard a <= stopMetres else { continue }
                for alight in stops where alight.seq > board.seq && OfflinePlaceGeometry.metres(alight.stop.point, board.stop.point) >= stopsApartMetres {
                    let b = OfflinePlaceGeometry.metres(alight.stop.point, end)
                    guard b <= stopMetres else { continue }
                    let option = Option(line: line, share: share, board: board, alight: alight, walk: a + b)
                    if best.map({ Option.before(option, $0) }) ?? true { best = option }
                }
            }
            if let best { options.append(best) }
        }
        guard !options.isEmpty else { return .unmatched }
        // The best variant of each service, best first.
        var services: [String: Option] = [:]
        for option in options {
            let key = TransitLineMatcher.group(option.line)
            if services[key].map({ Option.before(option, $0) }) ?? true { services[key] = option }
        }
        let ranked = services.values.sorted(by: Option.before)
        let top = ranked[0]
        func stops(_ option: Option) -> (String?, String?) {
            (name(option.board.stop, on: option.line, stations: stations, languages: languages),
             name(option.alight.stop, on: option.line, stations: stations, languages: languages))
        }
        let (board, alight) = stops(top)
        var display: String? = nil
        var relations = options.filter { TransitLineMatcher.group($0.line) == TransitLineMatcher.group(top.line) }.map(\.line.id)
        switch ranked.count {
        case 1: display = Self.display(top.line, languages: languages)
        case 2:
            let other = ranked[1]
            if let mine = Self.display(top.line, languages: languages), let theirs = Self.display(other.line, languages: languages) {
                display = mine == theirs ? mine : TransitLineMatcher.joined((mine, top.line.ref), (theirs, other.line.ref))
            }
            relations += options.filter { TransitLineMatcher.group($0.line) == TransitLineMatcher.group(other.line) }.map(\.line.id)
        default:
            // Many lines share the street: only the stops are named, when the best two agree on them.
            guard stops(ranked[1]) == (board, alight) else { return .ambiguous }
        }
        guard display != nil || (board != nil && alight != nil) else { return .unmatched }
        // Two stops of one name (the two sides of a square) are not a ride between places.
        if let board, board == alight { return .unmatched }
        let leg = TransitLineLabel.Leg(relationIDs: Array(Set(relations)).sorted(), mode: top.line.mode, display: display,
            boardStopID: top.board.stop.id, boardName: board, alightStopID: top.alight.stop.id, alightName: alight)
        return .matched(TransitLineLabel(legs: [leg], storeBuildID: storeBuildID, matcherVersion: version))
    }

    // MARK: Reading the store

    /// Asks the store for the bus lines on the ride's ways and matches the ride to them.
    static func outcome(_ ride: Ride, reader: OfflinePlaceStore.Reader, storeBuildID: String, languages: [String] = ["ko", "en"]) throws -> Outcome {
        guard ride.edges != nil else { return .unmatched }
        let lineWays = try reader.lines(onWays: Set(ride.wayIDs), modes: .road)
        let wide = shares(ride, lineWays: lineWays).filter { $0.value >= coverage }.keys.sorted()
        guard !wide.isEmpty else { return .unmatched }
        var stations: [Int64: OfflineStop] = [:]
        let lines = try wide.map { id in
            let line = try reader.line(id)
            for stop in line.stops { if let station = stop.stop.station, stations[station] == nil { stations[station] = try reader.stop(station) } }
            return line
        }
        return outcome(ride, lines: lines, lineWays: lineWays, stations: stations, storeBuildID: storeBuildID, languages: languages)
    }
}
