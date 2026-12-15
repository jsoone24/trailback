import CSQLite
import Foundation

/// One place row as a row source gives it: the store's columns and the row's box.
struct OfflinePlaceRow: Equatable {
    /// The OpenStreetMap key: id × 4 + type.
    var key: Int64
    /// The class as stored (`OfflinePlaceClass.rawValue`); a number this build does not know is kept as it is.
    var placeClass: Int
    var rank: Int
    var point: E7Point
    var areaSquareMetres: Int
    var names: OfflineNames
    var box: E7Box
    /// Read only when the question asks for the details: the rest of the row.
    var population: Int?
    var wikidata: String?
    var flags = 0
    /// The footprint as stored (`OfflinePlaceGeometry.encode`); nil for a place mapped only as a point.
    var footprint: [UInt8]?

    /// The row as the place questions answer it; nil for a class this build does not know.
    func landmark() throws -> LandmarkFootprint? {
        guard let placeClass = OfflinePlaceClass(rawValue: placeClass) else { return nil }
        return LandmarkFootprint(key: key, placeClass: placeClass, rank: rank, point: point, areaSquareMetres: areaSquareMetres,
            population: population, wikidata: wikidata, names: names, isRegion: flags & OfflinePlaceStoreBuilder.regionFlag != 0,
            footprint: try footprint.map(OfflinePlaceGeometry.decode))
    }
}

/// One airport row as a row source gives it.
struct OfflineAirportRow: Equatable {
    var id: Int64
    var point: E7Point
    var iata: String?, icao: String?
    var names: OfflineNames
    var kind: String?
    var areaSquareMetres: Int
    var box: E7Box
    /// The footprint as stored; read only when the question asks for it.
    var footprint: [UInt8]?

    func airport() throws -> OfflineAirport {
        OfflineAirport(id: id, point: point, iata: iata, icao: icao, names: names, kind: kind, areaSquareMetres: areaSquareMetres,
                       footprint: try footprint.map(OfflinePlaceGeometry.decode))
    }
}

/// Which place rows a question reads, by what they are and how well known. A row source gives every
/// row of these whose box meets the box asked for, and may give others: the question itself decides
/// what it uses. Precise enough that a hosted pack reads only the groups a question needs
/// (`HostedPlacePack.groups(for:)`).
struct OfflinePlaceKinds: Equatable, Sendable {
    /// Cities down to localities (classes 1–9).
    var settlements = false
    /// Cities alone (class 1); every settlement when `settlements` is set too.
    var cities = false
    /// Named squares of at least this rank; nil for none.
    var squares: Int?
    /// Islands, islets and any class under 20 that is none of the others, but the bounded areas.
    var islands = false
    /// Protected areas, archipelagos and administrative areas (classes 13–15), which only name a
    /// spot their outline holds: read by naming alone, never by a question that asks for every place.
    var areas = false
    /// Parks and gardens of at least this rank; nil for none.
    var open: Int?
    /// Every other landmark and sight (classes from 20) of at least this rank; nil for none.
    var landmarks: Int?

    static let all = OfflinePlaceKinds(settlements: true, squares: 0, islands: true, open: 0, landmarks: 0)
    static let settlements = OfflinePlaceKinds(settlements: true)
    /// What `landmarks(in:minRank:squares:)` reads.
    static func landmarks(minRank: Int, squares: Bool) -> OfflinePlaceKinds {
        OfflinePlaceKinds(squares: squares ? minRank : nil, open: minRank, landmarks: minRank)
    }

    static let squareClass = OfflinePlaceClass.square.rawValue
    static let parkClass = OfflinePlaceClass.park.rawValue, gardenClass = OfflinePlaceClass.garden.rawValue

    static let boundedClasses = OfflinePlaceClass.protectedArea.rawValue...OfflinePlaceClass.adminArea.rawValue

    func takes(placeClass: Int, rank: Int) -> Bool {
        switch placeClass {
        case 1...9: settlements || (cities && placeClass == 1)
        case Self.boundedClasses: areas
        case Self.squareClass: squares.map { rank >= $0 } ?? false
        case Self.parkClass, Self.gardenClass: open.map { rank >= $0 } ?? false
        case 20...: landmarks.map { rank >= $0 } ?? false
        default: islands
        }
    }

    /// The same as a condition on the R*Tree's class and rank columns.
    var sql: String? {
        func ranked(_ classes: String, _ rank: Int) -> String { rank > 0 ? "(\(classes) AND b.rank >= \(rank))" : classes }
        var parts: [String] = []
        if settlements { parts.append("b.class BETWEEN 1 AND 9") } else if cities { parts.append("b.class = 1") }
        if let squares { parts.append(ranked("b.class = \(Self.squareClass)", squares)) }
        let bounded = Self.boundedClasses
        if islands {
            parts.append("(b.class < 1 OR (b.class > \(Self.squareClass) AND b.class < \(bounded.lowerBound)) OR (b.class > \(bounded.upperBound) AND b.class < 20))")
        }
        if areas { parts.append("b.class BETWEEN \(bounded.lowerBound) AND \(bounded.upperBound)") }
        let openList = "\(Self.parkClass), \(Self.gardenClass)"
        if let open, let landmarks, open == landmarks {
            parts.append(ranked("b.class >= 20", open))
        } else {
            if let open { parts.append(ranked("b.class IN (\(openList))", open)) }
            if let landmarks { parts.append(ranked("(b.class >= 20 AND b.class NOT IN (\(openList)))", landmarks)) }
        }
        return parts.isEmpty ? "0" : "(" + parts.joined(separator: " OR ") + ")"
    }
}

/// Where the reader's place and airport questions get their rows: the store file's own tables, or the
/// cell blocks of a hosted pack. The questions themselves (`OfflinePlaceStore.Reader`) are written once,
/// above this. Used by one thread, as a store connection is.
///
/// A source that cannot read part of what a box needs throws (`OfflinePlaceStore.Unavailable`); it never
/// gives fewer rows as if there were no more: an answer of "nothing here" is kept by the library as final.
protocol OfflinePlaceRowSource: AnyObject {
    /// Every place row of `kinds` whose box meets `box`, edges included, each once, in no promised order.
    /// With `details` the population, Wikidata id, flags and footprint are read as well.
    func places(meeting box: E7Box, _ kinds: OfflinePlaceKinds, details: Bool, _ body: (OfflinePlaceRow) throws -> Void) throws
    /// Every airport whose box meets `box`, each once, in no promised order; with `footprints`, its footprint too.
    func airports(meeting box: E7Box, footprints: Bool, _ body: (OfflineAirportRow) throws -> Void) throws
    /// The names of places by key; a key the source does not have is left out. `points` gives, for a
    /// key, a point inside that place's box (its own point, or one inside its footprint): a source with
    /// no list of keys finds the place there.
    func names(of keys: Set<Int64>, at points: [Int64: E7Point]) throws -> [Int64: OfflineNames]
}

extension OfflinePlaceStore.Connection: OfflinePlaceRowSource {
    func places(meeting box: E7Box, _ kinds: OfflinePlaceKinds, details: Bool, _ body: (OfflinePlaceRow) throws -> Void) throws {
        let more = details ? ", p.population, p.wikidata, p.flags, p.footprint" : ""
        let condition = kinds.sql.map { " AND \($0)" } ?? ""
        let otherAt: Int32 = details ? 17 : 13
        try rows("SELECT p.osm, p.class, p.rank, p.lat, p.lon, p.area_m2, p.name, p.name_ko, p.name_en, b.min_lat, b.min_lon, b.max_lat, b.max_lon\(more)\(otherNameColumns("p.osm")) FROM place_box b JOIN place p ON p.id = b.id WHERE b.min_lon <= ?1 AND b.max_lon >= ?2 AND b.min_lat <= ?3 AND b.max_lat >= ?4\(condition)",
                 [box.east, box.west, box.north, box.south]) { row in
            var place = OfflinePlaceRow(key: row.int(0), placeClass: Int(row.int(1)), rank: Int(row.int(2)),
                point: E7Point(lat: Int32(row.int(3)), lon: Int32(row.int(4))), areaSquareMetres: Int(row.int(5)),
                names: OfflineNames(name: row.text(6), ko: row.text(7), en: row.text(8), other: otherNames(row, from: otherAt)),
                box: E7Box(south: row.int(9), west: row.int(10), north: row.int(11), east: row.int(12)))
            if details {
                place.population = row.optionalInt(13).map(Int.init); place.wikidata = row.text(14)
                place.flags = Int(row.int(15)); place.footprint = try row.blob(16)
            }
            try body(place)
        }
    }

    /// The columns that read a row's names in `nameLanguages`, by its OpenStreetMap key; none when it reads no other language.
    func otherNameColumns(_ key: String) -> String {
        nameLanguages.map { ", (SELECT name FROM place_name WHERE osm = \(key) AND lang = '\($0)')" }.joined()
    }
    /// The names in `nameLanguages` from the columns `otherNameColumns` added, from `first` on; nil for none.
    func otherNames(_ row: Row, from first: Int32) -> [String: String]? {
        var found: [String: String] = [:]
        for (index, language) in nameLanguages.enumerated() { if let name = row.text(first + Int32(index)) { found[language] = name } }
        return found.isEmpty ? nil : found
    }

    func airports(meeting box: E7Box, footprints: Bool, _ body: (OfflineAirportRow) throws -> Void) throws {
        let otherAt: Int32 = footprints ? 15 : 14
        try rows("SELECT a.id, a.lat, a.lon, a.iata, a.icao, a.name, a.name_ko, a.name_en, a.kind, a.area_m2, b.min_lat, b.min_lon, b.max_lat, b.max_lon\(footprints ? ", a.footprint" : "")\(otherNameColumns("a.id")) FROM airport_box b JOIN airport a ON a.id = b.id WHERE b.min_lon <= ?1 AND b.max_lon >= ?2 AND b.min_lat <= ?3 AND b.max_lat >= ?4",
                 [box.east, box.west, box.north, box.south]) { row in
            try body(OfflineAirportRow(id: row.int(0), point: E7Point(lat: Int32(row.int(1)), lon: Int32(row.int(2))), iata: row.text(3),
                icao: row.text(4), names: OfflineNames(name: row.text(5), ko: row.text(6), en: row.text(7), other: otherNames(row, from: otherAt)), kind: row.text(8),
                areaSquareMetres: Int(row.int(9)), box: E7Box(south: row.int(10), west: row.int(11), north: row.int(12), east: row.int(13)),
                footprint: footprints ? try row.blob(14) : nil))
        }
    }

    /// By the store's own list of keys; the points are not needed.
    func names(of keys: Set<Int64>, at points: [Int64: E7Point]) throws -> [Int64: OfflineNames] {
        var found: [Int64: OfflineNames] = [:]
        for key in keys {
            try rows("SELECT p.name, p.name_ko, p.name_en\(otherNameColumns("p.osm")) FROM place p WHERE p.osm = ?1", [key]) { row in
                found[key] = OfflineNames(name: row.text(0), ko: row.text(1), en: row.text(2), other: otherNames(row, from: 3))
            }
        }
        return found
    }
}
