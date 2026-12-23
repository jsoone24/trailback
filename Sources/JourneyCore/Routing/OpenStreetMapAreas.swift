import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The map areas a trip needs from OpenStreetMap, and the query that fetches them.
///
/// Only rectangles leave this Mac: no photo, time, name or note. Rail lines and major roads are
/// asked for around every motorised hop; every street and path only around short hops, where a
/// walk is drawn street by street. Each area becomes its own retained dataset, so a dataset's
/// coverage never claims the empty ground between two separate places.
public enum OpenStreetMapAreas {
    public struct Box: Equatable, Hashable, Sendable {
        public var south: Double, west: Double, north: Double, east: Double
        public init(south: Double, west: Double, north: Double, east: Double) {
            self.south = south; self.west = west; self.north = north; self.east = east
        }
        init(_ a: GeoCoordinate, _ b: GeoCoordinate, padMeters: Double) {
            let lat = padMeters / 111_320
            let middle = (a.latitude + b.latitude) / 2
            let lon = padMeters / max(1_000, 111_320 * cos(middle * .pi / 180))
            south = max(-90, min(a.latitude, b.latitude) - lat); north = min(90, max(a.latitude, b.latitude) + lat)
            west = max(-180, min(a.longitude, b.longitude) - lon); east = min(180, max(a.longitude, b.longitude) + lon)
        }
        var height: Double { north - south }
        /// The south-west and north-east corners.
        var corners: (GeoCoordinate, GeoCoordinate)? {
            guard let southWest = try? GeoCoordinate(latitude: south, longitude: west),
                  let northEast = try? GeoCoordinate(latitude: north, longitude: east) else { return nil }
            return (southWest, northEast)
        }
        var width: Double { east - west }
        func intersects(_ other: Box) -> Bool {
            south <= other.north && other.south <= north && west <= other.east && other.west <= east
        }
        func union(_ other: Box) -> Box {
            .init(south: min(south, other.south), west: min(west, other.west), north: max(north, other.north), east: max(east, other.east))
        }
        func contains(_ point: GeoCoordinate) -> Bool {
            (south...north).contains(point.latitude) && (west...east).contains(point.longitude)
        }
        var overpass: String { String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east) }
        /// The box an automatic area was asked for, from the name it is kept under ("… · s,w,n,e.osm").
        init?(fileTitle: String) {
            guard let last = fileTitle.components(separatedBy: " · ").last else { return nil }
            let parts = (last.hasSuffix(".osm") ? String(last.dropLast(4)) : last).split(separator: ",").compactMap { Double($0) }
            guard parts.count == 4, parts[0] < parts[2], parts[1] < parts[3],
                  (-90...90).contains(parts[0]), (-90...90).contains(parts[2]),
                  (-180...180).contains(parts[1]), (-180...180).contains(parts[3]) else { return nil }
            self.init(south: parts[0], west: parts[1], north: parts[2], east: parts[3])
        }
    }

    public struct Area: Equatable, Sendable {
        public let box: Box
        /// Every street and path, not only main roads.
        public let allStreets: Bool
        /// Only ferry crossings: asked for wide around photos of the water (`ferryAreas`).
        public var ferries = false
        /// Ferry areas asked for in one query (`ferryBatches`): each member's own box. `box` is then
        /// their union, and only the members are asked for, not the open ground between them.
        public var parts: [Box] = []
        /// The areas this one answers for: its members, or itself.
        public var members: [Area] {
            parts.isEmpty ? [self] : parts.map { var area = Area(box: $0, allStreets: allStreets); area.ferries = ferries; return area }
        }
    }

    /// How far a batch of ferry areas may spread, in degrees of latitude and of longitude.
    public static let ferryBatchDegrees = 2.0

    /// Ferry areas grouped so that one query asks for several: ferry ways are few, so each answer is
    /// small, and each query costs the public server a slot and the trip its wait. Each area joins the
    /// first batch whose union box stays within `limit` both ways. Other areas pass through unchanged.
    public static func ferryBatches(_ areas: [Area], limit: Double = ferryBatchDegrees) -> [Area] {
        var batches: [(box: Box, parts: [Box])] = []
        let ferries = areas.filter(\.ferries).flatMap(\.members).map(\.box).sorted { ($0.west, $0.south) < ($1.west, $1.south) }
        for box in ferries {
            if let index = batches.firstIndex(where: { $0.box.union(box).height <= limit && $0.box.union(box).width <= limit }) {
                batches[index].box = batches[index].box.union(box); batches[index].parts.append(box)
            } else {
                batches.append((box, [box]))
            }
        }
        return areas.filter { !$0.ferries } + batches.map { batch in
            var area = Area(box: batch.box, allStreets: false); area.ferries = true
            area.parts = batch.parts.count > 1 ? batch.parts : []
            return area
        }
    }

    /// How far around a leg on the water ferry crossings are asked for: a crossing's piers may lie
    /// kilometres from the photos taken on board.
    static let ferryMarginMeters = 3_000.0

    /// The areas ferry crossings are asked for: around each leg that may be on the water, joined where
    /// they overlap, leaving out legs `alreadyCovered` (a ferry area answered before holds both ends).
    /// Ferry ways are few, so these areas may be as large as the main-road ones.
    public static func ferryAreas(for legs: [RecallWaterHops.Leg], alreadyCovered: (GeoCoordinate, GeoCoordinate) -> Bool) -> [Area] {
        let boxes = legs.filter { !alreadyCovered($0.from, $0.to) }.map { Box($0.from, $0.to, padMeters: ferryMarginMeters) }
        return merge(boxes, limit: largestMainRoadDegrees).map { var area = Area(box: $0, allStreets: false); area.ferries = true; return area }
    }

    /// A hop between two consecutive trusted positions.
    public struct Hop: Sendable {
        public let from: GeoCoordinate, to: GeoCoordinate
        public let seconds: TimeInterval
        /// The owner gave the hop a walk, drive or ride: its road is looked for at any pace, so its areas are too.
        public let ownerRoad: Bool
        public init(from: GeoCoordinate, to: GeoCoordinate, seconds: TimeInterval, ownerRoad: Bool = false) {
            self.from = from; self.to = to; self.seconds = seconds; self.ownerRoad = ownerRoad
        }
    }

    /// Short hops within this distance get every street in a box around them; longer hops get every street
    /// in a band along their line (`streetBandMeters`), and motorised ones rail and main roads around it.
    static let streetHopMeters = 5_000.0
    /// How far either side of a longer hop's line its every street is asked for.
    static let streetBandMeters = 1_500.0
    /// Ground hops up to this length get their areas: a day's highway drive between two photos can run
    /// several hundred kilometres. Past `longGroundHopMeters` a hop must keep to a highway pace, which
    /// leaves out a flight between two photos hours apart.
    static let longestGroundHopMeters = 1_500_000.0
    static let longGroundHopMeters = 200_000.0
    static let longGroundHopMetersPerSecond = 130 / 3.6
    /// Areas larger than this are not requested: they would be most of a country.
    static let largestMainRoadDegrees = 0.8
    static let largestStreetDegrees = 0.12

    /// `alreadyCovered` answers whether one retained dataset holds both ends of a hop (for rail and main
    /// roads, both corners of the margin it needs): two datasets that each hold one end leave the ground
    /// between them missing.
    public static func areas(for hops: [Hop], alreadyCovered: (GeoCoordinate, GeoCoordinate, _ allStreets: Bool) -> Bool) -> [Area] {
        var streets: [Box] = [], main: [Box] = []
        for hop in hops where hop.seconds > 0 {
            let meters = GeoMath.distance(hop.from, hop.to)
            let pace = meters / hop.seconds
            guard meters >= 100, meters <= longestGroundHopMeters,
                  hop.ownerRoad || (pace <= 250 / 3.6 && (meters <= longGroundHopMeters || pace <= longGroundHopMetersPerSecond)) else { continue }
            if meters <= streetHopMeters, !alreadyCovered(hop.from, hop.to, true) {
                streets.append(Box(hop.from, hop.to, padMeters: 400))
            }
            // Faster than a brisk walk, or long: it may be a train, so rail is needed around it. A hop too
            // long for one area is asked for in a chain of areas along it at any pace: a coach on a highway
            // is no faster than a ferry, and a boat is told apart by its photos of water, not by these areas.
            // The road between two places strays from the line between them the farther apart they are,
            // so the margin grows with the hop; an area answered before covers it only if it holds the
            // margin added beyond the least one, or the road found there may be cut short of the way it went.
            // A longer hop gets every street too, in a band along the line between its ends: a photo is
            // often taken on a lane no main road reaches, and the road from it joins the main roads.
            if meters > streetHopMeters {
                for (from, to) in pieces(hop.from, hop.to, padMeters: streetBandMeters, limit: largestStreetDegrees) {
                    let needed = Box(from, to, padMeters: streetBandMeters - 500)
                    if let (southWest, northEast) = needed.corners, alreadyCovered(southWest, northEast, true) { continue }
                    streets.append(Box(from, to, padMeters: streetBandMeters))
                }
            }
            if meters > 1_200 || meters / hop.seconds > 2.5 {
                let pad = mainRoadMargin(meters, latitude: (hop.from.latitude + hop.to.latitude) / 2)
                for (from, to) in pieces(hop.from, hop.to, padMeters: pad, limit: largestMainRoadDegrees) {
                    let needed = Box(from, to, padMeters: pad - leastMainRoadMargin)
                    if let (southWest, northEast) = needed.corners, alreadyCovered(southWest, northEast, false) { continue }
                    main.append(Box(from, to, padMeters: pad))
                }
            }
        }
        return merge(streets, limit: largestStreetDegrees).map { Area(box: $0, allStreets: true) }
            + merge(main, limit: largestMainRoadDegrees).map { Area(box: $0, allStreets: false) }
    }

    /// How far either side of the line between a motorised hop's ends its rail and main roads are asked for:
    /// a quarter of the hop, at most 15 km, and at most a fifth of a degree of longitude, so that a chain
    /// of areas along an east-west hop far north or south still fits `largestMainRoadDegrees`.
    static let leastMainRoadMargin = 1_500.0
    static func mainRoadMargin(_ meters: Double, latitude: Double) -> Double {
        let degree = 111_320 * cos(latitude * .pi / 180)
        return max(leastMainRoadMargin, min(15_000, meters / 4, 0.2 * degree))
    }

    /// How far either side of the line between a road move's ends the main roads it may take are looked
    /// for when the owner gave it a walk, drive or ride and the areas kept could not join it: a quarter
    /// of the move, without the 15 km cap of the areas every hop gets (the road between two places a few
    /// hundred kilometres apart can bend that far off the line), and at most `widestOwnerRingMeters`.
    /// `widened`: half the move, for a second try when the road still could not be joined (a road around
    /// a canyon, a lake or a range can bend half its length off the line).
    static let widestOwnerRingMeters = 60_000.0
    static func ownerRingMargin(_ meters: Double, latitude: Double, widened: Bool = false) -> Double {
        max(mainRoadMargin(meters, latitude: latitude), min(meters / (widened ? 2 : 4), widestOwnerRingMeters))
    }
    /// The ring is pulled in cells of a fixed grid, so the same ground is the same cell for every move
    /// and every retry, and each cell keeps well within `largestMainRoadDegrees`.
    static let ownerRingCellDegrees = 0.5
    /// At most this many cells for one move, the nearest to its line first.
    static let mostOwnerRingCells = 40

    /// The main-road areas within `ownerRingMargin` of the line between a road move's two ends: the cells
    /// of the half-degree grid that come that near the line, nearest first, at most `mostOwnerRingCells`.
    /// Empty for a move across the antimeridian or shorter than a street hop (its every street is kept).
    public static func ownerRoadRing(from: GeoCoordinate, to: GeoCoordinate, widened: Bool = false) -> [Area] {
        let meters = GeoMath.distance(from, to)
        guard meters > streetHopMeters, meters <= longestGroundHopMeters, abs(from.longitude - to.longitude) <= 180 else { return [] }
        let middle = (from.latitude + to.latitude) / 2
        let margin = ownerRingMargin(meters, latitude: middle, widened: widened)
        // Metres on a plane through the move's middle latitude: enough to measure a few hundred kilometres.
        let perLatitude = 111_320.0, perLongitude = max(1_000, 111_320 * cos(middle * .pi / 180))
        func plane(_ latitude: Double, _ longitude: Double) -> (x: Double, y: Double) {
            ((longitude - from.longitude) * perLongitude, (latitude - from.latitude) * perLatitude)
        }
        let end = plane(to.latitude, to.longitude)
        let length2 = end.x * end.x + end.y * end.y
        func distanceToLine(_ p: (x: Double, y: Double)) -> Double {
            let t = length2 > 0 ? max(0, min(1, (p.x * end.x + p.y * end.y) / length2)) : 0
            let dx = p.x - t * end.x, dy = p.y - t * end.y
            return (dx * dx + dy * dy).squareRoot()
        }
        /// How far the line lies from a cell: 0 when it crosses the cell, else the nearer of its corners'
        /// distances to the line and the line's ends' distances to the cell.
        func distanceToCell(_ low: (x: Double, y: Double), _ high: (x: Double, y: Double)) -> Double {
            func inside(_ p: (x: Double, y: Double)) -> Bool { (low.x...high.x).contains(p.x) && (low.y...high.y).contains(p.y) }
            func outside(_ p: (x: Double, y: Double)) -> Double {
                let dx = max(low.x - p.x, 0, p.x - high.x), dy = max(low.y - p.y, 0, p.y - high.y)
                return (dx * dx + dy * dy).squareRoot()
            }
            if inside((0, 0)) || inside(end) { return 0 }
            // The line crosses the cell when it meets one of its sides.
            func crosses(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Bool {
                func side(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double), _ r: (x: Double, y: Double)) -> Double {
                    (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
                }
                let origin = (x: 0.0, y: 0.0)
                return side(origin, end, a) * side(origin, end, b) <= 0 && side(a, b, origin) * side(a, b, end) <= 0
            }
            let corners = [low, (x: high.x, y: low.y), high, (x: low.x, y: high.y)]
            if zip(corners, corners.dropFirst() + [low]).contains(where: { crosses($0.0, $0.1) }) { return 0 }
            return min(corners.map(distanceToLine).min() ?? .infinity, outside((0, 0)), outside(end))
        }
        let cell = ownerRingCellDegrees
        let box = Box(from, to, padMeters: margin)
        let rows = Int((box.south / cell).rounded(.down))...Int((box.north / cell).rounded(.down))
        let columns = Int((box.west / cell).rounded(.down))...Int((box.east / cell).rounded(.down))
        var cells: [(box: Box, distance: Double)] = []
        for row in rows {
            for column in columns {
                let south = max(-90, Double(row) * cell), north = min(90, Double(row + 1) * cell)
                let west = max(-180, Double(column) * cell), east = min(180, Double(column + 1) * cell)
                guard north > south, east > west else { continue }
                let distance = distanceToCell(plane(south, west), plane(north, east))
                guard distance <= margin else { continue }
                cells.append((Box(south: south, west: west, north: north, east: east), distance))
            }
        }
        return cells.sorted { a, b in a.distance == b.distance ? (a.box.south, a.box.west) < (b.box.south, b.box.west) : a.distance < b.distance }
            .prefix(mostOwnerRingCells).map { Area(box: $0.box, allStreets: false) }
    }

    /// The hop cut into equal parts along its great circle, few enough that each part's box keeps within `limit`
    /// (64 parts hold the longest ground hop at the widest margin).
    static func pieces(_ from: GeoCoordinate, _ to: GeoCoordinate, padMeters: Double, limit: Double) -> [(GeoCoordinate, GeoCoordinate)] {
        for count in 1...64 {
            let ends = (0...count).compactMap { step -> GeoCoordinate? in
                step == 0 ? from : (step == count ? to : GeoMath.interpolate(from, to, fraction: Double(step) / Double(count)))
            }
            guard ends.count == count + 1 else { return [(from, to)] }
            let parts = Array(zip(ends, ends.dropFirst()))
            if count == 64 || parts.allSatisfy({ part in
                let box = Box(part.0, part.1, padMeters: padMeters)
                return box.height <= limit && box.width <= limit
            }) { return parts }
        }
        return [(from, to)]
    }

    /// Whether a rectangle already answered by the server holds both ends of a hop. A rectangle
    /// asked for with every street also answers for rail and main roads, not the other way round.
    /// An area too large for one query was asked for in quarters (`quarters`); once all four are
    /// answered, the area they make up answers too (`withSplitAreas`), or a hop across two of them
    /// would ask for the whole area, and get the same quarters, on every calculation.
    static func answered(_ boxes: [(box: Box, allStreets: Bool)], from: GeoCoordinate, to: GeoCoordinate, allStreets: Bool) -> Bool {
        boxes.contains { ($0.allStreets || !allStreets) && $0.box.contains(from) && $0.box.contains(to) }
    }

    /// `boxes` with every area whose four quarters are all among them, at any depth. Quarters are
    /// matched to about ten metres: an automatic area's title keeps five decimals.
    static func withSplitAreas(_ boxes: [(box: Box, allStreets: Bool)]) -> [(box: Box, allStreets: Bool)] {
        struct Key: Hashable { let s, w, n, e: Int }
        func key(_ box: Box) -> Key {
            Key(s: Int((box.south * 10_000).rounded()), w: Int((box.west * 10_000).rounded()), n: Int((box.north * 10_000).rounded()), e: Int((box.east * 10_000).rounded()))
        }
        var result = boxes
        for streets in [true, false] {
            // Every street answers for main roads too, so a main-road area may be made of either kind of quarter.
            var known = Set(result.filter { $0.allStreets || !streets }.map { key($0.box) })
            var frontier = result.filter { $0.allStreets || !streets }.map(\.box)
            while !frontier.isEmpty {
                var found: [Box] = []
                for box in frontier {
                    let h = box.height, w = box.width
                    let parents = [Box(south: box.south, west: box.west, north: box.north + h, east: box.east + w),
                                   Box(south: box.south, west: box.west - w, north: box.north + h, east: box.east),
                                   Box(south: box.south - h, west: box.west, north: box.north, east: box.east + w),
                                   Box(south: box.south - h, west: box.west - w, north: box.north, east: box.east)]
                    for parent in parents where !known.contains(key(parent)) {
                        guard let quarters = quarters(parent), quarters.allSatisfy({ known.contains(key($0)) }) else { continue }
                        known.insert(key(parent)); found.append(parent)
                        if streets || !result.contains(where: { key($0.box) == key(parent) }) { result.append((parent, streets)) }
                    }
                }
                frontier = found
            }
        }
        return result
    }

    /// Whether an answer holds any way at all; an area with nothing mapped answers with an empty document.
    static func hasWays(_ data: Data) -> Bool {
        data.range(of: Data("<way".utf8)) != nil
    }

    /// Joins overlapping boxes while the joined box stays small enough to fetch at once.
    static func merge(_ boxes: [Box], limit: Double) -> [Box] {
        var result: [Box] = []
        for box in boxes.sorted(by: { $0.west < $1.west }) where box.height <= limit && box.width <= limit {
            var current = box
            var changed = true
            while changed {
                changed = false
                if let index = result.firstIndex(where: { $0.intersects(current) && $0.union(current).height <= limit && $0.union(current).width <= limit }) {
                    current = result.remove(at: index).union(current); changed = true
                }
            }
            result.append(current)
        }
        return result
    }

    static let railways = "rail|subway|light_rail|tram|monorail|narrow_gauge"
    static let mainRoads = "motorway|trunk|primary|secondary|tertiary|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link"

    public static func query(_ area: Area) -> String {
        let box = area.box.overpass
        if area.ferries {
            let ways = (area.parts.isEmpty ? [area.box] : area.parts).map { "way[\"route\"=\"ferry\"](\($0.overpass));" }.joined()
            return "[out:xml][timeout:\(area.parts.count > 1 ? 120 : 90)][maxsize:67108864];(\(ways));(._;>;);out body qt;"
        }
        let roads = area.allStreets ? "way[\"highway\"](\(box));" : "way[\"highway\"~\"^(\(mainRoads))$\"](\(box));"
        // Ferry crossings come with the roads: without them a boat ride can only look like a gap or a drive.
        return "[out:xml][timeout:120][maxsize:268435456];(way[\"railway\"~\"^(\(railways))$\"](\(box));way[\"route\"=\"ferry\"](\(box));\(roads));(._;>;);out body qt;"
    }

    /// The public Overpass servers of one operator, the load-balanced name first. Only these are asked:
    /// the same operator answers on each, so no rectangle goes anywhere new.
    public static let hosts = ["https://overpass-api.de", "https://z.overpass-api.de", "https://lz4.overpass-api.de"].map { URL(string: $0)! }
    public static let endpoint = hosts[0].appending(path: "api/interpreter")
    public static let maximumBytes = 64 * 1024 * 1024

    /// Sends one request and returns what came back. Tests pass their own, so no test reaches a server.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// An ephemeral session: no cookie, credential or cache is kept. URLSession asks for gzip by itself
    /// and unpacks the answer as it arrives; setting Accept-Encoding by hand would stop that unpacking.
    public static let liveTransport: Transport = { request in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
    public typealias Sleep = @Sendable (Double) async throws -> Void
    public static let liveSleep: Sleep = { try await Task.sleep(for: .seconds($0)) }

    /// How many rounds over the servers an area is asked for before it is left for the next calculation.
    static let rounds = 4

    /// Fetches one area. A server that answers with a gateway error (its backend is overloaded) or
    /// cannot be connected to is passed over for the next one at once. A server that says this Mac
    /// has used its slots is waited out until the slot it announces on its status page, and asked
    /// again; when every server is busy, the wait is at least 30 seconds, growing each round. An
    /// area that still fails is fetched again on the next calculation.
    public static func fetch(_ area: Area, transport: Transport = liveTransport, sleep: Sleep = liveSleep) async throws -> Data {
        var first = 0
        for round in 0..<rounds {
            var limited: URL?, unreachable: Error?, reached = false
            for offset in 0..<hosts.count {
                let host = hosts[(first + offset) % hosts.count]
                do { return try await fetchOnce(area, host: host, transport: transport) }
                catch Busy.gateway { reached = true; continue }
                // A server that took the request and then dropped it is overloaded, not out of reach:
                // the others are tried, and the round's wait follows if they fail too.
                catch let error as URLError where [.networkConnectionLost, .secureConnectionFailed, .timedOut].contains(error.code) {
                    reached = true; continue
                }
                catch Busy.rateLimited { limited = host; reached = true; break }
                catch let error where isConnectionFailure(error) {
                    // This Mac has no network at all: no other server will answer either.
                    if (error as? URLError)?.code == .notConnectedToInternet { throw error }
                    unreachable = error; continue
                }
            }
            // No server could be reached at all: the caller stops asking for the remaining areas.
            if !reached, let unreachable { throw unreachable }
            guard round < rounds - 1 else { break }
            let step = 30 * Double(round + 1)
            if let limited {
                // Asked again where the slot is, once it is free.
                first = hosts.firstIndex(of: limited) ?? 0
                try await sleep(await slotWait(limited, transport: transport) ?? step)
            } else {
                first = 0
                try await sleep(max(step, await slotWait(hosts[0], transport: transport) ?? step))
            }
        }
        throw LibraryError.temporal(String(localized: "OpenStreetMap 서버가 바빠 지도 자료를 받지 못했습니다. 다음 계산 때 다시 받습니다."))
    }
    enum Busy: Error {
        /// The server says this Mac has used its slots (429, or a rate_limited remark): wait for one.
        case rateLimited
        /// The server's gateway answered for an overloaded backend (502, 503, 504): try the next server.
        case gateway
    }

    /// How long to wait before asking a server again, from its status page: until the earliest slot it
    /// announces, at least 5 seconds and at most 2 minutes. Nil when the page cannot be read.
    static func slotWait(_ host: URL, transport: Transport) async -> Double? {
        var request = URLRequest(url: host.appending(path: "api/status"))
        request.timeoutInterval = 15
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await transport(request), (response as? HTTPURLResponse)?.statusCode == 200,
              let seconds = secondsUntilSlot(String(decoding: data.prefix(16_384), as: UTF8.self)) else { return nil }
        return min(120, max(5, seconds))
    }

    /// Seconds until a slot is free, read from an Overpass status page: 0 when it says "2 slots available
    /// now." (or "Rate limit: 0", no limit), the earliest "Slot available after: …, in 25 seconds." otherwise.
    /// Nil when the text says neither.
    static func secondsUntilSlot(_ status: String) -> Double? {
        var earliest: Double?
        for line in status.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
            if line == "rate limit: 0" { return 0 }
            if line.hasSuffix("available now."), let count = Int(line.prefix { $0.isNumber }), count > 0 { return 0 }
            if line.hasPrefix("slot available after:"), let range = line.range(of: ", in ") {
                let words = line[range.upperBound...].split(separator: " ")
                if let seconds = words.first.flatMap({ Double($0) }), words.dropFirst().first?.hasPrefix("second") == true {
                    earliest = min(earliest ?? seconds, max(0, seconds))
                }
            }
        }
        return earliest
    }

    /// Whether a request failed for want of a connection to that one server.
    static func isConnectionFailure(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code)
    }

    /// The server gave up on the area (too much data or too long to gather): ask for it in quarters.
    enum TooLarge: Error { case tooLarge }

    /// The area cut into four, each half as tall and wide; nil when it is already small enough that
    /// cutting it again would not help.
    static func quarters(_ box: Box) -> [Box]? {
        guard box.height > 0.02 || box.width > 0.02 else { return nil }
        let midLat = (box.south + box.north) / 2, midLon = (box.west + box.east) / 2
        return [Box(south: box.south, west: box.west, north: midLat, east: midLon), Box(south: box.south, west: midLon, north: midLat, east: box.east),
                Box(south: midLat, west: box.west, north: box.north, east: midLon), Box(south: midLat, west: midLon, north: box.north, east: box.east)]
    }

    /// An answer can be a well-formed document that only says the query failed (a remark instead of
    /// data): such an answer is never taken as "nothing mapped here".
    static func check(_ data: Data) throws {
        guard let remark = data.range(of: Data("<remark>".utf8)) else { return }
        let text = String(decoding: data[remark.lowerBound...].prefix(400), as: UTF8.self).lowercased()
        guard text.contains("error") else { return }
        if text.contains("rate_limited") { throw Busy.rateLimited }
        if text.contains("timed out") || text.contains("out of memory") { throw TooLarge.tooLarge }
        throw LibraryError.temporal(String(localized: "OpenStreetMap에서 받은 지도 자료를 읽을 수 없습니다."))
    }

    /// Whether a fetch failed because this Mac cannot reach the server at all, not because of one area.
    static func isUnreachable(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code)
    }

    static let userAgent = "Trailback-macOS (local travel archive)"

    /// The request carries the rectangle and a generic client name, nothing else.
    static func fetchOnce(_ area: Area, host: URL = hosts[0], transport: Transport = liveTransport) async throws -> Data {
        var request = URLRequest(url: host.appending(path: "api/interpreter"))
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        var allowed = CharacterSet.urlQueryAllowed; allowed.remove(charactersIn: "&=+")
        request.httpBody = Data(("data=" + (query(area).addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).utf8)
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw LibraryError.unavailable("OpenStreetMap") }
        if [406, 429].contains(http.statusCode) { throw Busy.rateLimited }
        if [502, 503, 504].contains(http.statusCode) { throw Busy.gateway }
        if data.count > maximumBytes { throw TooLarge.tooLarge }
        guard http.statusCode == 200, !data.isEmpty,
              String(decoding: data.prefix(512), as: UTF8.self).contains("<osm") else {
            throw LibraryError.temporal(String(localized: "OpenStreetMap에서 받은 지도 자료를 읽을 수 없습니다."))
        }
        try check(data)
        return data
    }
}
