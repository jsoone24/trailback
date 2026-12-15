import Foundation

/// Disposable hints about public/local map extents only. No photo coordinates,
/// journeys, filenames or routes. Callers must verify the map bytes on every read.
struct RoadCoverageMemo {
    private struct Entry: Codable {
        let key: String
        let value: RoadSubsetCoverage.Result
    }
    private struct Envelope: Codable {
        let payload: Data
        let checksum: String
    }
    private let file: URL
    private static let lock = NSLock()
    private static let limit = 128
    private static let byteLimit = 192 * 1024
    init(directory: URL) {
        file = directory.appendingPathComponent("road-extents-v1.json")
    }
    // Old mixed-v1 hints could contain all transport ways instead of just roads.
    private func key(_ source: NetworkDataset) -> String {
        (source.includesTransportWays == true ? "mixed-roads-v2:" : "road-v1:") + source.contentDigest
    }
    private func entries() -> [Envelope] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= Self.byteLimit, let data = try? Data(contentsOf: file), data.count <= Self.byteLimit,
              let rows = try? JSONDecoder().decode([Envelope].self, from: data),
              rows.count <= Self.limit else { return [] }
        return rows
    }
    private func decoded(_ row: Envelope) -> Entry? {
        guard row.payload.count < 2048, FileDigest.sha256(row.payload) == row.checksum,
              let entry = try? JSONDecoder().decode(Entry.self, from: row.payload) else { return nil }
        if case .bounds(let extent) = entry.value, !extent.isUsable { return nil }
        return entry
    }
    func find(_ source: NetworkDataset) -> RoadSubsetCoverage.Result? {
        Self.lock.withLock {
            let k = key(source)
            for row in entries().reversed() {
                if let entry = decoded(row), entry.key == k { return entry.value }
            }
            return nil
        }
    }
    func store(_ extent: NetworkCoverageExtent?, source: NetworkDataset) {
        Self.lock.withLock {
            let k = key(source)
            guard let payload = try? JSONEncoder().encode(Entry(key: k, value: extent.map(RoadSubsetCoverage.Result.bounds) ?? .noRoads)) else { return }
            var rows = Array(entries().filter { decoded($0).map { $0.key != k } == true }.suffix(Self.limit - 1))
            rows.append(Envelope(payload: payload, checksum: FileDigest.sha256(payload)))
            guard let data = try? JSONEncoder().encode(rows), data.count <= Self.byteLimit else { return }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch { /* A read-only or full cache never prevents route calculation. */ }
        }
    }
}
