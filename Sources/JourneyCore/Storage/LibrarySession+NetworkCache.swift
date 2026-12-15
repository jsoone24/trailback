import Foundation

/// One retained road/rail area as the settings window lists it.
public struct RetainedNetworkSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let importedAt: Date
    public let bytes: Int64
    /// Fetched by 동선 계산 ("OSM 자동 …"). Only these can be removed here; a file the owner
    /// imported is their own evidence.
    public let isAutomatic: Bool
}

extension LibrarySession {
    static let automaticNetworkPrefix = "OSM 자동"

    public func retainedNetworkSummaries() throws -> [RetainedNetworkSummary] {
        try networkDatasets().map { set in
            let size = try database.networkByteCount(sourceID: set.id)
            return RetainedNetworkSummary(id: set.id, title: set.title, importedAt: set.importedAt, bytes: size,
                isAutomatic: set.title.hasPrefix(Self.automaticNetworkPrefix))
        }.sorted { $0.importedAt > $1.importedAt }
    }

    /// Removes an automatic area, its retained bytes and the road guesses nobody reviewed. The next
    /// 동선 계산 fetches the area again when a trip needs it.
    ///
    /// Refuses when anything the owner reviewed or saved names this area: a reviewed road route,
    /// a saved route stage, a pinned route or a ferry review. Those keep it.
    public func deleteAutomaticNetwork(datasetID: UUID) throws {
        guard let source = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "이미 지운 OpenStreetMap 자료입니다."))
        }
        guard source.title.hasPrefix(Self.automaticNetworkPrefix) else {
            throw LibraryError.temporal(String(localized: "직접 가져온 도로망 파일은 여기서 지우지 않습니다."))
        }
        let id = datasetID.uuidString
        let reviewed = try database.rows("""
            SELECT id FROM entities WHERE kind='roadProposal'
              AND json_valid(CAST(payload AS TEXT)) AND json_extract(CAST(payload AS TEXT),'$.datasetID')=?
              AND id IN (SELECT json_extract(CAST(payload AS TEXT),'$.proposalID') FROM entities
                         WHERE kind='roadReview' AND json_valid(CAST(payload AS TEXT)))
            """, [.text(id)])
        guard reviewed.isEmpty else {
            throw LibraryError.temporal(String(localized: "이 자료로 확인한 경로 \(String(describing: reviewed.count))개가 있어 지우지 않았습니다. 확인한 경로는 이 자료를 근거로 남겨 둡니다."))
        }
        // Recomputable guesses, rail lines and the note that the area was fetched are not the owner's
        // work; anything else that names the area (route stages, pins, ferry reviews, photo place links) is.
        let saved = try database.rows("""
            SELECT id FROM entities WHERE kind NOT IN ('networkDataset','roadProposal','roadReview','recallRailLine','osmAreaRequest')
              AND instr(CAST(payload AS TEXT), ?) > 0
            """, [.text(id)])
        guard saved.isEmpty else {
            throw LibraryError.temporal(String(localized: "이 자료를 근거로 저장한 기록 \(String(describing: saved.count))개가 있어 지우지 않았습니다."))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.deleteNetworkBytes(sourceID: datasetID)
            try database.execute("""
                DELETE FROM entities WHERE kind='roadProposal'
                  AND json_valid(CAST(payload AS TEXT)) AND json_extract(CAST(payload AS TEXT),'$.datasetID')=?
                """, [.text(id)])
            // The area is no longer answered for: the next calculation may fetch it again.
            try database.execute("""
                DELETE FROM entities WHERE kind='osmAreaRequest'
                  AND json_valid(CAST(payload AS TEXT)) AND json_extract(CAST(payload AS TEXT),'$.datasetID')=?
                """, [.text(id)])
            try database.execute("DELETE FROM entities WHERE kind='networkDataset' AND id=?", [.text(id)])
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        forgetNetwork(datasetID)
    }

    /// Removes every automatic area that nothing reviewed or saved depends on, as `deleteAutomaticNetwork`
    /// would one at a time, but with the library read once for all of them: which areas a reviewed route
    /// or a saved record names is found in one pass, and the areas, their bytes and their unreviewed road
    /// guesses go in one change. (One at a time, each area read every road guess of the library again,
    /// which for some thousands of areas took hours.)
    /// Returns how many were removed and how many were kept for the owner's reviewed or saved work.
    public func deleteAutomaticNetworks() throws -> (deleted: Int, kept: Int) {
        let automatic = try networkDatasets().filter { $0.title.hasPrefix(Self.automaticNetworkPrefix) }
        guard !automatic.isEmpty else { return (0, 0) }
        let ids = Set(automatic.map(\.id.uuidString))
        var held = Set<String>()
        // Areas a reviewed road route was worked out on: from each review to its guess, by the guess's id.
        try database.forEachTextRow("""
            SELECT DISTINCT json_extract(CAST(guess.payload AS TEXT),'$.datasetID')
            FROM entities review JOIN entities guess
              ON guess.id=json_extract(CAST(review.payload AS TEXT),'$.proposalID')
            WHERE review.kind='roadReview' AND json_valid(CAST(review.payload AS TEXT))
              AND guess.kind='roadProposal' AND json_valid(CAST(guess.payload AS TEXT))
            """) { row in
            if let id = row.first ?? nil, ids.contains(id) { held.insert(id) }
        }
        try Task.checkCancellation()
        // Areas any saved record names (route stages, pins, ferry reviews, photo place links): every such
        // record is read once and each identifier written in it is looked up among the areas.
        try database.forEachRow("""
            SELECT id, payload FROM entities
            WHERE kind NOT IN ('networkDataset','roadProposal','roadReview','recallRailLine','osmAreaRequest')
            """) { _, payload in
            Self.identifiers(in: payload) { if ids.contains($0) { held.insert($0) } }
        }
        try Task.checkCancellation()
        let doomed = automatic.filter { !held.contains($0.id.uuidString) }
        guard !doomed.isEmpty else { return (0, automatic.count) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.execute("CREATE TEMP TABLE IF NOT EXISTS doomed_network(id TEXT PRIMARY KEY)")
            try database.execute("DELETE FROM temp.doomed_network")
            for set in doomed { try database.execute("INSERT INTO temp.doomed_network(id) VALUES(?)", [.text(set.id.uuidString)]) }
            try database.deleteNetworkBytes(listedIn: "temp.doomed_network")
            for kind in ["roadProposal", "osmAreaRequest"] {
                try database.execute("""
                    DELETE FROM entities WHERE kind=? AND json_valid(CAST(payload AS TEXT))
                      AND json_extract(CAST(payload AS TEXT),'$.datasetID') IN (SELECT id FROM temp.doomed_network)
                    """, [.text(kind)])
            }
            try database.execute("DELETE FROM entities WHERE kind='networkDataset' AND id IN (SELECT id FROM temp.doomed_network)")
            try database.execute("DELETE FROM temp.doomed_network")
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        for set in doomed { forgetNetwork(set.id) }
        return (doomed.count, automatic.count - doomed.count)
    }

    /// Every identifier written in a record's bytes in the form the library writes them (8-4-4-4-12
    /// characters with hyphens), handed to `body` as text.
    static func identifiers(in payload: Data, _ body: (String) -> Void) {
        payload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let hyphen = UInt8(ascii: "-")
            var index = 0
            while index + 36 <= bytes.count {
                guard bytes[index + 8] == hyphen, bytes[index + 13] == hyphen, bytes[index + 18] == hyphen, bytes[index + 23] == hyphen else {
                    index += 1; continue
                }
                if let text = String(bytes: UnsafeRawBufferPointer(rebasing: bytes[index..<(index + 36)]), encoding: .utf8) { body(text) }
                index += 1
            }
        }
    }

    private func forgetNetwork(_ id: UUID) {
        if networkCache?.key.id == id { networkCache = nil }
        if networkSnapCache?.key.id == id { networkSnapCache = nil }
        joinedRoadAreas = RouteFirstNetworks.joinedAreas(); joinedRoadCache = []; unjoinableAreas.remove(id)
        networkExtentCache = networkExtentCache.filter { $0.key.id != id }
        roadSubsetExtentCache = roadSubsetExtentCache.filter { $0.key.id != id }
        restrictedRoadWayCache = restrictedRoadWayCache.filter { $0.key.id != id }
        ferrySubsetCache = ferrySubsetCache.filter { $0.key.id != id }
        previewRoadSources = nil; overviewRoadInventory = nil
    }
}

/// Caches kept on this Mac outside the library. Each can be cleared at any time: it is rebuilt
/// from the library when needed.
public enum JourneyLocalCaches {
    /// Lists of the roads each mode may use in a retained area, so reopening a big area is quick.
    public static var roadAccessDirectory: URL? { RoadAccessDiskCache.directory }

    public static func size(of directory: URL?) -> Int64 {
        guard let directory, let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Removes the files directly inside the folder; the folder itself stays for the next write.
    public static func clear(_ directory: URL?) throws {
        guard let directory, FileManager.default.fileExists(atPath: directory.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
    }
}
