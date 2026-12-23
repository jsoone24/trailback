import Foundation
import Testing
@testable import JourneyCore

/// A check of a road dataset's bytes against its digest stands while the calculation saves its own records,
/// and does not stand once the bytes may have changed or another program wrote to the library.
extension LibrarySession {
    /// Whether the check noted for these bytes holds for the library as it is. A debug test build re-checks every kept
    /// read (`RoutingTuning.verifies`) and so never takes `bytesAlreadyVerified` as standing; the stamp is the same.
    func checkStandsForTests(_ key: RetainedRoadNetworkKey) -> Bool {
        guard let noted = routingMemo.verifiedBytes[key] else { return false }
        return (try? database.networkBytesStamp()) == noted
    }
}

struct NetworkBytesStampTests {
    private func checkedLibrary(_ fixture: ArchiveFixture) async throws -> (LibrarySession, NetworkDataset, RetainedRoadNetworkKey) {
        let file = fixture.root.appendingPathComponent("Generated-network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let library = try LibrarySession.create(at: fixture.library, title: "Generated network stamp")
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        _ = try await library.rawNetwork(datasetID: dataset.id)
        let key = RetainedRoadNetworkKey(dataset)
        #expect(await library.checkStandsForTests(key))
        return (library, dataset, key)
    }

    @Test func recordsSavedByTheCalculationLeaveTheCheckStanding() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, _, key) = try await checkedLibrary(fixture)
        try await library.insertForTests("Generated record", id: UUID(), kind: "generatedStampProbe")
        try await library.executeForTests("DELETE FROM entities WHERE kind=?", [.text("generatedStampProbe")])
        #expect(await library.checkStandsForTests(key))
    }

    @Test func aWriteToTheRetainedBytesEndsTheCheck() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, dataset, key) = try await checkedLibrary(fixture)
        try await library.executeForTests("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed".utf8)), .text(dataset.id.uuidString)])
        #expect(await library.checkStandsForTests(key) == false)
        await #expect(throws: (any Error).self) { try await library.rawNetwork(datasetID: dataset.id) }
    }

    @Test func aRecordWriteThatNamesTheRetainedBytesEndsTheCheck() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, _, key) = try await checkedLibrary(fixture)
        try await library.executeForTests("DELETE FROM entities WHERE kind='generatedStampProbe' AND id NOT IN (SELECT source_id FROM evidence_raw)")
        #expect(await library.checkStandsForTests(key) == false)
    }

    @Test func anotherProgramWritingTheLibraryEndsTheCheck() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, dataset, key) = try await checkedLibrary(fixture)
        let other = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try other.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed elsewhere".utf8)), .text(dataset.id.uuidString)])
        #expect(await library.checkStandsForTests(key) == false)
        await #expect(throws: (any Error).self) { try await library.rawNetwork(datasetID: dataset.id) }
    }

    @Test func anotherProgramWritingOnlyRecordsAlsoEndsTheCheck() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, _, key) = try await checkedLibrary(fixture)
        let other = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try other.insert("Generated record", id: UUID(), kind: "generatedStampProbe")
        #expect(await library.checkStandsForTests(key) == false)
    }

    @Test func aRolledBackTransactionEndsTheCheck() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, _, key) = try await checkedLibrary(fixture)
        try await library.executeForTests("BEGIN IMMEDIATE")
        try await library.insertForTests("Generated record", id: UUID(), kind: "generatedStampProbe")
        try await library.executeForTests("ROLLBACK")
        #expect(await library.checkStandsForTests(key) == false)
    }

    @Test func statementsNamingTheBytesOrOtherTablesAreToldFromRecordWrites() {
        #expect(Database.mayChangeNetworkBytes("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)") == false)
        #expect(Database.mayChangeNetworkBytes("  delete from entities where id=? and kind='recallRailLine'") == false)
        #expect(Database.mayChangeNetworkBytes("INSERT INTO track_points(id,source_id,time,payload) VALUES(?,?,?,?)") == false)
        #expect(Database.mayChangeNetworkBytes("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)"))
        #expect(Database.mayChangeNetworkBytes("DELETE FROM cache.network_bytes WHERE source_id=?"))
        #expect(Database.mayChangeNetworkBytes("DELETE FROM entities WHERE id IN (SELECT source_id FROM evidence_raw)"))
        #expect(Database.mayChangeNetworkBytes("ROLLBACK"))
        #expect(Database.mayChangeNetworkBytes("ATTACH DATABASE 'x' AS cache"))
        #expect(Database.mayChangeNetworkBytes("VACUUM"))
        #expect(Database.mayChangeNetworkBytes("UPDATE meta SET value=? WHERE key=?"))
    }
}
