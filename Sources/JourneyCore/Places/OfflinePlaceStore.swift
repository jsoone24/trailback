import CSQLite
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation

/// The offline place store (`JourneyTool build-place-store`): public-transport lines with their stops,
/// stations, airports, place names and landmark footprints for the whole area it was built for.
///
/// It is read only while a trip is recalculated; what a calculation takes from it is kept in the
/// library, so viewing a trip never needs it. It is read-only, opened per batch of questions, and never
/// mapped into memory: a store on a drive unplugged mid-read gives an error, not a crash.
public struct OfflinePlaceStore: Sendable, Equatable {
    /// The store file; for a hosted pack (`init(pack:at:)`), where its files are.
    public let url: URL
    public let buildID: String
    /// The time of the OpenStreetMap data, as the planet file's header gave it.
    public let osmBase: String
    public let coverage: E7Box
    public let sizeBytes: Int64
    public let counts: [String: Int]
    /// The hosted pack that answers in place of a store file (`init(pack:at:)`); nil for a store file.
    let pack: HostedPlacePack?
    /// Whether the store holds stops and public-transport lines. A store file does; a hosted pack holds
    /// places and airports only, and a question about a stop or a line is not answered by it
    /// (`Lookup.notHeld`), which is not an answer of "none".
    public var holdsTransit: Bool { pack == nil }
    /// The languages besides Korean and English (`OfflineNames.otherLanguages`) whose names this store
    /// reads into its answers: those asked for when it was opened that it holds. Empty for a Korean or
    /// English reader, whose answers are then as they always were.
    public let nameLanguages: [String]
    /// What the names in this store's answers depend on: its build, and the other languages it reads.
    /// The same as `buildID` when it reads none.
    public var namesID: String { nameLanguages.isEmpty ? buildID : buildID + "|names:" + nameLanguages.joined(separator: ",") }

    init(url: URL, buildID: String, osmBase: String, coverage: E7Box, sizeBytes: Int64, counts: [String: Int], pack: HostedPlacePack? = nil,
         nameLanguages: [String] = []) {
        self.url = url; self.buildID = buildID; self.osmBase = osmBase; self.coverage = coverage
        self.sizeBytes = sizeBytes; self.counts = counts; self.pack = pack; self.nameLanguages = nameLanguages
    }

    public static let fileName = "journey-world-places.sqlite"
    /// The path chosen in Settings; empty for the first known store that opens.
    public static let locationKey = "recall.osm.placeStore.v1"
    /// Paths of stores the build tool made.
    public static let registryKey = "recall.osm.placeStores.v1"

    public enum Unavailable: Error, Equatable, Sendable {
        /// Not there: the drive is not connected, or the file was never built or was moved.
        case missing
        /// macOS has not allowed this app to read that drive or folder.
        case permission
        /// Not a place store, or one of a format this build cannot read.
        case notAStore
        /// A build that did not finish.
        case incomplete
        /// Reading failed part way (a drive unplugged, damaged data).
        case io
    }

    /// A question the store could not answer although it is readable.
    public enum Lookup: Error, Equatable, Sendable {
        /// A line it does not hold.
        case notFound
        /// The question needs what this store does not keep at all: stops or lines, or a place by its
        /// key alone, asked of a hosted pack. Not an answer of "none", and the store stays in use.
        case notHeld
    }

    /// Whether the area the store was built for holds a position. Outside it the store knows nothing,
    /// which is not the same as knowing there is nothing.
    public func covers(_ point: E7Point) -> Bool {
        Int64(point.lat) >= coverage.south && Int64(point.lat) <= coverage.north
            && Int64(point.lon) >= coverage.west && Int64(point.lon) <= coverage.east
    }
    public func covers(_ coordinate: GeoCoordinate) -> Bool {
        covers(E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude))
    }

    /// Opens the store and reads its description; nothing else is read. Its answers carry names in those
    /// of `languages` (`AppLanguage.placeNameLanguages`) besides Korean and English that it holds.
    public static func open(_ url: URL, languages: [String] = AppLanguage.placeNameLanguages) throws -> OfflinePlaceStore {
        let connection = try Connection(url)
        let meta = try connection.meta()
        guard meta["format"] == OfflinePlaceStoreBuilder.format else { throw Unavailable.notAStore }
        guard meta["complete"] == "1" else { throw Unavailable.incomplete }
        guard let coverage = meta["coverage"].flatMap({ E7Box(values: $0, e7: true) }) else { throw Unavailable.notAStore }
        guard let size = WindowsFileGuard.fileSize(atPath: url.path) else { throw Unavailable.missing }
        var counts: [String: Int] = [:]
        for key in ["lines", "line_stops", "line_ways", "stops", "stop_areas", "places", "landmarks", "regions", "airports"]
            + OfflineTransitMode.allCases.map({ "lines_\($0)" }) {
            if let value = meta[key].flatMap(Int.init) { counts[key] = value }
        }
        let held = Set((meta[OfflinePlaceStoreBuilder.nameLanguagesKey] ?? "").split(separator: ",").map(String.init))
        var wanted: [String] = []
        for language in languages where held.contains(language) && !wanted.contains(language) { wanted.append(language) }
        return OfflinePlaceStore(url: url, buildID: meta["build_id"] ?? "", osmBase: meta["osm_base"] ?? "", coverage: coverage,
            sizeBytes: size, counts: counts, nameLanguages: wanted)
    }

    /// One connection for a batch of questions; for a hosted pack, one reader of its blocks.
    public func reader() throws -> Reader {
        if let pack { return Reader(HostedPlacePack.Rows(pack)) }
        let connection = try Connection(url)
        connection.nameLanguages = nameLanguages
        return Reader(connection)
    }

    public func stops(near point: GeoCoordinate, radius: Double, modes: TransitModeSet) throws -> [OfflineStop] {
        try reader().stops(near: point, radius: radius, modes: modes)
    }
    public func lines(servingStopsNear a: GeoCoordinate, _ b: GeoCoordinate, radius: Double, modes: TransitModeSet) throws -> [OfflineLine] {
        try reader().lines(servingStopsNear: a, b, radius: radius, modes: modes)
    }
    public func lines(onWays ways: Set<Int64>, modes: TransitModeSet) throws -> [Int64: Set<Int64>] {
        try reader().lines(onWays: ways, modes: modes)
    }
    public func line(_ id: Int64) throws -> OfflineLine { try reader().line(id) }
    public func airports(in box: E7Box) throws -> [OfflineAirport] { try reader().airports(in: box) }
    public func placeName(at point: GeoCoordinate, languages: [String] = ["ko", "en"]) throws -> OfflinePlaceName? {
        try reader().placeName(at: point, languages: languages)
    }
    public func landmarks(in box: E7Box, minRank: Int, squares: Bool = false) throws -> [LandmarkFootprint] {
        try reader().landmarks(in: box, minRank: minRank, squares: squares)
    }
    public func places(named query: String, near point: GeoCoordinate, radius: Double, limit: Int = 8) throws -> [OfflinePlaceMatch] {
        try reader().places(named: query, near: point, radius: radius, limit: limit)
    }

    // MARK: Questions

    public final class Reader {
        /// Where place and airport rows come from: the store file's own tables, or a hosted pack's cell
        /// blocks. The place questions below are written once, over either.
        let rows: any OfflinePlaceRowSource
        /// The store file's connection, which stops and lines are read through.
        private let file: Connection?
        /// The store file's connection; a reader of a hosted pack has none, and a question that needs
        /// it is not answered (`Lookup.notHeld`).
        var connection: Connection {
            get throws {
                guard let file else { throw Lookup.notHeld }
                return file
            }
        }
        /// Whether stops and public-transport lines can be asked of this reader.
        public var holdsTransit: Bool { file != nil }
        init(_ connection: Connection) { rows = connection; file = connection }
        /// A reader of rows that are not the store file's: places and airports only.
        init(_ rows: any OfflinePlaceRowSource) { self.rows = rows; file = nil }
        /// The administrative outlines read at the spots named so far, by key: the spots of a trip lie in
        /// the same few counties and states, whose outlines are the largest.
        private var outlineParts: [Int64: [E7Part]] = [:]
        private func parts(of row: OfflinePlaceRow) throws -> [E7Part]? {
            if let parts = outlineParts[row.key] { return parts }
            guard let stored = row.footprint else { return nil }
            if outlineParts.count >= 512 { outlineParts.removeAll() }
            let parts = try OfflinePlaceGeometry.decode(stored)
            outlineParts[row.key] = parts
            return parts
        }

        /// The footprints decoded at the spots named so far, by key, each with the bytes it was decoded from: the spots of a trip lie among
        /// the same few hundred places, and a footprint is a compressed outline that costs more to unpack than the row to read.
        private var decodedFootprints: [Int64: (bytes: [UInt8], parts: [E7Part])] = [:]
        /// `row.landmark()`, with the footprint taken from an earlier spot's unpacking when the stored bytes are the same.
        private func landmarkOf(_ row: OfflinePlaceRow) throws -> LandmarkFootprint? {
            guard let placeClass = OfflinePlaceClass(rawValue: row.placeClass) else { return nil }
            var parts: [E7Part]?
            if let stored = row.footprint {
                if let held = decodedFootprints[row.key], held.bytes == stored { parts = held.parts }
                else {
                    let decoded = try OfflinePlaceGeometry.decode(stored)
                    if decodedFootprints.count >= 2_048 { decodedFootprints.removeAll() }
                    decodedFootprints[row.key] = (stored, decoded)
                    parts = decoded
                }
            }
            return LandmarkFootprint(key: row.key, placeClass: placeClass, rank: row.rank, point: row.point, areaSquareMetres: row.areaSquareMetres,
                population: row.population, wikidata: row.wikidata, names: row.names, isRegion: row.flags & OfflinePlaceStoreBuilder.regionFlag != 0,
                footprint: parts)
        }

        /// Stops within `radius` metres serving any of `modes`, nearest first.
        public func stops(near point: GeoCoordinate, radius: Double, modes: TransitModeSet) throws -> [OfflineStop] {
            let centre = E7Point(latitude: point.latitude, longitude: point.longitude)
            let box = OfflinePlaceGeometry.box(around: centre, metres: radius)
            var found: [(Double, OfflineStop)] = []
            try connection.rows("SELECT s.id, s.kind, s.modes, s.station, s.lat, s.lon, s.name, s.name_ko, s.name_en FROM stop_box b JOIN stop s ON s.id = b.id WHERE b.min_lon <= ?1 AND b.max_lon >= ?2 AND b.min_lat <= ?3 AND b.max_lat >= ?4",
                                [box.east, box.west, box.north, box.south]) { row in
                let stop = Self.stop(row, 0)
                guard modes.isEmpty || !stop.modes.intersection(modes).isEmpty else { return }
                let distance = OfflinePlaceGeometry.metres(centre, stop.point)
                if distance <= radius { found.append((distance, stop)) }
            }
            return found.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.id < $1.1.id }.map(\.1)
        }

        static func stop(_ row: Connection.Row, _ first: Int32) -> OfflineStop {
            OfflineStop(id: row.int(first), kind: OfflineStopKind(rawValue: Int(row.int(first + 1))) ?? .member,
                        modes: TransitModeSet(rawValue: Int(row.int(first + 2))), station: row.optionalInt(first + 3),
                        point: E7Point(lat: Int32(row.int(first + 4)), lon: Int32(row.int(first + 5))),
                        names: OfflineNames(name: row.text(first + 6), ko: row.text(first + 7), en: row.text(first + 8)))
        }

        /// Lines of `modes` with a stop within `radius` of each point, by id.
        public func lines(servingStopsNear a: GeoCoordinate, _ b: GeoCoordinate, radius: Double, modes: TransitModeSet) throws -> [OfflineLine] {
            func serving(_ point: GeoCoordinate) throws -> Set<Int64> {
                var lines = Set<Int64>()
                for stop in try stops(near: point, radius: radius, modes: modes) where stop.kind != .stopArea {
                    try connection.rows("SELECT line FROM line_stop WHERE stop = ?1", [stop.id]) { lines.insert($0.int(0)) }
                }
                return lines
            }
            let both = try serving(a).intersection(serving(b))
            return try both.sorted().map(line).filter { modes.isEmpty || modes.contains($0.mode.set) }
        }

        /// Lines of `modes` with a stop within `radius` of the point, those of the nearest stop first.
        public func lineIDs(servingStopsNear point: GeoCoordinate, radius: Double, modes: TransitModeSet) throws -> [Int64] {
            var lines: [Int64] = [], seen = Set<Int64>()
            for stop in try stops(near: point, radius: radius, modes: modes) where stop.kind != .stopArea {
                var here: [Int64] = []
                try connection.rows("SELECT ls.line, l.mode FROM line_stop ls JOIN line l ON l.id = ls.line WHERE ls.stop = ?1", [stop.id]) { row in
                    guard let mode = OfflineTransitMode(rawValue: Int(row.int(1))), modes.isEmpty || modes.contains(mode.set) else { return }
                    here.append(row.int(0))
                }
                for line in here.sorted() where seen.insert(line).inserted { lines.append(line) }
            }
            return lines
        }

        /// One stop row (a stop area included) by its id; nil when there is none.
        public func stop(_ id: Int64) throws -> OfflineStop? {
            var found: OfflineStop?
            try connection.rows("SELECT id, kind, modes, station, lat, lon, name, name_ko, name_en FROM stop WHERE id = ?1", [id]) { found = Self.stop($0, 0) }
            return found
        }

        /// For each line of `modes` that runs on any of the ways, the ways it shares.
        public func lines(onWays ways: Set<Int64>, modes: TransitModeSet) throws -> [Int64: Set<Int64>] {
            var shared: [Int64: Set<Int64>] = [:]
            for way in ways.sorted() {
                try connection.rows("SELECT w.line, l.mode FROM line_way w JOIN line l ON l.id = w.line WHERE w.way = ?1", [way]) { row in
                    guard let mode = OfflineTransitMode(rawValue: Int(row.int(1))), modes.isEmpty || modes.contains(mode.set) else { return }
                    shared[row.int(0), default: []].insert(way)
                }
            }
            return shared
        }

        /// One line: its names, its track (nil for bus lines) and its stops in order.
        public func line(_ id: Int64) throws -> OfflineLine {
            var result: OfflineLine?
            try connection.rows("SELECT id, mode, master, ref, name, name_ko, name_en, master_name, master_name_ko, master_name_en, from_name, to_name, colour, network, operator, length_m, geom FROM line WHERE id = ?1", [id]) { row in
                let geometry = try row.blob(16).map { try OfflinePlaceGeometry.decode($0).map(\.points) }
                result = OfflineLine(id: row.int(0), mode: OfflineTransitMode(rawValue: Int(row.int(1))) ?? .train, master: row.optionalInt(2),
                    ref: row.text(3), names: OfflineNames(name: row.text(4), ko: row.text(5), en: row.text(6)),
                    masterNames: OfflineNames(name: row.text(7), ko: row.text(8), en: row.text(9)), from: row.text(10), to: row.text(11),
                    colour: row.text(12), network: row.text(13), operator: row.text(14), lengthMetres: row.optionalInt(15).map(Int.init),
                    geometry: geometry, stops: [])
            }
            guard var line = result else { throw Lookup.notFound }
            try connection.rows("SELECT ls.seq, ls.role, ls.part, ls.at_m, s.id, s.kind, s.modes, s.station, s.lat, s.lon, s.name, s.name_ko, s.name_en FROM line_stop ls JOIN stop s ON s.id = ls.stop WHERE ls.line = ?1 ORDER BY ls.seq", [id]) { row in
                line.stops.append(OfflineLineStop(seq: Int(row.int(0)), stop: Self.stop(row, 4), isPlatform: row.int(1) == 2,
                                                  part: row.optionalInt(2).map(Int.init), along: row.optionalInt(3).map(Double.init)))
            }
            return line
        }

        public func airports(in box: E7Box) throws -> [OfflineAirport] {
            var airports: [OfflineAirport] = []
            try rows.airports(meeting: box, footprints: true) { airports.append(try $0.airport()) }
            return airports.sorted { $0.id < $1.id }
        }

        /// The names of places by key (`LandmarkFootprint.key`); a key the store does not have is left out.
        ///
        /// `points` gives, for a key, a point inside that place's box (its own point, or one inside its
        /// footprint). A store file finds every key in its own list and does not need them. A hosted pack
        /// has no such list: it finds a key at its point, among the squares, parks, gardens and landmarks
        /// of rank 15 or more (what `landmarks(in:minRank:squares:)` is asked for), and a key given
        /// without a point is not answered (`Lookup.notHeld`).
        public func names(of keys: [Int64], at points: [Int64: E7Point] = [:]) throws -> [Int64: OfflineNames] {
            try rows.names(of: Set(keys), at: points)
        }

        /// Landmarks and sights whose box meets `box`, with rank at least `minRank`, best known first;
        /// with `squares`, named squares too.
        public func landmarks(in box: E7Box, minRank: Int, squares: Bool = false) throws -> [LandmarkFootprint] {
            var found: [LandmarkFootprint] = []
            try rows.places(meeting: box, .landmarks(minRank: minRank, squares: squares), details: true) { row in
                if let place = try row.landmark() { found.append(place) }
            }
            return found.sorted { $0.rank != $1.rank ? $0.rank > $1.rank : $0.key < $1.key }
        }

        /// Places and airports within `radius` metres of `point` whose name (local, Korean or English)
        /// holds every word of `query`, ignoring case, accents and width: a name that starts with the
        /// query first, then the better known, then the nearer. Read by area, so no name index is needed.
        public func places(named query: String, near point: GeoCoordinate, radius: Double, limit: Int = 8) throws -> [OfflinePlaceMatch] {
            let tokens = OfflinePlaceMatch.folded(query).split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty, radius.isFinite, radius > 0, limit > 0 else { return [] }
            let centre = E7Point(latitude: point.latitude, longitude: point.longitude)
            let box = OfflinePlaceGeometry.box(around: centre, metres: radius)
            var found: [OfflinePlaceMatch] = []
            func consider(_ match: OfflinePlaceMatch) {
                let names = [match.names.name, match.names.ko, match.names.en].compactMap { $0 }.map(OfflinePlaceMatch.folded)
                guard names.contains(where: { name in tokens.allSatisfy(name.contains) }),
                      OfflinePlaceGeometry.metres(centre, match.point) <= radius else { return }
                found.append(match)
            }
            try rows.places(meeting: box, .all, details: false) { row in
                guard let placeClass = OfflinePlaceClass(rawValue: row.placeClass) else { return }
                consider(OfflinePlaceMatch(key: row.key, names: row.names, placeClass: placeClass, airportCode: nil, rank: row.rank, point: row.point))
            }
            for airport in try airports(in: box) {
                let code = airport.iata ?? airport.icao
                var names = airport.names
                if names.isEmpty, let code { names = OfflineNames(name: code) }
                let match = OfflinePlaceMatch(key: airport.id, names: names, placeClass: nil, airportCode: code, rank: 90, point: airport.point)
                if let code, tokens == [OfflinePlaceMatch.folded(code)] { found.append(match) } else { consider(match) }
            }
            let first = tokens.joined(separator: " ")
            return Array(found.sorted { a, b in
                let aStarts = a.startsWith(first), bStarts = b.startsWith(first)
                if aStarts != bStarts { return aStarts }
                if a.rank != b.rank { return a.rank > b.rank }
                let da = OfflinePlaceGeometry.metres(centre, a.point), db = OfflinePlaceGeometry.metres(centre, b.point)
                if da != db { return da < db }
                // A place before an airport of the same number, so the order never depends on how the rows came.
                return a.key != b.key ? a.key < b.key : a.airportCode == nil && b.airportCode != nil
            }.prefix(limit))
        }

        /// The name of the place a point is in:
        /// 1. the smallest landmark (rank 30 or more, not a region) whose footprint holds it;
        /// 2. else the smallest named square or park that holds it;
        /// 3. else the airport whose area holds it;
        /// 4. else the most specific settlement whose reach (600 m for a neighbourhood … 15 km for a city)
        ///    takes it in, the nearer relative to that reach among places of one level, leaving out a
        ///    settlement across a town's boundary from it (`acrossABoundary`). A settlement whose own
        ///    outline holds the spot is as near as can be; one whose own outline comes near it, as near as
        ///    that outline;
        /// 5. else the best known protected area, island, islet or archipelago whose outline holds it,
        ///    the smaller of two as well known, an island or islet always before an archipelago;
        /// 6. else the smallest administrative area (admin level 3 or more) whose outline holds it;
        /// 7. else nil.
        /// Steps 5–6 come after every settlement, so a spot a settlement names keeps that name.
        /// `settlement` is the city or town around it, for a day's title, an airport's or a park's included:
        /// only another town's outline takes a town out of it, never a park, an airport or a county.
        /// What a spot's name can be taken from at the spot itself: a square, park or garden of any rank,
        /// a landmark from rank 30. And how far around the spot its settlements are looked for, in metres.
        /// Whoever fetches a hosted pack's rows for a name fetches by these (`PlaceStoreSource.nameAsks`).
        static let spotKinds = OfflinePlaceKinds(squares: 0, open: 0, landmarks: 30)
        /// The outlines that name a spot no settlement reaches (steps 5 and 6), read at the spot itself.
        static let areaKinds = OfflinePlaceKinds(islands: true, areas: true)
        static let islandClasses: Set<OfflinePlaceClass> = [.island, .islet]
        static let settlementReach = 15_000.0
        /// The administrative outlines read at a spot, `boundarySlack` around it, to tell which of its
        /// settlements are across a boundary from it.
        static let outlineKinds = OfflinePlaceKinds(areas: true)
        /// How far outside an outline a point may lie and still count as in it: outlines are kept simplified.
        static let boundarySlack = 300.0
        /// How far around a spot the city whose outline holds it is looked for, when no settlement within
        /// `settlementReach` owns that outline: a large city's point can lie farther out than that from a
        /// spot inside it.
        static let ownerReach = 40_000.0
        static let ownerKinds = OfflinePlaceKinds(cities: true)

        public func placeName(at coordinate: GeoCoordinate, languages: [String] = ["ko", "en"]) throws -> OfflinePlaceName? {
            let point = E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude)
            var landmark: LandmarkFootprint?, open: LandmarkFootprint?
            let here = E7Box(south: Int64(point.lat), west: Int64(point.lon), north: Int64(point.lat), east: Int64(point.lon))
            try rows.places(meeting: here, Self.spotKinds, details: true) { row in
                guard let place = try landmarkOf(row), let footprint = place.footprint, OfflinePlaceGeometry.contains(footprint, point) else { return }
                func smaller(_ current: LandmarkFootprint?) -> Bool {
                    guard let current else { return true }
                    return place.areaSquareMetres != current.areaSquareMetres ? place.areaSquareMetres < current.areaSquareMetres : place.key < current.key
                }
                // A historic area over 1 km² (a former township, a conservation district) is a region, not a place.
                let historicArea = place.placeClass == .historic && place.areaSquareMetres > 1_000_000
                if place.placeClass.isLandmark, !place.isRegion, !historicArea, place.rank >= 30, smaller(landmark) { landmark = place }
                if [.square, .park, .garden].contains(place.placeClass), smaller(open) { open = place }
            }
            var airport: (area: Int, id: Int64, names: OfflineNames)?
            try rows.airports(meeting: here, footprints: true) { row in
                guard !row.names.isEmpty, let stored = row.footprint else { return }
                guard OfflinePlaceGeometry.contains(try OfflinePlaceGeometry.decode(stored), point) else { return }
                if airport == nil || row.areaSquareMetres < airport!.area || (row.areaSquareMetres == airport!.area && row.id < airport!.id) {
                    airport = (row.areaSquareMetres, row.id, row.names)
                }
            }
            let box = OfflinePlaceGeometry.box(around: point, metres: Self.settlementReach)
            var settlements: [LandmarkFootprint] = []
            try rows.places(meeting: box, .settlements, details: true) { row in
                if let place = try landmarkOf(row) { settlements.append(place) }
            }
            var outlines: [OfflinePlaceRow] = []
            try rows.places(meeting: OfflinePlaceGeometry.box(around: point, metres: Self.boundarySlack), Self.outlineKinds, details: true) { row in
                if row.placeClass == OfflinePlaceClass.adminArea.rawValue, row.footprint != nil { outlines.append(row) }
            }
            typealias Chosen = (best: (level: Int, score: Double, place: LandmarkFootprint)?, town: (score: Double, place: LandmarkFootprint)?)
            func choose(_ far: [LandmarkFootprint]) throws -> Chosen {
                var chosen: Chosen = (nil, nil)
                let (across, ownDistance) = try acrossABoundary(point, settlements: settlements + far, outlines: outlines)
                for place in settlements + far.filter({ ownDistance[$0.key] != nil }) {
                    guard let radius = place.placeClass.settlementRadius, let level = place.placeClass.settlementLevel else { continue }
                    var distance = place.footprint.map { OfflinePlaceGeometry.distance(from: point, to: $0) } ?? OfflinePlaceGeometry.metres(point, place.point)
                    if let own = ownDistance[place.key] { distance = min(distance, own) }
                    guard distance <= radius, !across.contains(place.key) else { continue }
                    let score = 1 / (1 + distance / radius)
                    if chosen.best == nil || level < chosen.best!.level
                        || (level == chosen.best!.level && (score > chosen.best!.score || (score == chosen.best!.score && place.key < chosen.best!.place.key))) {
                        chosen.best = (level, score, place)
                    }
                    // Of two towns as near for their reach, the one with the lower key: never the one read last.
                    if place.placeClass == .city || place.placeClass == .town,
                       chosen.town == nil || score > chosen.town!.score || (score == chosen.town!.score && place.key < chosen.town!.place.key) {
                        chosen.town = (score, place)
                    }
                }
                return chosen
            }
            var (best, town) = try choose([])
            // An outline at the spot (within the slack) that no settlement in reach owns may be a city's whose
            // point lies farther out than its reach. Where one leaves out the place or the town chosen, or no
            // town was chosen, the cities within `ownerReach` that own one are added. An outline around both
            // (a county, a state) is left alone, so the farther cities are read only where they may tell.
            let named = [best?.place, town?.place].compactMap { $0 }
            let unowned = outlines.filter { row in !settlements.contains { Self.owns(row, $0) } }
            if try unowned.contains(where: { row in
                guard let parts = try parts(of: row) else { return false }
                return OfflinePlaceGeometry.distance(from: point, to: parts) <= Self.boundarySlack
                    && (town == nil || named.contains { OfflinePlaceGeometry.distance(from: $0.point, to: parts) > Self.boundarySlack })
            }) {
                var far: [LandmarkFootprint] = []
                let near = Set(settlements.map(\.key))
                try rows.places(meeting: OfflinePlaceGeometry.box(around: point, metres: Self.ownerReach), Self.ownerKinds, details: true) { row in
                    guard !near.contains(row.key), let place = try landmarkOf(row), unowned.contains(where: { Self.owns($0, place) }) else { return }
                    far.append(place)
                }
                if !far.isEmpty { (best, town) = try choose(far) }
            }
            if let chosen = landmark ?? open, let name = chosen.names.preferred(languages) {
                return OfflinePlaceName(name: name, settlement: town?.place.names.preferred(languages), names: chosen.names,
                                        settlementNames: town?.place.names, key: chosen.key, placeClass: chosen.placeClass)
            }
            // A spot inside an airport is at the airport, whichever town it borders.
            if let airport, let name = airport.names.preferred(languages) {
                return OfflinePlaceName(name: name, settlement: town?.place.names.preferred(languages), names: airport.names,
                                        settlementNames: town?.place.names, key: airport.id, placeClass: .aerodrome)
            }
            if let chosen = best?.place, let name = chosen.names.preferred(languages) {
                return OfflinePlaceName(name: name, settlement: town?.place.names.preferred(languages), names: chosen.names,
                                        settlementNames: town?.place.names, key: chosen.key, placeClass: chosen.placeClass)
            }
            return try containingArea(point, here: here, languages: languages)
        }

        /// Whether an administrative outline is a settlement's own: an area of the settlement's Wikidata
        /// id, or, where either has none, of its name and with its point inside; never one more than 25
        /// times the area its name reaches (a neighbourhood that shares its name with a whole region).
        static func owns(_ outline: OfflinePlaceRow, _ place: LandmarkFootprint) -> Bool {
            guard let radius = place.placeClass.settlementRadius, Double(outline.areaSquareMetres) <= 25 * .pi * radius * radius else { return false }
            if let a = outline.wikidata, let b = place.wikidata { return a == b }
            guard let name = place.names.name, name == outline.names.name else { return false }
            let box = outline.box
            return box.south <= Int64(place.point.lat) && Int64(place.point.lat) <= box.north
                && box.west <= Int64(place.point.lon) && Int64(place.point.lon) <= box.east
        }

        /// The settlements across a boundary from a point, and how far from it the settlements' own
        /// outlines (`owns`) among `outlines` come, for those that come within `boundarySlack`: 0 for one
        /// that holds it.
        ///
        /// A settlement is across a boundary when the outline of another settlement of its level or
        /// above holds the point, its own point lies more than `boundarySlack` outside that outline, and
        /// no outline of its own holds the point: a town across the line from the town the spot is in,
        /// never the city around a neighbourhood whose outline holds it. Its own outline coming within
        /// the slack keeps it only where no such outline holds the point. Only a settlement's own outline
        /// speaks for where it ends: a park, an airport, a county or a state around the spot never takes a
        /// town out, and a settlement no such outline speaks for is never left out.
        private func acrossABoundary(_ point: E7Point, settlements: [LandmarkFootprint], outlines: [OfflinePlaceRow])
            throws -> (across: Set<Int64>, own: [Int64: Double]) {
            var own: [Int64: Double] = [:]
            // The settlements' outlines that hold the point, each with the highest level of its owners.
            var holding: [(owners: [LandmarkFootprint], level: Int, parts: [E7Part])] = []
            for row in outlines {
                let owners = settlements.filter { Self.owns(row, $0) }
                guard let level = owners.compactMap(\.placeClass.settlementLevel).max(), let parts = try parts(of: row) else { continue }
                let distance = OfflinePlaceGeometry.distance(from: point, to: parts)
                guard distance <= Self.boundarySlack else { continue }
                for owner in owners { own[owner.key] = min(own[owner.key] ?? distance, distance) }
                if distance == 0 { holding.append((owners, level, parts)) }
            }
            var across = Set<Int64>()
            for place in settlements where own[place.key] != 0 {
                guard let level = place.placeClass.settlementLevel else { continue }
                if holding.contains(where: { holder in
                    holder.level >= level && !holder.owners.contains { $0.key == place.key }
                        && OfflinePlaceGeometry.distance(from: place.point, to: holder.parts) > Self.boundarySlack
                }) { across.insert(place.key) }
            }
            return (across, own)
        }

        /// Steps 5–6 of `placeName`: the best known protected area or island, else the smallest
        /// administrative area whose outline holds the point. No town goes with them: no settlement
        /// reaches the point.
        private func containingArea(_ point: E7Point, here: E7Box, languages: [String]) throws -> OfflinePlaceName? {
            var named: LandmarkFootprint?, admin: LandmarkFootprint?
            try rows.places(meeting: here, Self.areaKinds, details: true) { row in
                guard OfflinePlaceClass.areaClasses.contains(row.placeClass), !row.names.isEmpty,
                      let place = try landmarkOf(row), let footprint = place.footprint, OfflinePlaceGeometry.contains(footprint, point) else { return }
                func before(_ current: LandmarkFootprint?, byRank: Bool) -> Bool {
                    guard let current else { return true }
                    // An island or islet holding the spot is where it is: the archipelago around it never
                    // names it instead, however better known.
                    let group = place.placeClass == .archipelago, currentGroup = current.placeClass == .archipelago
                    if group != currentGroup, Self.islandClasses.contains(group ? current.placeClass : place.placeClass) { return currentGroup }
                    if byRank, place.rank != current.rank { return place.rank > current.rank }
                    return place.areaSquareMetres != current.areaSquareMetres ? place.areaSquareMetres < current.areaSquareMetres : place.key < current.key
                }
                if place.placeClass == .adminArea {
                    if before(admin, byRank: false) { admin = place }
                } else if before(named, byRank: true) { named = place }
            }
            guard let chosen = named ?? admin, let name = chosen.names.preferred(languages) else { return nil }
            return OfflinePlaceName(name: name, settlement: nil, names: chosen.names, key: chosen.key, placeClass: chosen.placeClass)
        }

        /// Random place points, for the build's own timing check.
        func randomPlacePoints(_ count: Int) throws -> [E7Point] {
            var points: [E7Point] = []
            try connection.rows("SELECT lat, lon FROM place WHERE id IN (SELECT abs(random()) % (SELECT max(id) FROM place) + 1 FROM place LIMIT ?1)", [Int64(count)]) { row in
                points.append(E7Point(lat: Int32(row.int(0)), lon: Int32(row.int(1))))
            }
            return points
        }
    }

    // MARK: SQLite

    /// One read-only connection; closed when the batch is done.
    final class Connection {
        private var db: OpaquePointer?
        let url: URL
        /// The languages besides Korean and English whose names the place and airport rows carry; each
        /// one a code of `OfflineNames.otherLanguages` the store holds.
        var nameLanguages: [String] = []

        init(_ url: URL) throws {
            self.url = url
            // The plain open says why a file cannot be read (absent, or not allowed by macOS).
            let descriptor = systemOpen(url.path, O_RDONLY)
            guard descriptor >= 0 else {
                switch errno {
                case EPERM, EACCES: throw Unavailable.permission
                case ENOENT, ENOTDIR: throw Unavailable.missing
                default: throw Unavailable.io
                }
            }
            systemClose(descriptor)
            var components = URLComponents()
            components.scheme = "file"; components.path = url.path
            components.queryItems = [URLQueryItem(name: "mode", value: "ro"), URLQueryItem(name: "immutable", value: "1")]
            guard let uri = components.string else { throw Unavailable.missing }
            let status = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
            guard status == SQLITE_OK else { sqlite3_close(db); db = nil; throw Self.unavailable(status) }
            try exec("PRAGMA mmap_size=0")
            // A small page cache. Apple's SQLite hands its cache back to the system whenever a statement
            // ends and takes it back page by page in the kernel, so a large one kept nothing between
            // questions and only cost time; several connections doing that at once queued in the kernel
            // and asking on all cores was slower than on one. The file's pages stay in the system's cache.
            #if canImport(Darwin)
            try exec("PRAGMA cache_size=-64")
            #else
            // The SQLite the app carries elsewhere keeps its cache between questions: with four pages of it the same index
            // pages were read from the system for every question.
            try exec("PRAGMA cache_size=-16384")
            #endif
        }
        deinit { for statement in statements.values { sqlite3_finalize(statement) }; sqlite3_close(db) }

        static func unavailable(_ status: Int32) -> Unavailable {
            switch status & 0xFF {
            case SQLITE_CANTOPEN: .missing
            case SQLITE_PERM, SQLITE_AUTH: .permission
            case SQLITE_NOTADB, SQLITE_CORRUPT, SQLITE_ERROR, SQLITE_SCHEMA: .notAStore
            default: .io
            }
        }

        private func exec(_ sql: String) throws {
            let status = sqlite3_exec(db, sql, nil, nil, nil)
            guard status == SQLITE_OK else { throw Self.unavailable(status) }
        }

        private var statements: [String: OpaquePointer] = [:]
        private func prepare(_ sql: String) throws -> OpaquePointer {
            if let statement = statements[sql] { sqlite3_reset(statement); sqlite3_clear_bindings(statement); return statement }
            var statement: OpaquePointer?
            let status = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
            guard status == SQLITE_OK, let statement else { sqlite3_finalize(statement); throw Self.unavailable(status) }
            statements[sql] = statement
            return statement
        }

        struct Row {
            let statement: OpaquePointer
            func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
            func optionalInt(_ column: Int32) -> Int64? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column) }
            func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
            func blob(_ column: Int32) throws -> [UInt8]? {
                guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
                let count = Int(sqlite3_column_bytes(statement, column))
                guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { throw Unavailable.io }
                return Array(UnsafeRawBufferPointer(start: bytes, count: count))
            }
        }

        func rows(_ sql: String, _ values: [Int64], _ body: (Row) throws -> Void) throws {
            let statement = try prepare(sql)
            defer { sqlite3_reset(statement) }
            for (index, value) in values.enumerated() { sqlite3_bind_int64(statement, Int32(index + 1), value) }
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return }
                guard status == SQLITE_ROW else { throw Self.unavailable(status) }
                try body(Row(statement: statement))
            }
        }

        func meta() throws -> [String: String] {
            var result: [String: String] = [:]
            try rows("SELECT key, value FROM meta", []) { row in
                if let key = row.text(0), let value = row.text(1) { result[key] = value }
            }
            return result
        }
    }
}

// MARK: - Where the store is

extension OfflinePlaceStore {
    /// The stores this Mac knows of: those the build tool registered; only when there are none, a store
    /// at the top of a connected local drive or in its `osm` folder. Network shares and the startup disk
    /// are never looked through. None, and no drive looked through, in a launch that goes without the stores.
    public static func knownLocations(_ defaults: UserDefaults = .standard, withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> [URL] {
        guard !withoutStores else { return [] }
        var paths = (defaults.stringArray(forKey: registryKey) ?? []).filter { !$0.isEmpty }
        #if !canImport(Darwin)
        // The same look as below on the Mac, over the local drives this system lists (drive letters, mount points): the top of
        // each drive and its `osm` folder only, the startup drive and network shares left out. Nothing is listed or opened beyond
        // those two paths, so a slow drive costs two lookups.
        if paths.isEmpty {
            for root in LocalVolumes.roots() {
                for candidate in [root.appendingPathComponent(fileName), root.appendingPathComponent("osm").appendingPathComponent(fileName)]
                    where FileManager.default.fileExists(atPath: candidate.path) {
                    paths.append(candidate.path)
                }
            }
        }
        #endif
        #if canImport(Darwin)
        if paths.isEmpty {
            let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsRootFileSystemKey]
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
            for volume in volumes.sorted(by: { $0.path < $1.path }) {
                guard let values = try? volume.resourceValues(forKeys: keys), values.volumeIsLocal == true,
                      values.volumeIsRootFileSystem != true, volume.path.hasPrefix("/Volumes/") else { continue }
                for candidate in [volume.appendingPathComponent(fileName), volume.appendingPathComponent("osm").appendingPathComponent(fileName)]
                    where FileManager.default.fileExists(atPath: candidate.path) {
                    paths.append(candidate.path)
                }
            }
        }
        #endif
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
    }

    /// Whether this Mac was ever told of a place store: one chosen in Settings, or one the build tool
    /// registered. Only Settings are read and no drive is looked at, so a view may ask. False in a launch
    /// that goes without the stores.
    public static func isKnown(_ defaults: UserDefaults = .standard, withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> Bool {
        guard !withoutStores else { return false }
        return !(defaults.string(forKey: locationKey) ?? "").isEmpty || (defaults.stringArray(forKey: registryKey) ?? []).contains { !$0.isEmpty }
    }

    /// The store chosen in Settings if it opens, else the first known store that opens.
    public static func resolve(_ defaults: UserDefaults = .standard) -> OfflinePlaceStore? {
        resolveReporting(defaults).store
    }

    /// `resolve`, and whether a store that was there was refused by macOS. No store, and none asked
    /// about, in a launch that goes without the stores.
    public static func resolveReporting(_ defaults: UserDefaults = .standard,
                                        withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> (store: OfflinePlaceStore?, denied: Bool) {
        guard !withoutStores else { return (nil, false) }
        let chosen = defaults.string(forKey: locationKey) ?? ""
        var denied = false
        func attempt(_ url: URL) -> OfflinePlaceStore? {
            do { return try open(url) } catch { if (error as? Unavailable) == .permission { denied = true }; return nil }
        }
        if !chosen.isEmpty, let store = attempt(URL(fileURLWithPath: chosen)) { return (store, false) }
        for url in knownLocations(defaults, withoutStores: false) where url.path != chosen {
            if let store = attempt(url) { return (store, false) }
        }
        return (nil, denied)
    }

    /// The build tool adds each store it makes.
    public static func register(_ url: URL, in defaults: UserDefaults) {
        var paths = defaults.stringArray(forKey: registryKey) ?? []
        guard !paths.contains(url.path) else { return }
        paths.append(url.path)
        defaults.set(paths, forKey: registryKey)
    }
}

/// Finds the place store (`OfflinePlaceStore.resolve`) for everyone who asks at the same time, with one
/// opening at most under way. Opening a store on a removable drive can wait as long as macOS waits on
/// the owner to allow that drive; every search and calculation asking meanwhile waits on that one
/// opening, never starts another, and never blocks the main thread: the opening runs on a queue of its
/// own. A caller cancelled while waiting stops waiting at once; the opening goes on for the others.
/// Nothing is kept once it has answered, so the next question finds the store again (another drive,
/// another choice in Settings).
public final class OfflinePlaceStoreOpener: @unchecked Sendable {
    public static let shared = OfflinePlaceStoreOpener()
    private let lock = NSLock()
    private var open: @Sendable () -> (store: OfflinePlaceStore?, denied: Bool)
    private var opening = false
    private var lastDenied = false
    private var waiters: [UUID: CheckedContinuation<OfflinePlaceStore?, Error>] = [:]
    private var started = 0

    public init() { open = { @Sendable in OfflinePlaceStore.resolveReporting() } }
    public init(open: @escaping @Sendable () -> OfflinePlaceStore?) { self.open = { (open(), false) } }
    /// For tests: an opening that also says whether the drive was refused.
    static func reporting(_ open: @escaping @Sendable () -> (store: OfflinePlaceStore?, denied: Bool)) -> OfflinePlaceStoreOpener {
        let opener = OfflinePlaceStoreOpener(); opener.open = open; return opener
    }

    /// Why the last opening found nothing: still opening, or refused; nil when the store is simply not there.
    public var block: OfflineStoreAccess.Block? {
        lock.withLock { opening ? .pending : lastDenied ? .denied : nil }
    }

    /// How many openings were started.
    public var openings: Int { lock.withLock { started } }

    public func store() async throws -> OfflinePlaceStore? {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<OfflinePlaceStore?, Error>) in
                let start: Bool? = lock.withLock {
                    if Task.isCancelled { return nil }
                    waiters[id] = continuation
                    guard !opening else { return false }
                    opening = true; started += 1
                    return true
                }
                guard let start else { return continuation.resume(throwing: CancellationError()) }
                guard start else { return }
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    let (store, denied) = open()
                    let answered = lock.withLock {
                        let all = waiters; waiters = [:]; opening = false; lastDenied = denied
                        return all
                    }
                    for waiter in answered.values { waiter.resume(returning: store) }
                }
            }
        } onCancel: {
            let waiter = lock.withLock { waiters.removeValue(forKey: id) }
            waiter?.resume(throwing: CancellationError())
        }
    }

    /// The store if it is open within `limit`; nil when it is not there, or still opening then (the
    /// opening goes on for whoever asks next). For a list that must not wait on a drive macOS is asking about.
    public func store(within limit: Duration) async -> OfflinePlaceStore? {
        await withTaskGroup(of: OfflinePlaceStore?.self) { group in
            group.addTask { try? await self.store() }
            group.addTask { try? await Task.sleep(for: limit); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

extension OfflinePlaceStoreOpener {
    /// The store if it opens within `limit`, else why not: still opening then (macOS has not answered
    /// about the drive), or refused. A calculation goes on without the store either way.
    public func access(within limit: Duration) async -> OfflineStoreAccess.Resolution<OfflinePlaceStore> {
        if let store = await store(within: limit) { return .init(store: store) }
        return .init(store: nil, block: block)
    }
}

/// The place store one calculation reads; once it stops answering, the rest of the calculation goes
/// without it and keeps what earlier calculations stored.
final class OfflinePlaceStoreInUse: @unchecked Sendable {
    private let lock = NSLock()
    private var store: OfflinePlaceStore?
    init(_ store: OfflinePlaceStore?) { self.store = store }
    var current: OfflinePlaceStore? { lock.withLock { store } }
    func drop() { lock.withLock { store = nil } }

    /// Runs `body` with the store; nil when there is none, when one of `covering` lies outside the area
    /// it was built for, or when the question fails. Only a store that became unreadable is dropped; a
    /// cancelled calculation stops.
    func ask<T>(covering points: [E7Point] = [], _ body: (OfflinePlaceStore.Reader) throws -> T) throws -> T? {
        guard let store = current, points.allSatisfy(store.covers) else { return nil }
        do { return try body(store.reader()) } catch is CancellationError {
            throw CancellationError()
        } catch is OfflinePlaceStore.Unavailable {
            drop(); return nil
        } catch { return nil }
    }
}

extension OfflinePlaceStoreInUse {
    /// What one chunk of questions came back with on its own connection.
    private enum ChunkAnswer<T> { case answered(T), unavailable, failed, cancelled }

    /// `body` for each chunk in turn, as `ask` would answer it, until the first chunk the store does not
    /// answer: the answers before that chunk, in order, and whether every chunk was answered.
    ///
    /// Up to `width` chunks are asked at once, each on a connection of its own (the store is read-only
    /// and immutable, and a reader is used by one thread only). A worker never shares `ask`'s store:
    /// a later chunk's `drop()` would turn an earlier chunk's answer into nil where asking in turn had
    /// answered it. The answers are taken in chunk order and stop exactly where the one-at-a-time loop
    /// stopped, so chunks asked past that point change nothing; under `RoutingTuning.verifies` the
    /// one-at-a-time loop runs as well and must agree.
    static func askInOrder<Chunk, T: Equatable>(_ chunks: [Chunk], of store: OfflinePlaceStore, width: Int = RoutingTuning.workers,
                                               _ body: (OfflinePlaceStore.Reader, Chunk) throws -> T) throws -> (answers: [T], complete: Bool) {
        guard width > 1, chunks.count > 1 else { return try askInTurn(chunks, of: store, body) }
        let outcomes = try ParallelWork.orderedMap(chunks, width: width) { chunk -> ChunkAnswer<T> in
            do { return .answered(try body(try store.reader(), chunk)) }
            catch is CancellationError { return .cancelled }
            catch is OfflinePlaceStore.Unavailable { return .unavailable }
            catch { return .failed }
        }
        var answers: [T] = [], complete = true
        fold: for outcome in outcomes {
            switch outcome {
            case .answered(let value): answers.append(value)
            // Only a chunk the loop would have reached stops the calculation.
            case .cancelled: throw CancellationError()
            case .unavailable, .failed: complete = false; break fold
            }
        }
        if RoutingTuning.verifies {
            let plain = try askInTurn(chunks, of: store, body)
            // The drive may go away between the two runs: where both reached a chunk they must agree, and
            // a difference in how far they reached is only a fault when the drive answered both in full.
            let shared = min(plain.answers.count, answers.count)
            precondition(plain.answers.prefix(shared) == answers.prefix(shared) && (!(plain.complete && complete) || plain.answers == answers),
                         "place store chunks asked in parallel differ")
        }
        return (answers, complete)
    }

    /// The one-at-a-time loop: one store in use, given up at the first chunk it does not answer.
    static func askInTurn<Chunk, T>(_ chunks: [Chunk], of store: OfflinePlaceStore,
                                    _ body: (OfflinePlaceStore.Reader, Chunk) throws -> T) throws -> (answers: [T], complete: Bool) {
        let inUse = OfflinePlaceStoreInUse(store)
        var answers: [T] = []
        for chunk in chunks {
            try Task.checkCancellation()
            guard let answer = try inUse.ask({ try body($0, chunk) }) else { return (answers, false) }
            answers.append(answer)
        }
        return (answers, true)
    }

    /// What one item came back with on its own connection; `notAsked` when it lies outside the store's area.
    private enum ItemAnswer<T> { case answered(T), unavailable, failed, cancelled, notAsked }

    /// `body` for each item as one store in use answers them in turn (`ask(covering:)`): nil for an
    /// item outside the store's area or one the question failed on, and for every item after the store
    /// became unreadable. Unlike `askInOrder`, a failed item does not end the asking.
    ///
    /// Up to `width` items are asked at once, each on a connection of its own; the answers are taken in
    /// item order, and the first item whose store was unreadable drops the store for the items after it
    /// as `ask` dropped it, so items asked past that point change nothing. Under
    /// `RoutingTuning.verifies` the one-at-a-time loop runs as well and is compared the tolerant way
    /// (`RoutingTuning.expectAgreement`), leaving out any run that met the store unreadable (a drive may
    /// go away or fail a question between runs).
    ///
    /// With `observesTask` false the task's cancellation is not looked at between items, for a caller whose
    /// loop asked the store without checking: only a CancellationError the body throws stops the asking.
    static func askEach<Item, T: Equatable>(_ items: [Item], of store: OfflinePlaceStore?, width: Int = RoutingTuning.workers,
                                            observesTask: Bool = true,
                                            covering: (Item) -> [E7Point], _ body: (OfflinePlaceStore.Reader, Item) throws -> T) throws -> [T?] {
        guard width > 1, items.count > 1, let store else {
            return try askEachInTurn(items, of: store, observesTask: observesTask, covering: covering, body).answers
        }
        func inParallel() throws -> (answers: [T?], dropped: Bool) {
            let outcomes = try ParallelWork.orderedMap(items, width: width, observesTask: observesTask) { item -> ItemAnswer<T> in
                guard covering(item).allSatisfy(store.covers) else { return .notAsked }
                do { return .answered(try body(try store.reader(), item)) }
                catch is CancellationError { return .cancelled }
                catch is OfflinePlaceStore.Unavailable { return .unavailable }
                catch { return .failed }
            }
            var answers: [T?] = [], dropped = false
            answers.reserveCapacity(items.count)
            for outcome in outcomes {
                if dropped { answers.append(nil); continue }
                switch outcome {
                case .answered(let value): answers.append(value)
                case .notAsked, .failed: answers.append(nil)
                case .unavailable: dropped = true; answers.append(nil)
                // Only an item the loop would have asked stops the calculation.
                case .cancelled: throw CancellationError()
                }
            }
            return (answers, dropped)
        }
        let (answers, dropped) = try inParallel()
        if RoutingTuning.verifies, !dropped {
            RoutingTuning.expectAgreement(answers, parallel: { let run = try inParallel(); return run.dropped ? nil : run.answers }, plain: {
                let run = try askEachInTurn(items, of: store, observesTask: observesTask, covering: covering, body)
                return run.dropped ? nil : run.answers
            }, "place store items asked in parallel differ")
        }
        return answers
    }

    /// The one-at-a-time loop: one store in use, asked about each item in turn; `dropped` when it became unreadable.
    static func askEachInTurn<Item, T>(_ items: [Item], of store: OfflinePlaceStore?, observesTask: Bool = true, covering: (Item) -> [E7Point],
                                       _ body: (OfflinePlaceStore.Reader, Item) throws -> T) throws -> (answers: [T?], dropped: Bool) {
        let inUse = OfflinePlaceStoreInUse(store)
        var answers: [T?] = []
        for item in items {
            if observesTask { try Task.checkCancellation() }
            answers.append(try inUse.ask(covering: covering(item)) { try body($0, item) })
        }
        return (answers, store != nil && inUse.current == nil)
    }
}

// MARK: - Build check

extension OfflinePlaceStore {
    public struct SampleReport: Sendable {
        public var samples = 0
        public var nameSeconds: [Double] = [], landmarkSeconds: [Double] = [], stopSeconds: [Double] = []
        public var named = 0, landmarks = 0, stops = 0
        public static func percentile(_ values: [Double], _ fraction: Double) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction + 0.5))]
        }
    }

    /// Times the questions a calculation asks around `points`: a place name, landmarks within 1 km,
    /// stops within 500 m.
    public func measure(at points: [E7Point]) throws -> SampleReport {
        let reader = try reader()
        let clock = ContinuousClock()
        func seconds(_ duration: Duration) -> Double { Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }
        var report = SampleReport()
        for point in points {
            guard let coordinate = point.coordinate else { continue }
            report.samples += 1
            let start = clock.now
            if try reader.placeName(at: coordinate) != nil { report.named += 1 }
            let named = clock.now
            report.landmarks += try reader.landmarks(in: OfflinePlaceGeometry.box(around: point, metres: 1_000), minRank: 15).count
            let landmarks = clock.now
            report.stops += try reader.stops(near: coordinate, radius: 500, modes: .all).count
            let stops = clock.now
            report.nameSeconds.append(seconds(named - start)); report.landmarkSeconds.append(seconds(landmarks - named))
            report.stopSeconds.append(seconds(stops - landmarks))
        }
        return report
    }

    /// `count` random place points of the store, for the build's own check.
    public func randomPoints(_ count: Int) throws -> [E7Point] { try reader().randomPlacePoints(count) }
}
