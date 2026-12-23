import CSQLite
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation

/// A box in integer 1e-7 degrees.
public struct E7Box: Equatable, Hashable, Sendable, Codable {
    public var south: Int64, west: Int64, north: Int64, east: Int64
    public init(south: Int64, west: Int64, north: Int64, east: Int64) {
        self.south = south; self.west = west; self.north = north; self.east = east
    }
    public static let world = E7Box(south: -900_000_000, west: -1_800_000_000, north: 900_000_000, east: 1_800_000_000)

    /// The box an area's title names, digit for digit: each of its `overpass` numbers (five decimals)
    /// read with integer arithmetic, so the box asked of the store is the box the title claims.
    public init?(_ box: OpenStreetMapAreas.Box) { self.init(values: box.overpass) }

    /// "s,w,n,e" in decimal degrees (at most seven decimals) or, with `e7`, in integer 1e-7 degrees.
    init?(values: String, e7: Bool = false) {
        let parts = values.split(separator: ",", omittingEmptySubsequences: false).map { e7 ? Int64($0.trimmingCharacters(in: .whitespaces)) : Self.decimal($0) }
        guard parts.count == 4, let s = parts[0], let w = parts[1], let n = parts[2], let e = parts[3] else { return nil }
        self.init(south: s, west: w, north: n, east: e)
    }

    static func decimal<S: StringProtocol>(_ text: S) -> Int64? {
        let bytes = Array(text.trimmingCharacters(in: .whitespaces).utf8)
        return bytes.withUnsafeBufferPointer { OfflineRoadStoreBuilder.e7($0, 0, $0.count, limit: 1_800_000_000).map(Int64.init) }
    }

    var metaValue: String { "\(south),\(west),\(north),\(east)" }
    func contains(_ other: E7Box) -> Bool {
        other.south >= south && other.north <= north && other.west >= west && other.east <= east
    }
}

/// The offline road store: every way the public-server query can return, for the whole area it was
/// built for, kept in compressed blocks of nearby whole ways under an R*Tree each for streets, main
/// roads and railways, and ferry crossings (`OfflineRoadStoreBuilder`).
///
/// An area is answered with the document the public server would give for the same query, so the
/// same parser turns either into the same network. It is read-only, opened per answer, and never
/// mapped into memory: a store on a drive unplugged mid-read gives an error, not a crash.
public struct OfflineRoadStore: Sendable, Equatable {
    public let url: URL
    public let buildID: String
    /// The time of the OpenStreetMap data, as the planet file's header gave it.
    public let osmBase: String
    public let coverage: E7Box
    public let sizeBytes: Int64

    public static let fileName = "journey-world-roads.sqlite"
    /// The path chosen in Settings; empty for the first known store that opens.
    public static let locationKey = "recall.osm.offlineStore.v1"
    /// Paths of stores the build tool made (`JourneyTool build-road-store`).
    public static let registryKey = "recall.osm.offlineStores.v1"
    /// Whether areas the store does not hold may be taken from the internet at all (Settings' "오프라인 지도에
    /// 없으면 인터넷에서 받기"); on unless turned off. Off, nothing is asked of the hosted road pack or of the
    /// public server. On, the pack is used without asking and the public server only after the owner agreed.
    public static let publicServerKey = "recall.osm.publicServer.v1"
    /// Where a store built for this Mac is looked for: the app's folder in Application Support, or the one
    /// it had before the rename while only that one holds a store (such a store is large, so it is not copied).
    public static var macLocation: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let current = support.appending(path: "Trailback/OfflineRoads/\(fileName)")
        let earlier = support.appending(path: "Journey/OfflineRoads/\(fileName)")
        return !FileManager.default.fileExists(atPath: current.path) && FileManager.default.fileExists(atPath: earlier.path) ? earlier : current
    }

    public enum Unavailable: Error, Equatable, Sendable {
        /// Not there: the drive is not connected, or the file was never built or was moved.
        case missing
        /// macOS has not allowed this app to read that drive or folder.
        case permission
        /// Not a road store, or one of a format this build cannot read.
        case notAStore
        /// A build that did not finish.
        case incomplete
        /// Reading failed part way (a drive unplugged, damaged data).
        case io
    }

    public struct Limits: Sendable {
        public var maxWays = 250_000, maxNodes = 499_999, maxBytes = OpenStreetMapAreas.maximumBytes
        public init(maxWays: Int = 250_000, maxNodes: Int = 499_999, maxBytes: Int = OpenStreetMapAreas.maximumBytes) {
            self.maxWays = maxWays; self.maxNodes = maxNodes; self.maxBytes = maxBytes
        }
        public static let standard = Limits()
    }

    /// Opens the store and reads its description; nothing else is read.
    public static func open(_ url: URL) throws -> OfflineRoadStore {
        let connection = try Connection(url)
        let meta = try connection.meta()
        guard meta["format"] == "1" else { throw Unavailable.notAStore }
        guard meta["complete"] == "1" else { throw Unavailable.incomplete }
        guard let coverage = meta["coverage"].flatMap({ E7Box(values: $0, e7: true) }) else { throw Unavailable.notAStore }
        guard let size = WindowsFileGuard.fileSize(atPath: url.path) else { throw Unavailable.missing }
        return OfflineRoadStore(url: url, buildID: meta["build_id"] ?? "", osmBase: meta["osm_base"] ?? "", coverage: coverage,
            sizeBytes: size)
    }

    /// Whether the store holds the whole of the area: its box and each of its parts.
    public func covers(_ area: OpenStreetMapAreas.Area) -> Bool {
        ([area.box] + area.parts).allSatisfy { E7Box($0).map(coverage.contains) ?? false }
    }

    /// The boxes an area asks for: a ferry batch asks only for its members.
    static func boxes(_ area: OpenStreetMapAreas.Area) throws -> [E7Box] {
        try (area.ferries && !area.parts.isEmpty ? area.parts : [area.box]).map { box in
            guard let e7 = E7Box(box) else { throw Unavailable.notAStore }
            return e7
        }
    }

    static func groups(_ area: OpenStreetMapAreas.Area) -> [OfflineRoadGroup] {
        area.ferries ? [.ferry] : area.allStreets ? [.street, .main, .ferry] : [.main, .ferry]
    }

    /// The area as an OpenStreetMap XML document in the public server's layout: the ways the query
    /// for it asks for (any node inside the closed box, or any segment across it) and every node of
    /// them, nodes then ways. `OpenStreetMapAreas.TooLarge` when it holds more than one document may
    /// carry, so it is asked for in quarters as with the server. Stops with `CancellationError` when the
    /// task running it is cancelled.
    ///
    /// The ways and nodes are the server's, but in id order where the server sends them in its own
    /// quadtile order: the network parsed from either holds the same ways, in a different array order.
    public func osmXML(for area: OpenStreetMapAreas.Area, limits: Limits = .standard) throws -> Data {
        let boxes = try Self.boxes(area)
        let connection = try Connection(url)
        var blockIDs = Set<Int64>()
        for group in Self.groups(area) {
            for box in boxes { blockIDs.formUnion(try connection.blocks(in: group.tree, box)) }
        }
        return try Self.collect(blockIDs.sorted(), boxes: boxes, limits: limits) { try connection.block($0) }.document(osmBase: osmBase)
    }

    /// What the blocks hold of the boxes, gathered in the order of `blocks`: the one loop the store and a
    /// hosted pack (`HostedRoadPack`) both answer with, so the same blocks in the same order give the same
    /// document and stop at the same limit. `read` gives one block as stored (its raw size and its
    /// compressed bytes); it is called on the calling thread, one block at a time, in order.
    static func collect<Block>(_ blocks: [Block], boxes: [E7Box], limits: Limits, read: (Block) throws -> (Int, Data)) throws -> Collector {
        var collector = Collector(boxes: boxes, limits: limits)
        // A few blocks at a time are read in turn and decoded side by side; what they hold is then added
        // in block order, first way wins, with the limits checked as it goes, and a block that could not
        // be read stops the work after the blocks before it, as reading them one at a time does.
        let window = RoutingTuning.workers > 1 ? RoutingTuning.workers * 4 : 1
        var start = 0
        while start < blocks.count {
            var taken: [(Int, Data)] = []
            var stop: (any Error)?
            for block in blocks[start..<min(start + window, blocks.count)] {
                if Task.isCancelled { stop = CancellationError(); break }
                do { taken.append(try read(block)) } catch { stop = error; break }
            }
            let decoded = ParallelWork.mapInOrder(taken) { block in Collector.decode(rawSize: block.0, block.1, boxes: boxes) }
            for block in decoded { try collector.add(block) }
            if let stop { throw stop }
            start += window
        }
        return collector
    }

    // MARK: Reading blocks

    struct Way { let tags: [(ArraySlice<UInt8>, ArraySlice<UInt8>)]; let nodes: [Int64] }
    struct Node { let lat: Int32, lon: Int32; let tags: [(ArraySlice<UInt8>, ArraySlice<UInt8>)] }

    struct Collector {
        let boxes: [E7Box], limits: Limits
        var ways: [Int64: Way] = [:]
        var nodes: [Int64: Node] = [:]

        init(boxes: [E7Box], limits: Limits) { self.boxes = boxes; self.limits = limits }

        /// A way of a block that meets the boxes, with its nodes' places and tags.
        struct DecodedWay {
            let id: Int64, tags: [(ArraySlice<UInt8>, ArraySlice<UInt8>)], ids: [Int64], lats: [Int32], lons: [Int32]
            let nodeTags: [Int: [(ArraySlice<UInt8>, ArraySlice<UInt8>)]]
        }
        /// The ways of one block that meet the boxes, in the block's order, up to the point where reading
        /// it failed (`failure`).
        struct Decoded {
            var ways: [DecodedWay] = []
            var failure: (any Error)?
        }

        /// One block's bytes read on their own: nothing of the collector is used, so blocks can be read
        /// side by side and added in order.
        static func decode(rawSize: Int, _ data: Data, boxes: [E7Box]) -> Decoded {
            var decoded = Decoded()
            do {
                let raw = try data.withUnsafeBytes { try OfflineRoadBytes.unlz4($0, rawSize: rawSize) }
                var reader = OfflineRoadBytes.Reader(raw)
                let count = try reader.count(BlockPacker.maximumWays * 64)
                var wayID: Int64 = 0
                var ids: [Int64] = [], lats: [Int32] = [], lons: [Int32] = []
                for index in 0..<count {
                    if index & 4095 == 4095 { try Task.checkCancellation() }
                    wayID &+= try reader.zigzag()
                    let tags = try Self.tags(&reader)
                    let nodeCount = try reader.count(raw.count)
                    ids.removeAll(keepingCapacity: true); lats.removeAll(keepingCapacity: true); lons.removeAll(keepingCapacity: true)
                    var id: Int64 = 0, lat: Int64 = 0, lon: Int64 = 0
                    for _ in 0..<nodeCount {
                        id &+= try reader.zigzag(); lat += try reader.zigzag(); lon += try reader.zigzag()
                        guard abs(lat) <= 900_000_000, abs(lon) <= 1_800_000_000 else { throw Unavailable.io }
                        ids.append(id); lats.append(Int32(lat)); lons.append(Int32(lon))
                    }
                    let taggedCount = try reader.count(nodeCount)
                    var nodeTags: [Int: [(ArraySlice<UInt8>, ArraySlice<UInt8>)]] = [:]
                    for _ in 0..<taggedCount {
                        let index = try reader.count(max(0, nodeCount - 1))
                        nodeTags[index] = try Self.tags(&reader)
                    }
                    guard OfflineRoadGeometry.wayHits(lats: lats, lons: lons, boxes) else { continue }
                    decoded.ways.append(DecodedWay(id: wayID, tags: tags, ids: ids, lats: lats, lons: lons, nodeTags: nodeTags))
                }
            } catch { decoded.failure = error }
            return decoded
        }

        /// Adds a decoded block: a way already added stays as it is, and its nodes already added too.
        mutating func add(_ block: Decoded) throws {
            for way in block.ways {
                guard ways[way.id] == nil else { continue }
                ways[way.id] = Way(tags: way.tags, nodes: way.ids)
                guard ways.count <= limits.maxWays else { throw OpenStreetMapAreas.TooLarge.tooLarge }
                for index in way.ids.indices where nodes[way.ids[index]] == nil {
                    nodes[way.ids[index]] = Node(lat: way.lats[index], lon: way.lons[index], tags: way.nodeTags[index] ?? [])
                }
                guard nodes.count <= limits.maxNodes else { throw OpenStreetMapAreas.TooLarge.tooLarge }
            }
            if let failure = block.failure { throw failure }
        }

        private static func tags(_ reader: inout OfflineRoadBytes.Reader) throws -> [(ArraySlice<UInt8>, ArraySlice<UInt8>)] {
            let count = try reader.count(reader.bytes.count)
            var tags: [(ArraySlice<UInt8>, ArraySlice<UInt8>)] = []
            tags.reserveCapacity(count)
            for _ in 0..<count {
                let key = try reader.slice(), value = try reader.slice()
                tags.append((reader.bytes[key], reader.bytes[value]))
            }
            return tags
        }

        static let nodeOpen = Array("  <node id=\"".utf8), latOpen = Array("\" lat=\"".utf8), lonOpen = Array("\" lon=\"".utf8)
        static let emptyClose = Array("\"/>\n".utf8), openClose = Array("\">\n".utf8), nodeEnd = Array("  </node>\n".utf8)
        static let wayOpen = Array("  <way id=\"".utf8), ndOpen = Array("    <nd ref=\"".utf8), wayEnd = Array("  </way>\n".utf8)

        func document(osmBase: String, width: Int = RoutingTuning.workers) throws -> Data {
            var out: [UInt8] = []
            out.reserveCapacity(nodes.count * 64 + ways.count * 160 + 512)
            out += Array("""
                <?xml version="1.0" encoding="UTF-8"?>
                <osm version="0.6" generator="Journey offline roads">
                <note>The data included in this document is from www.openstreetmap.org. The data is made available under ODbL.</note>
                <meta osm_base="
                """.utf8)
            OfflineRoadXML.escape(ArraySlice(osmBase.utf8), &out)
            out += Array("\"/>\n".utf8)
            // The nodes, then the ways, are written in id order in runs side by side and put together in
            // that order. The document only grows, so it is too large exactly when a run put after the
            // ones before it takes it over the limit, as writing one element at a time finds; a run that
            // alone takes it over stops early.
            let nodeIDs = nodes.keys.sorted(), wayIDs = ways.keys.sorted()
            let limit = limits.maxBytes
            let small = nodeIDs.count + wayIDs.count < Self.minimumParallelElements
            let part = max(Self.minimumParallelElements / 4, (nodeIDs.count + wayIDs.count) / (max(1, width) * 4) + 1)
            let nodeRuns = ParallelWork.mapInOrder(Array(stride(from: 0, to: nodeIDs.count, by: part)), width: small ? 1 : width) { start -> [UInt8]? in
                var run: [UInt8] = []
                for id in nodeIDs[start..<min(start + part, nodeIDs.count)] {
                    let node = nodes[id]!
                    run += Self.nodeOpen; OfflineRoadXML.integer(id, &run); run += Self.latOpen
                    OfflineRoadXML.degrees(node.lat, &run)
                    run += Self.lonOpen
                    OfflineRoadXML.degrees(node.lon, &run)
                    if node.tags.isEmpty { run += Self.emptyClose; continue }
                    run += Self.openClose
                    OfflineRoadXML.tags(node.tags, &run)
                    run += Self.nodeEnd
                    if run.count > limit { return nil }
                }
                return run
            }
            for run in nodeRuns {
                guard let run, out.count + run.count <= limit else { throw OpenStreetMapAreas.TooLarge.tooLarge }
                out += run
            }
            let wayRuns = ParallelWork.mapInOrder(Array(stride(from: 0, to: wayIDs.count, by: part)), width: small ? 1 : width) { start -> [UInt8]? in
                var run: [UInt8] = []
                for id in wayIDs[start..<min(start + part, wayIDs.count)] {
                    let way = ways[id]!
                    run += Self.wayOpen; OfflineRoadXML.integer(id, &run); run += Self.openClose
                    for node in way.nodes { run += Self.ndOpen; OfflineRoadXML.integer(node, &run); run += Self.emptyClose }
                    OfflineRoadXML.tags(way.tags, &run)
                    run += Self.wayEnd
                    if run.count > limit { return nil }
                }
                return run
            }
            for run in wayRuns {
                guard let run, out.count + run.count <= limit else { throw OpenStreetMapAreas.TooLarge.tooLarge }
                out += run
            }
            out += Array("</osm>\n".utf8)
            guard out.count <= limit else { throw OpenStreetMapAreas.TooLarge.tooLarge }
            return Data(out)
        }
        /// Fewer nodes and ways than this are written on the calling thread alone.
        static let minimumParallelElements = 4096
    }

    // MARK: SQLite

    /// One read-only connection; closed when the answer is done.
    final class Connection {
        private var db: OpaquePointer?
        let url: URL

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
            // A small page cache, as in the place store: Apple's SQLite gives its cache back whenever a
            // statement ends, so a large one kept nothing and cost kernel time on every core.
            #if canImport(Darwin)
            try exec("PRAGMA cache_size=-64")
            #else
            // The SQLite the app carries elsewhere keeps its cache between questions: with four pages of it the same index
            // pages were read from the system for every question.
            try exec("PRAGMA cache_size=-8192")
            #endif
        }
        deinit { sqlite3_finalize(blockStatement); sqlite3_close(db) }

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

        private func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            let status = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
            guard status == SQLITE_OK, let statement else { sqlite3_finalize(statement); throw Self.unavailable(status) }
            return statement
        }

        func meta() throws -> [String: String] {
            let statement = try prepare("SELECT key, value FROM meta")
            defer { sqlite3_finalize(statement) }
            var result: [String: String] = [:]
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return result }
                guard status == SQLITE_ROW else { throw Self.unavailable(status) }
                guard let key = sqlite3_column_text(statement, 0), let value = sqlite3_column_text(statement, 1) else { continue }
                result[String(cString: key)] = String(cString: value)
            }
        }

        /// The blocks whose box meets `box`; a negative id is the second box of the same block.
        func blocks(in tree: String, _ box: E7Box) throws -> [Int64] {
            let statement = try prepare("SELECT id FROM \(tree) WHERE min_lon <= ?1 AND max_lon >= ?2 AND min_lat <= ?3 AND max_lat >= ?4")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, box.east); sqlite3_bind_int64(statement, 2, box.west)
            sqlite3_bind_int64(statement, 3, box.north); sqlite3_bind_int64(statement, 4, box.south)
            var ids: [Int64] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return ids }
                guard status == SQLITE_ROW else { throw Self.unavailable(status) }
                ids.append(abs(sqlite3_column_int64(statement, 0)))
            }
        }

        private var blockStatement: OpaquePointer?
        func block(_ id: Int64) throws -> (Int, Data) {
            if blockStatement == nil { blockStatement = try prepare("SELECT raw_size, data FROM block WHERE id = ?") }
            let statement = blockStatement
            sqlite3_reset(statement)
            sqlite3_bind_int64(statement, 1, id)
            let status = sqlite3_step(statement)
            guard status == SQLITE_ROW else { throw status == SQLITE_DONE ? Unavailable.io : Self.unavailable(status) }
            let size = Int(sqlite3_column_int64(statement, 0))
            let length = Int(sqlite3_column_bytes(statement, 1))
            guard let bytes = sqlite3_column_blob(statement, 1), length > 0 else { throw Unavailable.io }
            return (size, Data(bytes: bytes, count: length))
        }

        /// Every block in id order, for the export of a hosted pack: its id, group number, raw size and
        /// its bytes as stored.
        func eachBlock(_ body: (Int64, Int, Int, Data) throws -> Void) throws {
            let statement = try prepare("SELECT id, grp, raw_size, data FROM block ORDER BY id")
            defer { sqlite3_finalize(statement) }
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return }
                guard status == SQLITE_ROW else { throw Self.unavailable(status) }
                let length = Int(sqlite3_column_bytes(statement, 3))
                guard let bytes = sqlite3_column_blob(statement, 3), length > 0 else { throw Unavailable.io }
                try body(sqlite3_column_int64(statement, 0), Int(sqlite3_column_int64(statement, 1)), Int(sqlite3_column_int64(statement, 2)),
                         Data(bytes: bytes, count: length))
            }
        }

        /// Every row of a tree, for the same export: the id as it is kept (negative for the second box of
        /// a block) and the box.
        func eachBox(of tree: String, _ body: (Int64, OfflineRoadBounds) throws -> Void) throws {
            let statement = try prepare("SELECT id, min_lon, max_lon, min_lat, max_lat FROM \(tree)")
            defer { sqlite3_finalize(statement) }
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return }
                guard status == SQLITE_ROW else { throw Self.unavailable(status) }
                try body(sqlite3_column_int64(statement, 0), OfflineRoadBounds(minLat: sqlite3_column_int(statement, 3), maxLat: sqlite3_column_int(statement, 4),
                                                                              minLon: sqlite3_column_int(statement, 1), maxLon: sqlite3_column_int(statement, 2)))
            }
        }

        /// Random boxes of a tree, for the build's own check: `count` of them, or every row when the tree
        /// has fewer; none for a count below one. A read that fails part way is an error, not fewer boxes.
        func randomBoxes(_ tree: String, count: Int) throws -> [E7Box] {
            let statement = try prepare("SELECT min_lat, min_lon, max_lat, max_lon FROM \(tree) ORDER BY random() LIMIT ?")
            defer { sqlite3_finalize(statement) }
            // A negative limit is no limit to SQLite.
            guard sqlite3_bind_int64(statement, 1, Int64(max(0, count))) == SQLITE_OK else { throw Unavailable.io }
            var boxes: [E7Box] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return boxes }
                guard status == SQLITE_ROW else { throw Self.unavailable(status) }
                boxes.append(E7Box(south: sqlite3_column_int64(statement, 0), west: sqlite3_column_int64(statement, 1),
                                   north: sqlite3_column_int64(statement, 2), east: sqlite3_column_int64(statement, 3)))
            }
        }
    }
}

// MARK: - Geometry

extension OfflineRoadGeometry {
    /// Whether a way meets any of the boxes as a bounding-box query would find it: a node inside the
    /// closed box, or a segment across it. A segment longer than half the globe east-west is taken as
    /// the two pieces either side of the antimeridian.
    static func wayHits(lats: [Int32], lons: [Int32], _ boxes: [E7Box]) -> Bool {
        guard let first = lats.indices.first else { return false }
        if lats.count == 1 { return boxes.contains { segmentHits(Int64(lons[first]), Int64(lats[first]), Int64(lons[first]), Int64(lats[first]), $0) } }
        for index in 1..<lats.count {
            let x1 = Int64(lons[index - 1]), y1 = Int64(lats[index - 1]), x2 = Int64(lons[index]), y2 = Int64(lats[index])
            for piece in pieces(x1, y1, x2, y2) {
                if boxes.contains(where: { segmentHits(piece.0, piece.1, piece.2, piece.3, $0) }) { return true }
            }
        }
        return false
    }

    /// A segment, or its two pieces split at ±180 when it runs across the antimeridian.
    static func pieces(_ x1: Int64, _ y1: Int64, _ x2: Int64, _ y2: Int64) -> [(Int64, Int64, Int64, Int64)] {
        guard abs(x2 - x1) > halfTurn else { return [(x1, y1, x2, y2)] }
        let edge = x1 > 0 ? halfTurn : -halfTurn
        let unwrapped = x1 > 0 ? x2 + 2 * halfTurn : x2 - 2 * halfTurn
        let y = y1 + (y2 - y1) * (edge - x1) / (unwrapped - x1)
        return [(x1, y1, edge, y), (-edge, y, x2, y2)]
    }

    /// Whether a segment meets a closed box, exactly, in integers: its own box must meet the box, and the
    /// corners of their overlap must not all lie strictly on one side of its line.
    static func segmentHits(_ x1: Int64, _ y1: Int64, _ x2: Int64, _ y2: Int64, _ box: E7Box) -> Bool {
        let minX = min(x1, x2), maxX = max(x1, x2), minY = min(y1, y2), maxY = max(y1, y2)
        guard maxX >= box.west, minX <= box.east, maxY >= box.south, minY <= box.north else { return false }
        // Corners taken inside the segment's own box keep every product within 64 bits.
        let left = max(box.west, minX), right = min(box.east, maxX), bottom = max(box.south, minY), top = min(box.north, maxY)
        let dx = x2 - x1, dy = y2 - y1
        var positive = false, negative = false
        for (x, y) in [(left, bottom), (left, top), (right, bottom), (right, top)] {
            let side = dx * (y - y1) - dy * (x - x1)
            if side > 0 { positive = true } else if side < 0 { negative = true } else { return true }
        }
        return positive && negative
    }
}

// MARK: - XML

enum OfflineRoadXML {
    /// Degrees from 1e-7 degrees: sign, whole degrees, a point and exactly seven digits.
    static func degrees(_ value: Int32, _ out: inout [UInt8]) {
        var magnitude = Int64(value)
        if magnitude < 0 { out.append(UInt8(ascii: "-")); magnitude = -magnitude }
        integer(magnitude / 10_000_000, &out)
        out.append(UInt8(ascii: "."))
        var fraction = magnitude % 10_000_000, digits = [UInt8](repeating: 0x30, count: 7), index = 6
        while fraction > 0 { digits[index] = 0x30 + UInt8(fraction % 10); fraction /= 10; index -= 1 }
        out += digits
    }

    /// A decimal integer, without going through a String.
    static func integer(_ value: Int64, _ out: inout [UInt8]) {
        if value < 0 { out.append(UInt8(ascii: "-")) }
        var rest = value.magnitude
        guard rest > 0 else { out.append(0x30); return }
        let start = out.count
        while rest > 0 { out.append(0x30 + UInt8(rest % 10)); rest /= 10 }
        out[start...].reverse()
    }

    static let tagOpen = Array("    <tag k=\"".utf8), valueOpen = Array("\" v=\"".utf8), tagClose = Array("\"/>\n".utf8)
    static func tags(_ tags: [(ArraySlice<UInt8>, ArraySlice<UInt8>)], _ out: inout [UInt8]) {
        for (key, value) in tags {
            out += tagOpen
            escape(key, &out)
            out += valueOpen
            escape(value, &out)
            out += tagClose
        }
    }

    /// Attribute text: markup characters and tab, line feed and carriage return as references, and any
    /// character XML 1.0 cannot carry (or bytes that are not UTF-8) as U+FFFD.
    static func escape(_ bytes: ArraySlice<UInt8>, _ out: inout [UInt8]) {
        if bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F && $0 != 0x26 && $0 != 0x3C && $0 != 0x3E && $0 != 0x22 && $0 != 0x27 }) {
            out += bytes; return
        }
        for scalar in String(decoding: bytes, as: UTF8.self).unicodeScalars {
            switch scalar.value {
            case 0x26: out += Array("&amp;".utf8)
            case 0x3C: out += Array("&lt;".utf8)
            case 0x3E: out += Array("&gt;".utf8)
            case 0x22: out += Array("&quot;".utf8)
            case 0x27: out += Array("&apos;".utf8)
            case 0x09: out += Array("&#9;".utf8)
            case 0x0A: out += Array("&#10;".utf8)
            case 0x0D: out += Array("&#13;".utf8)
            case 0x00...0x1F, 0xFFFE, 0xFFFF: out += [0xEF, 0xBF, 0xBD]
            default: out += Array(String(scalar).utf8)
            }
        }
    }
}

// MARK: - Where areas come from

/// What 지도 받기…, or the offer after a route run, does next (`OpenStreetMapAreaSource.step`).
public enum OpenStreetMapFetchStep: Equatable, Sendable {
    /// Nothing may be fetched and no offline map is connected.
    case notConnected
    /// Nothing may be fetched and what is left is not in the offline map.
    case notOffline
    /// What the offline map and the hosted pack hold is taken at once, nothing going to the public server;
    /// with `thenAsk`, the owner is then asked about whatever is still lacking.
    case take(thenAsk: Bool)
    /// The owner is asked whether the public server may be asked for the areas.
    case ask
    /// Nothing now: the owner cannot be asked here.
    case wait
}

/// Where a calculation takes its map areas from: the road store first when it holds the area, then the
/// hosted road pack when it does, then the public server when that is allowed. Without any of them an
/// area is left out, and its hops are drawn as unconfirmed straight lines.
public struct OpenStreetMapAreaSource: Sendable {
    /// An area neither the store nor the pack gave, with the public server not to be asked: left out, as chosen.
    struct NotAsked: Error {}

    public var store: OfflineRoadStore?
    /// The hosted road pack, fetched from without asking; nil when Settings turn fetching off, when no
    /// pack is hosted (`HostedRoadPackHost`), or while the offline map's drive is held
    /// (`holdingPublicServerWhileBlocked`, `forEstimate`).
    /// Whether a pack is used is decided by this alone, never by `allowsPublicServer`: a run the owner
    /// did not agree to send for still takes what the pack holds.
    public var pack: HostedRoadPackClient?
    public var allowsPublicServer: Bool
    /// Why no store is in hand though one is known (the drive has not answered, or was refused); nil otherwise.
    public var block: OfflineStoreAccess.Block?
    /// How much one answer from the store may hold; tests make it small.
    var limits = OfflineRoadStore.Limits.standard
    /// The public server; tests pass their own.
    var fetch: @Sendable (OpenStreetMapAreas.Area) async throws -> Data = { try await OpenStreetMapAreas.fetch($0) }

    public init(store: OfflineRoadStore?, allowsPublicServer: Bool, pack: HostedRoadPackClient? = nil) {
        self.store = store; self.allowsPublicServer = allowsPublicServer; self.pack = pack
    }
    init(store: OfflineRoadStore?, allowsPublicServer: Bool, pack: HostedRoadPackClient? = nil,
         fetch: @escaping @Sendable (OpenStreetMapAreas.Area) async throws -> Data) {
        self.store = store; self.allowsPublicServer = allowsPublicServer; self.pack = pack; self.fetch = fetch
    }

    /// The public server only, as before there was a store.
    public static let publicOnly = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true)

    /// Whether fetching from the internet is on in Settings: on unless turned off.
    static func allowsInternet(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: OfflineRoadStore.publicServerKey) as? Bool ?? true
    }

    /// The store chosen in Settings when it opens, else the first known store that opens; the hosted
    /// pack and whether the public server may be asked, both only with fetching on in Settings. Reads the
    /// stores' descriptions, so it is called off the main thread. Nothing is asked of any host here.
    /// `withoutStores`: no store is looked for (`OfflineStoreAccess.launchedWithoutStores`).
    public static func current(_ defaults: UserDefaults = .standard, hosted: HostedRoadPackClient? = .hosted,
                               withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> OpenStreetMapAreaSource {
        let allows = allowsInternet(defaults)
        return OpenStreetMapAreaSource(store: OfflineRoadStore.resolve(defaults, withoutStores: withoutStores), allowsPublicServer: allows, pack: allows ? hosted : nil)
    }

    /// Whether an area is answered without the public server: the offline store or the hosted pack holds
    /// the whole of it. The one question asked wherever an area is taken at once, counted as needing no
    /// consent, or started without the public server allowed. A pack whose directory is not in hand yet
    /// holds nothing (`HostedRoadPackClient.covers`).
    public func covers(_ area: OpenStreetMapAreas.Area) -> Bool { Self.covers(area, store: store, pack: pack) }

    static func covers(_ area: OpenStreetMapAreas.Area, store: OfflineRoadStore?, pack: HostedRoadPackClient?) -> Bool {
        store?.covers(area) == true || pack?.covers(area) == true
    }

    /// Whether anything but the public server may answer: an offline map is connected, or a pack is fetched from.
    public var answersWithoutPublicServer: Bool { store != nil || pack != nil }

    /// The source for work that never asks the public server (a day's or a few photos' rerun, a drawing):
    /// what the offline map and the hosted pack hold, and nothing else.
    public func withoutPublicServer() -> OpenStreetMapAreaSource {
        var own = self
        own.allowsPublicServer = false
        return own
    }

    /// The source for a calculation the owner did not ask the public server for by name: while the drive holding
    /// the offline map is pending or refused, nothing is sent to the public server or asked of the hosted pack for
    /// it (those hops are drawn unconfirmed, and the next run finds the drive, which answers them from this Mac).
    /// The owner's own "지도 받기" keeps the setting as it is.
    public func holdingPublicServerWhileBlocked() -> OpenStreetMapAreaSource {
        var held = self
        if block != nil { held.allowsPublicServer = false; held.pack = nil }
        return held
    }

    /// Whether the owner's whole-trip 경로 다시 찾기 asks first: no offline map is found (its drive is not
    /// connected), there is no hosted pack to fetch from, and Settings allow the public server, so the run
    /// would send the trip's area boxes there. A drive pending or refused is held instead
    /// (`holdingPublicServerWhileBlocked`), and with a store or a pack nothing is sent to the public
    /// server unless agreed.
    public var asksBeforeSending: Bool { store == nil && pack == nil && block == nil && allowsPublicServer }

    /// The source for a whole-trip run: the public server only when the owner agreed to it for this run
    /// (and Settings allow it). The hosted pack stays: it is fetched from without asking. Areas neither
    /// the offline map nor the pack gives are otherwise drawn unconfirmed.
    public func forRun(ownerAgreedToSend agreed: Bool) -> OpenStreetMapAreaSource {
        var run = self
        run.allowsPublicServer = agreed && allowsPublicServer
        return run
    }

    /// The source the size of what a trip lacks is worked out with (`LibrarySession.openStreetMapFetchEstimate`,
    /// which takes the pack's directory from its host the first time). For the owner's own 지도 받기… it is
    /// this source. For the offer nobody pressed (after a route run), nothing is asked of the hosted pack's
    /// host while the drive holding the offline map is pending or refused: the pack is left out, so the areas
    /// it may hold are counted with those the owner is asked about. Whether the public server may be asked
    /// stays as Settings have it, since asking the owner sends nothing.
    public func forEstimate(ownerAsked: Bool) -> OpenStreetMapAreaSource {
        var own = self
        if !ownerAsked, block != nil { own.pack = nil }
        return own
    }

    /// What 지도 받기…, or the offer after a route run, does with the size of what a trip lacks, worked out
    /// with this source. `asks`: the owner can be asked now (the offer after a run waits for the trip screen).
    /// What the hosted pack holds is taken first without asking, but it may not come after all (its host out
    /// of reach, its files gone), so with a pack the owner is asked after the take about whatever is still
    /// lacking, not only about the areas known beforehand to be the public server's.
    ///
    /// `unprompted`: the offer after a route run, which nobody pressed. With a hosted pack it puts no question:
    /// the pack holds the roads of the whole world, so an area it did not give is one its host could not be
    /// reached for (no internet, the host down), and that is no reason to offer the public server. Those moves
    /// stay unconfirmed and the next run asks the pack again; the owner's own 지도 받기… still asks.
    public func step(for estimate: OpenStreetMapFetchEstimate, asks: Bool, unprompted: Bool = false) -> OpenStreetMapFetchStep {
        guard allowsPublicServer else {
            return !answersWithoutPublicServer ? .notConnected : estimate.local == 0 ? .notOffline : .take(thenAsk: false)
        }
        let asks = asks && !(unprompted && pack != nil)
        if estimate.local > 0 { return .take(thenAsk: asks && (estimate.networkAreas > 0 || pack != nil)) }
        return asks ? .ask : .wait
    }

    /// The source for the size of what is still lacking after a take that did not ask the public server: the
    /// pack was asked for everything it holds a moment ago, so an area still lacking is one it could not give
    /// now, and is counted with those the owner is asked to send to the public server. Nothing is asked of
    /// the pack's host for this estimate.
    public func afterTakingWithoutPublicServer() -> OpenStreetMapAreaSource {
        var rest = self
        rest.pack = nil
        return rest
    }

    /// `current`, without waiting on a drive macOS has not answered about: after `patience` the source is
    /// the public server alone (when allowed) and `block` says why, so the calculation starts at once.
    /// `withoutStores`: no store is looked for and no drive is asked, so there is no store and no block.
    public static func currentWithin(patience: Duration = OfflineStoreAccess.patience, queues: String = "",
                                     _ defaults: UserDefaults = .standard, hosted: HostedRoadPackClient? = .hosted,
                                     withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) async -> OpenStreetMapAreaSource {
        let allows = allowsInternet(defaults)
        if withoutStores { return OpenStreetMapAreaSource(store: nil, allowsPublicServer: allows, pack: allows ? hosted : nil) }
        // UserDefaults is thread-safe; the compiler only does not know it.
        nonisolated(unsafe) let suite = defaults
        let found = await OfflineStoreAccess.resolve(patience: patience, queues: queues, locations: { OfflineRoadStore.orderedLocations(suite) },
                                                     open: { try OfflineRoadStore.open($0) })
        var source = OpenStreetMapAreaSource(store: found.store, allowsPublicServer: allows, pack: allows ? hosted : nil)
        source.block = found.block
        return source
    }
}

extension OfflineRoadStore {
    /// The stores this Mac knows of: those the build tool registered, then the one for this Mac. No drive
    /// is searched on the Mac: a store elsewhere is chosen in Settings (off the Mac the local drives are looked at, below). None in a launch that goes without the stores.
    public static func knownLocations(_ defaults: UserDefaults = .standard, withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> [URL] {
        guard !withoutStores else { return [] }
        var paths = (defaults.stringArray(forKey: registryKey) ?? []).filter { !$0.isEmpty }
        let mac = macLocation.path
        if FileManager.default.fileExists(atPath: mac), !paths.contains(mac) { paths.append(mac) }
        #if !canImport(Darwin)
        // Off the Mac nothing sits at the Mac's own place, and a library copied from a Mac does not bring the store. As the
        // place store is found, the top of each local drive and its `osm` folder are looked at when none is registered or
        // at the system's own place: two lookups per drive, nothing listed or opened beyond them.
        if paths.isEmpty {
            for root in LocalVolumes.roots() {
                for candidate in [root.appendingPathComponent(fileName), root.appendingPathComponent("osm").appendingPathComponent(fileName)]
                    where FileManager.default.fileExists(atPath: candidate.path) {
                    paths.append(candidate.path)
                }
            }
        }
        #endif
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
    }

    /// The store chosen in Settings first, then the known ones. None in a launch that goes without the stores.
    public static func orderedLocations(_ defaults: UserDefaults = .standard, withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> [URL] {
        guard !withoutStores else { return [] }
        let chosen = defaults.string(forKey: locationKey) ?? ""
        return (chosen.isEmpty ? [] : [URL(fileURLWithPath: chosen)]) + knownLocations(defaults, withoutStores: false).filter { $0.path != chosen }
    }

    /// The store chosen in Settings if it opens, else the first known store that opens.
    static func resolve(_ defaults: UserDefaults, withoutStores: Bool = OfflineStoreAccess.launchedWithoutStores) -> OfflineRoadStore? {
        for url in orderedLocations(defaults, withoutStores: withoutStores) { if let store = try? open(url) { return store } }
        return nil
    }

    /// The build tool adds each store it makes.
    public static func register(_ url: URL, in defaults: UserDefaults) {
        var paths = defaults.stringArray(forKey: registryKey) ?? []
        guard !paths.contains(url.path) else { return }
        paths.append(url.path)
        defaults.set(paths, forKey: registryKey)
    }
}

// MARK: - Build check

extension OfflineRoadStore {
    /// How quickly the store answers areas of each kind around random blocks, through the same parser
    /// an answer goes to in the app.
    public struct SampleReport: Sendable {
        public var samples = 0, tooLarge = 0
        public var storeSeconds: [Double] = [], parseSeconds: [Double] = [], bytes: [Int] = []
        public static func percentile(_ values: [Double], _ fraction: Double) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction + 0.5))]
        }
    }

    public enum AreaKind: String, Sendable, CaseIterable { case streets, main, ferries }

    /// One area of a kind centred on a point, `degrees` across, clamped to the globe.
    public static func area(_ kind: AreaKind, latitude: Double, longitude: Double, degrees: Double) -> OpenStreetMapAreas.Area {
        let half = degrees / 2
        let box = OpenStreetMapAreas.Box(south: max(-90, latitude - half), west: max(-180, longitude - half),
                                         north: min(90, latitude + half), east: min(180, longitude + half))
        var area = OpenStreetMapAreas.Area(box: box, allStreets: kind == .streets)
        area.ferries = kind == .ferries
        return area
    }

    /// The kinds of area a check samples: the group whose blocks its centres are taken from, and how many
    /// degrees across it is asked.
    static let sampledKinds: [(kind: AreaKind, group: OfflineRoadGroup, degrees: Double)] =
        [(.streets, .street, 0.12), (.main, .main, 0.8), (.ferries, .ferry, 0.2)]

    /// One area of a kind centred on the middle of a block's box.
    static func area(_ kind: AreaKind, around box: E7Box, degrees: Double) -> OpenStreetMapAreas.Area {
        area(kind, latitude: Double(box.south + box.north) / 2e7, longitude: Double(box.west + box.east) / 2e7, degrees: degrees)
    }

    /// Answers one area and parses the answer, timing each.
    public func measure(_ area: OpenStreetMapAreas.Area) throws -> (store: Double, parse: Double, bytes: Int, ways: Int)? {
        let clock = ContinuousClock()
        let start = clock.now
        let data: Data
        do { data = try osmXML(for: area) } catch OpenStreetMapAreas.TooLarge.tooLarge { return nil }
        let read = clock.now
        var ways = 0
        if OpenStreetMapAreas.hasWays(data) { ways = try OSMNetworkParser.parse(data, includeTransportWays: true).ways.count }
        let parsed = clock.now
        func seconds(_ duration: Duration) -> Double { Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }
        return (seconds(read - start), seconds(parsed - read), data.count, ways)
    }

    /// `count` areas: streets 0.12° across, main roads 0.8°, ferries 0.2°, each centred on a random block of its kind.
    public func sample(_ count: Int) throws -> SampleReport {
        let connection = try Connection(url)
        let ferries = max(1, count / 6), main = max(1, count / 3)
        let numbers = [AreaKind.streets: count - ferries - main, .main: main, .ferries: ferries]
        var report = SampleReport()
        for sampled in Self.sampledKinds {
            for box in try connection.randomBoxes(sampled.group.tree, count: numbers[sampled.kind] ?? 0) {
                report.samples += 1
                guard let measured = try measure(Self.area(sampled.kind, around: box, degrees: sampled.degrees)) else {
                    report.tooLarge += 1; continue
                }
                report.storeSeconds.append(measured.store); report.parseSeconds.append(measured.parse); report.bytes.append(measured.bytes)
            }
        }
        return report
    }
}
