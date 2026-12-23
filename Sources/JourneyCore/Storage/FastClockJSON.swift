import Foundation

// Fast reader for a clock revision row (`ClockRevision`): the library keeps one per photo whose time was ever
// touched (55,634 rows in a large one). A plain row is read by hand; a row with a RAW companion, an empty
// zone name or an explicit `recordedTimeSetAside: false` (which `ClockParameters.init` would normalise, where the
// decoder does not) is left to `JSONDecoder`.

extension RowScanner {
    mutating func clockParameters() -> ClockParameters? {
        var zone: String??, repeated: ClockParameters.RepeatedTime?, offset: Double?, drift: Double?
        var anchor: Date??, reported: Date??, estimated: Date??, setAside: Bool?
        guard object({ key, scanner in
            if key.isKey("timeZoneID") { guard zone == nil else { return false }; zone = scanner.optionalString(); return zone != nil }
            if key.isKey("repeatedTime") { guard repeated == nil else { return false }; repeated = scanner.rawEnum(ClockParameters.RepeatedTime.self); return repeated != nil }
            if key.isKey("offsetSeconds") { guard offset == nil else { return false }; offset = scanner.double(); return offset != nil }
            if key.isKey("driftPPM") { guard drift == nil else { return false }; drift = scanner.double(); return drift != nil }
            if key.isKey("anchor") { guard anchor == nil else { return false }; anchor = scanner.optional { $0.date() }; return anchor != nil }
            if key.isKey("reportedCaptureTime") { guard reported == nil else { return false }; reported = scanner.optional { $0.date() }; return reported != nil }
            if key.isKey("estimatedCaptureTime") { guard estimated == nil else { return false }; estimated = scanner.optional { $0.date() }; return estimated != nil }
            if key.isKey("recordedTimeSetAside") {
                // Only `true` or null: the init keeps `true` and turns false into absent, which the decoder does not.
                guard setAside == nil else { return false }
                if scanner.null() { return true }
                guard scanner.boolTrue() else { return false }
                setAside = true; return true
            }
            return scanner.skip()
        }), let repeated, let offset, let drift else { return nil }
        if let zone, zone?.isEmpty == true { return nil }
        return ClockParameters(timeZoneID: zone ?? nil, repeatedTime: repeated, offsetSeconds: offset, driftPPM: drift, anchor: anchor ?? nil,
                               reportedCaptureTime: reported ?? nil, estimatedCaptureTime: estimated ?? nil, recordedTimeSetAside: setAside == true)
    }
    mutating func clockRevision() -> ClockRevision? {
        var id: UUID?, photoID: UUID?, parameters: ClockParameters??, createdAt: Date?, reason: String?, supersedes: UUID??
        guard object({ key, scanner in
            if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
            if key.isKey("photoID") { guard photoID == nil else { return false }; photoID = scanner.uuid(); return photoID != nil }
            if key.isKey("parameters") { guard parameters == nil else { return false }; parameters = scanner.optional { $0.clockParameters() }; return parameters != nil }
            if key.isKey("createdAt") { guard createdAt == nil else { return false }; createdAt = scanner.date(); return createdAt != nil }
            if key.isKey("reason") { guard reason == nil else { return false }; reason = scanner.string(); return reason != nil }
            if key.isKey("supersedesID") { guard supersedes == nil else { return false }; supersedes = scanner.optional { $0.uuid() }; return supersedes != nil }
            if key.isKey("rawCompanion") { return scanner.null() }
            return scanner.skip()
        }), let id, let photoID, let createdAt, let reason else { return nil }
        return ClockRevision(id: id, photoID: photoID, parameters: parameters ?? nil, createdAt: createdAt, reason: reason, supersedesID: supersedes ?? nil)
    }
}

extension ClockRevision: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in var scanner = RowScanner(raw); return scanner.clockRevision().flatMap { scanner.atEnd() ? $0 : nil } }
    }
}
