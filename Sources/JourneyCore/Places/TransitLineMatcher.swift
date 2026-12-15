import Foundation

/// The line a train ride took, named from the offline place store: which line (or lines sharing the
/// track), where it was boarded and where left, and, with one change, the second line. Computed when a
/// trip is recalculated and kept with the ride, so showing it never needs the store.
public struct TransitLineLabel: Codable, Hashable, Sendable {
    public struct Leg: Codable, Hashable, Sendable {
        /// The route relations behind the name: the direction or service variants that fit, and a
        /// second line sharing the same track.
        public var relationIDs: [Int64]
        public var mode: OfflineTransitMode
        /// The line's name ("Metro Line 2", "1·4호선"); nil when different lines fit the ride about
        /// equally well and only the stations are named.
        public var display: String?
        public var boardStopID: Int64
        public var boardName: String?
        public var alightStopID: Int64
        public var alightName: String?
    }
    /// One leg, or two with a change between them.
    public var legs: [Leg]
    /// The place store the name came from, and the rules that chose it.
    public var storeBuildID: String
    public var matcherVersion: Int

    /// "Metro Line 2 Ardenvale → Harrow"; with a change "2호선 Ardenvale → Harrow, 4호선 → Millbrook".
    /// Nil when nothing is named.
    public var text: String? {
        var pieces: [String] = []
        for (index, leg) in legs.enumerated() {
            let stations: String?
            if index == 0 {
                stations = leg.boardName.flatMap { board in leg.alightName.map { "\(board) → \($0)" } }
            } else {
                stations = leg.alightName.map { "→ \($0)" }
            }
            let words = [leg.display.map(Self.shownDisplay), stations].compactMap { $0 }.joined(separator: " ")
            if !words.isEmpty { pieces.append(words) }
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: ", ")
    }
    /// A saved name that starts with the app's mode word ("버스 7"), with that word in the reader's language.
    static func shownDisplay(_ display: String) -> String {
        for word in ["지하철", "철도", "경전철", "노면전차", "모노레일", "버스", "트롤리버스", "페리"] where display.hasPrefix(word + " ") {
            return String(localized: String.LocalizationValue(word)) + display.dropFirst(word.count)
        }
        return display
    }
}

/// Matches a train ride (the photos or fixes before and after it, and its time) to the rail, subway,
/// tram, light-rail or monorail lines of the offline place store: a line with a stop near each end, in
/// the order it runs, whose track between the two stops fits the time and the fixes taken on the way.
/// At most one change. Lines that are variants of one service are one answer; two lines sharing the
/// track are named together; two different lines that fit about equally leave only the stations named,
/// or nothing when they disagree on those too. The same rules for every region; nothing here knows a
/// particular city, line or operator.
public enum TransitLineMatcher {
    public static let version = 1

    public struct Ride: Sendable {
        /// The last position before the move and the first after it.
        public var start: GeoCoordinate, end: GeoCoordinate
        public var departure: Date, arrival: Date
        /// How far from each end a stop may be: at least 400 m, more when the photos' positions are less
        /// exact, never over 1 km (further than that every station of a city would do).
        public var radius: Double
        /// Positions recorded during the move; none is fine (tunnels have none).
        public var fixes: [GeoCoordinate]
        /// OpenStreetMap ways of the railway path the ride was matched to, when known.
        public var pathWays: Set<Int64>
        public init(start: GeoCoordinate, end: GeoCoordinate, departure: Date, arrival: Date, radius: Double = 400,
                    fixes: [GeoCoordinate] = [], pathWays: Set<Int64> = []) {
            self.start = start; self.end = end; self.departure = departure; self.arrival = arrival
            self.radius = min(1_000, max(400, radius)); self.fixes = fixes; self.pathWays = pathWays
        }
        var seconds: Double { arrival.timeIntervalSince(departure) }
    }

    public struct Match: Equatable, Sendable {
        public var label: TransitLineLabel
        /// The track between the boarding and the alighting stop, in travel order.
        public var geometry: [GeoCoordinate]
    }

    enum Outcome: Equatable { case matched(Match), ambiguous, unmatched }

    static let walkingSpeed = 1.3
    static let changePenalty = 420.0, changeWalkTime = 120.0
    static let fixTolerance = 150.0, sameStationMetres = 150.0

    /// Speeds a ride of the mode may average between its two stops, in metres a second. A ride faster
    /// than this is not that line; a slower one only costs (the photos bracket waiting on the platform).
    static func band(_ mode: OfflineTransitMode) -> ClosedRange<Double> {
        switch mode {
        case .subway: 5...25
        case .tram, .lightRail: 3...15
        case .train: 8...70
        case .monorail: 4...20
        default: 1...40
        }
    }
    /// A usual running speed, so that a line going the long way round costs more than one going direct.
    static func cruise(_ mode: OfflineTransitMode) -> Double {
        switch mode {
        case .subway: 10
        case .train: 20
        case .tram: 6
        case .lightRail, .monorail: 8
        default: 8
        }
    }
    static func modeWord(_ mode: OfflineTransitMode) -> String {
        switch mode {
        case .subway: "지하철"
        case .train: "철도"
        case .lightRail: "경전철"
        case .tram: "노면전차"
        case .monorail: "모노레일"
        case .bus: "버스"
        case .trolleybus: "트롤리버스"
        case .ferry: "페리"
        }
    }

    // MARK: Names

    /// Marks between a line's two ends in its name ("A => B", "A <> B"); after a ":" also "A - B".
    static let arrows = ["<=>", "=>", "<>", "->", "→", "↔"], dashes = [" - ", " – "]

    /// The line's name in the first of `languages` it has, its route master's first, without the ends
    /// that follow a ":" ("Line 7: A => D" → "Line 7"). A name that is only its two ends ("A => D")
    /// gives way to the mode and the ref, or to no name; with no name at all the mode and the ref are the name.
    static func display(_ line: OfflineLine, languages: [String]) -> String? {
        let ends = [line.from, line.to].compactMap { $0 }.filter { !$0.isEmpty }
        let byRef = line.ref.flatMap { $0.isEmpty ? nil : "\(modeWord(line.mode)) \($0)" }
        for names in [line.masterNames, line.names] {
            guard let name = names.preferred(languages)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            if let colon = name.range(of: ":") {
                let after = name[colon.upperBound...]
                let before = name[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
                if !before.isEmpty, ends.contains(where: { after.contains($0) }) || (arrows + dashes).contains(where: { after.contains($0) }) { return before }
                return name
            }
            // Only the two ends: the ref names the line, else the next name, else nothing.
            if arrows.contains(where: { name.contains($0) }) { if let byRef { return byRef } else { continue } }
            return name
        }
        return byRef
    }

    /// Two names that differ only in their refs ("1호선", "4호선") as one ("1·4호선"); else both.
    static func joined(_ a: (display: String, ref: String?), _ b: (display: String, ref: String?)) -> String {
        if let x = a.ref, let y = b.ref, !x.isEmpty, !y.isEmpty, let ra = a.display.range(of: x), let rb = b.display.range(of: y),
           a.display[..<ra.lowerBound] == b.display[..<rb.lowerBound], a.display[ra.upperBound...] == b.display[rb.upperBound...] {
            return String(a.display[..<ra.lowerBound]) + "\(x)·\(y)" + String(a.display[ra.upperBound...])
        }
        return "\(a.display)/\(b.display)"
    }

    static func stationName(_ stop: OfflineStop, stations: [Int64: OfflineStop], languages: [String]) -> String? {
        stop.station.flatMap { stations[$0]?.names.preferred(languages) } ?? stop.names.preferred(languages)
    }

    // MARK: Matching

    struct Leg {
        let line: OfflineLine
        let board: OfflineLineStop, alight: OfflineLineStop
        let slice: [E7Point]
        /// Along the track from the boarding to the alighting stop.
        let metres: Double
    }
    struct Option {
        let legs: [Leg]
        let cost: Double
        let walk: Double
        var transfers: Int { legs.count - 1 }
        var minRelation: Int64 { legs.map(\.line.id).min() ?? 0 }
        var slice: [E7Point] { legs.flatMap(\.slice) }
        static func before(_ a: Option, _ b: Option) -> Bool {
            if a.cost != b.cost { return a.cost < b.cost }
            if a.transfers != b.transfers { return a.transfers < b.transfers }
            if a.walk != b.walk { return a.walk < b.walk }
            return a.minRelation < b.minRelation
        }
    }

    /// Variants of one service (direction, express or local) share a route master, or a ref and network.
    static func group(_ line: OfflineLine) -> String {
        if let master = line.master { return "m\(master)" }
        if let ref = line.ref, !ref.isEmpty { return "r\(line.mode.rawValue)|\(ref)|\(line.network ?? "")" }
        return "l\(line.id)"
    }

    /// The stops a ride can board or leave at: `stop*` members, or `platform*` ones on a line without any,
    /// with a place along the track.
    static func usable(_ line: OfflineLine) -> [OfflineLineStop] {
        let placed = line.stops.filter { $0.along != nil && $0.part != nil }
        let stops = placed.filter { !$0.isPlatform }
        return stops.isEmpty ? placed : stops
    }

    static func point(_ coordinate: GeoCoordinate) -> E7Point { E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude) }

    /// The rides on `line` from `board` to `alight`, when the line runs that way between them: along the
    /// track, and on a ring also round past the point where its track starts and ends (both ways when the
    /// line runs either way).
    static func legs(_ line: OfflineLine, _ board: OfflineLineStop, _ alight: OfflineLineStop, reverse: Bool) -> [Leg] {
        guard let geometry = line.geometry, let from = board.along, let to = alight.along, let part = board.part, board.part == alight.part,
              board.stop.id != alight.stop.id, from != to else { return [] }
        var found: [Leg] = []
        func add(_ pieces: [[E7Point]], metres: Double) {
            let slice = pieces.flatMap { $0 }
            if slice.count >= 2 { found.append(Leg(line: line, board: board, alight: alight, slice: slice, metres: metres)) }
        }
        if alight.seq > board.seq && to > from { add(OfflinePlaceGeometry.slice(geometry, from: from, to: to), metres: to - from) }
        if reverse && alight.seq < board.seq && to < from { add(OfflinePlaceGeometry.slice(geometry, from: from, to: to), metres: from - to) }
        if let (start, end) = ringSpan(geometry, part: part) {
            // A stop list that comes back to its first stop runs round and round: any stop is ahead.
            let circular = line.stops.count > 2 && line.stops.first?.stop.id == line.stops.last?.stop.id
            let ahead = alight.seq > board.seq || circular
            let behind = reverse && (alight.seq < board.seq || circular)
            if ahead && to < from {
                add(OfflinePlaceGeometry.slice(geometry, from: from, to: end) + OfflinePlaceGeometry.slice(geometry, from: start, to: to),
                    metres: end - from + to - start)
            }
            if behind && to > from {
                add(OfflinePlaceGeometry.slice(geometry, from: from, to: start) + OfflinePlaceGeometry.slice(geometry, from: end, to: to),
                    metres: from - start + end - to)
            }
        }
        return found
    }

    /// Where a closed part of a line's track starts and ends, measured along the whole track as
    /// `OfflinePlaceGeometry.project` measures it; nil when the part is not a ring.
    static func ringSpan(_ parts: [[E7Point]], part: Int) -> (start: Double, end: Double)? {
        guard parts.indices.contains(part), parts[part].count >= 4, parts[part].first == parts[part].last else { return nil }
        let start = parts[..<part].filter { $0.count >= 2 }.reduce(0) { $0 + OfflinePlaceGeometry.length($1) }
        return (start, start + OfflinePlaceGeometry.length(parts[part]))
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    /// What taking `legs` would cost the traveller in seconds, or nil when they cannot have been the ride.
    static func option(_ legs: [Leg], ride: Ride, fixes: [E7Point], lineWays: [Int64: Set<Int64>]) -> Option? {
        guard let first = legs.first, let last = legs.last else { return nil }
        let start = point(ride.start), end = point(ride.end)
        var walked = OfflinePlaceGeometry.metres(start, first.board.stop.point) + OfflinePlaceGeometry.metres(end, last.alight.stop.point)
        for (a, b) in zip(legs, legs.dropFirst()) { walked += OfflinePlaceGeometry.metres(a.alight.stop.point, b.board.stop.point) }
        let walkSeconds = walked / walkingSpeed
        let riding = ride.seconds - walkSeconds - Double(legs.count - 1) * changeWalkTime
        guard riding > 0 else { return nil }
        let metres = legs.reduce(0) { $0 + $1.metres }
        let speed = metres / riding
        let upper = legs.map { band($0.line.mode).upperBound }.max() ?? 0
        let lower = legs.map { band($0.line.mode).lowerBound }.min() ?? 0
        guard speed <= upper else { return nil }
        let slow = speed < lower ? min(1_800, (lower / max(speed, 0.1) - 1) * 300) : 0
        var fit = 0.0
        if !fixes.isEmpty {
            let parts = legs.map(\.slice)
            let distances = fixes.map { OfflinePlaceGeometry.project($0, onto: parts)?.distance ?? .infinity }
            let middle = median(distances)
            guard middle <= fixTolerance else { return nil }
            fit = middle * 2
        }
        var overlap = 0.0
        if !ride.pathWays.isEmpty {
            let shared = legs.reduce(into: Set<Int64>()) { $0.formUnion(lineWays[$1.line.id] ?? []) }
            overlap = 300 * Double(shared.count) / Double(ride.pathWays.count)
        }
        let running = legs.reduce(0) { $0 + $1.metres / cruise($1.line.mode) }
        let cost = walkSeconds + running + Double(legs.count - 1) * changePenalty + slow + fit - overlap
        return Option(legs: legs, cost: cost, walk: walked)
    }

    /// The share of `a`'s track that runs within 30 m of `b`'s.
    static func sharedShare(_ a: [E7Point], _ b: [E7Point]) -> Double {
        let length = OfflinePlaceGeometry.length(a)
        guard length > 0, b.count >= 2 else { return 0 }
        let samples = max(2, min(200, Int(length / 50)))
        var near = 0, walked = 0.0, index = 1
        for sample in 0..<samples {
            let target = length * Double(sample) / Double(samples - 1)
            while index < a.count - 1, walked + OfflinePlaceGeometry.metres(a[index - 1], a[index]) < target {
                walked += OfflinePlaceGeometry.metres(a[index - 1], a[index]); index += 1
            }
            let segment = OfflinePlaceGeometry.metres(a[index - 1], a[index])
            let t = segment > 0 ? max(0, min(1, (target - walked) / segment)) : 0
            let p = E7Point(latitude: a[index - 1].latitude + (a[index].latitude - a[index - 1].latitude) * t,
                            longitude: a[index - 1].longitude + OfflinePlaceGeometry.wrapped(a[index].longitude - a[index - 1].longitude) * t)
            if let distance = OfflinePlaceGeometry.project(p, onto: [b])?.distance, distance <= 30 { near += 1 }
        }
        return Double(near) / Double(samples)
    }

    /// The best ride on `lines` (each with its stops and track) between the ride's two ends, named.
    /// `stations` holds the stop areas the lines' stops belong to; `lineWays` the ways of the ride's
    /// railway path each line runs on. Changes are tried only when `transfers` is set, on up to `width` threads.
    static func outcome(_ ride: Ride, lines: [OfflineLine], stations: [Int64: OfflineStop], lineWays: [Int64: Set<Int64>],
                        storeBuildID: String, languages: [String] = ["ko", "en"], transfers: Bool = true, width: Int = 1) -> Outcome {
        guard ride.seconds > 0 else { return .unmatched }
        let start = point(ride.start), end = point(ride.end)
        let rail = lines.filter { TransitModeSet.rail.contains($0.mode.set) && $0.geometry != nil }
        // A service with one route relation may be ridden either way; one with a relation per direction only as each runs.
        let members = Dictionary(grouping: rail, by: group(_:))
        func reverse(_ line: OfflineLine) -> Bool { members[group(line)]?.count == 1 }
        let fixes: [E7Point] = {
            guard ride.fixes.count > 25 else { return ride.fixes.map(point) }
            return (0..<25).map { point(ride.fixes[$0 * (ride.fixes.count - 1) / 24]) }
        }()
        func near(_ stops: [OfflineLineStop], _ target: E7Point) -> [OfflineLineStop] {
            stops.filter { OfflinePlaceGeometry.metres($0.stop.point, target) <= ride.radius }
        }
        var options: [Option] = []
        for line in rail {
            let stops = usable(line)
            for board in near(stops, start) {
                for alight in near(stops, end) {
                    for leg in legs(line, board, alight, reverse: reverse(line)) {
                        if let option = option([leg], ride: ride, fixes: fixes, lineWays: lineWays) { options.append(option) }
                    }
                }
            }
        }
        if options.isEmpty, transfers {
            options = changes(ride, rail, start: start, end: end, reverse: reverse, near: near, width: width) { legs in
                option(legs, ride: ride, fixes: fixes, lineWays: lineWays)
            }
        }
        guard !options.isEmpty else { return .unmatched }
        // The best option of each service, best first.
        var best: [String: Option] = [:]
        for option in options {
            let key = option.legs.map { group($0.line) }.joined(separator: ">")
            if best[key].map({ Option.before(option, $0) }) ?? true { best[key] = option }
        }
        // Services that tie keep the order of their keys, not of the dictionary, which differs from one
        // run to the next.
        let ranked = best.sorted { a, b in
            Option.before(a.value, b.value) || (!Option.before(b.value, a.value) && a.key < b.key)
        }.map(\.value)
        let top = ranked[0]
        func refKey(_ option: Option) -> String {
            // A tram 2 and a subway 2 at the same stops are two lines.
            option.legs.map { leg in
                leg.line.ref.map { "\(leg.line.mode.rawValue)|\($0)|\(leg.line.network ?? "")" } ?? display(leg.line, languages: languages) ?? group(leg.line)
            }.joined(separator: ">")
        }
        func ends(_ option: Option) -> [Int64?] {
            [option.legs.first.map { $0.board.stop.station ?? $0.board.stop.id }, option.legs.last.map { $0.alight.stop.station ?? $0.alight.stop.id }]
        }
        func names(_ option: Option) -> [String?] {
            [option.legs.first.flatMap { stationName($0.board.stop, stations: stations, languages: languages) },
             option.legs.last.flatMap { stationName($0.alight.stop, stations: stations, languages: languages) }]
        }
        // Other lines on the same track between the same stations (two lines sharing their tracks).
        let sharing = top.legs.count == 1 ? ranked.dropFirst().filter { other in
            other.legs.count == 1 && refKey(other) != refKey(top)
                && min(sharedShare(top.slice, other.slice), sharedShare(other.slice, top.slice)) >= 0.9
        } : []
        let refs = Set([refKey(top)] + sharing.map(refKey))
        var named = true
        if refs.count > 2 { named = false }
        else if refs.count == 1, let rival = ranked.dropFirst().first(where: { refKey($0) != refKey(top) }),
                rival.cost - top.cost <= max(0.1 * abs(top.cost), 60) {
            // Two different lines fit about equally: name the stations when both say the same ones.
            guard ends(rival) == ends(top) || names(rival) == names(top) else { return .ambiguous }
            named = false
        }
        var legs: [TransitLineLabel.Leg] = []
        for (index, leg) in top.legs.enumerated() {
            var name = named ? display(leg.line, languages: languages) : nil
            var relations = [leg.line.id]
            if named, index == 0, let other = sharing.first, let mine = name, let theirs = display(other.legs[0].line, languages: languages) {
                name = joined((mine, leg.line.ref), (theirs, other.legs[0].line.ref))
                relations.append(other.legs[0].line.id)
            }
            // The service's other variants that fit, too.
            relations += options.filter { $0.legs.count == top.legs.count && group($0.legs[index].line) == group(leg.line) }.map { $0.legs[index].line.id }
            legs.append(.init(relationIDs: Array(Set(relations)).sorted(), mode: leg.line.mode, display: name,
                boardStopID: leg.board.stop.id, boardName: stationName(leg.board.stop, stations: stations, languages: languages),
                alightStopID: leg.alight.stop.id, alightName: stationName(leg.alight.stop, stations: stations, languages: languages)))
        }
        let geometry = top.slice.compactMap(\.coordinate)
        guard geometry.count >= 2 else { return .unmatched }
        return .matched(Match(label: TransitLineLabel(legs: legs, storeBuildID: storeBuildID, matcherVersion: version), geometry: geometry))
    }

    /// Rides with one change: a line from a stop near the start and another to a stop near the end, meeting
    /// at one station (the same stop area, or stops of one name within 150 m). With `width` over 1 the
    /// boarding lines are taken in runs side by side, and the options joined in the runs' order: the
    /// order the plain loop gives.
    static func changes(_ ride: Ride, _ lines: [OfflineLine], start: E7Point, end: E7Point, reverse: (OfflineLine) -> Bool,
                        near: ([OfflineLineStop], E7Point) -> [OfflineLineStop], width: Int = 1,
                        option: ([Leg]) -> Option?) -> [Option] {
        func nearest(_ stops: [OfflineLineStop], _ target: E7Point) -> OfflineLineStop? {
            near(stops, target).min { OfflinePlaceGeometry.metres($0.stop.point, target) < OfflinePlaceGeometry.metres($1.stop.point, target) }
        }
        let from = lines.compactMap { line in nearest(usable(line), start).map { (line, $0) } }
        let to = lines.compactMap { line in nearest(usable(line), end).map { (line, $0) } }
        func meet(_ a: OfflineStop, _ b: OfflineStop) -> Bool {
            if let x = a.station, x == b.station { return true }
            guard let x = a.names.preferred(), x == b.names.preferred() else { return false }
            return OfflinePlaceGeometry.metres(a.point, b.point) <= sameStationMetres
        }
        func options(boarding run: ArraySlice<(OfflineLine, OfflineLineStop)>) -> [Option] {
            var options: [Option] = []
            for (first, board) in run {
                for (second, alight) in to where group(first) != group(second) {
                    let changes = usable(first)
                    for transfer in usable(second) {
                        for leg2 in legs(second, transfer, alight, reverse: reverse(second)) {
                            for change in changes where meet(change.stop, transfer.stop) {
                                for leg1 in legs(first, board, change, reverse: reverse(first)) {
                                    if let option = option([leg1, leg2]) { options.append(option) }
                                }
                            }
                        }
                    }
                }
            }
            return options
        }
        guard width > 1, from.count >= 8 else { return options(boarding: from[...]) }
        let part = max(4, from.count / (width * 4) + 1)
        let runs = stride(from: 0, to: from.count, by: part).map { from[$0..<min(from.count, $0 + part)] }
        return ParallelWork.mapInOrder(runs, width: width) { options(boarding: $0) }.flatMap { $0 }
    }
}

// MARK: - Reading the store

extension TransitLineMatcher {
    /// The most lines read on each side for a change, nearest stop first.
    static let changeLines = 40

    /// Asks the store for the lines around the ride's two ends and matches it to them.
    /// `width`: how many threads the rides with one change are worked out on.
    static func outcome(_ ride: Ride, reader: OfflinePlaceStore.Reader, storeBuildID: String, languages: [String] = ["ko", "en"],
                        width: Int = 1) throws -> Outcome {
        let a = try reader.lineIDs(servingStopsNear: ride.start, radius: ride.radius, modes: .rail)
        guard !a.isEmpty else { return .unmatched }
        let b = try reader.lineIDs(servingStopsNear: ride.end, radius: ride.radius, modes: .rail)
        guard !b.isEmpty else { return .unmatched }
        var loaded: [Int64: OfflineLine] = [:], stations: [Int64: OfflineStop] = [:]
        func load(_ ids: [Int64]) throws -> [OfflineLine] {
            try ids.map { id in
                if let line = loaded[id] { return line }
                let line = try reader.line(id)
                loaded[id] = line
                for stop in line.stops { if let station = stop.stop.station, stations[station] == nil { stations[station] = try reader.stop(station) } }
                return line
            }
        }
        let ways = ride.pathWays.isEmpty ? [:] : try reader.lines(onWays: ride.pathWays, modes: .rail)
        let both = Set(b)
        let direct = try load(a.filter { both.contains($0) })
        let first = outcome(ride, lines: direct, stations: stations, lineWays: ways, storeBuildID: storeBuildID, languages: languages, transfers: false)
        guard first == .unmatched else { return first }
        let lines = try load(Array(a.prefix(changeLines)) + b.prefix(changeLines).filter { !a.prefix(changeLines).contains($0) })
        return outcome(ride, lines: lines, stations: stations, lineWays: ways, storeBuildID: storeBuildID, languages: languages, transfers: true,
                       width: width)
    }

    public static func match(_ ride: Ride, store: OfflinePlaceStore, languages: [String] = ["ko", "en"]) throws -> Match? {
        guard case .matched(let match) = try outcome(ride, reader: store.reader(), storeBuildID: store.buildID, languages: languages) else { return nil }
        return match
    }
}
