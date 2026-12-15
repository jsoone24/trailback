import CryptoKit
import CSQLite
import Foundation

/// Korean and English names, from a Wikidata JSON dump, for the places the OpenStreetMap planet left
/// without one, matched by the place's `wikidata` tag. A name OpenStreetMap has always stays; a Wikidata
/// label is taken only when it reads in its language (`AppLanguage.reads`), so an English label copied
/// into the Korean slot is not.
public enum OfflinePlaceWikidataNames {
    public struct Names: Equatable, Sendable {
        public var ko: String?, en: String?
        public init(ko: String? = nil, en: String? = nil) { self.ko = ko; self.en = en }
    }

    public struct Filled: Equatable, Sendable { public var ko = 0, en = 0 }

    /// The item numbers (Q…) of the store's places that miss a Korean or an English name.
    public static func wanted(in store: URL) throws -> Set<Int64> {
        var db: OpaquePointer?
        guard sqlite3_open_v2(store.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db); throw OfflinePlaceStoreBuilder.BuildError.io(store.path)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT wikidata FROM place WHERE wikidata GLOB 'Q[0-9]*' AND (name_ko IS NULL OR name_en IS NULL)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw OfflinePlaceStoreBuilder.BuildError.io(store.path) }
        defer { sqlite3_finalize(statement) }
        var wanted = Set<Int64>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0), let number = item(String(cString: text)) { wanted.insert(number) }
        }
        return wanted
    }

    /// The number of a `wikidata` tag ("Q42", or the first of "Q42;Q7").
    static func item(_ tag: String) -> Int64? {
        guard tag.first == "Q" else { return nil }
        return Int64(tag.dropFirst().prefix { $0.isNumber })
    }

    /// The item and its readable Korean and English labels, from one line of the dump (an entity
    /// followed by a comma), when the item is one of `wanted`; nil for anything else.
    public static func names(line: some Collection<UInt8>, wanted: Set<Int64>) -> (Int64, Names)? {
        // `{"type":"item","id":"Q42",…`: the id is near the start, so most lines end here.
        let head = Array(line.prefix(64))
        let marker = Array(#""id":"Q"#.utf8)
        guard let at = head.indices.first(where: { head[$0...].starts(with: marker) }) else { return nil }
        var number: Int64 = 0, index = at + marker.count, digits = 0
        while index < head.count, head[index] >= 48, head[index] <= 57, digits < 18 {
            number = number * 10 + Int64(head[index] - 48); index += 1; digits += 1
        }
        guard digits > 0, wanted.contains(number) else { return nil }
        var bytes = Array(line)
        while let last = bytes.last, last == UInt8(ascii: ",") || last == 10 || last == 13 || last == 32 { bytes.removeLast() }
        guard let entity = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              let labels = entity["labels"] as? [String: Any] else { return nil }
        func label(_ language: String, english: Bool) -> String? {
            guard let value = (labels[language] as? [String: Any])?["value"] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && AppLanguage.reads(trimmed, english: english) ? trimmed : nil
        }
        let names = Names(ko: label("ko", english: false), en: label("en", english: true))
        return names.ko == nil && names.en == nil ? nil : (number, names)
    }

    /// Writes the store again with each missing name filled from `names`, under a new build id (so a
    /// library names its spots again), and replaces it. The store is only replaced once complete.
    @discardableResult
    public static func fill(_ store: URL, with names: [Int64: Names], source: String, temporaryFolder: URL) throws -> Filled {
        try rewrite(store, source: source, kind: "wikidata", temporaryFolder: temporaryFolder) { writer in
            try writer.exec("CREATE TEMP TABLE wikidata_name(q INTEGER PRIMARY KEY, ko TEXT, en TEXT)")
            let insert = try writer.statement("INSERT OR REPLACE INTO wikidata_name VALUES(?,?,?)")
            for (item, name) in names { try insert.run([.int(item), .text(name.ko), .text(name.en)]) }
            for language in ["ko", "en"] {
                try writer.exec("""
                    UPDATE place SET name_\(language) = (SELECT \(language) FROM wikidata_name WHERE q = CAST(substr(place.wikidata, 2) AS INTEGER)),
                        flags = flags | \(language == "ko" ? taggedKoFlag : taggedEnFlag)
                    WHERE name_\(language) IS NULL AND wikidata GLOB 'Q[0-9]*'
                      AND EXISTS (SELECT 1 FROM wikidata_name WHERE q = CAST(substr(place.wikidata, 2) AS INTEGER) AND \(language) IS NOT NULL)
                    """)
            }
        }
    }

    /// Writes the store again with the names `matches` give places without a `wikidata` tag (each still
    /// under the name it was matched by), as `fill(_:with:)` does. The names an earlier fill by name gave
    /// (marked `namedKoFlag`/`namedEnFlag`) are taken off first, so a fill by name replaces the last one
    /// and never touches OpenStreetMap's names or those from a `wikidata` tag.
    @discardableResult
    public static func fill(_ store: URL, byName matches: [NameMatch], source: String, temporaryFolder: URL) throws -> Filled {
        try rewrite(store, source: source, kind: "wikidata_by_name", temporaryFolder: temporaryFolder) { writer in
            try writer.exec("UPDATE place SET name_ko = NULL, flags = flags & ~\(namedKoFlag) WHERE flags & \(namedKoFlag) != 0")
            try writer.exec("UPDATE place SET name_en = NULL, flags = flags & ~\(namedEnFlag) WHERE flags & \(namedEnFlag) != 0")
            try writer.exec("CREATE TEMP TABLE wikidata_match(id INTEGER PRIMARY KEY, label TEXT NOT NULL, ko TEXT, en TEXT)")
            let insert = try writer.statement("INSERT OR REPLACE INTO wikidata_match VALUES(?,?,?,?)")
            for match in matches { try insert.run([.int(Int64(match.place)), .text(match.label), .text(match.names.ko), .text(match.names.en)]) }
            for language in ["ko", "en"] {
                try writer.exec("""
                    UPDATE place SET name_\(language) = (SELECT \(language) FROM wikidata_match m WHERE m.id = place.id),
                        flags = flags | \(language == "ko" ? namedKoFlag : namedEnFlag)
                    WHERE name_\(language) IS NULL AND wikidata IS NULL
                      AND EXISTS (SELECT 1 FROM wikidata_match m WHERE m.id = place.id AND m.label = place.name AND m.\(language) IS NOT NULL)
                    """)
            }
        }
    }

    /// Bits of a place's `flags` saying a name is not OpenStreetMap's own: the Korean and the English name
    /// from the item its `wikidata` tag names, and from an item matched by name and position.
    public static let taggedKoFlag = 4, taggedEnFlag = 8, namedKoFlag = 16, namedEnFlag = 32

    private static func rewrite(_ store: URL, source: String, kind: String, temporaryFolder: URL,
                                _ body: (PlaceSQLite) throws -> Void) throws -> Filled {
        let files = FileManager.default
        let part = URL(fileURLWithPath: store.path + ".part")
        if files.fileExists(atPath: part.path) { try files.removeItem(at: part) }
        try files.copyItem(at: store, to: part)
        do {
            let writer = try PlaceSQLite(part, temporaryFolder: temporaryFolder)
            func count(_ sql: String) throws -> Int {
                var value = 0
                try writer.each(sql) { value = Int($0.int(0)) }
                return value
            }
            let koBefore = try count("SELECT count(*) FROM place WHERE name_ko IS NOT NULL")
            let enBefore = try count("SELECT count(*) FROM place WHERE name_en IS NOT NULL")
            var oldID = ""
            try writer.each("SELECT value FROM meta WHERE key = 'build_id'") { if case .string(let id) = $0.value(0) { oldID = id } }
            try writer.exec("BEGIN")
            try body(writer)
            let filled = Filled(ko: try count("SELECT count(*) FROM place WHERE name_ko IS NOT NULL") - koBefore,
                                en: try count("SELECT count(*) FROM place WHERE name_en IS NOT NULL") - enBefore)
            let digest = SHA256.hash(data: Data("\(oldID)|\(kind)|\(source)|\(filled.ko)|\(filled.en)".utf8))
            let meta = try writer.statement("INSERT OR REPLACE INTO meta VALUES(?,?)")
            for (key, value) in [("build_id", digest.map { String(format: "%02x", $0) }.joined()), ("\(kind)_source", source),
                                 ("\(kind)_ko", String(filled.ko)), ("\(kind)_en", String(filled.en))] {
                try meta.run([.text(key), .text(value)])
            }
            try writer.exec("COMMIT")
            try writer.close()
            _ = try OfflinePlaceStore.open(part)
            try files.removeItem(at: store)
            try files.moveItem(at: part, to: store)
            return filled
        } catch {
            try? files.removeItem(at: part)
            throw error
        }
    }

    // MARK: By name and position

    /// The store's places with neither a `wikidata` tag nor a Korean or English name, by the hash of
    /// their name, with where they are and how far a Wikidata item's point may be from theirs.
    public final class Unlinked: @unchecked Sendable {
        let byName: [UInt64: [Int32]]
        let lat: [Int32], lon: [Int32], reach: [Float]
        public var count: Int { byName.values.reduce(0) { $0 + $1.count } }
        init(byName: [UInt64: [Int32]], lat: [Int32], lon: [Int32], reach: [Float]) {
            self.byName = byName; self.lat = lat; self.lon = lon; self.reach = reach
        }
    }

    /// A place, the item whose label equals the place's name within its reach, and the item's names.
    public struct NameMatch: Equatable, Sendable {
        public var place: Int32, item: Int64, label: String, names: Names
        /// The item's English label as written, and the items it is an instance of (P31).
        public var english: String? = nil
        public var kinds: [Int64] = []

        /// One line of a file of matches kept for choosing which to take.
        public var line: String {
            func clean(_ text: String?) -> String { (text ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
            return [String(place), String(item), clean(label), clean(names.ko), clean(names.en), clean(english),
                    kinds.map(String.init).joined(separator: ",")].joined(separator: "\t")
        }
        public init(place: Int32, item: Int64, label: String, names: Names, english: String? = nil, kinds: [Int64] = []) {
            self.place = place; self.item = item; self.label = label; self.names = names; self.english = english; self.kinds = kinds
        }
        public init?(line: Substring) {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 7, let place = Int32(parts[0]), let item = Int64(parts[1]) else { return nil }
            func text(_ part: Substring) -> String? { part.isEmpty ? nil : String(part) }
            self.init(place: place, item: item, label: String(parts[2]), names: Names(ko: text(parts[3]), en: text(parts[4])),
                      english: text(parts[5]), kinds: parts[6].split(separator: ",").compactMap { Int64($0) })
        }
    }

    /// Letters and digits only, without case or diacritics: "Törvel Pass" and "Torvelpass" are one name.
    static func folded(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func hash(_ text: some Sequence<UInt8>) -> UInt64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text { value = (value ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return value
    }

    /// Two kilometres, or the place's own size when larger.
    static let minimumReach: Float = 2_000

    public static func unlinked(in store: URL) throws -> Unlinked {
        var db: OpaquePointer?
        guard sqlite3_open_v2(store.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db); throw OfflinePlaceStoreBuilder.BuildError.io(store.path)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        var top: Int64 = 0
        guard sqlite3_prepare_v2(db, "SELECT max(id) FROM place", -1, &statement, nil) == SQLITE_OK else { throw OfflinePlaceStoreBuilder.BuildError.io(store.path) }
        if sqlite3_step(statement) == SQLITE_ROW { top = sqlite3_column_int64(statement, 0) }
        sqlite3_finalize(statement)
        var lat = [Int32](repeating: 0, count: Int(top) + 1), lon = lat, reach = [Float](repeating: 0, count: Int(top) + 1)
        var byName: [UInt64: [Int32]] = [:]
        let sql = "SELECT id, name, lat, lon, area_m2 FROM place WHERE wikidata IS NULL AND name IS NOT NULL AND (name_ko IS NULL OR name_en IS NULL)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw OfflinePlaceStoreBuilder.BuildError.io(store.path) }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            guard let text = sqlite3_column_text(statement, 1) else { continue }
            let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, 1)))
            byName[hash(bytes), default: []].append(Int32(id))
            lat[id] = Int32(sqlite3_column_int64(statement, 2)); lon[id] = Int32(sqlite3_column_int64(statement, 3))
            reach[id] = max(minimumReach, Float(Double(sqlite3_column_int64(statement, 4)).squareRoot()))
        }
        return Unlinked(byName: byName, lat: lat, lon: lon, reach: reach)
    }

    /// The places one line of the dump matches: an item with a point (P625) and a readable Korean or English
    /// label, one of whose labels (any language) is a place's name and whose point is within its reach.
    public static func matches(line: some Collection<UInt8>, unlinked: Unlinked) -> [NameMatch] {
        let bytes = Array(line)
        guard bytes.count > 40, contains(bytes, #""P625""#), contains(bytes, #""language":"ko""#) || contains(bytes, #""language":"en""#) else { return [] }
        var trimmed = bytes[...]
        while let last = trimmed.last, last == UInt8(ascii: ",") || last == 10 || last == 13 || last == 32 { trimmed = trimmed.dropLast() }
        guard let entity = try? JSONSerialization.jsonObject(with: Data(trimmed)) as? [String: Any],
              let id = entity["id"] as? String, let item = Self.item(id),
              let labels = entity["labels"] as? [String: Any],
              let claims = entity["claims"] as? [String: Any], let points = claims["P625"] as? [[String: Any]],
              let value = ((points.first?["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any],
              let latitude = (value["latitude"] as? NSNumber)?.doubleValue, let longitude = (value["longitude"] as? NSNumber)?.doubleValue
        else { return [] }
        func label(_ language: String, english: Bool) -> String? {
            guard let text = (labels[language] as? [String: Any])?["value"] as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && AppLanguage.reads(trimmed, english: english) ? trimmed : nil
        }
        let names = Names(ko: label("ko", english: false), en: label("en", english: true))
        guard names.ko != nil || names.en != nil else { return [] }
        let all = Set(labels.values.compactMap { ($0 as? [String: Any])?["value"] as? String })
        let english = (labels["en"] as? [String: Any])?["value"] as? String
        let kinds = (claims["P31"] as? [[String: Any]] ?? []).compactMap { claim -> Int64? in
            ((((claim["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any])?["id"] as? String).flatMap(Self.item)
        }
        var found: [NameMatch] = []
        for text in all {
            guard let places = unlinked.byName[hash(text.utf8)] else { continue }
            for place in places {
                let index = Int(place)
                let dLat = (Double(unlinked.lat[index]) / 1e7 - latitude) * 111_320
                let dLon = (Double(unlinked.lon[index]) / 1e7 - longitude) * 111_320 * cos(latitude * .pi / 180)
                if (dLat * dLat + dLon * dLon).squareRoot() <= Double(unlinked.reach[index]) {
                    found.append(NameMatch(place: place, item: item, label: text, names: names, english: english, kinds: kinds))
                }
            }
        }
        return found
    }

    static func contains(_ bytes: [UInt8], _ text: String) -> Bool {
        let needle = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { buffer in
            needle.withUnsafeBufferPointer { memmem(buffer.baseAddress, buffer.count, $0.baseAddress, $0.count) != nil }
        }
    }

    /// How an item's English label stands to the name it matched a place by.
    enum Standing: Equatable {
        /// No English label; the same name; the name and what tells two items of it apart ("Name, Region",
        /// "Name (Region)"); the name and other words (its station, its parish); a part of the name;
        /// another name altogether (a translation, or the name in Latin letters).
        case unlabelled, same, qualified, longer, shorter, other
    }

    static func standing(of english: String?, to name: String) -> Standing {
        guard let english else { return .unlabelled }
        let label = folded(english), own = folded(name)
        if label == own { return .same }
        if !own.isEmpty, label.contains(own) { return folded(unqualified(english)) == own ? .qualified : .longer }
        if !label.isEmpty, own.contains(label) { return .shorter }
        return .other
    }

    /// A label without what Wikidata adds to tell items of one name apart: "Name, Region" and
    /// "Name (Region)" are "Name".
    static func unqualified(_ label: String) -> String {
        var end = label.endIndex
        for mark in [", ", " ("] {
            if let range = label.range(of: mark), range.lowerBound < end { end = range.lowerBound }
        }
        let cut = label[..<end].trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? label : cut
    }

    /// Kinds of item (P31) that are mostly named after a place and are not the place — a railway station,
    /// a parish, a canton: of the matches of such a kind, five or more, at least half have the name and
    /// other words as their English label. One whose label is the bare name is still the station and not
    /// the village, and its Korean label says so ("…역"). Measured on the 20261207 dump: 116 kinds of the
    /// 680 thousand matches, railway stations far ahead.
    static func kindsNamedAfterPlaces(_ matches: [NameMatch]) -> Set<Int64> {
        var all: [Int64: Int] = [:], longer: [Int64: Int] = [:]
        for match in matches {
            let isLonger = standing(of: match.english, to: match.label) == .longer
            for kind in Set(match.kinds) {
                all[kind, default: 0] += 1
                if isLonger { longer[kind, default: 0] += 1 }
            }
        }
        return Set(all.filter { $0.value >= 5 && (longer[$0.key] ?? 0) * 2 >= $0.value }.keys)
    }

    enum Side { case settlement, other }

    /// A settlement (town to locality), or a landmark or natural feature; squares, islands and the
    /// bounded areas (a park's or a county's outline) are neither.
    static func side(of placeClass: OfflinePlaceClass) -> Side? {
        switch placeClass {
        case .square, .island, .islet, .protectedArea, .archipelago, .adminArea, .aerodrome: nil
        default: placeClass.isSettlement ? .settlement : .other
        }
    }

    /// Kinds of item that are almost always a settlement, and kinds that almost never are, measured on the
    /// matches whose English label is the place's own name: of fifty or more such matches of a kind, 95 %
    /// on one side.
    static func kindSides(_ matches: [NameMatch], classes: [Int32: OfflinePlaceClass]) -> (settlement: Set<Int64>, other: Set<Int64>) {
        guard !classes.isEmpty else { return ([], []) }
        var counts: [Int64: (settlement: Int, other: Int)] = [:]
        for match in matches where standing(of: match.english, to: match.label) == .same {
            guard let placeClass = classes[match.place], let side = side(of: placeClass) else { continue }
            for kind in Set(match.kinds) {
                var count = counts[kind] ?? (0, 0)
                if side == .settlement { count.settlement += 1 } else { count.other += 1 }
                counts[kind] = count
            }
        }
        var settlement: Set<Int64> = [], other: Set<Int64> = []
        for (kind, count) in counts where count.settlement + count.other >= 50 {
            let total = Double(count.settlement + count.other)
            if Double(count.settlement) >= 0.95 * total { settlement.insert(kind) }
            else if Double(count.other) >= 0.95 * total { other.insert(kind) }
        }
        return (settlement, other)
    }

    /// The classes of the places `matches` name, read from the store.
    public static func classes(in store: URL, of matches: [NameMatch]) throws -> [Int32: OfflinePlaceClass] {
        let wanted = Set(matches.map(\.place))
        var db: OpaquePointer?
        guard sqlite3_open_v2(store.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db); throw OfflinePlaceStoreBuilder.BuildError.io(store.path)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, class FROM place WHERE wikidata IS NULL AND name IS NOT NULL", -1, &statement, nil) == SQLITE_OK
        else { throw OfflinePlaceStoreBuilder.BuildError.io(store.path) }
        defer { sqlite3_finalize(statement) }
        var classes: [Int32: OfflinePlaceClass] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int32(sqlite3_column_int64(statement, 0))
            if wanted.contains(id), let placeClass = OfflinePlaceClass(rawValue: Int(sqlite3_column_int64(statement, 1))) { classes[id] = placeClass }
        }
        return classes
    }

    /// One name per place, in Korean: a match is taken only when the item is the place and not something
    /// named after it or after a part of it — its English label is the name, the name with a qualifier,
    /// or (for a name not written in Latin letters) another name, and its kind is not one mostly named
    /// after places. A place more than one such item matches keeps the name only when they all agree. A place more than one such item
    /// matches keeps a language only when they all agree.
    public static func resolve(_ matches: [NameMatch], classes: [Int32: OfflinePlaceClass] = [:]) -> [NameMatch] {
        let namedAfter = kindsNamedAfterPlaces(matches)
        let sides = kindSides(matches, classes: classes)
        let taken = matches.compactMap { match -> NameMatch? in
            guard namedAfter.isDisjoint(with: match.kinds) else { return nil }
            if let placeClass = classes[match.place], let side = Self.side(of: placeClass) {
                // A town and a castle, a park or a hill of one name: the item must be of the place's side.
                let kinds = Set(match.kinds)
                let settlement = !kinds.isDisjoint(with: sides.settlement), other = !kinds.isDisjoint(with: sides.other)
                if side == .settlement ? (other && !settlement) : (settlement && !other) { return nil }
            }
            var match = match
            switch standing(of: match.english, to: match.label) {
            case .longer, .shorter: return nil
            case .other:
                // Another English name for a name in Latin letters is as often another place's (a hamlet
                // named after a works, a cave after its park) as a translation.
                if AppLanguage.reads(match.label, english: true) { return nil }
            case .same, .qualified, .unlabelled: break
            }
            // The English label is the name itself, or for a name in another script as often a name in a
            // third language (a village's Tatar or Lithuanian name) as its English one: a place matched by
            // name keeps its own name in English, as one with no English name does.
            match.names.en = nil
            // A Korean label told apart by its region ("…, 주" or "… (코뮌)") keeps only the name.
            match.names.ko = match.names.ko.map(unqualified)
            guard match.names.ko != nil else { return nil }
            return match
        }
        return Dictionary(grouping: taken, by: \.place).values.compactMap { group in
            guard var first = group.min(by: { $0.item < $1.item }) else { return nil }
            let items = Dictionary(group.map { ($0.item, $0) }, uniquingKeysWith: { a, _ in a }).values
            if items.count > 1 {
                let ko = Set(items.map(\.names.ko)), en = Set(items.map(\.names.en))
                first.names = Names(ko: ko.count == 1 ? ko.first! : nil, en: en.count == 1 ? en.first! : nil)
                // Matched by different labels (an alias of another place): the place's own name is the label.
                if Set(items.map(\.label)).count > 1 { return nil }
            }
            return first.names.ko == nil && first.names.en == nil ? nil : first
        }.sorted { $0.place < $1.place }
    }
}
