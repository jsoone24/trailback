import Foundation

extension Database {
    /// The kinds the library needs to open (photos, folders, location records, clocks and trips):
    /// an unreadable row of one of these is left out and counted rather than failing the read.
    /// Every other kind is read whole or not at all, so that a damaged newer record never lets
    /// an older, withdrawn one stand in for it.
    static let kindsReadPerRow: Set<String> = ["evidenceSource", "semanticInterval", "clockRevision", "locationRevision",
        "tripRevision", "tripAnalysis", "tripReview", "photoSubject"]

    func entities<T: Decodable>(_ kind: String, as: T.Type) throws -> [T] {
        let rows = try kindRows(kind)
        if Self.kindsReadPerRow.contains(kind) { return decodeReadable(rows, as: T.self, kind: kind) }
        return try decodeAll(rows, as: T.self)
    }
    /// Every row of one kind in saved order; a large kind is read in rowid slices on connections of
    /// their own side by side, as one statement reads it.
    private func kindRows(_ kind: String) throws -> [Data] {
        if kind == "networkDataset", hasNetworkDatasetIndex {
            return try rows("SELECT payload FROM entities INDEXED BY entities_network_dataset WHERE kind='networkDataset' ORDER BY rowid")
        }
        return try rowsSideBySide(kind: kind, { slice in "SELECT payload FROM entities WHERE kind=?\(slice) ORDER BY rowid" }, [.text(kind)])
    }
    /// Kinds read whole many times in one analysis, kept while their rows stay as they were (`kept`).
    static let keptKinds: Set<String> = ["clockRevision", "locationRevision", "semanticInterval", "evidenceSource"]
    func entities<T: Decodable & Equatable>(_ kind: String, as type: T.Type) throws -> [T] {
        let read = { () throws -> [T] in
            let rows = try self.kindRows(kind)
            if Self.kindsReadPerRow.contains(kind) { return self.decodeReadable(rows, as: T.self, kind: kind) }
            return try self.decodeAll(rows, as: T.self)
        }
        guard Self.keptKinds.contains(kind) else { return try read() }
        return try kept("entities \(kind)", as: T.self, kind: kind, inAddedOrder: true, read)
    }
    /// The newest readable revision of each trip, as `TripSnapshot.trips` has them, without reading
    /// the older revisions: each newest row is found through its index. Falls back to reading every
    /// revision when a newest row cannot be read, so that the one before it stands in as before.
    func latestTripRevisions() throws -> [TripRevision] {
        TripSnapshot(revisions: try latestTripRevisionRecords(), analyses: [], reviews: []).trips
    }
    /// Each trip's newest revision as saved, a deleted trip's too (its last revision says so).
    func latestTripRevisionRecords() throws -> [TripRevision] {
        let rows = try rows("""
            SELECT payload FROM entities WHERE rowid IN (SELECT max(rowid) FROM entities\(indexedBy("entities_trip_revision_trip"))
              WHERE kind='tripRevision' AND \(Self.tripOfRevision) IS NOT NULL GROUP BY \(Self.tripOfRevision))
            """)
        // The rows are read in one statement and decoded side by side in runs (one run when they are
        // few); any row that cannot be read sends the whole read to the fallback, as one pass does.
        guard let latest = try? Self.decodeRows(rows, as: TripRevision.self) else {
            var newest: [UUID: TripRevision] = [:]
            for revision in try entities("tripRevision", as: TripRevision.self) { newest[revision.trip.id] = revision }
            return Array(newest.values)
        }
        return latest
    }
    /// The newest readable revision of one trip; nil once the owner deleted the trip, as in `TripSnapshot.trips`.
    func latestTripRevision(tripID: UUID) throws -> TripRevision? {
        let sql = "SELECT payload FROM entities\(indexedBy("entities_trip_revision_trip")) WHERE kind='tripRevision' AND \(Self.tripOfRevision)=? ORDER BY rowid DESC"
        let latest = try newestReadable(sql, [.text(tripID.uuidString)], as: TripRevision.self) { $0.trip.id == tripID }
        return latest?.removedAt == nil ? latest : nil
    }
    /// The first row of `sql` that reads as `T` and passes `accept`. The newest row alone is read
    /// first; the older ones only when it cannot be read, so a trip's long history stays on disk.
    private func newestReadable<T: Decodable>(_ sql: String, _ values: [Value], as type: T.Type, accept: (T) -> Bool) throws -> T? {
        let decoder = JSONDecoder()
        func readable(_ data: Data) -> T? { (try? Self.decodeRow(T.self, with: decoder, data)).flatMap { accept($0) ? $0 : nil } }
        if let first = try rows(sql + " LIMIT 1", values).first, let value = readable(first) { return value }
        for row in try rows(sql, values).dropFirst() { if let value = readable(row) { return value } }
        return nil
    }
    /// The ids of every revision of one trip, read from the index rather than the records.
    func tripRevisionIDs(tripID: UUID) throws -> Set<UUID> {
        var ids = Set<UUID>()
        try forEachRow("SELECT id, x'' FROM entities\(indexedBy("entities_trip_revision_trip")) WHERE kind='tripRevision' AND \(Self.tripOfRevision)=?", [.text(tripID.uuidString)]) { id, _ in
            if let value = UUID(uuidString: id) { ids.insert(value) }
        }
        return ids
    }
    /// The newest readable analysis made for any of these revisions.
    func latestTripAnalysis(revisionIDs: Set<UUID>) throws -> TripAnalysis? {
        guard !revisionIDs.isEmpty else { return nil }
        let ids = String(decoding: try JSONEncoder().encode(revisionIDs.map(\.uuidString)), as: UTF8.self)
        let sql = """
            SELECT payload FROM entities\(indexedBy("entities_trip_analysis_revision")) WHERE kind='tripAnalysis' AND \(Self.revisionOfAnalysis) IN (SELECT value FROM json_each(?))
            ORDER BY rowid DESC
            """
        return try newestReadable(sql, [.text(ids)], as: TripAnalysis.self) { revisionIDs.contains($0.tripRevisionID) }
    }
    func tripAnalysis(id: UUID) throws -> TripAnalysis? {
        try rows("SELECT payload FROM entities WHERE id=? AND kind='tripAnalysis'", [.text(id.uuidString)])
            .first.flatMap { try? JSONDecoder().decode(TripAnalysis.self, from: $0) }
    }
    func tripRevision(id: UUID) throws -> TripRevision? {
        try rows("SELECT payload FROM entities WHERE id=? AND kind='tripRevision'", [.text(id.uuidString)])
            .first.flatMap { try? JSONDecoder().decode(TripRevision.self, from: $0) }
    }

    func insert<T: Encodable>(_ record: T, id: UUID, kind: String) throws {
        let payload = try JSONEncoder().encode(record)
        let appendOnly = Self.appendOnlyKinds.contains(kind)
        try execute(Self.addsRecord, [.text(id.uuidString), .text(kind), .data(payload)], appendOnly: appendOnly)
        if kind == "roadProposal" { proposalLedger?.append(rowID: lastInsertRowID, id: id.uuidString, payload: payload) }
    }
    func insert(_ evidence: ImportedEvidence) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try insertEvidenceWithinTransaction(evidence)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    func insertEvidenceWithinTransaction(_ evidence: ImportedEvidence) throws {
        try insert(evidence.source, id: evidence.source.id, kind: "evidenceSource")
        try execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(evidence.source.id.uuidString), .text(evidence.source.contentDigest), .data(evidence.rawData)])
        for interval in evidence.intervals { try insert(interval, id: interval.id, kind: "semanticInterval") }
        for point in evidence.points {
            try execute(Self.addsTrackPoint, [.text(point.id.uuidString), .text(point.sourceID.uuidString), .real(point.timestamp.timeIntervalSince1970), .data(try JSONEncoder().encode(point))])
        }
    }
    /// The newest road proposal's row of the records table (0 when there is none). Of road proposals
    /// alone: a newer row of another kind may be deleted (a photo's reading replaced) and its row number
    /// given to the next record, while no road proposal is deleted without the library's stamp moving.
    func lastRoadProposalRowID() throws -> Int64 {
        try scalar("SELECT coalesce(max(rowid),0) FROM entities WHERE kind='roadProposal'").flatMap(Int64.init) ?? 0
    }
    /// The points of the listed sources only (a trip's own), in the table's order.
    func trackPoints(onlySources included: Set<UUID>) throws -> [TrackObservation] {
        guard !included.isEmpty else { return [] }
        let list = included.map { "'" + $0.uuidString + "'" }.joined(separator: ",")
        return decodeReadable(try rows("SELECT payload FROM track_points WHERE source_id IN (\(list)) ORDER BY time, id"),
                              as: TrackObservation.self, kind: "trackPoints")
    }

    /// The points of every source but `excluded` (the photos' own positions, which a snapshot of the other evidence leaves out
    /// and which are nearly all of the table): only the rows that stay are read and decoded.
    func trackPoints(excludingSources excluded: Set<UUID>) throws -> [TrackObservation] {
        guard !excluded.isEmpty else { return try trackPoints() }
        let list = excluded.map { "'" + $0.uuidString + "'" }.joined(separator: ",")
        return decodeReadable(try rows("SELECT payload FROM track_points WHERE source_id NOT IN (\(list)) ORDER BY time, id"),
                              as: TrackObservation.self, kind: "trackPoints")
    }

    func trackPoints() throws -> [TrackObservation] {
        // In the table's order: by the time column, which is the point's own time, then by id text.
        try kept("track_points", as: TrackObservation.self, kind: "trackPoints", sortedBy: { a, b in
            let at = a.timestamp.timeIntervalSince1970, bt = b.timestamp.timeIntervalSince1970
            return at != bt ? at < bt : a.id.uuidString < b.id.uuidString
        }) {
            decodeReadable(try orderedPayloadsSideBySide(table: "track_points", order: "time, id"), as: TrackObservation.self, kind: "trackPoints")
        }
    }
}
