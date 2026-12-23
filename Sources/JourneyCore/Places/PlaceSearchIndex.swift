import CSQLite
import Foundation

/// The place store as a `PlaceSearchSource`, read only and never on the main actor:
/// - places, stations and airports around the map's view and the trip's spots, of every rank, read
///   straight from the store's boxes;
/// - anywhere in the store, the better-known ones, when the store's name list (`PlaceSearchIndex`,
///   made with the store by the build tool) is beside it; without it, a note says so.
/// With no store (its drive not connected) it finds nothing and says so.
public struct OfflinePlaceSearchSource: PlaceSearchSource {
    public let index: PlaceSearchIndex?
    /// The store, found through the one opener every search shares (`OfflinePlaceStoreOpener`).
    public let store: @Sendable () async throws -> OfflinePlaceStore?
    /// Why no store was found, asked after it was not: refused by macOS, or just not there.
    public let block: @Sendable () -> OfflineStoreAccess.Block?
    public init(index: PlaceSearchIndex? = nil,
                store: @escaping @Sendable () async throws -> OfflinePlaceStore? = { try await OfflinePlaceStoreOpener.shared.store() },
                block: @escaping @Sendable () -> OfflineStoreAccess.Block? = { OfflinePlaceStoreOpener.shared.block }) {
        self.index = index; self.store = store; self.block = block
    }

    public func candidates(for query: PlaceSearchQuery) async throws -> PlaceSearchBatch {
        guard let store = try await store() else {
            return PlaceSearchBatch(notes: [block() == .denied ? .placeStoreDenied : .placeStoreMissing])
        }
        var batch = PlaceSearchBatch()
        let reader: OfflinePlaceStore.Reader
        do {
            reader = try store.reader()
            // Each box is read over its own connection, side by side, and the boxes are joined in their order.
            // A cancelled search stops every box's read, not only the one on the calling thread.
            // The cores left over by the boxes match each box's rows: one box (the view alone) gets them all.
            let cancel = CancelFlag()
            let boxes = Self.nearbyBoxes(query.context)
            let matchers = max(1, RoutingTuning.workers / max(1, boxes.count))
            let found = try ParallelWork.orderedMap(boxes, cancel: cancel) { box in
                try store.reader().searchCandidates(in: box, matching: query.folded, cancel: cancel, width: matchers)
            }
            var seen = Set<String>()
            for candidate in found.joined() where seen.insert(candidate.id).inserted { batch.candidates.append(candidate) }
        } catch is CancellationError { throw CancellationError() }
        catch { return PlaceSearchBatch(notes: [.placeStoreMissing]) }
        guard let index else { return batch }
        switch await index.readiness(for: store) {
        case .ready(let url):
            do { batch.candidates += try PlaceSearchIndex.search(url, query.folded, reader: reader) }
            catch is CancellationError { throw CancellationError() }
            catch { await index.forget(store); batch.notes.insert(.placeSearchListMissing) }
        case .missing: batch.notes.insert(.placeSearchListMissing)
        }
        return batch
    }

    /// The view (up to 30 km out) and the trip's six busiest areas of about 25 km, each 12 km around.
    public static func nearbyBoxes(_ context: PlaceSearchContext) -> [E7Box] {
        var boxes: [E7Box] = []
        if let centre = context.viewCenter {
            let reach = min(30_000, max(2_000, (context.viewSpanMetres ?? 10_000) * 0.6))
            boxes.append(OfflinePlaceGeometry.box(around: E7Point(latitude: centre.latitude, longitude: centre.longitude), metres: reach))
        }
        var cells: [String: (count: Int, latitude: Double, longitude: Double)] = [:]
        for point in context.tripPoints where !point.isNullIsland {
            let key = "\(Int((point.latitude / 0.25).rounded(.down))):\(Int((point.longitude / 0.25).rounded(.down)))"
            let cell = cells[key] ?? (0, 0, 0)
            cells[key] = (cell.count + 1, cell.latitude + point.latitude, cell.longitude + point.longitude)
        }
        let busiest = cells.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }.prefix(6)
        for (_, cell) in busiest {
            let centre = E7Point(latitude: cell.latitude / Double(cell.count), longitude: cell.longitude / Double(cell.count))
            boxes.append(OfflinePlaceGeometry.box(around: centre, metres: 12_000))
        }
        return boxes
    }

    // MARK: Candidates from store rows

    static func names(_ names: OfflineNames, codes: [String?] = []) -> [String] {
        var all: [String] = []
        for name in [names.name, names.ko, names.en] + codes { if let name, !name.isEmpty, !all.contains(name) { all.append(name) } }
        return all
    }

    static func place(osm: Int64, placeClass raw: Int, rank: Int, point: E7Point, names: OfflineNames, box: E7Box?) -> PlaceSearchCandidate? {
        guard let placeClass = OfflinePlaceClass(rawValue: raw), let coordinate = point.coordinate,
              let title = names.preferred(AppLanguage.placeNameLanguages) else { return nil }
        return PlaceSearchCandidate(id: "place:\(osm)", names: Self.names(names), title: title,
            kind: placeClass.isLandmark ? .landmark : .settlement, placeClass: placeClass, coordinate: coordinate,
            bounds: box.flatMap(PlaceSearchBounds.init), importance: rank, placeNames: names)
    }

    static func stop(id: Int64, kind raw: Int, point: E7Point, names: OfflineNames) -> PlaceSearchCandidate? {
        guard let coordinate = point.coordinate, let title = names.preferred(AppLanguage.placeNameLanguages) else { return nil }
        let kind = OfflineStopKind(rawValue: raw)
        return PlaceSearchCandidate(id: "stop:\(id)", names: Self.names(names), title: title, kind: .station,
            coordinate: coordinate, importance: stopImportance(raw), detail: kind == .ferryTerminal ? String(localized: "여객 터미널") : nil,
            placeNames: names)
    }
    static func stopImportance(_ raw: Int) -> Int {
        switch OfflineStopKind(rawValue: raw) {
        case .station, .stopArea: 45
        case .ferryTerminal: 35
        default: 25
        }
    }

    static func airport(id: Int64, point: E7Point, iata: String?, icao: String?, names: OfflineNames, kind: String?, box: E7Box?) -> PlaceSearchCandidate? {
        guard let coordinate = point.coordinate, let title = names.preferred(AppLanguage.placeNameLanguages) ?? iata ?? icao else { return nil }
        return PlaceSearchCandidate(id: "airport:\(id)", names: Self.names(names, codes: [iata, icao]), title: title, kind: .airport,
            coordinate: coordinate, bounds: box.flatMap(PlaceSearchBounds.init), importance: airportImportance(kind: kind, iata: iata), detail: iata,
            placeNames: names)
    }
    static func airportImportance(kind: String?, iata: String?) -> Int { kind == "international" ? 75 : iata != nil ? 60 : 35 }
}

extension OfflinePlaceStore.Reader {
    /// Named places, stations and airports whose box meets `box` and one of whose names answers the
    /// query. At most `rows` rows of each kind are read, so a view over a whole country stays quick.
    /// A reader of a hosted pack, which holds no stops, gives the places and airports alone.
    /// `cancel` stops a read on a helper thread, where the task's cancellation is not seen.
    /// The rows are read in turn on the reader's connection; their names are then compared with the
    /// query by up to `width` threads, in runs joined in the order the rows were read, so the places
    /// found and their order are those of comparing each row as it is read.
    func searchCandidates(in box: E7Box, matching query: PlaceSearchText.Folded, rows: Int = 80_000, cancel: CancelFlag? = nil,
                          width: Int = 1) throws -> [PlaceSearchCandidate] {
        var read = 0
        func step() throws -> Bool {
            read += 1
            if read % 2_000 == 0 {
                try Task.checkCancellation()
                if cancel?.isSet == true { throw CancellationError() }
            }
            return read <= rows
        }
        /// The rows compared a run at a time; a run is at least `Self.matchRun` rows, so a small read
        /// stays on the calling thread.
        func matching<Row>(_ read: [Row], _ candidate: (Row) -> PlaceSearchCandidate?) throws -> [PlaceSearchCandidate] {
            let part = max(Self.matchRun, read.count / (max(1, width) * 4) + 1)
            return try ParallelWork.orderedMap(Array(stride(from: 0, to: read.count, by: part)), width: width, cancel: cancel) { start in
                read[start..<min(start + part, read.count)].compactMap(candidate)
            }.flatMap { $0 }
        }
        typealias PlaceRow = (osm: Int64, placeClass: Int, rank: Int, point: E7Point, names: OfflineNames, box: E7Box)
        typealias StopRow = (id: Int64, kind: Int, point: E7Point, names: OfflineNames)
        let bounds = [box.east, box.west, box.north, box.south]
        var placeRows: [PlaceRow] = []
        try self.rows.places(meeting: box, .all, details: false) { row in
            guard try step() else { return }
            placeRows.append((row.key, row.placeClass, row.rank, row.point, row.names, row.box))
        }
        var found = try matching(placeRows) { row in
            guard PlaceSearchText.match(query, names: OfflinePlaceSearchSource.names(row.names)) != nil else { return nil }
            return OfflinePlaceSearchSource.place(osm: row.osm, placeClass: row.placeClass, rank: row.rank, point: row.point, names: row.names, box: row.box)
        }
        placeRows = []
        read = 0
        var stopRows: [StopRow] = []
        if holdsTransit {
            try connection.rows("SELECT s.id, s.kind, s.lat, s.lon, s.name, s.name_ko, s.name_en FROM stop_box b JOIN stop s ON s.id = b.id WHERE b.min_lon <= ?1 AND b.max_lon >= ?2 AND b.min_lat <= ?3 AND b.max_lat >= ?4 AND s.kind IN (1, 2, 3, 8, 9)",
                                bounds) { row in
                guard try step() else { return }
                stopRows.append((row.int(0), Int(row.int(1)), E7Point(lat: Int32(row.int(2)), lon: Int32(row.int(3))),
                                 OfflineNames(name: row.text(4), ko: row.text(5), en: row.text(6))))
            }
        }
        found += try matching(stopRows) { row in
            guard PlaceSearchText.match(query, names: OfflinePlaceSearchSource.names(row.names)) != nil else { return nil }
            return OfflinePlaceSearchSource.stop(id: row.id, kind: row.kind, point: row.point, names: row.names)
        }
        try self.rows.airports(meeting: box, footprints: false) { row in
            guard PlaceSearchText.match(query, names: OfflinePlaceSearchSource.names(row.names, codes: [row.iata, row.icao])) != nil else { return }
            if let airport = OfflinePlaceSearchSource.airport(id: row.id, point: row.point, iata: row.iata, icao: row.icao, names: row.names,
                kind: row.kind, box: row.box) { found.append(airport) }
        }
        return found
    }

    /// The fewest rows one thread compares at a time.
    static let matchRun = 1_000
}

// MARK: - The name list

/// A name list made from a place store, for finding its better-known places anywhere: landmarks and
/// settlements of rank 25 or more (anything with a Wikidata entry), every city, town and island,
/// stations, halts, ferry terminals and airports.
///
/// The list holds only keys: each name's words (and the words run together), each with the place's
/// rank and a reference to its row in the store, in one sorted table, so a word's prefix is one range
/// of it and the best known of a word come first. Names, positions and footprints are read from the
/// store itself, which is connected whenever the list is asked.
///
/// The app only reads the list. It is made with the store, by `JourneyTool build-place-store`, or for
/// a store already built by `JourneyTool build-place-search`, and kept beside the store
/// (`fileName(for:)`); the store itself is never changed. Without the list, or with one made from
/// another build of the store, places are found only near the map's view and the trip.
public actor PlaceSearchIndex {
    public static let version = 2
    /// The longest key kept; longer words and queries are cut to it and the names compared in full.
    static let keyLength = 24
    /// Rows read for one word of a query at most; a word with more is not used to narrow the others.
    static let wordRows = 50_000
    /// Store rows read for one query at most, the best known first, to find `limit` that match.
    static let lookups = 4_000

    public enum Readiness: Sendable, Equatable { case ready(URL), missing }

    private let directory: URL?
    private let recheckAfter: Duration
    private var ready: [String: URL] = [:]
    private var missingSince: [String: ContinuousClock.Instant] = [:]

    /// `directory` nil: beside the store; tests give their own. A list found missing is looked for
    /// again after `recheckAfter`, so one made (or a drive connected) while the app runs is used.
    public init(directory: URL? = nil, recheckAfter: Duration = .seconds(15)) {
        self.directory = directory; self.recheckAfter = recheckAfter
    }

    /// "journey-world-places.sqlite" → "journey-world-places.search.sqlite".
    public static func fileName(for storeURL: URL) -> String {
        storeURL.deletingPathExtension().lastPathComponent + ".search.sqlite"
    }

    /// Where the list of `store` is kept.
    public nonisolated func location(for store: OfflinePlaceStore) -> URL {
        (directory ?? store.url.deletingLastPathComponent()).appending(path: Self.fileName(for: store.url))
    }

    /// The list when one made for this build of the store is there. Never makes one.
    public func readiness(for store: OfflinePlaceStore) -> Readiness {
        if let url = ready[store.buildID] { return .ready(url) }
        if let since = missingSince[store.buildID], ContinuousClock.now - since < recheckAfter { return .missing }
        let url = location(for: store)
        guard Self.isCurrent(url, buildID: store.buildID) else { missingSince[store.buildID] = .now; return .missing }
        ready[store.buildID] = url; missingSince[store.buildID] = nil
        return .ready(url)
    }

    /// A list that stopped answering is looked for again on the next search.
    public func forget(_ store: OfflinePlaceStore) { ready[store.buildID] = nil; missingSince[store.buildID] = nil }

    static func isCurrent(_ url: URL, buildID: String) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path), let db = try? SearchSQLite(url, readOnly: true) else { return false }
        var meta: [String: String] = [:]
        try? db.rows("SELECT key, value FROM meta", []) { meta[$0.text(0) ?? ""] = $0.text(1) }
        return meta["version"] == String(version) && meta["build_id"] == buildID && meta["complete"] == "1"
    }

    // MARK: Making it

    public struct Summary: Sendable { public var entries = 0, keys = 0, bytes: Int64 = 0 }

    /// A store row as the list refers to it: the row id and what kind of row it is.
    enum Kind: Int64 { case place = 1, stop = 2, airport = 3 }
    static func ref(_ kind: Kind, _ id: Int64) -> Int64 { id << 2 | kind.rawValue }

    /// Reads the store once, front to back, and writes the list of `store` to `url` (by default beside
    /// the store), through a `.part` file renamed into place when complete. Keys are sorted in batches
    /// before they are written, so no second copy of the list is made; about 64 MB of memory and no
    /// temporary files. Stops between rows when its task is cancelled.
    @discardableResult
    public static func write(_ store: OfflinePlaceStore, to url: URL? = nil, progress: ((Int) -> Void)? = nil) throws -> Summary {
        let url = url ?? store.url.deletingLastPathComponent().appending(path: fileName(for: store.url))
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = URL(fileURLWithPath: url.path + ".part")
        if files.fileExists(atPath: part.path) { try files.removeItem(at: part) }
        defer { try? files.removeItem(at: part) }
        var summary = Summary()
        do {
            let db = try SearchSQLite(part, readOnly: false)
            try db.exec("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA locking_mode=EXCLUSIVE; PRAGMA cache_size=-32768; PRAGMA temp_store=MEMORY")
            try db.exec("""
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
                CREATE TABLE word(key TEXT NOT NULL, rank INTEGER NOT NULL, ref INTEGER NOT NULL, PRIMARY KEY(key, rank, ref)) WITHOUT ROWID;
                """)
            let reader = try OfflinePlaceStore.Connection(store.url)
            // rank is kept as 100 - rank, so a key's best known come first.
            var batch: [(key: String, order: Int64, ref: Int64)] = []
            let batchSize = 500_000
            batch.reserveCapacity(batchSize)
            func flush() throws {
                guard !batch.isEmpty else { return }
                batch.sort { a, b in
                    if a.key != b.key { return a.key.utf8.lexicographicallyPrecedes(b.key.utf8) }
                    return a.order != b.order ? a.order < b.order : a.ref < b.ref
                }
                try db.exec("BEGIN")
                for row in batch { try db.run("INSERT OR IGNORE INTO word VALUES (?1, ?2, ?3)", [.text(row.key), .int(row.order), .int(row.ref)]) }
                try db.exec("COMMIT")
                batch.removeAll(keepingCapacity: true)
                try Task.checkCancellation()
            }
            func keys(names: [String?], codes: [String?]) -> Set<String> {
                var keys = Set<String>()
                for name in names.compactMap({ $0 }) {
                    let folded = PlaceSearchText.Folded(name)
                    for word in folded.words { keys.insert(String(word.prefix(keyLength))) }
                    if folded.words.count > 1 { keys.insert(String(folded.compact.prefix(keyLength))) }
                }
                for code in codes.compactMap({ $0 }) { keys.insert(String(PlaceSearchText.Folded(code).compact.prefix(keyLength))) }
                keys.remove("")
                return keys
            }
            func add(_ kind: Kind, id: Int64, rank: Int64, keys: Set<String>) throws {
                guard !keys.isEmpty else { return }
                summary.entries += 1; summary.keys += keys.count
                let order = 100 - max(0, min(100, rank)), reference = Self.ref(kind, id)
                for key in keys { batch.append((key, order, reference)) }
                if batch.count >= batchSize { try flush() }
                if summary.entries % 100_000 == 0 { progress?(summary.entries) }
            }
            // Rows read are held until there are enough; their names are folded side by side, a run of rows
            // per core, and the rows are then added one after another in the order they were read. One worker
            // adds each row as soon as it is read.
            var pending: [(kind: Kind, id: Int64, rank: Int64, names: [String?], codes: [String?])] = []
            let pendingLimit = RoutingTuning.workers > 1 ? 65_536 : 1
            func drain() throws {
                guard !pending.isEmpty else { return }
                let rows = pending
                pending.removeAll(keepingCapacity: true)
                let run = max(256, rows.count / (RoutingTuning.workers * 4) + 1)
                let folded = ParallelWork.mapInOrder(Array(stride(from: 0, to: rows.count, by: run))) { start in
                    rows[start..<min(start + run, rows.count)].map { keys(names: $0.names, codes: $0.codes) }
                }.flatMap { $0 }
                for (row, found) in zip(rows, folded) { try add(row.kind, id: row.id, rank: row.rank, keys: found) }
            }
            func queue(_ kind: Kind, id: Int64, rank: Int64, names: [String?], codes: [String?] = []) throws {
                pending.append((kind, id, rank, names, codes))
                if pending.count >= pendingLimit { try drain() }
            }
            try reader.rows("SELECT id, rank, name, name_ko, name_en FROM place WHERE rank >= 25 OR class IN (1, 2, 11)", []) { row in
                try queue(.place, id: row.int(0), rank: row.int(1), names: [row.text(2), row.text(3), row.text(4)])
            }
            try drain()
            try reader.rows("SELECT id, kind, name, name_ko, name_en FROM stop WHERE kind IN (1, 2, 8)", []) { row in
                try queue(.stop, id: row.int(0), rank: Int64(OfflinePlaceSearchSource.stopImportance(Int(row.int(1)))), names: [row.text(2), row.text(3), row.text(4)])
            }
            try drain()
            try reader.rows("SELECT id, iata, icao, name, name_ko, name_en, kind FROM airport", []) { row in
                let iata = row.text(1)
                try queue(.airport, id: row.int(0), rank: Int64(OfflinePlaceSearchSource.airportImportance(kind: row.text(6), iata: iata)),
                          names: [row.text(3), row.text(4), row.text(5)], codes: [iata, row.text(2)])
            }
            try drain()
            try flush()
            for (key, value) in [("version", String(version)), ("build_id", store.buildID), ("entries", String(summary.entries)), ("complete", "1")] {
                try db.run("INSERT INTO meta VALUES (?1, ?2)", [.text(key), .text(value)])
            }
            try db.close()
        }
        if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
        try files.moveItem(at: part, to: url)
        summary.bytes = ((try? files.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        return summary
    }

    // MARK: Asking it

    /// Places whose names have a word starting with each word of the query (or start with its words
    /// run together), the better known first, read from `reader`'s store and compared in full.
    ///
    /// The query's rarest word is looked up first; each other word that is not too common narrows
    /// what it found, and every name is compared with the whole query before `limit` is counted, so a
    /// common word ("museum") never crowds out the place the other words name.
    static func search(_ url: URL, _ query: PlaceSearchText.Folded, reader: OfflinePlaceStore.Reader, limit: Int = 300) throws -> [PlaceSearchCandidate] {
        let words = Set(query.words.map { String($0.prefix(keyLength)) }).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let db = try SearchSQLite(url, readOnly: true)
        func bounds(_ key: String) -> [SearchSQLite.Value] { [.text(key), .text(key + "\u{10FFFF}")] }
        /// The rows of a key range, a key's best known first; at most `wordRows`.
        func scan(_ key: String, _ body: (_ ref: Int64, _ order: Int64, _ exact: Bool) -> Void) throws {
            var scanned = 0
            try db.rows("SELECT ref, rank, key = ?1 FROM word WHERE key >= ?1 AND key < ?2 LIMIT \(wordRows)", bounds(key)) { row in
                scanned += 1
                if scanned % 5_000 == 0 { try Task.checkCancellation() }
                body(row.int(0), row.int(1), row.int(2) != 0)
            }
        }
        var sized: [(word: String, rows: Int)] = []
        for word in words {
            var rows = 0
            try db.rows("SELECT count(*) FROM (SELECT 1 FROM word WHERE key >= ?1 AND key < ?2 LIMIT \(wordRows + 1))", bounds(word)) { rows = Int($0.int(0)) }
            sized.append((word, rows))
        }
        sized.sort { $0.rows != $1.rows ? $0.rows < $1.rows : $0.word < $1.word }

        var hits: [Int64: (exact: Bool, order: Int64)] = [:]
        func keep(_ ref: Int64, _ order: Int64, _ exact: Bool) {
            if let hit = hits[ref], hit.exact || !exact { return }
            hits[ref] = (exact, order)
        }
        try scan(sized[0].word, keep)
        for other in sized.dropFirst() where other.rows <= wordRows && !hits.isEmpty {
            var present = Set<Int64>()
            try scan(other.word) { ref, _, _ in if hits[ref] != nil { present.insert(ref) } }
            hits = hits.filter { present.contains($0.key) }
        }
        // "남산타워" for "남산 타워": the words run together start a name.
        if query.words.count > 1 { try scan(String(query.compact.prefix(keyLength)), keep) }

        let ordered = hits.sorted { a, b in
            if a.value.exact != b.value.exact { return a.value.exact }
            if a.value.order != b.value.order { return a.value.order < b.value.order }
            return a.key < b.key
        }
        var found: [PlaceSearchCandidate] = []
        for (index, hit) in ordered.prefix(lookups).enumerated() {
            if index % 500 == 0 { try Task.checkCancellation() }
            guard let candidate = try reader.searchCandidate(hit.key),
                  PlaceSearchText.match(query, names: candidate.names) != nil else { continue }
            found.append(candidate)
            if found.count >= limit { break }
        }
        return found
    }
}

extension OfflinePlaceStore.Reader {
    /// The store row a name list key refers to, as a search candidate.
    func searchCandidate(_ ref: Int64) throws -> PlaceSearchCandidate? {
        let id = ref >> 2
        var found: PlaceSearchCandidate?
        switch PlaceSearchIndex.Kind(rawValue: ref & 3) {
        case .place:
            try connection.rows("SELECT p.osm, p.class, p.rank, p.lat, p.lon, p.name, p.name_ko, p.name_en, b.min_lat, b.min_lon, b.max_lat, b.max_lon FROM place p JOIN place_box b ON b.id = p.id WHERE p.id = ?1", [id]) { row in
                found = OfflinePlaceSearchSource.place(osm: row.int(0), placeClass: Int(row.int(1)), rank: Int(row.int(2)),
                    point: E7Point(lat: Int32(row.int(3)), lon: Int32(row.int(4))), names: OfflineNames(name: row.text(5), ko: row.text(6), en: row.text(7)),
                    box: E7Box(south: row.int(8), west: row.int(9), north: row.int(10), east: row.int(11)))
            }
        case .stop:
            try connection.rows("SELECT id, kind, lat, lon, name, name_ko, name_en FROM stop WHERE id = ?1", [id]) { row in
                found = OfflinePlaceSearchSource.stop(id: row.int(0), kind: Int(row.int(1)), point: E7Point(lat: Int32(row.int(2)), lon: Int32(row.int(3))),
                    names: OfflineNames(name: row.text(4), ko: row.text(5), en: row.text(6)))
            }
        case .airport:
            try connection.rows("SELECT a.id, a.lat, a.lon, a.iata, a.icao, a.name, a.name_ko, a.name_en, a.kind, b.min_lat, b.min_lon, b.max_lat, b.max_lon FROM airport a JOIN airport_box b ON b.id = a.id WHERE a.id = ?1", [id]) { row in
                found = OfflinePlaceSearchSource.airport(id: row.int(0), point: E7Point(lat: Int32(row.int(1)), lon: Int32(row.int(2))),
                    iata: row.text(3), icao: row.text(4), names: OfflineNames(name: row.text(5), ko: row.text(6), en: row.text(7)), kind: row.text(8),
                    box: E7Box(south: row.int(9), west: row.int(10), north: row.int(11), east: row.int(12)))
            }
        case nil: break
        }
        return found
    }
}

/// The name list's own connection: text keys, which the store's reader does not bind.
final class SearchSQLite {
    enum Value { case int(Int64), text(String?), null }
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    init(_ url: URL, readOnly: Bool) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        let status = sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK else { sqlite3_close(db); db = nil; throw OfflinePlaceStore.Connection.unavailable(status) }
        if readOnly { try exec("PRAGMA query_only=1") }
    }
    deinit { try? close() }

    func close() throws {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements = [:]
        guard let db else { return }
        self.db = nil
        guard sqlite3_close(db) == SQLITE_OK else { throw OfflinePlaceStore.Unavailable.io }
    }

    func exec(_ sql: String) throws {
        let status = sqlite3_exec(db, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw OfflinePlaceStore.Connection.unavailable(status) }
    }

    private func prepared(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        let statement: OpaquePointer
        if let kept = statements[sql] { statement = kept; sqlite3_reset(kept); sqlite3_clear_bindings(kept) } else {
            var raw: OpaquePointer?
            let status = sqlite3_prepare_v2(db, sql, -1, &raw, nil)
            guard status == SQLITE_OK, let raw else { sqlite3_finalize(raw); throw OfflinePlaceStore.Connection.unavailable(status) }
            statements[sql] = raw; statement = raw
        }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .int(let number): sqlite3_bind_int64(statement, position, number)
            case .text(let text?): sqlite3_bind_text(statement, position, text, -1, searchTransient)
            case .text(nil), .null: sqlite3_bind_null(statement, position)
            }
        }
        return statement
    }

    func run(_ sql: String, _ values: [Value]) throws {
        let statement = try prepared(sql, values)
        defer { sqlite3_reset(statement) }
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else { throw OfflinePlaceStore.Connection.unavailable(status) }
    }

    struct Row {
        let statement: OpaquePointer
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
    }

    func rows(_ sql: String, _ values: [Value], _ body: (Row) throws -> Void) throws {
        let statement = try prepared(sql, values)
        defer { sqlite3_reset(statement) }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw OfflinePlaceStore.Connection.unavailable(status) }
            try body(Row(statement: statement))
        }
    }
}

private let searchTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
