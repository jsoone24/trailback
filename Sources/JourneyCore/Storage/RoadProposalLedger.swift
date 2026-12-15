import Foundation

/// Where each stored road proposal is, by the move it names, so the proposals of a few moves are read
/// without looking inside every proposal of the library. Made by one pass over the proposals for a
/// library state (`Database.CacheStamp`); a proposal this connection adds afterwards is added to it
/// (adding one does not change the stamp), and any other change makes it again.
///
/// It answers exactly what this query did, rows and order:
///
///     SELECT payload FROM entities WHERE kind='roadProposal' AND
///         (id IN (ids) OR CASE WHEN json_valid(CAST(payload AS TEXT)) THEN
///             coalesce(json_extract(CAST(payload AS TEXT),'$.movementID') IN (moves), 1)
///         ELSE 1 END)
///     ORDER BY rowid
///
/// A payload that is not JSON is in every answer; one without a move is in every answer for at least
/// one move (`NULL IN ()` is false, not null, in SQLite); one whose move is not text is in none.
struct RoadProposalLedger {
    let stamp: Database.CacheStamp
    private var byMovement: [String: [Int64]] = [:]
    private var byID: [String: Int64] = [:]
    private var unreadable: [Int64] = []
    private var unnamed: [Int64] = []

    init(stamp: Database.CacheStamp) { self.stamp = stamp }

    enum Movement { case invalid, missing, text(String), other }

    mutating func add(rowID: Int64, id: String, movement: Movement) {
        byID[id] = rowID
        switch movement {
        case .invalid: unreadable.append(rowID)
        case .missing: unnamed.append(rowID)
        case .text(let value): byMovement[value, default: []].append(rowID)
        case .other: break
        }
    }

    /// A row this connection just added, read as SQLite's JSON functions read it.
    mutating func append(rowID: Int64, id: String, payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed]) else {
            add(rowID: rowID, id: id, movement: .invalid); return
        }
        guard let dictionary = object as? [String: Any] else { add(rowID: rowID, id: id, movement: .missing); return }
        switch dictionary["movementID"] {
        case nil, is NSNull: add(rowID: rowID, id: id, movement: .missing)
        case let text as String: add(rowID: rowID, id: id, movement: .text(text))
        default: add(rowID: rowID, id: id, movement: .other)
        }
    }

    /// The rows of the query above, in rowid order.
    func rowIDs(movements: Set<String>, ids: Set<String>) -> [Int64] {
        var rows = Set(unreadable)
        if !movements.isEmpty { rows.formUnion(unnamed) }
        for movement in movements { rows.formUnion(byMovement[movement] ?? []) }
        for id in ids { if let row = byID[id] { rows.insert(row) } }
        return rows.sorted()
    }
}

extension Database {
    /// The payloads of the road proposals that name any of `movements`, or have one of `ids`, in the
    /// order they were saved (the query of `RoadProposalLedger`).
    func roadProposalPayloads(movements: Set<String>, ids: Set<String>) throws -> [Data] {
        guard RoutingTuning.keepsReads else { return try roadProposalPayloadsByQuery(movements: movements, ids: ids) }
        // Made from road proposals alone: a photo's scene or other reading written meanwhile leaves it standing.
        let stamp = try cacheStamp(ignoringReadings: true)
        if proposalLedger?.stamp != stamp {
            proposalLedger = nil
            let ledger = try makeProposalLedger(stamp: stamp)
            guard try cacheStamp(ignoringReadings: true) == stamp else { return try roadProposalPayloadsByQuery(movements: movements, ids: ids) }
            proposalLedger = ledger
        }
        guard let ledger = proposalLedger else { return try roadProposalPayloadsByQuery(movements: movements, ids: ids) }
        let rowIDs = ledger.rowIDs(movements: movements, ids: ids)
        let payloads = rowIDs.isEmpty ? [] : try rows("""
            SELECT payload FROM entities WHERE kind='roadProposal' AND rowid IN (SELECT value FROM json_each(?)) ORDER BY rowid
            """, [.text("[" + rowIDs.map(String.init).joined(separator: ",") + "]")])
        // Another connection saved meanwhile (outside a transaction): asked again the plain way.
        guard try cacheStamp(ignoringReadings: true) == stamp, payloads.count == rowIDs.count else {
            return try roadProposalPayloadsByQuery(movements: movements, ids: ids)
        }
        if RoutingTuning.verifies {
            let fresh = try roadProposalPayloadsByQuery(movements: movements, ids: ids)
            precondition(fresh == payloads, "Road proposal ledger differs from the library")
        }
        return payloads
    }

    func roadProposalPayloadsByQuery(movements: Set<String>, ids: Set<String>) throws -> [Data] {
        let moves = String(decoding: try JSONEncoder().encode(movements.sorted()), as: UTF8.self)
        let explicit = String(decoding: try JSONEncoder().encode(ids.sorted()), as: UTF8.self)
        // Keep row ordering for the latest matching request and retain malformed
        // JSON or missing movement keys so decoding still diagnoses them.
        return try rows("""
            SELECT payload FROM entities WHERE kind='roadProposal' AND
                (id IN (SELECT value FROM json_each(?)) OR CASE WHEN json_valid(CAST(payload AS TEXT)) THEN
                    coalesce(json_extract(CAST(payload AS TEXT),'$.movementID') IN (SELECT value FROM json_each(?)), 1)
                ELSE 1 END)
            ORDER BY rowid
            """, [.text(explicit), .text(moves)])
    }

    private func makeProposalLedger(stamp: CacheStamp) throws -> RoadProposalLedger {
        var ledger = RoadProposalLedger(stamp: stamp)
        try forEachTextRow("""
            SELECT rowid, id,
                CASE WHEN json_valid(CAST(payload AS TEXT)) THEN coalesce(json_type(CAST(payload AS TEXT),'$.movementID'), 'missing') ELSE 'invalid' END,
                CASE WHEN json_valid(CAST(payload AS TEXT)) AND json_type(CAST(payload AS TEXT),'$.movementID')='text'
                    THEN json_extract(CAST(payload AS TEXT),'$.movementID') END
            FROM entities WHERE kind='roadProposal' ORDER BY rowid
            """) { columns in
            guard let row = columns[0].flatMap(Int64.init), let id = columns[1] else { return }
            let movement: RoadProposalLedger.Movement
            switch columns[2] {
            case "invalid": movement = .invalid
            case "missing", "null": movement = .missing
            case "text": movement = columns[3].map { .text($0) } ?? .other
            default: movement = .other
            }
            ledger.add(rowID: row, id: id, movement: movement)
        }
        return ledger
    }
}
