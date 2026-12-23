import Foundation
import Testing
@testable import JourneyCore

private extension LibrarySession {
    func insertAreas(_ numbers: Range<Int>) throws {
        for number in numbers {
            let id = UUID()
            let area = NetworkDataset(id: id, title: "area \(number)", contentDigest: "\(number)", importedAt: Date(timeIntervalSince1970: Double(number)),
                origin: .synthetic, attribution: "", licenseURL: nil, nodeCount: number, wayCount: 1, warnings: [])
            try database.insert(area, id: id, kind: "networkDataset")
        }
    }
    func removeArea(_ id: UUID) throws { try database.execute("DELETE FROM entities WHERE kind='networkDataset' AND id=?", [.text(id.uuidString)]) }
    func areas() throws -> [NetworkDataset] { try database.entities("networkDataset", as: NetworkDataset.self) }
    /// The records themselves, whatever index the library has.
    func areaRows() throws -> [Data] { try database.rows("SELECT payload FROM entities NOT INDEXED WHERE kind='networkDataset' ORDER BY rowid") }
    var hasIndex: Bool { database.hasNetworkDatasetIndex }
    var check: String? { get throws { try database.scalar("PRAGMA integrity_check") } }
}

/// The road areas read through their own index are the records as saved, in the order they were saved.
@Suite struct NetworkDatasetIndexTests {
    @Test func areasReadThroughTheIndexAreTheRecords() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root, title: "areas")
        try await session.insertAreas(0..<20)
        try await session.addNetworkDatasetIndexIfMissing()
        #expect(await !session.hasIndex)   // too few to matter
        try await session.insertAreas(20..<150)
        let before = try await session.areas()
        try await session.addNetworkDatasetIndexIfMissing(fewest: 100)
        #expect(await session.hasIndex)
        #expect(try await session.areas() == before)
        // SQLite keeps the index with every later change.
        try await session.insertAreas(150..<160)
        try await session.removeArea(before[3].id)
        let after = try await session.areas()
        #expect(after.count == 159 && after.map(\.nodeCount) == Array(0..<3) + Array(4..<160))
        #expect(try await Database.decodeEachRow(session.areaRows(), as: NetworkDataset.self) == after)
        #expect(try await session.check == "ok")
    }
}
