import Foundation

/// A line drawn for a hop of the open trip without asking anyone (a train, a flight, a ferry or a 기타
/// move), as the maps show it. Never saved: deliberately absent from archive and export models.
public struct RecallLocalLine: Identifiable, Equatable, Sendable {
    /// Who drew it: along the retained OpenStreetMap railway. Nil for a flight's curve, a boat or a 기타 move.
    public enum Provider: String, Sendable { case openStreetMap }
    public let id: String
    public let requestID: String
    public let movementID: UUID
    public let mode: TravelMode
    public let start: Date
    public let end: Date
    public let geometry: [GeoCoordinate]
    public let expectedTravelTime: TimeInterval
    public var provider: Provider?

    public init(id: String, requestID: String, movementID: UUID, mode: TravelMode, start: Date, end: Date,
                geometry: [GeoCoordinate], expectedTravelTime: TimeInterval = 0, provider: Provider? = nil) {
        self.id = id; self.requestID = requestID; self.movementID = movementID; self.mode = mode
        self.start = start; self.end = end; self.geometry = geometry
        self.expectedTravelTime = expectedTravelTime; self.provider = provider
    }
}

/// How the trip's hops are drawn without a road: a train along the retained railway, a flight as an arc,
/// a ferry over the water through its photos, and a 기타 move straight between its ends. The Mac app's
/// maps (`AppleRecallDirections`) and `trailbackd` draw with these same rules. Nothing is sent anywhere.
public enum RecallLocalLines {
    /// A train, a flight, a ferry or a 기타 move: drawn here, never by a road.
    public static func isLocal(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode) -> Bool {
        [.rail, .flight, .ferry].contains(mode) || (mode == .unknown && request.isOther)
    }

    /// The id of the one line drawn here for a request in a mode.
    public static func lineID(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode) -> String {
        "\(request.id):\(mode.rawValue):local"
    }

    /// The way a flight or a ferry is drawn: a boat goes where its photos were taken (a harbour cruise is
    /// a loop, not a straight line), an aircraft along its great-circle curve. Nil for a train (its way is the
    /// railway's) and without the positions it needs.
    public static func geometry(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode) -> [GeoCoordinate]? {
        if mode == .ferry, let first = request.points.first?.coordinate {
            let points = request.points.map(\.coordinate)
            return zip(points, points.dropFirst()).reduce([first]) { $0 + RecallConnectorBuilder.path($1.0, $1.1).dropFirst() }
        }
        if mode == .flight, let first = request.points.first?.coordinate, let last = request.points.last?.coordinate {
            return RecallConnectorBuilder.path(first, last)
        }
        return nil
    }

    /// The line of a request drawn here along `geometry`.
    public static func line(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode, geometry: [GeoCoordinate]) -> RecallLocalLine {
        RecallLocalLine(id: lineID(request, mode: mode), requestID: request.id, movementID: request.movementID, mode: mode,
                        start: request.start, end: request.end, geometry: geometry, expectedTravelTime: 0,
                        provider: mode == .rail ? .openStreetMap : nil)
    }

    /// A 기타 move's one line: a straight connection between its two ends, never bowed however far apart they
    /// are (a move the owner named is no flight), with the mode `.unknown` and no provider. Nil without two ends.
    public static func otherLine(_ request: RecallOnlineRoadPlan.Request, id: String) -> RecallLocalLine? {
        guard request.isOther, let first = request.points.first?.coordinate, let last = request.points.last?.coordinate else { return nil }
        return RecallLocalLine(id: id, requestID: request.id, movementID: request.movementID, mode: .unknown,
                               start: request.start, end: request.end, geometry: [first, last], expectedTravelTime: 0, provider: nil)
    }

    /// What drawing one request here comes to.
    public enum Outcome: Sendable {
        case line(RecallLocalLine)
        /// An inferred train with no railway under it stays the photo-order line, read as this mode instead.
        case fallback(TravelMode)
        case failure(id: String, RecallHopLookupFailure)
        /// Not drawn here: a walk, drive or ride is drawn only by a road saved in the library.
        case notLocal
    }

    /// Draws one request in `mode` as the Mac app's worker does (`AppleRecallDirections.work`).
    /// - Parameter chosen: the owner picked the mode, so a train with no railway is not read as another.
    /// - Parameter railway: the retained railway between the request's ends (`LibrarySession.railwayPath`).
    public static func draw(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode, chosen: Bool,
                            railway: (RecallOnlineRoadPlan.Request) async -> [GeoCoordinate]?) async -> Outcome {
        let id = lineID(request, mode: mode)
        if mode == .unknown, request.isOther {
            return otherLine(request, id: id).map(Outcome.line) ?? .notLocal
        }
        guard mode == .rail || mode == .flight || mode == .ferry else { return .notLocal }
        let geometry = mode == .rail ? await railway(request) : self.geometry(request, mode: mode)
        if let geometry, geometry.count >= 2 { return .line(line(request, mode: mode, geometry: geometry)) }
        if let next = RecallDirectionsQueue.fallbackMode(after: mode, cause: mode == .rail ? .noRailway : .noPosition, chosen: chosen) {
            return .fallback(next)
        }
        return .failure(id: id, .init(providers: mode == .rail ? ["OSM"] : [], mode: mode,
            photoSeconds: request.end.timeIntervalSince(request.start), cause: mode == .rail ? .noRailway : .noPosition))
    }

    /// Consecutive legs of one request drawn alike, meeting at the same point, become one line. A
    /// whole trip holds thousands of legs, and the map stays quick with fewer overlays. The joined
    /// line keeps its first leg's id.
    public static func joined(_ legs: [RecallLocalLine?]) -> [RecallLocalLine] {
        var result: [RecallLocalLine] = [], run: [RecallLocalLine] = []
        func close() {
            defer { run = [] }
            guard let first = run.first, let last = run.last else { return }
            guard run.count > 1 else { result.append(first); return }
            let geometry = run.dropFirst().reduce(first.geometry) { $0 + $1.geometry.dropFirst() }
            result.append(RecallLocalLine(id: first.id, requestID: first.requestID, movementID: first.movementID, mode: first.mode,
                start: first.start, end: last.end, geometry: geometry,
                expectedTravelTime: run.reduce(0) { $0 + $1.expectedTravelTime }, provider: first.provider))
        }
        for leg in legs {
            guard let leg else { close(); continue }
            if let previous = run.last, previous.mode != leg.mode || previous.provider != leg.provider
                || !(previous.geometry.last.flatMap { end in leg.geometry.first.map { GeoMath.distance(end, $0) <= 30 } } ?? false) { close() }
            run.append(leg)
        }
        close()
        return result
    }

    /// The longest wait between one flight the owner chose landing and the next leaving for the two to be
    /// one flight: the connector builder's wait for a flight's own leg (`RecallConnectorBuilder.legDwell`).
    public static let flightJoinSeconds: TimeInterval = 10 * 60

    /// The flight lines among `lines` in runs that meet: each leaves no later than `flightJoinSeconds` after
    /// the run before it landed. A move between two chosen flights that no line draws is inside its run.
    /// Only lines `chosen` accepts take part: a flight the app guessed is never joined to another.
    public static func flightRuns(_ lines: [RecallLocalLine], chosen: (RecallLocalLine) -> Bool = { _ in true }) -> [[RecallLocalLine]] {
        var runs: [[RecallLocalLine]] = [], landed = Date.distantPast
        for line in lines.filter({ $0.mode == .flight && $0.end > $0.start && chosen($0) }).sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            if !runs.isEmpty, line.start.timeIntervalSince(landed) <= flightJoinSeconds {
                runs[runs.count - 1].append(line); landed = max(landed, line.end)
            } else {
                runs.append([line]); landed = line.end
            }
        }
        return runs
    }

    /// `lines` with each run of flights the owner chose that meet (`flightRuns`) drawn as one flight: one
    /// smoothed great-circle line from the first position on the ground to the last, through the readings of
    /// its moves (`points`) that an airliner could have flown through, still a flight's dashed curve. It
    /// spans the run's whole time, so the move between two of them is part of it. Other lines stay as they are.
    public static func joiningFlights(_ lines: [RecallLocalLine], chosen: (RecallLocalLine) -> Bool = { _ in true },
                                      points: (RecallLocalLine) -> [RecallConnectorBuilder.Point]) -> [RecallLocalLine] {
        let runs = flightRuns(lines, chosen: chosen).filter { $0.count > 1 }
        guard !runs.isEmpty else { return lines }
        let joined = Set(runs.flatMap { $0.map(\.id) })
        let flights = runs.map { run -> RecallLocalLine in
            var seen = Set<String>()
            let readings = run.flatMap(points).filter {
                seen.insert("\($0.time.timeIntervalSince1970)|\($0.coordinate.latitude)|\($0.coordinate.longitude)").inserted
            }
            let geometry = RecallConnectorBuilder.flightGeometry(through: readings)
            let first = run[0], last = run.max { $0.end < $1.end } ?? first
            return RecallLocalLine(id: "\(first.id)+\(last.id)", requestID: first.requestID, movementID: first.movementID, mode: .flight,
                start: first.start, end: last.end, geometry: geometry, expectedTravelTime: 0, provider: nil)
        }
        return (lines.filter { !joined.contains($0.id) } + flights).sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// The readings `joiningFlights` passes a line's flight through: its request's timed positions, else its two ends.
    public static func readings(of line: RecallLocalLine, request: RecallOnlineRoadPlan.Request?) -> [RecallConnectorBuilder.Point] {
        let timed = (request?.points ?? []).compactMap { point in
            point.time.map { RecallConnectorBuilder.Point(time: $0, coordinate: point.coordinate) }
        }
        if timed.count >= 2 { return timed }
        guard let first = line.geometry.first, let last = line.geometry.last else { return [] }
        return [.init(time: line.start, coordinate: first), .init(time: line.end, coordinate: last)]
    }

    // MARK: Which lines a map shows

    /// A road saved as a guess (dashed), which a line drawn here for the same hop may replace.
    public static func mayReplace(_ layer: RecallMapLayer) -> Bool {
        layer.roadProposalID != nil && layer.kind == .unreviewedHypothesis
    }

    /// A line drawn here that takes the place of a saved road guess on every map: a boat on the water,
    /// whose photos lie off the streets the guess drove along, and a 기타 move's straight line (the owner
    /// said it took no road).
    public static func drawnHere(_ line: RecallLocalLine) -> Bool {
        line.mode == .ferry || line.mode == .unknown
    }

    /// A flight the app guessed for a single move it reads as in the air. The links draw the whole flight
    /// as one curve over that time (`RecallConnectorBuilder`), so this line is not drawn and covers
    /// nothing: a short hop's own curve would cut that flight in pieces. A flight the owner chose is drawn.
    public static func leftToLinks(_ line: RecallLocalLine, chosen: Bool) -> Bool {
        line.mode == .flight && !chosen
    }

    /// Whether `lines` together run over all of `start...end`, a second's rounding aside.
    public static func covers(_ start: Date, _ end: Date, with lines: [RecallLocalLine]) -> Bool {
        var reached = start
        for line in lines.sorted(by: { $0.start < $1.start }) {
            guard line.start <= reached.addingTimeInterval(1) else { return false }
            reached = max(reached, line.end)
        }
        return !lines.isEmpty && reached >= end.addingTimeInterval(-1)
    }

    /// The saved road guesses lines drawn here take the place of, by layer id: those the lines run over
    /// from end to end, and those a mode the owner is trying out runs over.
    public static func replacedGuesses(_ layers: [RecallMapLayer], by lines: [RecallLocalLine], previewing: Set<String>) -> Set<String> {
        let replacing = lines.filter(drawnHere)
        guard !replacing.isEmpty else { return [] }
        var replaced = Set<String>()
        for layer in layers where mayReplace(layer) {
            let over = replacing.filter { $0.start < layer.end && $0.end > layer.start }
            guard !over.isEmpty else { continue }
            if over.contains(where: { previewing.contains($0.requestID) }) || covers(layer.start, layer.end, with: over) {
                replaced.insert(layer.id)
            }
        }
        return replaced
    }

    /// The lines drawn here that a map shows, and the saved road guesses they replace, as the Mac app's
    /// map picks them (`RecallTripMapView.onlineLineSet`), before flights that meet are joined.
    /// - Parameters:
    ///   - stored: the map's stored layers in its days (not the location samples).
    ///   - rail: the train rides the map draws by the ride: the hops inside one are not drawn here.
    ///   - previewing: requests whose mode the owner is trying out; always shown.
    ///   - replacingPreview: the previews that replace a guess wherever they run (none on the whole-trip map).
    ///   - inScope: whether a line is in the map's days (`isVisible(in:through: nil)`).
    ///   - reached: whether a line is reached under the day map's time cursor (`isVisible(in:through:)`).
    ///   - chosenFlight: whether the owner chose 비행기 for the move a line draws.
    public static func shown(_ all: [RecallLocalLine], stored: [RecallMapLayer], rail: [DateInterval], previewing: Set<String>,
                             replacingPreview: Set<String>, inScope: (RecallLocalLine) -> Bool, reached: (RecallLocalLine) -> Bool,
                             chosenFlight: (RecallLocalLine) -> Bool) -> (lines: [RecallLocalLine], replaced: Set<String>) {
        func overlaps(_ line: RecallLocalLine, _ start: Date, _ end: Date) -> Bool { start < line.end && end > line.start }
        // A mode the owner is trying out is always shown; it replaces the other guesses for that hop.
        // A flight the app guessed for one move is left to the links, which draw the whole flight.
        let shown = all.filter { line in
            inScope(line) && (previewing.contains(line.requestID) || !rail.contains { overlaps(line, $0.start, $0.end) })
                && !leftToLinks(line, chosen: chosenFlight(line))
        }
        // A stored route already covers that time; drawing the line too would double it. A boat on the
        // water or a 기타 move takes the place of a saved road guess where it runs over all of it.
        let replacing = shown.filter { line in
            drawnHere(line) && (previewing.contains(line.requestID)
                || !stored.contains { !mayReplace($0) && overlaps(line, $0.start, $0.end) })
        }
        let replaced = replacedGuesses(stored, by: replacing, previewing: replacingPreview)
        let kept = stored.filter { !replaced.contains($0.id) }
        let lines = shown.filter { line in
            reached(line) && (previewing.contains(line.requestID) ||
                !(drawnHere(line) ? kept : stored).contains { overlaps(line, $0.start, $0.end) })
        }
        return (lines, replaced)
    }
}
