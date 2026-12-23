import Crypto
import CSQLite
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation

/// Builds the offline place store (`OfflinePlaceStore`): public-transport lines with their stops,
/// stations, airports, place names and landmark footprints.
///
/// Two plain byte streams go in, so the builder needs no osmium and tests feed it strings:
/// - transit: OPL lines in any order (`osmium add-locations-to-ways … -f opl,locations_on_ways=true`
///   for rail and ferry routes, stations and stops, then `osmium cat` of the bus routes and route
///   masters, which are relations only). Relations are kept until the stream ends.
/// - places: GeoJSON text sequence lines from `osmium export`, which has already assembled every area,
///   holes and multipolygons included.
///
/// Everything is written to `<store>.part`; `finish` writes `complete=1` last and renames it.
public final class OfflinePlaceStoreBuilder {
    public static let format = "journey-places-1"

    public struct Counts: Codable, Equatable, Sendable {
        public var nodesIn = 0, waysIn = 0, relationsIn = 0, linesIn = 0
        public var linesByMode: [String: Int] = [:]
        public var linesDropped = 0, lineStops = 0, lineWays = 0, missingWays = 0, missingStops = 0
        public var stops = 0, stopAreas = 0
        public var featuresIn = 0, places = 0, landmarks = 0, regions = 0, airports = 0
        /// Places from the area stage (`feedAreas`): islands, protected and administrative areas with an outline.
        public var areas = 0
        public var droppedUnnamed = 0, droppedMinor = 0, droppedUnclassified = 0, droppedInvalid = 0
        /// Features the area stage read again that the place stage had already stored (an islet's way):
        /// the first is kept.
        public var droppedDuplicate = 0
        public init() {}
        public var lines: Int { linesByMode.values.reduce(0, +) }
        /// Every feature read is stored once or counted as dropped once.
        public var featuresAccounted: Int { places + airports + droppedUnnamed + droppedMinor + droppedUnclassified + droppedInvalid + droppedDuplicate }
    }

    public enum BuildError: Error, LocalizedError {
        case format(String), io(String)
        public var errorDescription: String? {
            switch self {
            case .format(let what): String(localized: "장소 자료 형식이 올바르지 않습니다: \(String(describing: what))")
            case .io(let what): String(localized: "장소 자료를 쓰지 못했습니다: \(String(describing: what))")
            }
        }
    }

    public private(set) var counts = Counts()
    public let store: URL
    var partURL: URL { URL(fileURLWithPath: store.path + ".part") }
    let stageURL: URL
    private let writer: PlaceSQLite

    public init(store: URL, temporaryFolder: URL) throws {
        self.store = store
        stageURL = temporaryFolder.appending(path: "place-stage.sqlite")
        let files = FileManager.default
        try files.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
        for url in [URL(fileURLWithPath: store.path + ".part"), stageURL] where files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
        writer = try PlaceSQLite(URL(fileURLWithPath: store.path + ".part"), temporaryFolder: temporaryFolder)
        try writer.exec("""
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
            CREATE TABLE line(id INTEGER PRIMARY KEY, mode INTEGER NOT NULL, master INTEGER, ref TEXT, name TEXT, name_ko TEXT, name_en TEXT,
                master_name TEXT, master_name_ko TEXT, master_name_en TEXT, from_name TEXT, to_name TEXT, colour TEXT, network TEXT,
                operator TEXT, length_m INTEGER, geom BLOB);
            CREATE TABLE line_stop(line INTEGER, seq INTEGER, stop INTEGER NOT NULL, role INTEGER NOT NULL, part INTEGER, at_m INTEGER,
                PRIMARY KEY(line, seq)) WITHOUT ROWID;
            CREATE TABLE line_way(way INTEGER, line INTEGER, PRIMARY KEY(way, line)) WITHOUT ROWID;
            CREATE VIRTUAL TABLE line_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat);
            CREATE TABLE stop(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, modes INTEGER NOT NULL, station INTEGER, lat INTEGER NOT NULL,
                lon INTEGER NOT NULL, name TEXT, name_ko TEXT, name_en TEXT);
            CREATE VIRTUAL TABLE stop_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat);
            CREATE TABLE airport(id INTEGER PRIMARY KEY, lat INTEGER NOT NULL, lon INTEGER NOT NULL, iata TEXT, icao TEXT, name TEXT,
                name_ko TEXT, name_en TEXT, kind TEXT, area_m2 INTEGER NOT NULL, footprint BLOB);
            CREATE VIRTUAL TABLE airport_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat);
            CREATE TABLE place(id INTEGER PRIMARY KEY, osm INTEGER NOT NULL, class INTEGER NOT NULL, rank INTEGER NOT NULL,
                lat INTEGER NOT NULL, lon INTEGER NOT NULL, area_m2 INTEGER NOT NULL, population INTEGER, wikidata TEXT,
                name TEXT, name_ko TEXT, name_en TEXT, flags INTEGER NOT NULL, footprint BLOB);
            CREATE VIRTUAL TABLE place_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat, +class INTEGER, +rank INTEGER);
            \(Self.placeNameTable);
            """)
        try writer.exec("ATTACH DATABASE '\(stageURL.path.replacingOccurrences(of: "'", with: "''"))' AS stage")
        try writer.exec("PRAGMA stage.journal_mode=OFF; PRAGMA stage.synchronous=OFF")
        try writer.exec("""
            CREATE TABLE stage.place_stage(h INTEGER NOT NULL, osm INTEGER NOT NULL, class INTEGER NOT NULL, rank INTEGER NOT NULL,
                lat INTEGER NOT NULL, lon INTEGER NOT NULL, area_m2 INTEGER NOT NULL, population INTEGER, wikidata TEXT, name TEXT,
                name_ko TEXT, name_en TEXT, flags INTEGER NOT NULL, footprint BLOB, s INTEGER, w INTEGER, n INTEGER, e INTEGER, other TEXT)
            """)
    }

    // MARK: - Transit (OPL)

    struct Tagged { var kind: OfflineStopKind?; var modes: TransitModeSet; var names: OfflineNames; var isStation: Bool }
    enum Role: UInt8 { case none = 0, forward, backward, stop, platform, other }
    struct Member { var type: UInt8; var id: Int64; var role: Role }
    struct Relation { var id: Int64; var tags: [String: String]; var members: [Member] }

    private var pending: [UInt8] = []
    private var nodePoints: [Int64: E7Point] = [:]
    private var nodeTags: [Int64: Tagged] = [:]
    private var wayPoints: [E7Point] = []
    private var wayRanges: [Int64: (start: Int, count: Int32)] = [:]
    private var wayTags: [Int64: Tagged] = [:]
    private var relations: [Relation] = []
    private var stops: [Int64: StopRow] = [:]
    private var lineBoxes: [(Int64, OfflineRoadBounds)] = []

    struct StopRow { var kind: OfflineStopKind; var modes: TransitModeSet; var station: Int64?; var point: E7Point; var names: OfflineNames }

    static let relationKeys: Set<String> = ["type", "route", "route_master", "public_transport", "ref", "name", "name:ko", "name:en",
                                            "from", "to", "colour", "network", "operator"]

    public func feedTransit(_ data: Data) throws { try data.withUnsafeBytes { try feedTransit($0) } }

    public func feedTransit(_ bytes: UnsafeRawBufferPointer) throws {
        try lines(bytes) { line in try handleTransit(line) }
    }

    /// Calls `body` with each complete line; a partial last line waits for the next chunk.
    private func lines(_ bytes: UnsafeRawBufferPointer, _ body: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        let all = bytes.bindMemory(to: UInt8.self)
        var start = 0
        while start < all.count {
            guard let base = all.baseAddress, let found = memchr(base + start, 0x0A, all.count - start) else {
                pending.append(contentsOf: all[start...]); return
            }
            let end = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
            if pending.isEmpty {
                try body(UnsafeBufferPointer(rebasing: all[start..<end]))
            } else {
                pending.append(contentsOf: all[start..<end])
                let line = pending
                pending.removeAll(keepingCapacity: true)
                try line.withUnsafeBufferPointer { try body($0) }
            }
            start = end + 1
        }
    }

    private func flushPending(_ body: (UnsafeBufferPointer<UInt8>) throws -> Void) rethrows {
        guard !pending.isEmpty else { return }
        let line = pending
        pending.removeAll()
        try line.withUnsafeBufferPointer { try body($0) }
    }

    private func handleTransit(_ line: UnsafeBufferPointer<UInt8>) throws {
        guard let first = line.first, first == UInt8(ascii: "n") || first == UInt8(ascii: "w") || first == UInt8(ascii: "r") else { return }
        guard let id = OfflineRoadStoreBuilder.integer(line, 1, OfflineRoadStoreBuilder.fieldEnd(line, 1)) else { return }
        var tags: (Int, Int)?, x: (Int, Int)?, y: (Int, Int)?, nodes: (Int, Int)?, members: (Int, Int)?
        Self.fields(line) { letter, start, end in
            switch letter {
            case UInt8(ascii: "T"): tags = (start, end)
            case UInt8(ascii: "x"): x = (start, end)
            case UInt8(ascii: "y"): y = (start, end)
            case UInt8(ascii: "N"): nodes = (start, end)
            case UInt8(ascii: "M"): members = (start, end)
            default: break
            }
        }
        let decoded = tags.flatMap { Self.decodeTags(line, $0.0, $0.1) } ?? []
        switch first {
        case UInt8(ascii: "n"):
            counts.nodesIn += 1
            guard let x, let y, let lon = OfflineRoadStoreBuilder.e7(line, x.0, x.1, limit: 1_800_000_000),
                  let lat = OfflineRoadStoreBuilder.e7(line, y.0, y.1, limit: 900_000_000) else { return }
            nodePoints[id] = E7Point(lat: lat, lon: lon)
            if let tagged = Self.tagged(decoded) { nodeTags[id] = tagged }
        case UInt8(ascii: "w"):
            counts.waysIn += 1
            guard let nodes else { return }
            let start = wayPoints.count
            Self.wayNodes(line, nodes.0, nodes.1) { point in
                if wayPoints.count == start || wayPoints.last != point { wayPoints.append(point) }
            }
            let count = wayPoints.count - start
            guard count > 0 else { return }
            wayRanges[id] = (start, Int32(count))
            if let tagged = Self.tagged(decoded) { wayTags[id] = tagged }
        default:
            counts.relationsIn += 1
            var kept: [String: String] = [:]
            for (key, value) in decoded where Self.relationKeys.contains(key) { kept[key] = value }
            let isRoute = kept["route"].flatMap(OfflineTransitMode.init(osm:)) != nil && (kept["type"] ?? "route") == "route"
            let isMaster = kept["type"] == "route_master" || kept["route_master"] != nil
            let isArea = kept["public_transport"] == "stop_area"
            guard isRoute || isMaster || isArea else { return }
            relations.append(Relation(id: id, tags: kept, members: members.map { Self.members(line, $0.0, $0.1) } ?? []))
        }
    }

    /// The fields of a line after its id: each starts with its letter and ends at a space.
    static func fields(_ line: UnsafeBufferPointer<UInt8>, _ body: (UInt8, Int, Int) -> Void) {
        var cursor = 0
        while cursor < line.count, line[cursor] != 0x20 { cursor += 1 }
        while cursor < line.count {
            cursor += 1
            guard cursor < line.count else { return }
            let start = cursor
            while cursor < line.count, line[cursor] != 0x20 { cursor += 1 }
            body(line[start], start + 1, cursor)
        }
    }

    /// OPL text with `%hex%` escapes decoded.
    static func unescape(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(end - start)
        var cursor = start
        while cursor < end {
            let byte = line[cursor]
            if byte == UInt8(ascii: "%") {
                var close = cursor + 1, value: UInt32 = 0
                while close < end, line[close] != UInt8(ascii: "%") {
                    guard let digit = OfflineRoadStoreBuilder.hex(line[close]), close - cursor <= 8 else { return nil }
                    value = value << 4 | digit; close += 1
                }
                guard close < end, close > cursor + 1, let scalar = Unicode.Scalar(value) else { return nil }
                bytes.append(contentsOf: UTF8.encode(scalar)!)
                cursor = close + 1
            } else {
                bytes.append(byte); cursor += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func decodeTags(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> [(String, String)]? {
        var tags: [(String, String)] = []
        var cursor = start
        while cursor < end {
            var comma = cursor
            while comma < end, line[comma] != UInt8(ascii: ",") { comma += 1 }
            var equals = cursor
            while equals < comma, line[equals] != UInt8(ascii: "=") { equals += 1 }
            guard equals < comma, let key = unescape(line, cursor, equals), let value = unescape(line, equals + 1, comma) else { return nil }
            tags.append((key, value))
            cursor = comma + 1
        }
        return tags
    }

    /// `n<id>x<lon>y<lat>` entries; one without a location is skipped.
    static func wayNodes(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int, _ body: (E7Point) -> Void) {
        var cursor = start
        while cursor < end {
            var comma = cursor
            while comma < end, line[comma] != UInt8(ascii: ",") { comma += 1 }
            var x = cursor
            while x < comma, line[x] != UInt8(ascii: "x") { x += 1 }
            var y = x
            while y < comma, line[y] != UInt8(ascii: "y") { y += 1 }
            if x < comma, y < comma, let lon = OfflineRoadStoreBuilder.e7(line, x + 1, y, limit: 1_800_000_000),
               let lat = OfflineRoadStoreBuilder.e7(line, y + 1, comma, limit: 900_000_000) {
                body(E7Point(lat: lat, lon: lon))
            }
            cursor = comma + 1
        }
    }

    /// `<n|w|r><id>@<role>` entries, roles %-escaped.
    static func members(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> [Member] {
        var members: [Member] = []
        var cursor = start
        while cursor < end {
            var comma = cursor
            while comma < end, line[comma] != UInt8(ascii: ",") { comma += 1 }
            var at = cursor + 1
            while at < comma, line[at] != UInt8(ascii: "@") { at += 1 }
            let type: UInt8? = switch line[cursor] {
            case UInt8(ascii: "n"): 0
            case UInt8(ascii: "w"): 1
            case UInt8(ascii: "r"): 2
            default: nil
            }
            if let type, let id = OfflineRoadStoreBuilder.integer(line, cursor + 1, at) {
                let role = at < comma ? (unescape(line, at + 1, comma) ?? "") : ""
                members.append(Member(type: type, id: id, role: Self.role(role)))
            }
            cursor = comma + 1
        }
        return members
    }

    static func role(_ text: String) -> Role {
        if text.isEmpty { return .none }
        if text.hasPrefix("stop") { return .stop }
        if text.hasPrefix("platform") { return .platform }
        if text == "forward" { return .forward }
        if text == "backward" { return .backward }
        return .other
    }

    /// The stop kind, modes and names of an object, when it is a stop or has a name.
    static func tagged(_ tags: [(String, String)]) -> Tagged? {
        guard !tags.isEmpty else { return nil }
        func tag(_ key: String) -> String? { tags.first { $0.0 == key }?.1 }
        var kind: OfflineStopKind?
        switch tag("railway") {
        case "station": kind = .station
        case "halt": kind = .halt
        case "tram_stop": kind = .tramStop
        case "subway_entrance": kind = .subwayEntrance
        default: break
        }
        if kind == nil {
            switch tag("public_transport") {
            case "station": kind = .station
            case "stop_position": kind = .stopPosition
            case "platform": kind = .platform
            default: break
            }
        }
        if kind == nil, tag("highway") == "bus_stop" { kind = .busStop }
        if kind == nil, tag("amenity") == "ferry_terminal" { kind = .ferryTerminal }
        var modes: TransitModeSet = []
        for (key, mode) in [("subway", TransitModeSet.subway), ("train", .train), ("light_rail", .lightRail), ("tram", .tram),
                            ("monorail", .monorail), ("bus", .bus), ("trolleybus", .trolleybus), ("ferry", .ferry)] where tag(key) == "yes" {
            modes.insert(mode)
        }
        switch tag("station") {
        case "subway": modes.insert(.subway)
        case "light_rail": modes.insert(.lightRail)
        case "monorail": modes.insert(.monorail)
        case "train": modes.insert(.train)
        default: if tag("railway") == "station" || tag("railway") == "halt", modes.isEmpty { modes.insert(.train) }
        }
        switch kind {
        case .tramStop: modes.insert(.tram)
        case .subwayEntrance: modes.insert(.subway)
        case .busStop: modes.insert(.bus)
        case .ferryTerminal: modes.insert(.ferry)
        default: break
        }
        let names = OfflineNames(name: tag("name"), ko: tag("name:ko"), en: tag("name:en"))
        guard kind != nil || !names.isEmpty else { return nil }
        let isStation = tag("railway") == "station" || tag("public_transport") == "station"
        return Tagged(kind: kind, modes: modes, names: names, isStation: isStation)
    }

    private func points(ofWay id: Int64) -> ArraySlice<E7Point>? {
        guard let range = wayRanges[id] else { return nil }
        return wayPoints[range.start..<(range.start + Int(range.count))]
    }

    /// The middle of a way's points (a closed way's first point counted once).
    private func centre(ofWay id: Int64) -> E7Point? {
        guard var points = points(ofWay: id), !points.isEmpty else { return nil }
        if points.count > 1, points.first == points.last { points = points.dropLast() }
        let lat = points.reduce(0.0) { $0 + Double($1.lat) } / Double(points.count)
        let lon = points.reduce(0.0) { $0 + Double($1.lon) } / Double(points.count)
        return E7Point(lat: Int32(lat.rounded()), lon: Int32(lon.rounded()))
    }

    private func location(_ member: Member) -> E7Point? {
        switch member.type {
        case 0: nodePoints[member.id]
        case 1: centre(ofWay: member.id)
        default: stops[member.id * 4 + 2]?.point
        }
    }

    private func taggedInfo(_ member: Member) -> Tagged? {
        member.type == 0 ? nodeTags[member.id] : member.type == 1 ? wayTags[member.id] : nil
    }

    /// What one route relation's line is made of: its stops and their places along it, its geometry, length,
    /// encoded blob and boxes. Worked out from what is fixed before the line loop (node and way points, the
    /// stops already there), so relations can be worked on side by side; the loop adds only stop modes.
    struct PreparedLine {
        var mode: OfflineTransitMode
        /// The member, stop id and point of each stop found, in member order.
        var stops: [(member: Member, id: Int64, point: E7Point)]
        var missingStops: Int, missingWays: Int
        var wayIDs: [Int64]
        var geometry: [[E7Point]]?
        var length: Double?
        var blob: Result<[UInt8]?, any Error>
        var projections: [(part: Int, along: Double, distance: Double)?]
        var boxes: [(Int64, OfflineRoadBounds)]
    }

    /// The line of `relation`, or nil when it is not a route. Reads only; a stop not yet in `stops` is at
    /// its member's location, which is where the loop puts it.
    private func prepareLine(_ relation: Relation) -> PreparedLine? {
        guard let mode = relation.tags["route"].flatMap(OfflineTransitMode.init(osm:)), (relation.tags["type"] ?? "route") == "route" else { return nil }
        // Stops: `stop*` members, else `platform*` members.
        let stopMembers = relation.members.filter { $0.role == .stop && $0.type != 2 }
        let platformMembers = relation.members.filter { $0.role == .platform && $0.type != 2 }
        let chosen = stopMembers.isEmpty ? platformMembers : stopMembers
        var lineStops: [(member: Member, id: Int64, point: E7Point)] = []
        var missingStops = 0
        for member in chosen {
            let id = member.id * 4 + Int64(member.type)
            guard let point = stops[id]?.point ?? location(member) else { missingStops += 1; continue }
            lineStops.append((member, id, point))
        }
        // Ways: every member way that is not a stop or platform.
        var ways: [(points: [E7Point], direction: OfflinePlaceGeometry.Direction)] = []
        var wayIDs: [Int64] = []
        var missingWays = 0
        for member in relation.members where member.type == 1 && member.role != .stop && member.role != .platform {
            wayIDs.append(member.id)
            guard mode.hasGeometry else { continue }
            guard let points = points(ofWay: member.id) else { missingWays += 1; continue }
            ways.append((Array(points), member.role == .forward ? .forward : member.role == .backward ? .backward : .either))
        }
        var geometry: [[E7Point]]?
        if mode.hasGeometry {
            let parts = OfflinePlaceGeometry.assemble(ways).map { OfflinePlaceGeometry.simplify($0, tolerance: 2) }.filter { $0.count >= 2 }
            if !parts.isEmpty { geometry = parts }
        }
        let length = geometry.map { $0.reduce(0) { $0 + OfflinePlaceGeometry.length($1) } }
        let blob = Result { try geometry.map { try OfflinePlaceGeometry.encode($0.map { E7Part(points: $0) }) } }
        var projections: [(part: Int, along: Double, distance: Double)?] = []
        for (seq, entry) in lineStops.enumerated() {
            var projected = geometry.flatMap { OfflinePlaceGeometry.project(entry.point, onto: $0) }
            // A ring's stop list ends where it began: that last stop is at the end of the ring, not its start.
            if seq > 0, seq == lineStops.count - 1, entry.id == lineStops[0].id, let geometry, let found = projected,
               let ring = TransitLineMatcher.ringSpan(geometry, part: found.part) {
                projected = (found.part, ring.end, found.distance)
            }
            projections.append(projected)
        }
        let boxes = geometry.map { Self.chunkBoxes(line: relation.id, $0) } ?? []
        return PreparedLine(mode: mode, stops: lineStops, missingStops: missingStops, missingWays: missingWays, wayIDs: wayIDs,
                            geometry: geometry, length: length, blob: blob, projections: projections, boxes: boxes)
    }

    /// Resolves the relations against the nodes and ways read, and writes lines, their stops and ways.
    /// `width` threads work out the lines of `batchSize` relations at a time; the rows are the same at any width.
    public func finishTransit(width: Int = RoutingTuning.workers, batchSize: Int = 4096) throws {
        flushPending { line in try? handleTransit(line) }
        // Stops tagged as such.
        for (id, tagged) in nodeTags {
            guard let kind = tagged.kind, let point = nodePoints[id] else { continue }
            stops[id * 4] = StopRow(kind: kind, modes: tagged.modes, station: nil, point: point, names: tagged.names)
        }
        for (id, tagged) in wayTags {
            guard let kind = tagged.kind, let point = centre(ofWay: id) else { continue }
            stops[id * 4 + 1] = StopRow(kind: kind, modes: tagged.modes, station: nil, point: point, names: tagged.names)
        }
        // A relation can come twice: once matched, once as a member another matched relation pulled in.
        relations.sort { $0.id != $1.id ? $0.id < $1.id : $0.members.count > $1.members.count }
        var seen = Set<Int64>()
        relations.removeAll { !seen.insert($0.id).inserted }
        // Route masters: the master of each route, and what its routes inherit.
        var masterOf: [Int64: Int64] = [:], masterTags: [Int64: [String: String]] = [:], areaOf: [Int64: Int64] = [:]
        for relation in relations where relation.tags["type"] == "route_master" || relation.tags["route_master"] != nil {
            masterTags[relation.id] = relation.tags
            for member in relation.members where member.type == 2 { masterOf[member.id] = masterOf[member.id] ?? relation.id }
        }
        // Stop areas: a station row named by the area (or its station), which its members point to.
        for relation in relations where relation.tags["public_transport"] == "stop_area" {
            var lat = 0.0, lon = 0.0, located = 0
            var names = OfflineNames(name: relation.tags["name"], ko: relation.tags["name:ko"], en: relation.tags["name:en"])
            var stationNames: OfflineNames?, modes: TransitModeSet = []
            for member in relation.members where member.type != 2 {
                guard let point = location(member) else { continue }
                lat += Double(point.lat); lon += Double(point.lon); located += 1
                if let tagged = taggedInfo(member) {
                    modes.formUnion(tagged.modes)
                    if tagged.isStation, stationNames == nil, !tagged.names.isEmpty { stationNames = tagged.names }
                }
            }
            guard located > 0 else { continue }
            if names.isEmpty, let stationNames { names = stationNames }
            let areaID = relation.id * 4 + 2
            stops[areaID] = StopRow(kind: .stopArea, modes: modes, station: nil,
                point: E7Point(lat: Int32((lat / Double(located)).rounded()), lon: Int32((lon / Double(located)).rounded())), names: names)
            counts.stopAreas += 1
            for member in relation.members where member.type != 2 {
                let id = member.id * 4 + Int64(member.type)
                areaOf[id] = areaOf[id] ?? areaID
                if stops[id] != nil, stops[id]!.station == nil { stops[id]!.station = areaID }
            }
        }
        // Lines.
        let insertLine = try writer.statement("INSERT INTO line VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
        let insertLineStop = try writer.statement("INSERT INTO line_stop VALUES(?,?,?,?,?,?)")
        var lineWays: [(Int64, Int64)] = []
        try writer.exec("BEGIN")
        // The relations are worked on in batches: each batch's lines are worked out side by side, then
        // written in relation order. Only one batch of finished geometry is held at a time, so memory
        // stays bounded by the batch, not by the number of relations (millions in a planet build) or
        // the number of workers. `stops` is only read while a batch is worked out and only written after.
        var batchStart = 0
        while batchStart < relations.count {
            let batch = relations[batchStart..<min(relations.count, batchStart + max(1, batchSize))]
            batchStart = batch.endIndex
            let prepared = ParallelWork.mapInOrder(Array(batch), width: width) { prepareLine($0) }
            for (relation, line) in zip(batch, prepared) {
                guard let line else { continue }
                let mode = line.mode
                counts.linesIn += 1
                var tags = relation.tags
                let master = masterOf[relation.id]
                let masterTags = master.flatMap { masterTags[$0] } ?? [:]
                for key in ["ref", "colour", "network", "operator", "name:ko", "name:en"] where tags[key] == nil { tags[key] = masterTags[key] }
                counts.missingStops += line.missingStops
                for (member, id, point) in line.stops {
                    if stops[id] == nil {
                        let tagged = taggedInfo(member)
                        stops[id] = StopRow(kind: member.role == .platform ? .platform : .member, modes: tagged?.modes ?? [], station: areaOf[id],
                                            point: point, names: tagged?.names ?? OfflineNames())
                    }
                    stops[id]!.modes.insert(mode.set)
                    if let station = stops[id]!.station { stops[station]?.modes.insert(mode.set) }
                }
                counts.missingWays += line.missingWays
                guard line.geometry != nil || !line.stops.isEmpty || !line.wayIDs.isEmpty else { counts.linesDropped += 1; continue }
                for way in Set(line.wayIDs) { lineWays.append((way, relation.id)) }
                let blob = try line.blob.get()
                try insertLine.run([.int(relation.id), .int(Int64(mode.rawValue)), .optionalInt(master), .text(tags["ref"]), .text(tags["name"]),
                    .text(tags["name:ko"]), .text(tags["name:en"]), .text(masterTags["name"]), .text(masterTags["name:ko"]),
                    .text(masterTags["name:en"]), .text(tags["from"]), .text(tags["to"]), .text(tags["colour"]), .text(tags["network"]),
                    .text(tags["operator"]), .optionalInt(line.length.map { Int64($0.rounded()) }), .blob(blob)])
                for (seq, entry) in line.stops.enumerated() {
                    let projected = line.projections[seq]
                    try insertLineStop.run([.int(relation.id), .int(Int64(seq)), .int(entry.id), .int(entry.member.role == .platform ? 2 : 1),
                        .optionalInt(projected.map { Int64($0.part) }), .optionalInt(projected.map { Int64($0.along.rounded()) })])
                }
                counts.lineStops += line.stops.count
                counts.linesByMode[String(describing: mode), default: 0] += 1
                lineBoxes += line.boxes
            }
        }
        // Ways in key order, so the table is written front to back.
        lineWays.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        let insertWay = try writer.statement("INSERT OR IGNORE INTO line_way VALUES(?,?)")
        for (way, line) in lineWays { try insertWay.run([.int(way), .int(line)]) }
        counts.lineWays = lineWays.count
        let insertStop = try writer.statement("INSERT INTO stop VALUES(?,?,?,?,?,?,?,?,?)")
        for id in stops.keys.sorted() {
            let stop = stops[id]!
            try insertStop.run([.int(id), .int(Int64(stop.kind.rawValue)), .int(Int64(stop.modes.rawValue)), .optionalInt(stop.station),
                .int(Int64(stop.point.lat)), .int(Int64(stop.point.lon)), .text(stop.names.name), .text(stop.names.ko), .text(stop.names.en)])
        }
        counts.stops = stops.count
        try writer.exec("COMMIT")
        // What only the transit stream needed.
        nodePoints = [:]; nodeTags = [:]; wayPoints = []; wayRanges = [:]; wayTags = [:]; relations = []
    }

    /// One box per 32 vertices of a line (neighbouring chunks share their joining vertex); a chunk across
    /// the antimeridian gets two boxes, the second under the negative id.
    static func chunkBoxes(line: Int64, _ parts: [[E7Point]]) -> [(Int64, OfflineRoadBounds)] {
        var boxes: [(Int64, OfflineRoadBounds)] = []
        var chunk: Int64 = 0
        for part in parts {
            var start = 0
            while start < part.count - 1 || (part.count == 1 && start == 0) {
                let end = min(part.count, start + 33)
                let points = part[start..<end]
                let id = line << 12 | (chunk & 0xFFF)
                let lats = points.map(\.lat), lons = points.map(\.lon)
                if Int64(lons.max()!) - Int64(lons.min()!) > OfflineRoadGeometry.halfTurn {
                    let split = OfflineRoadGeometry.antimeridianBoxes(lats: lats, lons: lons)
                    boxes.append((id, split[0])); boxes.append((-id, split[1]))
                } else {
                    boxes.append((id, OfflineRoadBounds(minLat: lats.min()!, maxLat: lats.max()!, minLon: lons.min()!, maxLon: lons.max()!)))
                }
                chunk += 1
                start = end - 1
                if part.count == 1 { break }
            }
        }
        return boxes
    }

    // MARK: - Places (GeoJSON text sequence)

    enum Parsed {
        case place(PlaceRow), airport(OfflineAirport), unnamed, minor, unclassified, invalid
    }
    struct PlaceRow {
        var osm: Int64, placeClass: OfflinePlaceClass, rank: Int, point: E7Point, area: Int, population: Int?, wikidata: String?
        var names: OfflineNames, flags: Int, footprint: [UInt8]?, box: E7Box
    }
    public static let regionFlag = 1, pointOnlyFlag = 2
    /// The most vertices an outline is kept with: a containing area's outline (`feedAreas`) is kept
    /// finer, since whether a spot is inside it is all it is asked.
    public static let footprintVertices = 512, areaFootprintVertices = 2_048
    private var airports: [OfflineAirport] = []
    private var placeBatch: [[UInt8]] = []
    /// Whether the features fed now are the area stage's.
    private var areaStage = false

    /// The area stage, after every place: outlines of islands, archipelagos, protected areas and
    /// administrative areas (`OfflinePlaceClass.area`), as GeoJSON text sequence. Each is stored only as
    /// one of those classes, whatever else it is tagged, and never when the place stage stored its object.
    public func feedAreas(_ data: Data) throws {
        if !areaStage {
            flushPending { line in placeBatch.append(Array(line)) }
            try flushPlaces()
            areaStage = true
        }
        try feedPlaces(data)
    }

    public func feedPlaces(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            try lines(raw) { line in
                if !line.isEmpty { placeBatch.append(Array(line)) }
            }
        }
        if placeBatch.count >= 20_000 { try flushPlaces() }
    }

    /// Parses the waiting features on every core, then stages them in order.
    private func flushPlaces() throws {
        guard !placeBatch.isEmpty else { return }
        let batch = placeBatch, area = areaStage
        placeBatch.removeAll(keepingCapacity: true)
        let pointer = UnsafeMutablePointer<Parsed>.allocate(capacity: batch.count)
        pointer.initialize(repeating: .invalid, count: batch.count)
        defer { pointer.deinitialize(count: batch.count); pointer.deallocate() }
        // Each slice writes only its own indices.
        nonisolated(unsafe) let target = pointer
        let slices = max(1, min(batch.count, ProcessInfo.processInfo.activeProcessorCount * 4))
        DispatchQueue.concurrentPerform(iterations: slices) { slice in
            var index = slice
            while index < batch.count {
                target[index] = Self.parseFeature(batch[index], area: area)
                index += slices
            }
        }
        let results = Array(UnsafeBufferPointer(start: pointer, count: batch.count))
        let insert = try writer.statement("INSERT INTO stage.place_stage VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
        try writer.exec("BEGIN")
        for result in results {
            counts.featuresIn += 1
            switch result {
            case .place(let row):
                let h = OfflineRoadGeometry.hilbert(lat: row.point.lat, lon: row.point.lon)
                try insert.run([.int(Int64(h)), .int(row.osm), .int(Int64(row.placeClass.rawValue)), .int(Int64(row.rank)),
                    .int(Int64(row.point.lat)), .int(Int64(row.point.lon)), .int(Int64(row.area)), .optionalInt(row.population.map(Int64.init)),
                    .text(row.wikidata), .text(row.names.name), .text(row.names.ko), .text(row.names.en), .int(Int64(row.flags)),
                    .blob(row.footprint), .int(row.box.south), .int(row.box.west), .int(row.box.north), .int(row.box.east),
                    .text(Self.encodeOther(row.names.other))])
                counts.places += 1
                if area { counts.areas += 1 }
                if row.placeClass.isLandmark { counts.landmarks += 1 }
                if row.flags & Self.regionFlag != 0 { counts.regions += 1 }
            case .airport(let airport): airports.append(airport); counts.airports += 1
            case .unnamed: counts.droppedUnnamed += 1
            case .minor: counts.droppedMinor += 1
            case .unclassified: counts.droppedUnclassified += 1
            case .invalid: counts.droppedInvalid += 1
            }
        }
        try writer.exec("COMMIT")
    }

    /// One feature as stored. `area`: a feature of the area stage (`feedAreas`), which is an outline of
    /// one of `OfflinePlaceClass.area`'s classes or nothing.
    static func parseFeature(_ bytes: [UInt8], area areaStage: Bool = false) -> Parsed {
        var data = bytes[...]
        // A record separator (RFC 8142) may lead the line.
        while let first = data.first, first == 0x1E || first == 0x20 { data = data.dropFirst() }
        guard let object = try? JSONSerialization.jsonObject(with: Data(data)) as? [String: Any],
              let properties = object["properties"] as? [String: Any], let geometry = object["geometry"] as? [String: Any],
              let type = properties["@type"] as? String, let rawID = (properties["@id"] as? NSNumber)?.int64Value else { return .invalid }
        let typeCode: Int64 = type == "node" ? 0 : type == "way" ? 1 : type == "relation" ? 2 : 3
        guard typeCode < 3 else { return .invalid }
        func tag(_ key: String) -> String? { (properties[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let areaClass = areaStage ? OfflinePlaceClass.area(tag) : nil
        if areaStage, areaClass == nil { return .unclassified }
        // Geometry: a point, or rings (the first of each polygon its outer ring).
        var parts: [E7Part] = [], point: E7Point?
        func e7(_ pair: Any) -> E7Point? {
            guard let values = pair as? [NSNumber], values.count >= 2 else { return nil }
            let lon = values[0].doubleValue, lat = values[1].doubleValue
            guard abs(lat) <= 90, abs(lon) <= 180 else { return nil }
            return E7Point(latitude: lat, longitude: lon)
        }
        func polygon(_ rings: Any) {
            for (index, ring) in ((rings as? [Any]) ?? []).enumerated() {
                let points = ((ring as? [Any]) ?? []).compactMap(e7)
                if points.count >= 4 { parts.append(E7Part(points: points, inner: index > 0)) }
            }
        }
        switch geometry["type"] as? String {
        case "Point": point = geometry["coordinates"].flatMap(e7)
        case "Polygon": polygon(geometry["coordinates"] as Any)
        case "MultiPolygon": for item in (geometry["coordinates"] as? [Any]) ?? [] { polygon(item) }
        default: return .invalid
        }
        guard point != nil || parts.contains(where: { !$0.inner }) else { return .invalid }
        // An area names what its outline holds: one mapped as a point names nothing.
        if areaStage, parts.isEmpty { return .unclassified }
        let other = OfflineNames.otherNames(properties.compactMap { key, value in (value as? String).map { (key: key, value: $0) } })
        let names = OfflineNames(name: tag("name"), ko: tag("name:ko"), en: tag("name:en"), other: other)
        // Kept for a name of its own, in Korean or in English: one named only in other languages is left
        // out, as it always was, so the rows Korean and English readers read stay the same.
        let named = names.name != nil || names.ko != nil || names.en != nil
        let key = rawID * 4 + typeCode
        let area = parts.isEmpty ? 0 : OfflinePlaceGeometry.area(parts)
        let simplified = parts.isEmpty ? nil
            : OfflinePlaceGeometry.simplifyFootprint(parts, area: area, maximum: areaStage ? areaFootprintVertices : footprintVertices)
        let representative = simplified.flatMap(OfflinePlaceGeometry.representativePoint) ?? point ?? OfflinePlaceGeometry.centroid(parts)
        guard let representative else { return .invalid }
        let footprint = try? simplified.map(OfflinePlaceGeometry.encode)
        let box = simplified.flatMap { OfflinePlaceGeometry.bounds($0.flatMap(\.points)) }
            ?? E7Box(south: Int64(representative.lat), west: Int64(representative.lon), north: Int64(representative.lat), east: Int64(representative.lon))

        if !areaStage, tag("aeroway") == "aerodrome" {
            let iata = tag("iata"), icao = tag("icao")
            guard iata != nil || icao != nil || named else { return .unnamed }
            return .airport(OfflineAirport(id: key, point: representative, iata: iata, icao: icao, names: names,
                kind: tag("aerodrome:type"), areaSquareMetres: Int(area.rounded()), footprint: simplified))
        }
        guard let placeClass = areaClass ?? OfflinePlaceClass.of(tag) else { return .unclassified }
        guard named else { return .unnamed }
        let wikidata = tag("wikidata")
        let minor = tag("memorial") == "plaque" || tag("memorial") == "stolperstein" || tag("historic") == "wayside_cross"
            || tag("historic") == "boundary_stone"
        if wikidata == nil, minor || placeClass == .artwork { return .minor }
        // How well known: links to Wikidata and Wikipedia, translations, a sightseeing tag, size.
        var rank = 0.0
        if wikidata != nil { rank += 25 }
        if tag("wikipedia") != nil { rank += 10 }
        let translations = properties.keys.filter { $0.hasPrefix("name:") }.count
        rank += Double(min(25, 3 * translations))
        if ["attraction", "museum", "zoo", "theme_park", "aquarium"].contains(tag("tourism") ?? "") { rank += 20 }
        if ["castle", "monument", "memorial", "ruins", "archaeological_site"].contains(tag("historic") ?? "") { rank += 15 }
        if tag("heritage") != nil { rank += 10 }
        if area > 100 { rank += 20 * min(1, log10(area / 100) / 5) }
        if minor { rank -= 15 }
        var flags = 0
        if area > 10_000_000 { flags |= regionFlag }
        if simplified == nil { flags |= pointOnlyFlag }
        let population = tag("population").flatMap { Int($0.filter(\.isNumber)) }
        return .place(PlaceRow(osm: key, placeClass: placeClass, rank: Int(max(0, min(100, rank)).rounded()), point: representative,
            area: Int(area.rounded()), population: population, wikidata: wikidata, names: names, flags: flags, footprint: footprint, box: box))
    }

    // MARK: - Names in other languages

    /// The names of places and airports in the languages of `OfflineNames.otherLanguages`, by the
    /// OpenStreetMap key a place row (`place.osm`) or an airport (`airport.id`) has.
    static let placeNameTable = "CREATE TABLE IF NOT EXISTS place_name(osm INTEGER NOT NULL, lang TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(osm, lang)) WITHOUT ROWID"
    /// The meta key listing the languages `place_name` holds, comma-separated in code order.
    public static let nameLanguagesKey = "name_languages"

    static func encodeOther(_ other: [String: String]?) -> String? {
        guard let other, !other.isEmpty else { return nil }
        return other.sorted { $0.key < $1.key }.map { "\($0.key)\u{1F}\($0.value)" }.joined(separator: "\u{1E}")
    }
    static func decodeOther(_ text: String) -> [(String, String)] {
        text.split(separator: "\u{1E}").compactMap { pair in
            let parts = pair.split(separator: "\u{1F}", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
    }

    /// The OpenStreetMap key of one OPL line (`osmium cat -f opl`) and its names in the languages of
    /// `OfflineNames.otherLanguages`; nil for a line with none.
    public static func otherNames(oplLine line: UnsafeBufferPointer<UInt8>) -> (key: Int64, names: [String: String])? {
        guard line.count > 1 else { return nil }
        let typeCode: Int64
        switch line[0] {
        case UInt8(ascii: "n"): typeCode = 0
        case UInt8(ascii: "w"): typeCode = 1
        case UInt8(ascii: "r"): typeCode = 2
        default: return nil
        }
        var cursor = 1, id: Int64 = 0
        while cursor < line.count, line[cursor] >= 48, line[cursor] <= 57 { id = id * 10 + Int64(line[cursor] - 48); cursor += 1 }
        guard cursor > 1 else { return nil }
        var names: [String: String] = [:]
        fields(line) { letter, start, end in
            guard letter == UInt8(ascii: "T"), let tags = decodeTags(line, start, end) else { return }
            names = OfflineNames.otherNames(tags.map { (key: $0.0, value: $0.1) })
        }
        return names.isEmpty ? nil : (id * 4 + typeCode, names)
    }

    /// Adds names in other languages to a store built without them, by OpenStreetMap key, keeping only
    /// those of keys a place row or an airport has; every other row and column stays as it was. Writes
    /// `<store>.part` with the list of languages, checks that it opens, and only then replaces the store.
    /// The build id stays: Korean and English readers read the same names as before, and their kept spot
    /// names, landmarks and airports stay current. A reader of another language names again because what
    /// its names depend on (`OfflinePlaceStore.namesID`) now lists that language. Filling the same store
    /// again with other names in the same languages is not seen by such a reader; build a new store for
    /// that. Returns the names kept, by language.
    @discardableResult
    public static func addOtherNames(_ store: URL, names: [(key: Int64, language: String, name: String)], source: String,
                                     temporaryFolder: URL) throws -> [String: Int] {
        let files = FileManager.default
        let part = URL(fileURLWithPath: store.path + ".part")
        if files.fileExists(atPath: part.path) { try files.removeItem(at: part) }
        try files.copyItem(at: store, to: part)
        do {
            let writer = try PlaceSQLite(part, temporaryFolder: temporaryFolder)
            try writer.exec("BEGIN")
            try writer.exec("DROP TABLE IF EXISTS place_name")
            try writer.exec(placeNameTable)
            try writer.exec("CREATE TEMP TABLE given(osm INTEGER NOT NULL, lang TEXT NOT NULL, name TEXT NOT NULL)")
            let insert = try writer.statement("INSERT INTO given VALUES(?,?,?)")
            for item in names where OfflineNames.otherLanguages.contains(item.language) && !item.name.isEmpty {
                try insert.run([.int(item.key), .text(item.language), .text(item.name)])
            }
            try writer.exec("""
                INSERT OR IGNORE INTO place_name SELECT osm, lang, name FROM given g
                WHERE EXISTS (SELECT 1 FROM place WHERE place.osm = g.osm) OR EXISTS (SELECT 1 FROM airport WHERE airport.id = g.osm)
                ORDER BY osm, lang
                """)
            var kept: [String: Int] = [:]
            try writer.each("SELECT lang, count(*) FROM place_name GROUP BY lang ORDER BY lang") { row in
                if case .string(let code) = row.value(0) { kept[code] = Int(row.int(1)) }
            }
            let meta = try writer.statement("INSERT OR REPLACE INTO meta VALUES(?,?)")
            for (key, value) in [("other_names_source", source), (nameLanguagesKey, kept.keys.sorted().joined(separator: ","))] {
                try meta.run([.text(key), .text(value)])
            }
            try writer.exec("COMMIT")
            try writer.exec("ANALYZE place_name")
            try writer.close()
            _ = try OfflinePlaceStore.open(part)
            try files.removeItem(at: store)
            try files.moveItem(at: part, to: store)
            return kept
        } catch {
            try? files.removeItem(at: part)
            throw error
        }
    }

    // MARK: - Finish

    /// Places in Hilbert order, airports, the R*Trees, statistics and the description, `complete=1`
    /// last; then `<store>.part` becomes the store.
    @discardableResult public func finish(meta: [String: String]) throws -> Counts {
        flushPending { line in placeBatch.append(Array(line)) }
        try flushPlaces()
        try writer.exec("BEGIN")
        let insertAirport = try writer.statement("INSERT OR IGNORE INTO airport VALUES(?,?,?,?,?,?,?,?,?,?,?)")
        let insertName = try writer.statement("INSERT OR IGNORE INTO place_name VALUES(?,?,?)")
        let airportBox = try writer.statement("INSERT OR IGNORE INTO airport_box VALUES(?,?,?,?,?)")
        for airport in airports.sorted(by: { $0.id < $1.id }) {
            let blob = try airport.footprint.map(OfflinePlaceGeometry.encode)
            try insertAirport.run([.int(airport.id), .int(Int64(airport.point.lat)), .int(Int64(airport.point.lon)), .text(airport.iata),
                .text(airport.icao), .text(airport.names.name), .text(airport.names.ko), .text(airport.names.en), .text(airport.kind),
                .int(Int64(airport.areaSquareMetres)), .blob(blob)])
            for (language, name) in (airport.names.other ?? [:]).sorted(by: { $0.key < $1.key }) { try insertName.run([.int(airport.id), .text(language), .text(name)]) }
            let box = airport.footprint.flatMap { OfflinePlaceGeometry.bounds($0.flatMap(\.points)) }
                ?? E7Box(south: Int64(airport.point.lat), west: Int64(airport.point.lon), north: Int64(airport.point.lat), east: Int64(airport.point.lon))
            try airportBox.run([.int(airport.id), .int(box.west), .int(box.east), .int(box.south), .int(box.north)])
        }
        airports = []
        // Places, renumbered in Hilbert order so neighbours share pages; an object staged twice (by the
        // place stage and again by the area stage) keeps the row staged first.
        let insertPlace = try writer.statement("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
        var boxes: [(E7Box, Int32)] = []   // box, class << 8 | rank
        // A copy dropped is always the area stage's, which is never a landmark.
        try writer.each("SELECT flags FROM stage.place_stage WHERE rowid NOT IN (SELECT min(rowid) FROM stage.place_stage GROUP BY osm)") { row in
            counts.droppedDuplicate += 1; counts.places -= 1; counts.areas -= 1
            if row.int(0) & Int64(Self.regionFlag) != 0 { counts.regions -= 1 }
        }
        try writer.each("SELECT osm, class, rank, lat, lon, area_m2, population, wikidata, name, name_ko, name_en, flags, footprint, s, w, n, e, other FROM stage.place_stage WHERE rowid IN (SELECT min(rowid) FROM stage.place_stage GROUP BY osm) ORDER BY h, osm") { row in
            let id = Int64(boxes.count + 1)
            try insertPlace.run([.int(id)] + (0..<13).map { row.value($0) })
            if case .string(let text) = row.value(17) {
                for (language, name) in Self.decodeOther(text) { try insertName.run([.int(row.int(0)), .text(language), .text(name)]) }
            }
            boxes.append((E7Box(south: row.int(13), west: row.int(14), north: row.int(15), east: row.int(16)), Int32(row.int(1) << 8 | row.int(2))))
        }
        try writer.exec("COMMIT")
        try writer.exec("DETACH DATABASE stage")
        try? FileManager.default.removeItem(at: stageURL)
        // The R*Trees, after the rows.
        try writer.exec("BEGIN")
        let placeBox = try writer.statement("INSERT INTO place_box VALUES(?,?,?,?,?,?,?)")
        for (index, (box, word)) in boxes.enumerated() {
            try placeBox.run([.int(Int64(index + 1)), .int(box.west), .int(box.east), .int(box.south), .int(box.north),
                              .int(Int64(word >> 8)), .int(Int64(word & 0xFF))])
        }
        boxes = []
        let stopBox = try writer.statement("INSERT INTO stop_box VALUES(?,?,?,?,?)")
        for id in stops.keys.sorted() {
            let point = stops[id]!.point
            try stopBox.run([.int(id), .int(Int64(point.lon)), .int(Int64(point.lon)), .int(Int64(point.lat)), .int(Int64(point.lat))])
        }
        stops = [:]
        let lineBox = try writer.statement("INSERT INTO line_box VALUES(?,?,?,?,?)")
        for (id, box) in lineBoxes {
            try lineBox.run([.int(id), .int(Int64(box.minLon)), .int(Int64(box.maxLon)), .int(Int64(box.minLat)), .int(Int64(box.maxLat))])
        }
        lineBoxes = []
        try writer.exec("""
            CREATE INDEX line_stop_by_stop ON line_stop(stop);
            CREATE INDEX airport_by_iata ON airport(iata);
            CREATE INDEX airport_by_icao ON airport(icao);
            CREATE INDEX place_by_osm ON place(osm);
            """)
        try writer.exec("COMMIT")
        try writer.exec("ANALYZE")
        var all = meta
        all["format"] = Self.format
        all["lines"] = String(counts.lines)
        for mode in OfflineTransitMode.allCases { all["lines_\(mode)"] = String(counts.linesByMode[String(describing: mode)] ?? 0) }
        all["line_stops"] = String(counts.lineStops); all["line_ways"] = String(counts.lineWays)
        all["stops"] = String(counts.stops); all["stop_areas"] = String(counts.stopAreas)
        all["places"] = String(counts.places); all["landmarks"] = String(counts.landmarks); all["regions"] = String(counts.regions)
        all["airports"] = String(counts.airports); all["areas"] = String(counts.areas)
        var languages: [String] = []
        try writer.each("SELECT DISTINCT lang FROM place_name ORDER BY lang") { if case .string(let code) = $0.value(0) { languages.append(code) } }
        all[Self.nameLanguagesKey] = languages.joined(separator: ",")
        let countsText = ["lines", "line_stops", "line_ways", "stops", "places", "landmarks", "airports"].map { "\($0)=\(all[$0]!)" }.joined(separator: ",")
        let digest = SHA256.hash(data: Data("\(Self.format)|\(all["source_md5"] ?? "")|\(all["osm_base"] ?? "")|\(countsText)".utf8))
        all["build_id"] = digest.map { String(format: "%02x", $0) }.joined()
        all.removeValue(forKey: "complete")
        try writer.exec("BEGIN")
        let insertMeta = try writer.statement("INSERT OR REPLACE INTO meta VALUES(?,?)")
        for (key, value) in all.sorted(by: { $0.key < $1.key }) + [("complete", "1")] { try insertMeta.run([.text(key), .text(value)]) }
        try writer.exec("COMMIT")
        try writer.close()
        let files = FileManager.default
        if files.fileExists(atPath: store.path) { try files.removeItem(at: store) }
        try files.moveItem(at: partURL, to: store)
        return counts
    }

    /// Removes the unfinished store and the staging file.
    public func discard() {
        try? writer.close()
        try? FileManager.default.removeItem(at: partURL)
        try? FileManager.default.removeItem(at: stageURL)
    }
}

// MARK: - Writing SQLite

/// The writer's connection: one file, written once, front to back, with nothing to roll back.
final class PlaceSQLite {
    private var db: OpaquePointer?
    private var statements: [String: Statement] = [:]
    let url: URL

    enum Value {
        case int(Int64), real(Double), string(String), bytes([UInt8]), null
        static func text(_ value: String?) -> Value { value.map(Value.string) ?? .null }
        static func blob(_ value: [UInt8]?) -> Value { value.map(Value.bytes) ?? .null }
        static func optionalInt(_ value: Int64?) -> Value { value.map(Value.int) ?? .null }
    }

    final class Statement {
        let raw: OpaquePointer
        unowned let owner: PlaceSQLite
        /// Set when the connection closes, which finalizes every statement first.
        var finalized = false
        init(_ raw: OpaquePointer, owner: PlaceSQLite) { self.raw = raw; self.owner = owner }
        deinit { if !finalized { sqlite3_finalize(raw) } }
        func bind(_ values: [Value]) {
            sqlite3_reset(raw)
            for (index, value) in values.enumerated() {
                let position = Int32(index + 1)
                switch value {
                case .int(let number): sqlite3_bind_int64(raw, position, number)
                case .real(let number): sqlite3_bind_double(raw, position, number)
                case .string(let text): sqlite3_bind_text(raw, position, text, -1, transient)
                case .bytes(let bytes): bytes.withUnsafeBytes { _ = sqlite3_bind_blob(raw, position, $0.baseAddress, Int32($0.count), transient) }
                case .null: sqlite3_bind_null(raw, position)
                }
            }
        }
        func run(_ values: [Value]) throws {
            bind(values)
            guard sqlite3_step(raw) == SQLITE_DONE else { throw OfflinePlaceStoreBuilder.BuildError.io(owner.message) }
        }
    }

    struct Row {
        let raw: OpaquePointer
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(raw, column) }
        func value(_ column: Int32) -> Value {
            switch sqlite3_column_type(raw, column) {
            case SQLITE_INTEGER: return .int(sqlite3_column_int64(raw, column))
            case SQLITE_FLOAT: return .real(sqlite3_column_double(raw, column))
            case SQLITE_TEXT: return .string(String(cString: sqlite3_column_text(raw, column)))
            case SQLITE_BLOB:
                let count = Int(sqlite3_column_bytes(raw, column))
                guard count > 0, let bytes = sqlite3_column_blob(raw, column) else { return .bytes([]) }
                return .bytes(Array(UnsafeRawBufferPointer(start: bytes, count: count)))
            default: return .null
            }
        }
    }

    init(_ url: URL, temporaryFolder: URL) throws {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db); db = nil
            throw OfflinePlaceStoreBuilder.BuildError.io(url.path)
        }
        try exec("PRAGMA page_size=16384")
        try exec("PRAGMA journal_mode=OFF")
        try exec("PRAGMA synchronous=OFF")
        try exec("PRAGMA locking_mode=EXCLUSIVE")
        try exec("PRAGMA cache_size=-1048576")
        try? exec("PRAGMA temp_store_directory='\(temporaryFolder.path.replacingOccurrences(of: "'", with: "''"))'")
    }
    deinit { try? close() }

    var message: String { db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? url.path }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw OfflinePlaceStoreBuilder.BuildError.io(message) }
    }

    /// A prepared statement, kept for the life of the connection.
    func statement(_ sql: String) throws -> Statement {
        if let statement = statements[sql] { return statement }
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let raw else {
            sqlite3_finalize(raw); throw OfflinePlaceStoreBuilder.BuildError.io(message)
        }
        let statement = Statement(raw, owner: self)
        statements[sql] = statement
        return statement
    }

    func each(_ sql: String, _ body: (Row) throws -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let raw else {
            sqlite3_finalize(raw); throw OfflinePlaceStoreBuilder.BuildError.io(message)
        }
        defer { sqlite3_finalize(raw) }
        while true {
            let status = sqlite3_step(raw)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw OfflinePlaceStoreBuilder.BuildError.io(message) }
            try body(Row(raw: raw))
        }
    }

    func close() throws {
        for statement in statements.values where !statement.finalized { sqlite3_finalize(statement.raw); statement.finalized = true }
        statements = [:]
        guard let db else { return }
        guard sqlite3_close(db) == SQLITE_OK else { throw OfflinePlaceStoreBuilder.BuildError.io(url.path) }
        self.db = nil
    }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
