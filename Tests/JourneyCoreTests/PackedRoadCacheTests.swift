import Foundation
import Testing
import CSQLite
@testable import JourneyCore

/// Fetched road areas kept packed in the road cache read exactly as the raw ones do, and a cache that
/// was never packed reads as before. Synthetic areas only.
struct PackedRoadCacheTests {
    static func xml(nodes: Int, offset: Int = 0) -> String {
        let points = (0..<nodes).map { "<node id='\($0 + 1 + offset)' lat='\(Double($0) * 0.0001)' lon='0.001'/>" }.joined()
        let refs = (0..<nodes).map { "<nd ref='\($0 + 1 + offset)'/>" }.joined()
        return "<osm>\(points)<way id='\(10_000_000 + offset)'>\(refs)<tag k='highway' v='residential'/></way></osm>"
    }

    /// An area 동선 계산 fetched by a version that kept fetches raw: fetched now, which keeps it packed,
    /// then put back raw by hand, so a cache from before reads and packs as it did.
    static func fetched(_ library: LibrarySession, _ f: ArchiveFixture, nodes: Int, offset: Int) async throws -> (NetworkDataset, Data) {
        let (set, bytes) = try await fetchedNow(library, f, nodes: nodes, offset: offset)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        if db.hasPackedRoads, let digest = try db.scalar("SELECT sha256 FROM cache.network_packed WHERE source_id=?", [.text(set.id.uuidString)]) {
            try db.execute("INSERT INTO cache.network_bytes(source_id,sha256,bytes) VALUES(?,?,?)", [.text(set.id.uuidString), .text(digest), .data(bytes)])
            try db.execute("DELETE FROM cache.network_packed WHERE source_id=?", [.text(set.id.uuidString)])
            if try db.scalar("SELECT count(*) FROM cache.network_packed") == "0" { try db.execute("DROP TABLE cache.network_packed") }
        }
        return (set, bytes)
    }

    /// An area 동선 계산 fetches now.
    static func fetchedNow(_ library: LibrarySession, _ f: ArchiveFixture, nodes: Int, offset: Int) async throws -> (NetworkDataset, Data) {
        let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · \(offset),0,0.01,0.01.osm")
        let bytes = Data(xml(nodes: nodes, offset: offset).utf8)
        try bytes.write(to: file)
        let set = try await library.importNetwork(at: file, origin: .openStreetMap)
        try FileManager.default.removeItem(at: file)
        return (set, bytes)
    }

    @Test func aFetchIsKeptPackedWhenThatShrinksItAndReadsTheSame() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Packed")
        let (set, bytes) = try await Self.fetchedNow(library, f, nodes: 2_000, offset: 0)
        let db = try openDatabase(f)
        #expect(db.hasPackedRoads)
        #expect(try db.scalar("SELECT count(*) FROM cache.network_packed WHERE source_id=?", [.text(set.id.uuidString)]) == "1")
        #expect(try db.scalar("SELECT count(*) FROM cache.network_bytes WHERE source_id=?", [.text(set.id.uuidString)]) == "0")
        let stored = Int(try #require(try db.scalar("SELECT length(bytes) FROM cache.network_packed WHERE source_id=?", [.text(set.id.uuidString)]))) ?? 0
        #expect(stored < bytes.count / 3)
        #expect(try db.networkBytes(sourceID: set.id) == bytes)
        #expect(try await library.rawNetwork(datasetID: set.id) == bytes)
    }

    /// Packs one cached area by hand, as the explicit action does for each.
    static func packByHand(_ db: Database, _ id: UUID) throws {
        try db.execute(Database.packedRoadTableSchema)
        let raw = try #require(try db.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(id.uuidString)]).first)
        let digest = try #require(try db.scalar("SELECT sha256 FROM cache.network_bytes WHERE source_id=?", [.text(id.uuidString)]))
        let packed = try #require(RoadAreaPacking.pack(raw))
        try db.execute("INSERT INTO cache.network_packed(source_id,sha256,codec,raw_size,bytes) VALUES(?,?,?,?,?)",
            [.text(id.uuidString), .text(digest), .text(String(RoadAreaPacking.lzfse)), .text(String(raw.count)), .data(packed)])
        try db.execute("DELETE FROM cache.network_bytes WHERE source_id=?", [.text(id.uuidString)])
    }

    private func openDatabase(_ f: ArchiveFixture) throws -> Database {
        try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
    }

    @Test func packingGivesBackTheSameBytesAndRefusesWhatItCannotShrink() throws {
        let raw = Data(Self.xml(nodes: 3_000).utf8)
        let packed = try #require(RoadAreaPacking.pack(raw))
        #expect(packed.count < raw.count / 3)
        #expect(RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: raw.count, packed) == raw)
        // A wrong length, an unknown codec or damaged bytes give nothing, never other bytes of that length.
        #expect(RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: raw.count - 1, packed) == nil)
        #expect(RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: raw.count + 1, packed) == nil)
        #expect(RoadAreaPacking.unpack(codec: 2, rawSize: raw.count, packed) == nil)
        #expect(RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: -1, packed) == nil)
        #expect(RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: Int.max, packed) == nil)
        // Bytes with no pattern in them do not shrink: they stay raw.
        var generator = SystemRandomNumberGenerator()
        let noise = Data((0..<65_536).map { _ in UInt8.random(in: 0...255, using: &generator) })
        #expect(RoadAreaPacking.pack(noise) == nil)
        #expect(RoadAreaPacking.pack(Data()) == nil && RoadAreaPacking.pack(Data([7])) == nil)
    }

    @Test func packedAreasReadByteEqualThroughEveryReader() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Packed")
        let areas = [try await Self.fetched(library, f, nodes: 2_000, offset: 0),
                     try await Self.fetched(library, f, nodes: 1_500, offset: 100_000),
                     try await Self.fetched(library, f, nodes: 30, offset: 200_000)]
        let db = try openDatabase(f)
        // A cache never packed has no packed table and reads as before.
        #expect(!db.hasPackedRoads)
        for (set, bytes) in areas { #expect(try db.networkBytes(sourceID: set.id) == bytes) }
        try Self.packByHand(db, areas[0].0.id)
        try Self.packByHand(db, areas[1].0.id)
        #expect(db.hasPackedRoads)
        #expect(try db.rows("SELECT bytes FROM cache.network_bytes").count == 1)

        let reopened = try LibrarySession.open(at: f.library)
        let fresh = try openDatabase(f)
        let ids = areas.map(\.0.id)
        #expect(fresh.cachedNetworkIDs() == Set(ids.map(\.uuidString)))
        #expect(fresh.networkBytes(sourceIDs: ids) == areas.map(\.1))
        let reader = fresh.networkBytesReader
        for (set, bytes) in areas {
            #expect(try fresh.networkBytes(sourceID: set.id) == bytes)
            #expect(reader(set.id) == bytes)
            #expect(try fresh.networkByteCount(sourceID: set.id) == Int64(bytes.count))
            #expect(FileDigest.sha256(try #require(try fresh.networkBytes(sourceID: set.id))) == set.contentDigest)
            #expect(try await reopened.rawNetwork(datasetID: set.id) == bytes)
        }
        #expect(Set(try await reopened.networkDatasets().map(\.id)) == Set(ids))
        let summaries = try await reopened.retainedNetworkSummaries()
        for (set, bytes) in areas { #expect(summaries.first { $0.id == set.id }?.bytes == Int64(bytes.count)) }
        // The packed area's road network is built from its unpacked bytes.
        #expect(try await reopened.network(datasetID: areas[0].0.id).nodes.count == 2_000)

        // Removing a packed area removes its packed bytes.
        try await reopened.deleteAutomaticNetwork(datasetID: areas[0].0.id)
        #expect(try fresh.rows("SELECT bytes FROM cache.network_packed WHERE source_id=?", [.text(areas[0].0.id.uuidString)]).isEmpty)
        #expect(Set(try await reopened.networkDatasets().map(\.id)) == Set(ids.dropFirst()))
    }

    @Test func aPackedAreaThatDoesNotUnpackIsNotThere() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Damaged")
        let (long, _) = try await Self.fetched(library, f, nodes: 2_000, offset: 0)
        let (damaged, _) = try await Self.fetched(library, f, nodes: 2_000, offset: 100_000)
        let (unknown, _) = try await Self.fetched(library, f, nodes: 2_000, offset: 200_000)
        let db = try openDatabase(f)
        for id in [long.id, damaged.id, unknown.id] { try Self.packByHand(db, id) }
        try db.execute("UPDATE cache.network_packed SET raw_size=raw_size+1 WHERE source_id=?", [.text(long.id.uuidString)])
        try db.execute("UPDATE cache.network_packed SET bytes=substr(bytes,1,length(bytes)/2) WHERE source_id=?", [.text(damaged.id.uuidString)])
        try db.execute("UPDATE cache.network_packed SET codec=9 WHERE source_id=?", [.text(unknown.id.uuidString)])

        let reopened = try LibrarySession.open(at: f.library)
        let fresh = try openDatabase(f)
        let reader = fresh.networkBytesReader
        for set in [long, damaged, unknown] {
            #expect(try fresh.networkBytes(sourceID: set.id) == nil)
            #expect(reader(set.id) == nil)
            await #expect(throws: LibraryError.self) { try await reopened.rawNetwork(datasetID: set.id) }
        }
        #expect(fresh.networkBytes(sourceIDs: [long.id, damaged.id, unknown.id]) == [nil, nil, nil])
    }

    @Test func whatAnOlderVersionSeesOfAPackedCache() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Older")
        let (packed, _) = try await Self.fetched(library, f, nodes: 2_000, offset: 0)
        let (raw, rawBytes) = try await Self.fetched(library, f, nodes: 30, offset: 100_000)
        let db = try openDatabase(f)
        try Self.packByHand(db, packed.id)
        let cache = f.library.appendingPathComponent(Database.roadCacheName)
        // The cache stays a usable road cache to the check every version makes before attaching it:
        // its mark and its plain table are there.
        #expect(Database.roadCacheIsUnusable(at: cache) == false)
        #expect(try db.scalar("PRAGMA cache.application_id") == String(Database.roadCacheApplicationID))
        // The plain table, the only one an older version reads, no longer holds the packed area, nor does
        // the library: to that version it is an area the road cache lost, fetched again on the next 동선 계산.
        #expect(try db.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(packed.id.uuidString)]).isEmpty)
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(packed.id.uuidString)]).isEmpty)
        #expect(try db.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(raw.id.uuidString)]).first == rawBytes)
        // The library's own format does not change.
        #expect(try db.scalar("PRAGMA main.user_version") == String(Database.currentFormat))
    }

    @Test func anAreaTheOwnersRecordsPointToComesBackFromThePackedFormRaw() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Back")
        await library.setKeepsAutomaticCopies(true)
        let (placed, placeBytes) = try await Self.fetched(library, f, nodes: 2_000, offset: 0)
        let db = try openDatabase(f)
        try Self.packByHand(db, placed.id)
        // Photo location evidence whose map place names the packed area.
        let evidence = UUID()
        let raw = Data("{\"mapPlace\":{\"datasetID\":\"\(placed.id.uuidString)\",\"name\":\"Museum\"}}".utf8)
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(evidence.uuidString), .text("evidenceSource"), .data(Data("{}".utf8))])
        try db.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(evidence.uuidString), .text(FileDigest.sha256(raw)), .data(raw)])

        let reopened = try LibrarySession.open(at: f.library)
        await reopened.setKeepsAutomaticCopies(true)
        #expect(await reopened.takeDailySnapshotIfDue() != nil)
        #expect(try await reopened.compactStorageIfNeeded().returnedRoadAreas == 1)
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(placed.id.uuidString)]).first == placeBytes)
        #expect(try db.rows("SELECT bytes FROM cache.network_packed WHERE source_id=?", [.text(placed.id.uuidString)]).isEmpty)
        #expect(try await reopened.rawNetwork(datasetID: placed.id) == placeBytes)
    }

    // MARK: The explicit packing

    private static func fileDigests(_ f: ArchiveFixture) throws -> [String: String] {
        var digests: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: f.library.path) where name.hasSuffix(".sqlite") || name.hasSuffix("-journal") {
            digests[name] = try FileDigest.sha256(of: f.library.appendingPathComponent(name))
        }
        return digests
    }

    @Test func packingTheRoadCacheKeepsEveryAreaByteEqualAndCanBeStoppedAndRunAgain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Pack")
        var areas: [(NetworkDataset, Data)] = []
        for index in 0..<(LibrarySession.roadAreasPerPack * 2 + 3) {
            areas.append(try await Self.fetched(library, f, nodes: 200 + index * 10, offset: index * 100_000))
        }
        let db = try openDatabase(f)
        // Bytes no packing shrinks, and bytes that no longer give the digest they were kept under: both stay raw.
        var generator = SystemRandomNumberGenerator()
        let noise = Data((0..<65_536).map { _ in UInt8.random(in: 0...255, using: &generator) })
        let noiseID = UUID().uuidString, damagedID = UUID().uuidString
        try db.execute("INSERT INTO cache.network_bytes(source_id,sha256,bytes) VALUES(?,?,?)", [.text(noiseID), .text(FileDigest.sha256(noise)), .data(noise)])
        try db.execute("INSERT INTO cache.network_bytes(source_id,sha256,bytes) VALUES(?,?,?)",
            [.text(damagedID), .text(String(repeating: "0", count: 64)), .data(Data(Self.xml(nodes: 500, offset: 9_000_000).utf8))])
        let rawBefore = try db.rows("SELECT bytes FROM cache.network_bytes ORDER BY source_id")
        let total = areas.count + 2

        // A dry run counts and writes nothing.
        let files = try Self.fileDigests(f)
        let dry = try await library.packRoadCache(dryRun: true)
        #expect(dry.dryRun && dry.rawAreasBefore == total && dry.packedAreas == 0)
        #expect(dry.rawBytesBefore == rawBefore.reduce(0) { $0 + Int64($1.count) })
        #expect(try Self.fileDigests(f) == files)
        #expect(!db.hasPackedRoads)

        // Stopped after one batch: each area is whole in one form, and every one reads as before.
        let first = try await library.packRoadCache(batchLimit: 1)
        let firstBatch = Self.packedInFirstBatch(areas.map(\.0.id.uuidString) + [noiseID, damagedID])
        #expect(first.packedAreas == firstBatch.packed && first.keptRaw == firstBatch.raw && first.notMatching == firstBatch.notMatching)
        #expect(Int(try db.scalar("SELECT (SELECT count(*) FROM cache.network_bytes) + (SELECT count(*) FROM cache.network_packed)") ?? "") == total)
        #expect(try db.scalar("SELECT count(*) FROM cache.network_bytes WHERE source_id IN (SELECT source_id FROM cache.network_packed)") == "0")
        let midway = try openDatabase(f)
        for (set, bytes) in areas {
            #expect(try midway.networkBytes(sourceID: set.id) == bytes)
            #expect(try await library.rawNetwork(datasetID: set.id) == bytes)
        }

        // Run again to the end: only the two odd rows stay raw, unchanged.
        let second = try await library.packRoadCache()
        #expect(second.packedAreasBefore == first.packedAreas)
        #expect(first.packedAreas + second.packedAreas == areas.count)
        #expect(second.keptRaw == 1 && second.notMatching == 1)
        #expect(second.packedRawBytes + first.packedRawBytes == areas.reduce(0) { $0 + Int64($1.1.count) })
        #expect(second.packedBytes + first.packedBytes < (second.packedRawBytes + first.packedRawBytes) / 3)
        #expect(Set(try db.rows("SELECT CAST(source_id AS BLOB) FROM cache.network_bytes").map { String(decoding: $0, as: UTF8.self) }) == [noiseID, damagedID])
        #expect(try db.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(noiseID)]).first == noise)
        if let room = ArchiveSnapshots.freeBytes(at: f.library), room > ArchiveSnapshots.spareBytes + 1_000_000_000 {
            #expect(second.vacuumed && second.fileBytesAfter < first.fileBytesBefore)
        }
        // Every packed row holds the digest the raw bytes were kept under and unpacks to them.
        let reopened = try LibrarySession.open(at: f.library)
        let fresh = try openDatabase(f)
        #expect(try fresh.scalar("PRAGMA cache.quick_check") == "ok")
        #expect(fresh.networkBytes(sourceIDs: areas.map(\.0.id)) == areas.map(\.1))
        for (set, bytes) in areas {
            #expect(try fresh.scalar("SELECT sha256 FROM cache.network_packed WHERE source_id=?", [.text(set.id.uuidString)]) == set.contentDigest)
            #expect(try await reopened.rawNetwork(datasetID: set.id) == bytes)
        }

        // A third time there is nothing left to pack, and nothing changes.
        let filesAfter = try Self.fileDigests(f)
        let third = try await reopened.packRoadCache()
        #expect(third.packedAreas == 0 && third.keptRaw == 1 && third.notMatching == 1 && !third.vacuumed)
        #expect(try Self.fileDigests(f) == filesAfter)

        // A new fetch is still kept raw.
        let (late, lateBytes) = try await Self.fetched(reopened, f, nodes: 300, offset: 50_000_000)
        #expect(try fresh.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(late.id.uuidString)]).first == lateBytes)
        #expect(try fresh.rows("SELECT bytes FROM cache.network_packed WHERE source_id=?", [.text(late.id.uuidString)]).isEmpty)
    }

    /// What the first batch of `roadAreasPerPack` holds, in the order packing takes the areas.
    private static func packedInFirstBatch(_ ids: [String]) -> (packed: Int, raw: Int, notMatching: Int) {
        let noise = ids[ids.count - 2], damaged = ids[ids.count - 1]
        let batch = ids.sorted().prefix(LibrarySession.roadAreasPerPack)
        return (batch.filter { $0 != noise && $0 != damaged }.count, batch.contains(noise) ? 1 : 0, batch.contains(damaged) ? 1 : 0)
    }

    /// The road area rows of a trip file, read as any reader of the file does.
    private static func packagedAreas(_ file: URL) -> [String: Data] {
        var handle: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(handle) }
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, "SELECT source_id, bytes FROM network_bytes", -1, &statement, nil) == SQLITE_OK else { return [:] }
        var rows: [String: Data] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(statement, 0))
            rows[id] = Data(bytes: sqlite3_column_blob(statement, 1), count: Int(sqlite3_column_bytes(statement, 1)))
        }
        return rows
    }

    @Test func withoutARoadCacheThereIsNothingToPackAndNoneIsMade() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "No cache")
        let result = try await library.packRoadCache()
        #expect(result.rawAreasBefore == 0 && result.packedAreas == 0)
        #expect(!FileManager.default.fileExists(atPath: f.library.appendingPathComponent(Database.roadCacheName).path))
    }

    @Test func routesOverAPackedAreaAreTheSameAndTravelRawInATripFile() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (sender, trip) = try await h.trip(f)
        let tripID = trip.trip.id
        let analysis = try await sender.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
        let areaBytes = Data(RoutingPersistenceTests.xml.utf8)
        try areaBytes.write(to: file)
        let dataset = try await sender.importNetwork(at: file, origin: .openStreetMap)
        let db = try openDatabase(f)
        #expect(try db.networkBytes(sourceID: dataset.id) == areaBytes)
        let before = try await sender.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: dataset.id, mode: .walking)
        #expect(before.options.contains { !$0.path.nodeIDs.isEmpty })

        // A second trip over the same photos leans on the same area.
        let other = try await sender.saveTrip(title: "Other", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: trip.trip.photoIDs, evidenceSourceIDs: [])
        let otherAnalysis = try await sender.analyzeTrip(tripID: other.trip.id, includePhotoGPS: true)
        let otherMovement = try #require(otherAnalysis.movements.first { $0.pointIDs.count == 2 })
        _ = try await sender.proposeRoadRoute(tripID: other.trip.id, movementID: otherMovement.id, datasetID: dataset.id, mode: .walking)

        // The fetch kept it packed already; packing the cache leaves it so.
        _ = try await sender.packRoadCache()
        #expect(try db.scalar("SELECT count(*) FROM cache.network_packed WHERE source_id=?", [.text(dataset.id.uuidString)]) == "1")
        #expect(try db.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(dataset.id.uuidString)]).isEmpty)

        // The same route is found again from the packed area, by a library opened afresh.
        try db.execute("DELETE FROM entities WHERE id=?", [.text(before.id.uuidString)])
        let reopened = try LibrarySession.open(at: f.library)
        let after = try await reopened.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: dataset.id, mode: .walking)
        #expect(after.id != before.id)
        #expect(after.options.map(\.path.nodeIDs) == before.options.map(\.path.nodeIDs))
        #expect(after.options.map(\.path.waypointNodeIDs) == before.options.map(\.path.waypointNodeIDs))
        #expect(after.datasetDigest == before.datasetDigest)

        // A trip file made from a packed cache holds the area raw, as before.
        let package = f.root.appendingPathComponent("Trip.\(LibrarySession.tripPackageExtension)")
        _ = try await reopened.exportTrip(tripID, to: package)
        #expect(Self.packagedAreas(package) == [dataset.id.uuidString: areaBytes])

        // The receiver takes the trip in, packs its cache, and then takes in another trip leaning on the same area.
        let receiverURL = f.root.appendingPathComponent("Receiver.journeylibrary")
        let receiver = try LibrarySession.create(at: receiverURL, title: "Receiver")
        try await receiver.importTrip(from: package)
        #expect(try await receiver.packRoadCache().packedAreas == 1)
        let otherPackage = f.root.appendingPathComponent("Other.\(LibrarySession.tripPackageExtension)")
        _ = try await reopened.exportTrip(other.trip.id, to: otherPackage)
        try await receiver.importTrip(from: otherPackage)
        let received = try Database(url: receiverURL.appendingPathComponent("Archive.sqlite"), create: false)
        #expect(try received.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(dataset.id.uuidString)]).isEmpty)
        #expect(try await receiver.rawNetwork(datasetID: dataset.id) == areaBytes)
        let shown = try await receiver.recallPresentation(tripID: other.trip.id).map.map
        #expect(shown.layers.contains { $0.roadMode == .walking })
    }

    @Test func aRunAfterAStoppedCompactionStillGivesTheRoomBack() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Room")
        var areas: [(NetworkDataset, Data)] = []
        for index in 0..<3 { areas.append(try await Self.fetched(library, f, nodes: 3_000, offset: index * 100_000)) }
        // Every area packed before a stop, the raw pages not yet given back.
        let db = try openDatabase(f)
        for (set, _) in areas { try Self.packByHand(db, set.id) }
        // The command's dry run opens the library read-only and counts what is there.
        let dry = try await LibrarySession.openReadingOnly(at: f.library).packRoadCache(dryRun: true)
        #expect(dry.rawAreasBefore == 0 && dry.packedAreasBefore == 3)
        let result = try await library.packRoadCache()
        #expect(result.packedAreas == 0 && result.packedAreasBefore == 3)
        #expect(result.vacuumed && result.fileBytesAfter < result.fileBytesBefore)
        for (set, bytes) in areas { #expect(try await library.rawNetwork(datasetID: set.id) == bytes) }
    }
}
