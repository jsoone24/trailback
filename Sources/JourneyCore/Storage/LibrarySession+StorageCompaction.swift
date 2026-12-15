import Foundation

/// What packing the road cache did (`packRoadCache`). With `dryRun` only the counts before are filled.
public struct RoadCachePacking: Equatable, Sendable, Codable {
    public var dryRun = false
    /// Areas kept raw in the road cache before, and their bytes.
    public var rawAreasBefore = 0
    public var rawBytesBefore: Int64 = 0
    /// Areas already packed before.
    public var packedAreasBefore = 0
    /// Areas packed now, their raw bytes and their packed bytes.
    public var packedAreas = 0
    public var packedRawBytes: Int64 = 0
    public var packedBytes: Int64 = 0
    /// Areas left raw because packing would not make them smaller.
    public var keptRaw = 0
    /// Areas left raw because their bytes no longer give the digest they were kept under.
    public var notMatching = 0
    /// Stopped early: the disk was short of room for the next batch.
    public var shortOfRoom = false
    public var vacuumed = false
    public var fileBytesBefore: Int64 = 0
    public var fileBytesAfter: Int64 = 0
}

/// What removing old road guesses did (`pruneRoadProposals`). With `dryRun` nothing is removed and
/// `removable` says what would be.
public struct RoadProposalPruning: Equatable, Sendable, Codable {
    public var dryRun = false
    public var proposalsBefore = 0
    public var proposalBytesBefore: Int64 = 0
    /// Analyses older than the newest `analysesKeptPerTrip` of their trip. They all stay.
    public var olderAnalyses = 0
    /// Road guesses of those analyses that nothing else names, and their bytes.
    public var removable = 0
    public var removableBytes: Int64 = 0
    /// Road guesses of those analyses kept because another record or kept bytes name them.
    public var keptNamed = 0
    public var removed = 0
    public var vacuumed = false
    public var fileBytesBefore: Int64 = 0
    public var fileBytesAfter: Int64 = 0
}

extension LibrarySession {
    /// Road areas packed per transaction, so a stop or a crash leaves each batch whole in one form.
    static let roadAreasPerPack = 16

    private var roadCacheFileBytes: Int64 {
        let file = url.appendingPathComponent(Database.roadCacheName)
        return (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// The bytes of the pages a database of this connection uses, free pages left out: what VACUUM writes again.
    func liveBytes(schema: String) -> Int64 {
        func value(_ pragma: String) -> Int64 { (try? database.scalar("PRAGMA \(schema).\(pragma)")).flatMap { Int64($0) } ?? 0 }
        return max(0, value("page_count") - value("freelist_count")) * value("page_size")
    }

    /// VACUUM of one database of this connection, when it has free pages and the disk has room for
    /// SQLite's working copy of its live pages, by the margin the automatic copies keep.
    func vacuumExplicitly(schema: String) -> Bool {
        guard !database.isInTransaction,
              (try? database.scalar("PRAGMA \(schema).freelist_count")).flatMap({ Int64($0) }) ?? 0 > 0 else { return false }
        if let room = ArchiveSnapshots.freeBytes(at: url), room < Self.roomVacuumNeeds(live: liveBytes(schema: schema)) {
            Self.compactionLog.error("Not compacted: the disk is short of room")
            return false
        }
        do { try database.execute("VACUUM \(schema)"); return true }
        catch {
            Self.compactionLog.error("Compaction failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Packs the raw areas of the road cache (`RoadAreaPacking`) that were kept before fetches were kept
    /// packed, only when asked to. Each area is packed only when its bytes still give the digest they were kept
    /// under and unpack again to the same bytes; an area packing would not shrink stays raw. Areas move
    /// `roadAreasPerPack` at a time, each batch in one transaction, so a stop at any point leaves every
    /// area whole in one form or the other, and running it again packs only what is still raw. The
    /// road cache is then compacted. A version older than this one reads the packed areas as not kept.
    /// `batchLimit` (tests): stops after that many batches, as a stop between batches would.
    public func packRoadCache(dryRun: Bool = false, batchLimit: Int? = nil) async throws -> RoadCachePacking {
        var result = RoadCachePacking()
        result.dryRun = dryRun
        guard !database.isInTransaction else { throw LibraryError.database("The library is busy") }
        result.fileBytesBefore = roadCacheFileBytes
        result.fileBytesAfter = result.fileBytesBefore
        // Never makes a road cache: without one there is nothing to pack.
        guard database.hasRoadCache else { return result }
        var areas: [(id: String, digest: String, size: Int64)] = []
        try database.forEachTextRow("SELECT source_id, sha256, length(bytes) FROM cache.network_bytes ORDER BY source_id") { row in
            if let id = row[0], let digest = row[1] { areas.append((id, digest, row[2].flatMap { Int64($0) } ?? 0)) }
        }
        result.rawAreasBefore = areas.count
        result.rawBytesBefore = areas.reduce(0) { $0 + $1.size }
        if database.hasPackedRoads {
            result.packedAreasBefore = Int(try database.scalar("SELECT count(*) FROM cache.network_packed") ?? "0") ?? 0
        }
        guard !dryRun else { return result }

        if !areas.isEmpty, !database.hasPackedRoads {
            try database.execute("BEGIN IMMEDIATE")
            do { try database.execute(Database.packedRoadTableSchema); try database.execute("COMMIT") }
            catch { try? database.execute("ROLLBACK"); throw error }
        }
        enum Outcome { case packed(Data), raw, notMatching }
        var start = areas.startIndex, batches = 0
        while start < areas.endIndex {
            try Task.checkCancellation()
            if let batchLimit, batches >= batchLimit { break }
            let batch = Array(areas[start..<min(start + Self.roadAreasPerPack, areas.endIndex)])
            start += batch.count
            batches += 1
            // The packed rows are written before the raw ones go: room for the batch and its journal.
            let size = batch.reduce(0) { $0 + $1.size }
            if let room = ArchiveSnapshots.freeBytes(at: url), room < size * 2 + ArchiveSnapshots.spareBytes {
                Self.compactionLog.error("Road areas not packed: the disk is short of room")
                result.shortOfRoom = true
                break
            }
            var read: [(id: String, digest: String, bytes: Data)] = []
            for area in batch {
                if let bytes = try database.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(area.id)]).first {
                    read.append((area.id, area.digest, bytes))
                }
            }
            let outcomes = try ParallelWork.orderedMap(read, observesTask: false) { area -> Outcome in
                guard FileDigest.sha256(area.bytes) == area.digest else { return .notMatching }
                guard let packed = RoadAreaPacking.pack(area.bytes),
                      RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: area.bytes.count, packed) == area.bytes else { return .raw }
                return .packed(packed)
            }
            try database.execute("BEGIN IMMEDIATE")
            var packed = 0, rawBytes: Int64 = 0, packedBytes: Int64 = 0
            do {
                for (area, outcome) in zip(read, outcomes) {
                    guard case .packed(let bytes) = outcome else { continue }
                    try database.execute("""
                        INSERT INTO cache.network_packed(source_id,sha256,codec,raw_size,bytes) VALUES(?1,?2,\(RoadAreaPacking.lzfse),\(area.bytes.count),?3)
                        ON CONFLICT(source_id) DO UPDATE SET sha256=excluded.sha256, codec=excluded.codec,
                          raw_size=excluded.raw_size, bytes=excluded.bytes
                        """, [.text(area.id), .text(area.digest), .data(bytes)])
                    // Only the raw bytes just packed leave: the same digest and length.
                    try database.execute("DELETE FROM cache.network_bytes WHERE source_id=? AND sha256=? AND length(bytes)=\(area.bytes.count)",
                        [.text(area.id), .text(area.digest)])
                    packed += 1; rawBytes += Int64(area.bytes.count); packedBytes += Int64(bytes.count)
                }
                try database.execute("COMMIT")
            } catch { try? database.execute("ROLLBACK"); throw error }
            result.packedAreas += packed
            result.packedRawBytes += rawBytes
            result.packedBytes += packedBytes
            for outcome in outcomes {
                if case .raw = outcome { result.keptRaw += 1 }
                if case .notMatching = outcome { result.notMatching += 1 }
            }
            // Let the screen's own reads in between batches.
            await Task.yield()
        }
        // Also when nothing was packed now: a run stopped during the compaction gives the free pages back the next time.
        result.vacuumed = vacuumExplicitly(schema: "cache")
        result.fileBytesAfter = roadCacheFileBytes
        Self.compactionLog.info("Road cache packed: \(result.packedAreas) areas, \(result.packedRawBytes) -> \(result.packedBytes) bytes, \(result.keptRaw) left raw, \(result.notMatching) not matching, vacuum \(result.vacuumed), \(result.fileBytesBefore) -> \(result.fileBytesAfter) bytes")
        return result
    }

    /// The road guesses `pruneRoadProposals` removes: those made for an analysis older than the newest
    /// `analysesKeptPerTrip` its trip can read, unless any other record (an analysis, a review, a pin, a
    /// saved route…) names the guess itself or kept bytes or points are filed under it. A guess naming
    /// another (one carried from an older one) does not keep it. Every analysis stays, and so does
    /// every guess of an analysis that cannot be placed in a trip.
    func prunableRoadProposals(width: Int = RoutingTuning.workers) throws -> (older: Set<String>, proposals: Set<String>, named: Int) {
        let older = try olderAnalysesOfEachTrip()
        let proposals = try roadProposals(of: older, width: width)
        guard !proposals.isEmpty else { return (older, [], 0) }
        let others = "kind<>'roadProposal'"
        let naming = try database.foldSideBySide([
            .init(sql: { "SELECT id, payload FROM entities WHERE \(others)\($0)" },
                  rowids: "SELECT rowid, length(payload) FROM entities WHERE \(others) ORDER BY rowid"),
            .init(sql: { _ in "SELECT source_id, x'' FROM evidence_raw UNION SELECT DISTINCT source_id, x'' FROM track_points" }),
        ], width: width, start: Set<String>()) { [proposals] named, read, id, payload in
            if read == 0 {
                Self.forEachQuotedUUID(in: payload) { if proposals[$0] != nil { named.insert($0) } }
            } else if proposals[id] != nil {
                named.insert(id)
            }
        }
        var named = Set<String>()
        for part in naming.joined() { named.formUnion(part) }
        let removable = Set(proposals.keys).subtracting(named)
        return (older, removable, proposals.count - removable.count)
    }

    /// Removes the road guesses of older calculations (`prunableRoadProposals`), only when asked to;
    /// nothing in the app does it on its own, and the automatic tidying keeps its own rule. One
    /// transaction removes them all or none; the library is then compacted. Every kept row stays as it
    /// was, and what the trip screen reads (the analysis in use and the one before it, with their
    /// guesses and every reviewed one) is unchanged. Run it with the app closed.
    public func pruneRoadProposals(dryRun: Bool = false) async throws -> RoadProposalPruning {
        var result = RoadProposalPruning()
        result.dryRun = dryRun
        guard !database.isInTransaction else { throw LibraryError.database("The library is busy") }
        result.fileBytesBefore = databaseFileBytes()
        result.fileBytesAfter = result.fileBytesBefore
        try database.forEachTextRow("SELECT count(*), coalesce(sum(length(payload)),0) FROM entities WHERE kind='roadProposal'") { row in
            result.proposalsBefore = row[0].flatMap { Int($0) } ?? 0
            result.proposalBytesBefore = row[1].flatMap { Int64($0) } ?? 0
        }
        let (older, removable, named) = try prunableRoadProposals()
        result.olderAnalyses = older.count
        result.removable = removable.count
        result.keptNamed = named
        guard !removable.isEmpty else {
            // A run stopped during the compaction gives the free pages back the next time.
            if !dryRun { result.vacuumed = vacuumExplicitly(schema: "main"); result.fileBytesAfter = databaseFileBytes() }
            return result
        }
        let list = String(decoding: try JSONEncoder().encode(removable.sorted()), as: UTF8.self)
        // `+kind` keeps the planner on the primary key, as in `removeCalculations`.
        result.removableBytes = Int64(try database.scalar(
            "SELECT coalesce(sum(length(payload)),0) FROM entities WHERE +kind='roadProposal' AND id IN (SELECT value FROM json_each(?))",
            [.text(list)]) ?? "0") ?? 0
        guard !dryRun else { return result }
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.execute("DELETE FROM entities WHERE +kind='roadProposal' AND id IN (SELECT value FROM json_each(?))", [.text(list)])
            result.removed = Int(try database.scalar("SELECT changes()") ?? "0") ?? 0
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        previewWorkspaceCache = nil; tripRoutingCache = nil; forgetRoutingReads()
        overviewRoadInventory = nil
        result.vacuumed = vacuumExplicitly(schema: "main")
        result.fileBytesAfter = databaseFileBytes()
        Self.compactionLog.info("Road guesses pruned: \(result.removed) of \(result.proposalsBefore) (\(result.removableBytes) bytes), \(result.keptNamed) named kept, vacuum \(result.vacuumed), \(result.fileBytesBefore) -> \(result.fileBytesAfter) bytes")
        return result
    }
}
