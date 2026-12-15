import Foundation

/// The aerodromes with an IATA or ICAO code the offline place store has around one trip, kept in the
/// library by 다시 계산 so that viewing the trip never needs the store: their footprints and names join
/// the bundled airport catalog (`AirportCatalog.merging`). A newer store changes nothing until the
/// trip is calculated again.
public struct OfflineAirportSet: Codable, Identifiable, Equatable, Sendable {
    public struct Airport: Codable, Equatable, Sendable {
        /// The place store's key: OpenStreetMap id × 4 + type.
        public let osmID: Int64
        public let iata: String?, icao: String?
        public let names: OfflineNames
        public let latitude: Double, longitude: Double
        /// `aerodrome:type`, when tagged.
        public let kind: String?
        public let areaSquareMetres: Int
        /// The footprint simplified to at most `footprintVertices` points, as `OfflinePlaceGeometry.encode` stores it.
        public let footprint: Data?
    }
    public let id: UUID
    public let tripID: UUID
    public let storeBuildID: String
    public let version: Int
    /// Names this set's contents: the store build and the airports in it.
    public let digest: String
    public let airports: [Airport]

    public static let version = 1
    /// Around every 0.5° cell the trip's positions touch, this far out.
    public static let padding = 50_000.0
    public static let footprintVertices = 64
    /// More than this many near one trip and the largest are kept.
    public static let maximumAirports = 3_000

    public init(tripID: UUID, storeBuildID: String, airports: [Airport]) {
        id = UUID(); self.tripID = tripID; self.storeBuildID = storeBuildID; version = Self.version
        let ordered = airports.sorted { $0.osmID < $1.osmID }
        self.airports = ordered
        digest = FileDigest.sha256(Data(([storeBuildID, "v\(Self.version)"] + ordered.map { "\($0.osmID)" }).joined(separator: ",").utf8))
    }

    /// The aerodromes of `found` that have a code, each with its footprint simplified for the library.
    /// Fewer airports than this are simplified on the calling thread.
    static let parallelMinimum = 64

    public static func airports(_ found: [OfflineAirport], width: Int = RoutingTuning.workers) -> [Airport] {
        let coded = found.filter { ($0.iata?.isEmpty == false) || ($0.icao?.isEmpty == false) }
            .sorted { a, b in
                if (a.iata != nil) != (b.iata != nil) { return a.iata != nil }
                return a.areaSquareMetres == b.areaSquareMetres ? a.id < b.id : a.areaSquareMetres > b.areaSquareMetres
            }
        let kept = Array(coded.prefix(maximumAirports))
        // Each airport's footprint is simplified on its own, runs of them side by side, put back in order.
        let width = kept.count < parallelMinimum ? 1 : width
        let part = max(16, kept.count / (max(1, width) * 4) + 1)
        let runs = stride(from: 0, to: kept.count, by: part).map { Array(kept[$0..<min($0 + part, kept.count)]) }
        return ParallelWork.mapInOrder(runs, width: width) { run in
            run.map { airport in
                let footprint = airport.footprint.flatMap {
                    OfflinePlaceGeometry.simplifyFootprint($0, area: Double(airport.areaSquareMetres), maximum: footprintVertices)
                }
                return Airport(osmID: airport.id, iata: airport.iata?.uppercased(), icao: airport.icao?.uppercased(), names: airport.names,
                    latitude: airport.point.latitude, longitude: airport.point.longitude, kind: airport.kind,
                    areaSquareMetres: airport.areaSquareMetres, footprint: footprint.flatMap { try? Data(OfflinePlaceGeometry.encode($0)) })
            }
        }.flatMap { $0 }
    }

    /// The boxes asked of the store for a trip's positions: each 0.5° cell they touch, `padding` around it.
    public static func boxes(around coordinates: [GeoCoordinate]) -> [E7Box] {
        var cells = Set<[Int]>()
        for coordinate in coordinates {
            cells.insert([Int(floor(coordinate.latitude * 2)), Int(floor(coordinate.longitude * 2))])
        }
        return cells.sorted { $0[0] == $1[0] ? $0[1] < $1[1] : $0[0] < $1[0] }.map { cell in
            let south = Double(cell[0]) / 2, west = Double(cell[1]) / 2
            let dLat = padding / 111_195, dLon = padding / max(1_000, 111_195 * cos((south + 0.25) * .pi / 180))
            return E7Box(south: Int64((max(-90, south - dLat) * 1e7).rounded(.down)),
                         west: Int64((max(-180, west - min(180, dLon)) * 1e7).rounded(.down)),
                         north: Int64((min(90, south + 0.5 + dLat) * 1e7).rounded(.up)),
                         east: Int64((min(180, west + 0.5 + min(180, dLon)) * 1e7).rounded(.up)))
        }
    }

    /// Whether an aerodrome missing from the bundled catalog joins it: one mapped as an area of at least
    /// 1 km², with an IATA code or else at least 4 km², that is not only military, private or for gliders
    /// (one shared by the military and the public, `military/public`, is an airport like any other).
    /// A point alone, or a small field, would only make a town's photos look like an airport's.
    static func joins(_ airport: Airport) -> Bool {
        guard airport.footprint != nil else { return false }
        let kinds = (airport.kind?.lowercased() ?? "").split { "/;,".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
        guard kinds.isEmpty || !kinds.allSatisfy({ kind in ["military", "private", "gliding"].contains(where: { kind.contains($0) }) })
        else { return false }
        return airport.areaSquareMetres >= (airport.iata?.isEmpty == false ? 1_000_000 : 4_000_000)
    }
}

extension AirportCatalog {
    /// This catalog with a trip's offline aerodromes: a bundled airport stays as it is and takes the
    /// store's footprint and names when the codes match, or when its reference point lies in the
    /// footprint; an aerodrome within 3 km of a bundled airport adds nothing more. The others are added
    /// (see `OfflineAirportSet.joins`). The digest changes with the set, so only after a recalculation.
    public func merging(_ set: OfflineAirportSet?, width: Int = RoutingTuning.workers) -> AirportCatalog {
        guard let set, !set.airports.isEmpty else { return self }
        var list = airports
        var byCode: [String: Int] = [:]
        for (index, airport) in list.enumerated() {
            byCode["id:" + airport.id.uppercased()] = index
            if let iata = airport.iata?.uppercased() { byCode["iata:" + iata] = index }
        }
        let bundledCount = list.count
        var ids = Set(list.map(\.id)), addedCells: [String: [Int]] = [:]
        let indexByID = Dictionary(list.indices.map { (list[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        let extras = set.airports.sorted(by: { $0.areaSquareMetres == $1.areaSquareMetres ? $0.osmID < $1.osmID : $0.areaSquareMetres > $1.areaSquareMetres })
        // What each aerodrome is on its own (its position, its footprint, the bundled airports within
        // 3 km) is worked out side by side in runs; which it joins or enriches is decided below, in turn.
        // Codes are only ever added below, so one known now is still known when the aerodrome's turn
        // comes; the bundled airports near it would never be used, so they are not looked up.
        let codes = byCode
        func coded(_ extra: OfflineAirportSet.Airport) -> Bool {
            extra.iata.flatMap({ codes["iata:" + $0] }) != nil || extra.icao.flatMap({ codes["id:" + $0] }) != nil
        }
        let width = extras.count < OfflineAirportSet.parallelMinimum ? 1 : width
        let part = max(16, extras.count / (max(1, width) * 4) + 1)
        let runs = stride(from: 0, to: extras.count, by: part).map { Array(extras[$0..<min($0 + part, extras.count)]) }
        let looks = ParallelWork.mapInOrder(runs, width: width) { run in
            run.map { extra -> (coordinate: GeoCoordinate, footprint: [E7Part]?, bundled: [Int])? in
                guard let coordinate = try? GeoCoordinate(latitude: extra.latitude, longitude: extra.longitude) else { return nil }
                let footprint = extra.footprint.flatMap { try? OfflinePlaceGeometry.decode(Array($0)) }
                let bundled = coded(extra) ? [] : ((try? around(coordinate, pointRadius: 3_000, footprintRadius: 0)) ?? []).compactMap { indexByID[$0.airport.id] }
                return (coordinate, footprint, bundled)
            }
        }.flatMap { $0 }
        for (extra, look) in zip(extras, looks) {
            guard let (coordinate, footprint, bundled) = look else { continue }
            func enrich(_ index: Int) {
                if list[index].footprint == nil, let footprint { list[index].footprint = footprint }
                if list[index].names == nil, !extra.names.isEmpty { list[index].names = extra.names }
            }
            if let index = extra.iata.flatMap({ byCode["iata:" + $0] }) ?? extra.icao.flatMap({ byCode["id:" + $0] }) {
                if index < bundledCount { enrich(index) }
                continue
            }
            if !bundled.isEmpty {
                for index in bundled {
                    let point = E7Point(latitude: list[index].coordinate.latitude, longitude: list[index].coordinate.longitude)
                    if let footprint, OfflinePlaceGeometry.distance(from: point, to: footprint) <= Self.footprintReach { enrich(index) }
                }
                continue
            }
            let cell = (Int(floor(coordinate.latitude * 20)), Int(floor(coordinate.longitude * 20)))
            let close = (-1...1).contains { dy in (-1...1).contains { dx in
                (addedCells["\(cell.0 + dy):\(cell.1 + dx)"] ?? []).contains { GeoMath.distance(list[$0].coordinate, coordinate) <= 3_000 }
            } }
            guard !close, OfflineAirportSet.joins(extra) else { continue }
            let id = extra.icao ?? "osm-\(extra.osmID)"
            guard ids.insert(id).inserted else { continue }
            var place = AirportPlace(id: id, iata: extra.iata, name: extra.names.en ?? extra.names.name ?? extra.iata ?? id,
                coordinate: coordinate, country: "", type: extra.kind ?? "aerodrome", scheduledService: false)
            place.footprint = footprint
            place.names = extra.names.isEmpty ? nil : extra.names
            list.append(place)
            addedCells["\(cell.0):\(cell.1)", default: []].append(list.count - 1)
            byCode["id:" + id.uppercased()] = list.count - 1
            if let iata = extra.iata { byCode["iata:" + iata] = list.count - 1 }
        }
        return AirportCatalog(airports: list, sourceDigest: sourceDigest + ":" + set.digest)
    }

    /// The airport a flight left from or came down at, from the last position on the ground before it
    /// or the first after: the one airport with an IATA code whose footprint holds the point (or reaches
    /// within `footprintReach`), else the only one whose footprint lies within 5 km when that one is a
    /// large airport (at least 5 km²): a small city airport near the last photo in town is no answer.
    /// Nil otherwise, and always for airports known only by a reference point.
    public func flightEnd(_ coordinate: GeoCoordinate) -> AirportPlace? {
        guard let near = try? around(coordinate, pointRadius: 0, footprintRadius: 5_000)
            .filter({ $0.airport.iata != nil && $0.airport.footprint != nil }) else { return nil }
        let reached = near.filter(\.withinFootprint)
        if reached.count == 1 { return reached[0].airport }
        if reached.isEmpty, near.count == 1, let footprint = near[0].airport.footprint,
           OfflinePlaceGeometry.area(footprint) >= 5_000_000 { return near[0].airport }
        return nil
    }
}
