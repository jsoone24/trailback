import Foundation
#if canImport(os)
import os
#endif

/// What tidying the library database did. Only data the app can make or fetch again is touched:
/// road areas fetched for 동선 계산 move to the road cache beside the database, and route
/// calculations older than the newest few of each trip go. The owner's records all stay, and so do
/// the bytes of every area one of them points to: an area that is in the cache only when a record
/// comes to point to it moves back into the library.
public struct LibraryCompaction: Equatable, Sendable {
    public enum Skipped: Equatable, Sendable { case nothingToDo, noCopy, busy }
    public var skipped: Skipped?
    public var movedRoadAreas = 0
    public var movedRoadBytes: Int64 = 0
    /// Areas moved back from the road cache because a record the owner keeps points to them.
    public var returnedRoadAreas = 0
    public var removedAnalyses = 0
    public var removedRoadGuesses = 0
    public var vacuumed = false
    public var bytesBefore: Int64 = 0
    public var bytesAfter: Int64 = 0
}

extension LibrarySession {
    /// Calculations of each trip kept besides the owner's records: the one in use and the one before it.
    static let analysesKeptPerTrip = 2
    /// VACUUM only when it gives back at least this share of the file.
    static let vacuumMinimumGain = 0.2
    /// Road areas moved per transaction, so a stop or a crash leaves each batch whole in one place.
    static let roadAreasPerMove = 16

    /// Tidies the database when there is something to tidy. Runs only behind an automatic copy made
    /// within the last half hour (the daily one, taken first); it makes no copy of its own, which would
    /// push older copies out of the rotation. Without such a copy nothing is changed this time.
    @discardableResult public func compactStorageIfNeeded(now: Date = Date()) async throws -> LibraryCompaction {
        var result = LibraryCompaction()
        guard !database.isInTransaction else { result.skipped = .busy; return result }
        // Without a fresh copy nothing is tidied, and giving free pages back is all that could happen:
        // when there are too few of them to give back, nothing changes whatever there is to tidy, so the
        // library is not looked through to find it. (On a large library that look reads every road
        // guess, and the first trip opened after the library waited behind it.)
        if !hasFreshCopy(now: now), vacuumGain() < Self.vacuumMinimumGain {
            result.skipped = .noCopy
            result.bytesBefore = databaseFileBytes()
            return result
        }
        // Areas are moved only when the road cache can take them: a cache that cannot be opened would
        // otherwise ask for a fresh copy of the library at every opening and then move nothing.
        let areas = try automaticRoadAreas()
        let kept = try ownerKeptRoadAreas(among: Set(areas.keys))
        let inLibrary = try database.libraryNetworkIDs(), inCache = database.cachedNetworkIDs()
        var roadIDs = areas.keys.filter { inLibrary.contains($0) && !kept.contains($0) }.sorted()
        // Moved bytes leave free pages behind until VACUUM gives them back: with no room for it
        // afterwards, moving would only add the cache to the disk. Then nothing moves this time.
        if !roadIDs.isEmpty, try !roomToVacuum(afterMoving: roadIDs) { roadIDs = [] }
        if !roadIDs.isEmpty, !database.prepareRoadCache() { roadIDs = [] }
        let returning = kept.filter { inCache.contains($0) && !inLibrary.contains($0) }.sorted()
        var (analyses, proposals) = try supersededCalculations()
        result.bytesBefore = databaseFileBytes()
        guard !roadIDs.isEmpty || !returning.isEmpty || !analyses.isEmpty || !database.hasHistoryIndexes else {
            // Giving free pages back changes no record and needs no copy.
            result.vacuumed = vacuumIfWorthwhile()
            result.bytesAfter = databaseFileBytes()
            if !result.vacuumed { result.skipped = .nothingToDo }
            return result
        }
        guard hasFreshCopy(now: now) else { result.skipped = .noCopy; return result }

        if !database.hasHistoryIndexes {
            try database.execute("BEGIN IMMEDIATE")
            do { try database.createHistoryIndexes(); try database.execute("COMMIT") }
            catch { try? database.execute("ROLLBACK"); throw error }
        }
        if !returning.isEmpty {
            result.returnedRoadAreas = try await moveRoadAreasBack(returning, digests: areas)
        }
        if !roadIDs.isEmpty {
            (result.movedRoadAreas, result.movedRoadBytes) = try await moveRoadAreasToCache(roadIDs)
            // The screen's own work ran between the batches: a review saved meanwhile may name one of
            // the old calculations, so they are found again with no pause before they are removed.
            (analyses, proposals) = try supersededCalculations()
        }
        if !analyses.isEmpty {
            (result.removedAnalyses, result.removedRoadGuesses) = try removeCalculations(analyses: analyses, proposals: proposals)
        }
        result.vacuumed = vacuumIfWorthwhile()
        result.bytesAfter = databaseFileBytes()
        Self.compactionLog.info("Library compaction: moved \(result.movedRoadAreas) road areas (\(result.movedRoadBytes) bytes), returned \(result.returnedRoadAreas), removed \(result.removedAnalyses) analyses and \(result.removedRoadGuesses) road guesses, vacuum \(result.vacuumed), \(result.bytesBefore) -> \(result.bytesAfter) bytes")
        return result
    }

    /// An automatic copy made within the last half hour (the daily one), which tidying runs behind.
    private func hasFreshCopy(now: Date) -> Bool {
        guard let copy = ArchiveSnapshots.copies(in: snapshotsURL).last?.date else { return false }
        return copy <= now && now.timeIntervalSince(copy) < ArchiveSnapshots.rewriteInterval
    }

    static let compactionLog = Logger(subsystem: AppIdentity.logSubsystem, category: "library")

    func databaseFileBytes() -> Int64 {
        let file = url.appendingPathComponent("Archive.sqlite")
        return (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// The areas 동선 계산 fetched, with the digest each was kept under.
    private func automaticRoadAreas() throws -> [String: String] {
        Dictionary(try database.entities("networkDataset", as: NetworkDataset.self)
            .filter { $0.title.hasPrefix(Self.automaticNetworkPrefix) }
            .map { ($0.id.uuidString, $0.contentDigest) }, uniquingKeysWith: { first, _ in first })
    }

    /// The areas among `candidates` something the owner keeps points to: the area of a reviewed road
    /// route, an area any record of the owner names (a saved route stage, a pin, a ferry review, a day
    /// record's route, a photo's map place), and an area a photo's map place names in kept photo
    /// location evidence. Their bytes stay in the library, so the library's own copies hold them.
    /// The same records keep an area from being deleted (`deleteAutomaticNetwork`).
    func ownerKeptRoadAreas(among candidates: Set<String>, width: Int = RoutingTuning.workers) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        var kept = Set<String>()
        // `+kind` keeps the planner on the primary key: through the kind index it would look inside
        // every road proposal of the library (a gigabyte) to find the few reviewed ones.
        try database.forEachRow("""
            SELECT json_extract(CAST(payload AS TEXT),'$.datasetID'), x'' FROM entities WHERE +kind='roadProposal'
              AND json_valid(CAST(payload AS TEXT))
              AND id IN (SELECT json_extract(CAST(payload AS TEXT),'$.proposalID') FROM entities
                         WHERE kind='roadReview' AND json_valid(CAST(payload AS TEXT)))
            """) { id, _ in if candidates.contains(id) { kept.insert(id) } }
        // A reviewed line that also comes from other areas (`RoadRouteProposal.otherAreas`) keeps them too.
        try database.forEachRow("""
            SELECT json_extract(area.value,'$.id'), x'' FROM entities, json_each(CAST(entities.payload AS TEXT),'$.otherAreas') AS area
            WHERE +entities.kind='roadProposal' AND json_valid(CAST(entities.payload AS TEXT))
              AND entities.id IN (SELECT json_extract(CAST(payload AS TEXT),'$.proposalID') FROM entities
                                  WHERE kind='roadReview' AND json_valid(CAST(payload AS TEXT)))
            """) { id, _ in if candidates.contains(id) { kept.insert(id) } }
        // Guesses, rail lines, the note that an area was fetched and the calculations are not the owner's.
        // The records and the kept evidence are looked through side by side, each in slices.
        let owners = "kind NOT IN ('networkDataset','roadProposal','roadReview','recallRailLine','osmAreaRequest','tripAnalysis')"
        let evidence = "source_id IN (SELECT id FROM entities WHERE kind='evidenceSource')"
        let named = try database.foldSideBySide([
            .init(sql: { "SELECT id, payload FROM entities WHERE \(owners)\($0)" },
                  rowids: "SELECT rowid, length(payload) FROM entities WHERE \(owners) ORDER BY rowid"),
            .init(sql: { "SELECT source_id, bytes FROM evidence_raw WHERE \(evidence)\($0)" },
                  rowids: "SELECT rowid, length(bytes) FROM evidence_raw WHERE \(evidence) ORDER BY rowid"),
        ], width: width, start: Set<String>()) { found, _, _, payload in
            Self.forEachQuotedUUID(in: payload) { if candidates.contains($0) { found.insert($0) } }
        }
        for part in named.joined() { kept.formUnion(part) }
        return kept
    }

    /// Moves areas the owner's records point to back from the road cache into the library, one area a
    /// transaction, each only when its bytes still give the digest it was kept under.
    private func moveRoadAreasBack(_ ids: [String], digests: [String: String]) async throws -> Int {
        var returned = 0
        for id in ids {
            try Task.checkCancellation()
            guard let digest = digests[id],
                  let bytes = try database.cachedNetworkBytes(sourceID: id) else { continue }
            guard FileDigest.sha256(bytes) == digest else {
                Self.compactionLog.error("Road area not moved back: its cached bytes do not match")
                continue
            }
            if let room = ArchiveSnapshots.freeBytes(at: url), room < Int64(bytes.count) + ArchiveSnapshots.spareBytes {
                Self.compactionLog.error("Road areas not moved back: the disk is short of room")
                break
            }
            // The library keeps one row per content; another area with the same bytes already holds them.
            guard try database.scalar("SELECT count(*) FROM evidence_raw WHERE sha256=?", [.text(digest)]) == "0" else {
                Self.compactionLog.error("Road area not moved back: the library holds the same bytes for another record")
                continue
            }
            try database.execute("BEGIN IMMEDIATE")
            do {
                try database.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(id), .text(digest), .data(bytes)])
                try database.execute("DELETE FROM cache.network_bytes WHERE source_id=?", [.text(id)])
                if database.hasPackedRoads { try database.execute("DELETE FROM cache.network_packed WHERE source_id=?", [.text(id)]) }
                try database.execute("COMMIT")
                returned += 1
            } catch { try? database.execute("ROLLBACK"); throw error }
            await Task.yield()
        }
        return returned
    }

    private func moveRoadAreasToCache(_ ids: [String]) async throws -> (Int, Int64) {
        var moved = 0, bytes: Int64 = 0
        var start = ids.startIndex
        while start < ids.endIndex {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + Self.roadAreasPerMove, ids.endIndex)])
            start += batch.count
            let list = String(decoding: try JSONEncoder().encode(batch), as: UTF8.self)
            let size = Int64(try database.scalar("SELECT coalesce(sum(length(bytes)),0) FROM evidence_raw WHERE source_id IN (SELECT value FROM json_each(?))", [.text(list)]) ?? "0") ?? 0
            // The cache grows before the library shrinks: leave room for the batch and for the system.
            if let room = ArchiveSnapshots.freeBytes(at: url), room < size + ArchiveSnapshots.spareBytes {
                Self.compactionLog.error("Road areas not moved: the disk is short of room")
                break
            }
            try database.execute("BEGIN IMMEDIATE")
            do {
                try database.execute("""
                    INSERT INTO cache.network_bytes(source_id,sha256,bytes)
                    SELECT source_id,sha256,bytes FROM evidence_raw WHERE source_id IN (SELECT value FROM json_each(?1))
                    ON CONFLICT(source_id) DO UPDATE SET sha256=excluded.sha256, bytes=excluded.bytes
                    """, [.text(list)])
                // Only bytes now held whole in the cache leave the library.
                try database.execute("""
                    DELETE FROM evidence_raw WHERE source_id IN (SELECT value FROM json_each(?1))
                      AND EXISTS (SELECT 1 FROM cache.network_bytes c WHERE c.source_id=evidence_raw.source_id
                                  AND c.sha256=evidence_raw.sha256 AND length(c.bytes)=length(evidence_raw.bytes))
                    """, [.text(list)])
                let removed = Int(try database.scalar("SELECT changes()") ?? "0") ?? 0
                // An area kept packed as well is now held raw: one form of it is enough.
                if database.hasPackedRoads {
                    try database.execute("DELETE FROM cache.network_packed WHERE source_id IN (SELECT value FROM json_each(?1)) AND source_id IN (SELECT source_id FROM cache.network_bytes)", [.text(list)])
                }
                if removed > 0 { try database.markCurrentFormat() }
                try database.execute("COMMIT")
                moved += removed
            } catch { try? database.execute("ROLLBACK"); throw error }
            bytes += size
            // Let the screen's own reads in between batches.
            await Task.yield()
        }
        return (moved, bytes)
    }

    /// The analyses of each trip older than the newest `analysesKeptPerTrip`, and the road guesses
    /// made for them, that nothing the owner keeps points to. An analysis whose revision cannot be
    /// placed in a trip is never one of them. Any other record that names one — a review, a saved
    /// route, a journal — keeps it; a named guess keeps its analysis too. Calculations naming each
    /// other (a guess carried from an older one) do not keep each other.
    func supersededCalculations(width: Int = RoutingTuning.workers) throws -> (analyses: Set<String>, proposals: Set<String>) {
        var analyses = try olderAnalysesOfEachTrip()
        guard !analyses.isEmpty else { return ([], []) }
        // Every road proposal is looked inside, in slices read side by side; each id is one row.
        var proposals = try roadProposals(of: analyses, width: width)
        // The other records, and the rows that hold bytes or points of their own, side by side.
        let others = "kind NOT IN ('tripAnalysis','roadProposal')"
        let naming = try database.foldSideBySide([
            .init(sql: { "SELECT id, payload FROM entities WHERE \(others)\($0)" },
                  rowids: "SELECT rowid, length(payload) FROM entities WHERE \(others) ORDER BY rowid"),
            .init(sql: { _ in "SELECT source_id, x'' FROM evidence_raw UNION SELECT DISTINCT source_id, x'' FROM track_points" }),
        ], width: width, start: Set<String>()) { [analyses, proposals] named, read, id, payload in
            if read == 0 {
                Self.forEachQuotedUUID(in: payload) { if analyses.contains($0) || proposals[$0] != nil { named.insert($0) } }
            } else if analyses.contains(id) || proposals[id] != nil {
                // Rows that hold bytes or points of their own stay as well.
                named.insert(id)
            }
        }
        var named = Set<String>()
        for part in naming.joined() { named.formUnion(part) }
        analyses.subtract(named)
        analyses.subtract(proposals.filter { named.contains($0.key) }.map(\.value))
        proposals = proposals.filter { analyses.contains($0.value) && !named.contains($0.key) }
        return (analyses, Set(proposals.keys))
    }

    /// The analyses of each trip older than the newest `analysesKeptPerTrip` it can read. An analysis
    /// whose revision cannot be placed in a trip is never one of them.
    func olderAnalysesOfEachTrip() throws -> Set<String> {
        var tripOfRevision: [String: String] = [:]
        try database.forEachRow("SELECT id, \(Database.tripOfRevision) FROM entities\(database.indexedBy("entities_trip_revision_trip")) WHERE kind='tripRevision'") { id, trip in
            if !trip.isEmpty { tripOfRevision[id] = String(decoding: trip, as: UTF8.self) }
        }
        var byTrip: [String: [String]] = [:]
        try database.forEachRow("SELECT id, \(Database.revisionOfAnalysis) FROM entities\(database.indexedBy("entities_trip_analysis_revision")) WHERE kind='tripAnalysis' ORDER BY rowid") { id, revision in
            if let trip = tripOfRevision[String(decoding: revision, as: UTF8.self)] { byTrip[trip, default: []].append(id) }
        }
        var analyses = Set(byTrip.values.flatMap { $0.dropLast(Self.analysesKeptPerTrip) })
        guard !analyses.isEmpty else { return [] }
        // The trip screen uses the newest analysis it can read. Newer ones it cannot read stay, and so
        // do the older ones until `analysesKeptPerTrip` readable ones are kept, so that it still finds the same one.
        for ids in byTrip.values where ids.count > Self.analysesKeptPerTrip {
            var readable = 0
            for id in ids.reversed() where readable < Self.analysesKeptPerTrip {
                analyses.remove(id)
                if let uuid = UUID(uuidString: id), try database.tripAnalysis(id: uuid) != nil { readable += 1 }
            }
        }
        return analyses
    }

    /// The road proposals made for `analyses`, each with its analysis.
    func roadProposals(of analyses: Set<String>, width: Int) throws -> [String: String] {
        guard !analyses.isEmpty else { return [:] }
        let found = try database.foldSideBySide([
            .init(sql: { """
                SELECT id, CASE WHEN json_valid(CAST(payload AS TEXT)) THEN json_extract(CAST(payload AS TEXT),'$.analysisID') END
                FROM entities WHERE kind='roadProposal'\($0)
                """ }, rowids: "SELECT rowid, 1 FROM entities WHERE kind='roadProposal' ORDER BY rowid"),
        ], width: width, start: [String: String]()) { [analyses] proposals, _, id, analysis in
            let analysis = String(decoding: analysis, as: UTF8.self)
            if analyses.contains(analysis) { proposals[id] = analysis }
        }
        var proposals: [String: String] = [:]
        for part in found.joined() { proposals.merge(part) { _, later in later } }
        return proposals
    }

    /// Removes the calculations `supersededCalculations` found, in one transaction.
    private func removeCalculations(analyses: Set<String>, proposals: Set<String>) throws -> (Int, Int) {
        func remove(_ ids: Set<String>, kind: String) throws -> Int {
            // `+kind` keeps the planner on the primary key: through the kind index it would read every
            // road proposal of the library (tens of thousands) to find the few named here, while the
            // whole library waits behind this actor.
            try database.execute("DELETE FROM entities WHERE +kind=? AND id IN (SELECT value FROM json_each(?))",
                [.text(kind), .text(String(decoding: try JSONEncoder().encode(Array(ids)), as: UTF8.self))])
            return Int(try database.scalar("SELECT changes()") ?? "0") ?? 0
        }
        try database.execute("BEGIN IMMEDIATE")
        let removed: (Int, Int)
        do {
            removed = (try remove(analyses, kind: "tripAnalysis"), try remove(proposals, kind: "roadProposal"))
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        previewWorkspaceCache = nil; tripRoutingCache = nil; forgetRoutingReads()
        overviewRoadInventory = nil
        return removed
    }

    /// Calls `body` with every `"XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX"` string in a JSON payload.
    static func forEachQuotedUUID(in payload: Data, _ body: (String) -> Void) {
        payload.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let quote = UInt8(ascii: "\""), dash = UInt8(ascii: "-")
            var index = 0
            let end = bytes.count - 37
            while index < end {
                if bytes[index] == quote, bytes[index + 37] == quote, bytes[index + 9] == dash, bytes[index + 14] == dash,
                   bytes[index + 19] == dash, bytes[index + 24] == dash {
                    let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[(index + 1)...(index + 36)]), as: UTF8.self)
                    body(text)
                    index += 37
                } else { index += 1 }
            }
        }
    }

    /// The share of the database file that is free pages.
    private func vacuumGain() -> Double {
        guard let pages = try? database.scalar("PRAGMA main.page_count").flatMap(Double.init), pages > 0,
              let free = try? database.scalar("PRAGMA main.freelist_count").flatMap(Double.init) else { return 0 }
        return free / pages
    }

    /// The bytes of the pages the database uses, free pages left out: what VACUUM writes again.
    private func liveDatabaseBytes() -> Int64 {
        func value(_ pragma: String) -> Int64 { (try? database.scalar("PRAGMA main.\(pragma)")).flatMap { Int64($0) } ?? 0 }
        return max(0, value("page_count") - value("freelist_count")) * value("page_size")
    }

    /// VACUUM writes the live pages into a working copy and then back through the rollback journal:
    /// about twice the live data, besides the margin the automatic copies keep.
    static func roomVacuumNeeds(live: Int64) -> Int64 { live * 2 + ArchiveSnapshots.spareBytes }

    /// Whether, once `ids` are in the road cache (which grows by their bytes), VACUUM will still have room.
    private func roomToVacuum(afterMoving ids: [String]) throws -> Bool {
        guard let room = ArchiveSnapshots.freeBytes(at: url) else { return true }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let moving = Int64(try database.scalar("SELECT coalesce(sum(length(bytes)),0) FROM evidence_raw WHERE source_id IN (SELECT value FROM json_each(?))", [.text(list)]) ?? "0") ?? 0
        guard room - moving >= Self.roomVacuumNeeds(live: max(0, liveDatabaseBytes() - moving)) else {
            Self.compactionLog.error("Road areas not moved: the disk would be short of room to compact the library afterwards")
            return false
        }
        return true
    }

    /// Gives the free pages back to the disk when that frees at least a fifth of the file and the
    /// disk has room for SQLite's working copy of the live pages, by the same margin the automatic copies keep.
    private func vacuumIfWorthwhile() -> Bool {
        guard !database.isInTransaction, vacuumGain() >= Self.vacuumMinimumGain else { return false }
        if let room = ArchiveSnapshots.freeBytes(at: url), room < Self.roomVacuumNeeds(live: liveDatabaseBytes()) {
            Self.compactionLog.error("Library not compacted: the disk is short of room")
            return false
        }
        do { try database.execute("VACUUM main"); return true }
        catch {
            Self.compactionLog.error("Library compaction failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}
