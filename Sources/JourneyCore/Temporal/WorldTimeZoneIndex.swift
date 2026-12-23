import Foundation

/// Memory-mapped worldwide polygon index. All vertices/holes are retained at
/// microdegree precision; boundary uncertainty stays explicit.
public final class WorldTimeZoneIndex: @unchecked Sendable {
    private struct Metadata: Decodable {
        let version: String
        let zones: [String]
        let source: String
        let license: String
        let coordinateScale: Int
    }
    private let data: Data
    private let cells: [[Int]]
    private let offsets: [Int]
    private let polygonStart: Int
    private let zones: [String]
    /// Zones asked of the system so far and whether it knows them (`TimeZone(identifier:)` costs about 9 µs, so each is asked once).
    /// Asked only for the few zones a lookup names, never for the whole list at start: on Windows that burst, beside other threads
    /// using time zones, ended in heap corruption.
    private var knownZones: [String: Bool] = [:]
    private func systemKnows(_ identifier: String) -> Bool {
        edgeLock.lock(); defer { edgeLock.unlock() }
        if let known = knownZones[identifier] { return known }
        let known = TimeZone(identifier: identifier) != nil
        knownZones[identifier] = known
        return known
    }
    private let edgeLock = NSLock()
    /// A polygon's vertices with its edges listed by latitude band (1/64 degree, about 1.7 km), so one
    /// lookup visits only the edges near its own latitude. An edge is listed in every band it spans.
    private struct PolygonEdges {
        let coordinates: [Int32]
        let firstBand: Int
        let bands: [[Int32]]
        func edges(inBand band: Int) -> [Int32] {
            let local = band - firstBand
            return bands.indices.contains(local) ? bands[local] : []
        }
        /// The band an edge is listed in first, given its lower latitude: its own band, kept within the
        /// polygon's bands as `contains` lists it.
        func listingBand(_ latitude: Double) -> Int { min(firstBand + bands.count - 1, max(firstBand, WorldTimeZoneIndex.band(latitude))) }
    }
    private static let bandsPerDegree = 64.0
    private static let bandCount = 180 * 64
    /// The band of a latitude in degrees. The same function places edges and queries, so an edge whose
    /// latitude span meets a query's span always shares a band with it.
    private static func band(_ latitude: Double) -> Int {
        min(bandCount - 1, max(0, Int(floor((latitude + 90) * bandsPerDegree))))
    }
    private var edgeCache: [Int: PolygonEdges] = [:]
    public let version: String
    public let sourceURL: String
    public let license: String

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 20, data.prefix(8) == Data("JTZIDX02".utf8) else { throw Self.invalid }
        var cursor = 8
        func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            guard cursor <= data.count - MemoryLayout<T>.size else { throw Self.invalid }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: T.self) }
            cursor += MemoryLayout<T>.size
            return T(littleEndian: value)
        }
        let length = Int(try integer(UInt32.self))
        guard length <= 131_072, cursor <= data.count - length else { throw Self.invalid }
        let metadata = try JSONDecoder().decode(Metadata.self, from: data[cursor..<(cursor + length)])
        cursor += length
        guard metadata.coordinateScale == 1_000_000, !metadata.zones.isEmpty, metadata.zones.count <= 4096,
              // A system whose time zone data is older than the index (the ICU in a Swift toolchain, a distro's tzdata)
              // may lack a zone the index names; those few are left out of answers, the index still reads.
              metadata.zones.filter({ TimeZone(identifier: $0) == nil }).count <= 16,
              try integer(UInt32.self) == 16_200 else { throw Self.invalid }
        var cells: [[Int]] = []
        for _ in 0..<16_200 {
            let count = Int(try integer(UInt32.self))
            guard count <= 4096 else { throw Self.invalid }
            cells.append(try (0..<count).map { _ in Int(try integer(UInt32.self)) })
        }
        let count = Int(try integer(UInt32.self))
        guard (1...500_000).contains(count) else { throw Self.invalid }
        var offsets: [Int] = []
        for _ in 0...count {
            let value = try integer(UInt64.self)
            guard value <= UInt64(data.count), offsets.last.map({ $0 < Int(value) }) ?? (value == 0) else { throw Self.invalid }
            offsets.append(Int(value))
        }
        guard offsets.last == data.count - cursor, cells.joined().allSatisfy({ $0 < count }) else { throw Self.invalid }
        self.data = data; self.cells = cells; self.offsets = offsets; polygonStart = cursor
        zones = metadata.zones
        version = metadata.version; sourceURL = metadata.source; license = metadata.license
    }

    /// Includes zones within the declared location uncertainty of a boundary.
    /// Returning several IDs is deliberate: the caller must not choose silently.
    public func timeZoneIDs(at coordinate: GeoCoordinate, uncertaintyMeters: Double = 25) throws -> [String] {
        _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard uncertaintyMeters.isFinite, (0...1000).contains(uncertaintyMeters) else { throw Self.invalid }
        let latitudeDelta = (uncertaintyMeters + 0.1) / 110_000
        let longitudeDelta = min(180, latitudeDelta / max(0.000001, cos(coordinate.latitude * .pi / 180)))
        var longitudes = [coordinate.longitude]
        if coordinate.longitude + longitudeDelta >= 180 { longitudes.append(coordinate.longitude - 360) }
        if coordinate.longitude - longitudeDelta <= -180 { longitudes.append(coordinate.longitude + 360) }
        var result: [String] = []
        var candidates: [Int] = []
        try data.withUnsafeBytes { raw in
            for longitude in longitudes {
                let lowerY = min(89, max(0, Int(floor((coordinate.latitude - latitudeDelta + 90) / 2))))
                let upperY = min(89, max(0, Int(floor((coordinate.latitude + latitudeDelta + 90) / 2))))
                let lowerX = Int(floor((longitude - longitudeDelta + 180) / 2))
                let upperX = Int(floor((longitude + longitudeDelta + 180) / 2))
                candidates.removeAll(keepingCapacity: true)
                for y in lowerY...upperY {
                    for rawX in lowerX...upperX {
                        let x = ((rawX % 180) + 180) % 180
                        candidates.append(contentsOf: cells[y * 180 + x])
                    }
                }
                candidates.sort()
                var previous = -1
                for index in candidates where index != previous {
                    previous = index
                    try Task.checkCancellation()
                    if let zone = try contains(index: index, longitude: longitude, latitude: coordinate.latitude,
                        uncertaintyMeters: uncertaintyMeters + 0.1, raw: raw), !result.contains(zone) { result.append(zone) }
                }
            }
        }
        return result.filter { systemKnows($0) }.sorted()
    }

    private func contains(index: Int, longitude: Double, latitude: Double,
        uncertaintyMeters: Double, raw: UnsafeRawBufferPointer) throws -> String? {
        var cursor = polygonStart + offsets[index]
        let limit = polygonStart + offsets[index + 1]
        func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            guard cursor <= limit - MemoryLayout<T>.size else { throw Self.invalid }
            let value = raw.loadUnaligned(fromByteOffset: cursor, as: T.self)
            cursor += MemoryLayout<T>.size; return T(littleEndian: value)
        }
        func scalar() throws -> Double { Double(try integer(Int32.self)) / 1_000_000 }
        let zone = Int(try integer(UInt16.self)), count = Int(try integer(UInt16.self))
        guard zone < zones.count, count > 0 else { throw Self.invalid }
        let minX = try scalar(), minY = try scalar(), maxX = try scalar(), maxY = try scalar()
        let latitudeDelta = uncertaintyMeters / 110_000
        let longitudeDelta = min(180, latitudeDelta / max(0.000001, cos(latitude * .pi / 180)))
        guard longitude >= minX - longitudeDelta, longitude <= maxX + longitudeDelta,
              latitude >= minY - latitudeDelta, latitude <= maxY + latitudeDelta else { return nil }
        let edges: PolygonEdges
        edgeLock.lock()
        let retained = edgeCache[index]
        edgeLock.unlock()
        if let retained { edges = retained }
        else {
            let firstBand = Self.band(minY), lastBand = max(firstBand, Self.band(maxY))
            var bands = Array(repeating: [Int32](), count: lastBand - firstBand + 1), coordinates: [Int32] = []
            for _ in 0..<count {
                let points = Int(try integer(UInt32.self))
                guard points >= 4, points <= (limit - cursor) / 8 else { throw Self.invalid }
                var previousX: Int64 = 0, previousY: Int64 = 0
                var firstX: Int64 = 0, firstY: Int64 = 0
                for vertex in 0..<points {
                    if vertex.isMultiple(of: 4096) { try Task.checkCancellation() }
                    let x = previousX + Int64(try integer(Int32.self)), y = previousY + Int64(try integer(Int32.self))
                    guard (-180_000_000...180_000_000).contains(x), (-90_000_000...90_000_000).contains(y) else { throw Self.invalid }
                    let offset = coordinates.count
                    coordinates.append(Int32(x)); coordinates.append(Int32(y))
                    if vertex > 0 {
                        // Kept within the polygon's own bands even if a vertex lies outside its stated box.
                        let lower = min(lastBand, max(firstBand, Self.band(Double(min(previousY, y)) / 1_000_000)))
                        let upper = max(firstBand, min(lastBand, Self.band(Double(max(previousY, y)) / 1_000_000)))
                        for band in lower...upper { bands[band - firstBand].append(Int32(offset)) }
                    } else { firstX = x; firstY = y }
                    previousX = x; previousY = y
                }
                guard previousX == firstX, previousY == firstY else { throw Self.invalid }
            }
            guard cursor == limit else { throw Self.invalid }
            let prepared = PolygonEdges(coordinates: coordinates, firstBand: firstBand, bands: bands)
            edgeLock.lock()
            if edgeCache[index] == nil { edgeCache[index] = prepared }
            edges = edgeCache[index] ?? prepared
            edgeLock.unlock()
        }
        // Every edge that can decide the answer (one crossing this latitude, or one within the
        // uncertainty, which is less than `latitudeDelta` away) lies in these bands; others change nothing.
        // An edge spanning several of them is visited once, in the first of them it is listed in.
        let lower = Self.band(latitude - latitudeDelta), upper = Self.band(latitude + latitudeDelta)
        var inside = false
        let scaleX = 111_195 * cos(latitude * .pi / 180), scaleY = 111_195.0
        for band in lower...upper {
            for stored in edges.edges(inBand: band) {
                let offset = Int(stored)
                let x = Double(edges.coordinates[offset]) / 1_000_000, y = Double(edges.coordinates[offset + 1]) / 1_000_000
                let previousX = Double(edges.coordinates[offset - 2]) / 1_000_000, previousY = Double(edges.coordinates[offset - 1]) / 1_000_000
                if band > lower, max(lower, edges.listingBand(min(previousY, y))) < band { continue }
                let ax = (previousX - longitude) * scaleX, ay = (previousY - latitude) * scaleY
                let bx = (x - longitude) * scaleX, by = (y - latitude) * scaleY
                let dx = bx - ax, dy = by - ay, squared = dx * dx + dy * dy
                let fraction = squared > 0 ? min(1, max(0, -(ax * dx + ay * dy) / squared)) : 0
                if hypot(ax + fraction * dx, ay + fraction * dy) <= uncertaintyMeters { return zones[zone] }
                if (y > latitude) != (previousY > latitude),
                   longitude < (previousX - x) * (latitude - y) / (previousY - y) + x { inside.toggle() }
            }
        }
        return inside ? zones[zone] : nil
    }

    private static var invalid: LibraryError { .temporal(String(localized: "전 세계 시간대 경계 자료의 형식을 확인할 수 없습니다.")) }
}
