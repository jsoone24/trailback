import Foundation
import Testing
@testable import JourneyCore

struct NetworkReadIsolationTests {
    @Test func networkReadsDoNotDecodeUnrelatedRouteHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.root.appendingPathComponent("Generated-network.osm")
        let bytes = Data(RoutingPersistenceTests.xml.utf8)
        try bytes.write(to: file)
        let library = try LibrarySession.create(at: fixture.library, title: "Generated network isolation")
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        // Route-history corruption must remain visible when reading routes, but
        // must not make an intact network depend on decoding every old proposal.
        try db.insert("Invalid generated route history", id: UUID(), kind: "roadProposal")
        #expect(try await library.rawNetwork(datasetID: dataset.id) == bytes)
        #expect(try await library.network(datasetID: dataset.id).nodes.count > 0)
        await #expect(throws: (any Error).self) { try await library.routingSnapshot() }
    }

    @Test func severalNetworksBytesAreReadSideBySideAsInTurn() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try LibrarySession.create(at: fixture.library, title: "Generated network bytes side by side")
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let ids = (0..<5).map { _ in UUID() }
        for (index, id) in ids.enumerated() where index != 2 {
            try db.insert("Generated network \(index)", id: id, kind: "generatedBytesProbe")
            try db.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)",
                [.text(id.uuidString), .text("digest-\(index)"), .data(Data(repeating: UInt8(index), count: 1_000 * (index + 1)))])
        }
        let inTurn = try ids.map { try db.networkBytes(sourceID: $0) }
        #expect(inTurn[2] == nil && inTurn[4]?.count == 5_000)
        #expect(db.networkBytes(sourceIDs: ids) == inTurn)
        #expect(db.networkBytes(sourceIDs: [ids[3]]) == [inTurn[3]])
        #expect(db.networkBytes(sourceIDs: []).isEmpty)
    }

    @Test func duplicateNetworkImportVerifiesRetainedBytes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.root.appendingPathComponent("Generated-network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let library = try LibrarySession.create(at: fixture.library, title: "Generated retained network")
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt".utf8)), .text(dataset.id.uuidString)])
        await #expect(throws: (any Error).self) { try await library.importNetwork(at: file, origin: .synthetic) }
        await #expect(throws: (any Error).self) { try await library.rawNetwork(datasetID: dataset.id) }
    }
}

struct RowDecodingSideBySideTests {
    @Test func eachRowDecodedSideBySideAnswersAsDecodedInTurn() throws {
        let encoder = JSONEncoder()
        var rows = try (0..<5_000).map { try encoder.encode(GeoCoordinate(latitude: Double($0) / 100, longitude: -Double($0) / 50)) }
        for index in [0, 1_237, 2_500, 4_999] { rows[index] = Data("Generated unreadable row \(index)".utf8) }
        let inTurn = rows.map { try? JSONDecoder().decode(GeoCoordinate.self, from: $0) }
        #expect(Database.decodingParts(rows).count > 1)
        #expect(Database.decodeEachRow(rows, as: GeoCoordinate.self, width: 6) == inTurn)
        #expect(Database.decodeEachRow(rows, as: GeoCoordinate.self, width: 1) == inTurn)
        #expect(Database.decodeEachRow([], as: GeoCoordinate.self).isEmpty)
    }
}

struct PhotoContextLocalTimeTests {
    @Test func weekdayAndTimeAnswersAsThePOSIXFormatter() throws {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "EEE HH:mm"
        let zones = ["Asia/Seoul", "Europe/Madrid", "America/Los_Angeles", "Asia/Kolkata", "Asia/Kathmandu", "Pacific/Chatham",
                     "Australia/Lord_Howe", "Asia/Dubai", "UTC", "America/St_Johns"].compactMap(TimeZone.init(identifier:))
        #expect(zones.count == 10)
        // Every hour across two years, around each DST change, at odd seconds, and before 1970.
        var times = stride(from: 1_514_764_800.0, to: 1_577_836_800.0, by: 3_600 * 7 + 59.5).map(Date.init(timeIntervalSince1970:))
        times += [-1.5, -86_400.25, -1_000_000_000.75, 0, 59.999, 1_521_939_599, 1_521_939_600, 1_540_688_399.5, 1_540_688_400]
            .map(Date.init(timeIntervalSince1970:))
        for zone in zones {
            formatter.timeZone = zone
            for time in times { #expect(PhotoContext.weekdayAndTime(time, in: zone) == formatter.string(from: time)) }
        }
    }
}
