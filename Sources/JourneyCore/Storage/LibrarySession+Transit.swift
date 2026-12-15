import Foundation
import CryptoKit

extension LibrarySession {
    public func transitDatasets() throws -> [TransitDataset] { try database.entities("transitDataset", as: TransitDataset.self) }
    public func transitStopChoices(datasetID: UUID) throws -> [GTFSStop] {
        try transitFeed(datasetID: datasetID).stops.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Caller owns security-scoped access. Both temporary comparisons and imports
    /// parse the same bounded bytes and check that no input changed during reading.
    static func readTransitFolder(_ folder: URL) throws -> ([String: Data], GTFSFeed) {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }.sorted()
        guard names.count <= 64 else { throw LibraryError.temporal(String(localized: "최상위 항목이 64개 이하인 대중교통 자료(GTFS) 폴더를 선택하세요.")) }
        var files: [String: Data] = [:], fingerprints: [String: FileFingerprint] = [:], total = 0
        for name in names {
            try Task.checkCancellation()
            let file = try SafePath.resolve(name, under: root)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw LibraryError.temporal(String(localized: "대중교통 자료는 바로가기가 아닌 실제 파일을 선택하세요.")) }
            if values.isRegularFile != true { continue }
            let before = try FileFingerprint.read(file)
            total += before.bytes
            guard before.bytes <= 64 * 1024 * 1024, total <= 128 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "대중교통 자료는 파일당 64MiB, 폴더 전체 128MiB까지 가져올 수 있습니다.")) }
            files[name] = try Data(contentsOf: file)
            guard try FileFingerprint.read(file) == before else { throw LibraryError.temporal(String(localized: "읽는 도중 대중교통 자료 파일이 변경됐습니다. 내보내기가 끝나면 다시 시도하세요.")) }
            fingerprints[name] = before
        }
        let feed = try GTFSReader.parse(files)
        for (name, before) in fingerprints {
            guard try FileFingerprint.read(SafePath.resolve(name, under: root)) == before else { throw LibraryError.temporal(String(localized: "읽는 도중 대중교통 자료 폴더가 변경됐습니다. 파일 내보내기가 끝나면 다시 시도하세요.")) }
        }
        guard try FileManager.default.contentsOfDirectory(atPath: root.path).filter({ !$0.hasPrefix(".") }).sorted() == names else { throw LibraryError.temporal(String(localized: "가져오는 도중 대중교통 자료 폴더의 목록이 바뀌었습니다. 내보내기가 끝나면 다시 시도하세요.")) }
        return (files, feed)
    }

    /// Explicitly retain top-level files from an extracted feed; no original writes, archive execution or download.
    @discardableResult public func importTransit(folder: URL, attribution: String, licenseURL: String? = nil, expectedDigest: String? = nil) throws -> TransitDataset {
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        let credit = attribution.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !credit.isEmpty, credit.count <= 2000 else { throw LibraryError.temporal(String(localized: "대중교통 자료(GTFS)의 출처와 저작자 표시를 2,000자 이내로 적으세요.")) }
        let (files, feed) = try Self.readTransitFolder(folder)
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let (bundle, digest) = try Self.transitBundle(files)
        guard expectedDigest == nil || expectedDigest == digest else {
            throw LibraryError.temporal(String(localized: "비교한 뒤 시간표가 변경되었습니다. 다시 비교하세요."))
        }
        if let previous = try transitDatasets().first(where: { $0.contentDigest == digest }) {
            _ = try rawTransitFiles(datasetID: previous.id)
            return previous
        }
        let dataset = TransitDataset(id: UUID(), title: root.lastPathComponent, importedAt: Date(), contentDigest: digest, fileDigests: files.mapValues(transitDigest),
            attribution: credit, licenseURL: licenseURL, timeZoneID: feed.timeZoneID, stopCount: feed.stops.count, tripCount: feed.trips.count, warnings: feed.warnings)
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.insert(dataset, id: dataset.id, kind: "transitDataset")
            try database.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(dataset.id.uuidString), .text(digest), .data(bundle)])
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        transitCache = (dataset.id, feed)
        return dataset
    }

    static func transitBundle(_ files: [String: Data]) throws -> (bytes: Data, digest: String) {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(files)
        return (bytes, transitDigest(bytes))
    }

    public func rawTransitFiles(datasetID: UUID) throws -> [String: Data] {
        guard let dataset = try transitDatasets().first(where: { $0.id == datasetID }),
              let bytes = try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(datasetID.uuidString)]).first,
              transitDigest(bytes) == dataset.contentDigest else { throw LibraryError.temporal(String(localized: "보관한 대중교통 자료가 없거나 원본의 확인값(SHA-256)과 일치하지 않습니다. 확인된 보관함 백업을 복원하세요.")) }
        let files = try JSONDecoder().decode([String: Data].self, from: bytes)
        guard files.mapValues(transitDigest) == dataset.fileDigests else { throw LibraryError.temporal(String(localized: "대중교통 자료 파일이 보관 당시의 내용과 일치하지 않습니다.")) }
        return files
    }

    public func transitFeed(datasetID: UUID) throws -> GTFSFeed {
        let files = try rawTransitFiles(datasetID: datasetID)
        if let cache = transitCache, cache.id == datasetID { return cache.feed }
        let feed = try GTFSReader.parse(files)
        transitCache = (datasetID, feed)
        return feed
    }
}
private func transitDigest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
