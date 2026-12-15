import Foundation
import Testing
import CSQLite
@testable import JourneyCore

/// Tidying the database keeps every record the owner made and the newest calculations of each trip,
/// and moves fetched road areas into the road cache beside it. Synthetic records only.
struct LibraryCompactionTests {
    private struct Named: Encodable { let id: UUID; let note: String }
    private struct Guess: Encodable { let id: UUID; let tripID: UUID; let analysisID: UUID; let datasetID: UUID; let movementID: UUID }
    private struct Kinds: Equatable { let rows: [String: Int] }

    private static func xml(nodes: Int, offset: Int = 0) -> String {
        let points = (0..<nodes).map { "<node id='\($0 + 1 + offset)' lat='\(Double($0) * 0.0001)' lon='0.001'/>" }.joined()
        let refs = (0..<nodes).map { "<nd ref='\($0 + 1 + offset)'/>" }.joined()
        return "<osm>\(points)<way id='\(10_000_000 + offset)'>\(refs)<tag k='highway' v='residential'/></way></osm>"
    }
    private static func trip(_ id: UUID, title: String) -> TravelTrip {
        TravelTrip(id: id, title: title, start: Date(timeIntervalSince1970: 1_781_161_600), end: Date(timeIntervalSince1970: 1_781_561_600),
            timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
    }
    private static func analysis(_ id: UUID, revision: UUID, filler: Int = 0) -> TripAnalysis {
        TripAnalysis(id: id, tripRevisionID: revision, inputSignature: "synthetic-\(id.uuidString)", generatedAt: Date(), algorithm: "synthetic",
            visits: [], movements: [], photos: [], warnings: Array(repeating: "synthetic filler", count: filler), observationIDs: nil, providerIntervals: nil)
    }
    private func kinds(_ db: Database) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        try db.forEachRow("SELECT kind, CAST(count(*) AS TEXT) FROM entities GROUP BY kind") { kind, count in
            counts[kind] = Int(String(decoding: count, as: UTF8.self))
        }
        return counts
    }
    private func has(_ id: UUID, _ db: Database) throws -> Bool {
        try !db.rows("SELECT payload FROM entities WHERE id=?", [.text(id.uuidString)]).isEmpty
    }

    @Test func keepsTheNewestTwoAnalysesOfEachTripAndEveryRecordTheOwnerMade() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Compaction")
        await library.setKeepsAutomaticCopies(true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let tripID = UUID(), otherTripID = UUID(), dataset = UUID()
        let r1 = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "First"), createdAt: Date(), supersedesID: nil)
        let r2 = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "Second"), createdAt: Date(), supersedesID: r1.id)
        let other = TripRevision(id: UUID(), trip: Self.trip(otherTripID, title: "Other"), createdAt: Date(), supersedesID: nil)
        let a = (0..<5).map { _ in UUID() }
        try db.insert(r1, id: r1.id, kind: "tripRevision")
        try db.insert(Self.analysis(a[0], revision: r1.id, filler: 4_000), id: a[0], kind: "tripAnalysis")
        try db.insert(Self.analysis(a[1], revision: r1.id), id: a[1], kind: "tripAnalysis")
        try db.insert(other, id: other.id, kind: "tripRevision")
        let b1 = UUID()
        try db.insert(Self.analysis(b1, revision: other.id), id: b1, kind: "tripAnalysis")
        try db.insert(r2, id: r2.id, kind: "tripRevision")
        try db.insert(Self.analysis(a[2], revision: r2.id), id: a[2], kind: "tripAnalysis")
        try db.insert(Self.analysis(a[3], revision: r2.id), id: a[3], kind: "tripAnalysis")
        try db.insert(Self.analysis(a[4], revision: r2.id), id: a[4], kind: "tripAnalysis")
        // Road guesses for the oldest, the third and the newest analysis.
        let p = (0..<3).map { _ in UUID() }
        for (guess, analysis) in zip(p, [a[0], a[2], a[4]]) {
            try db.insert(Guess(id: guess, tripID: tripID, analysisID: analysis, datasetID: dataset, movementID: UUID()), id: guess, kind: "roadProposal")
        }
        // The owner's records: a review of the second analysis, a saved route over the third one's guess,
        // a journal and clock records naming nothing old.
        let review = TripReviewRevision(id: UUID(), analysisID: a[1], candidateID: UUID(), decision: .accepted, title: "Visit",
            mode: .unknown, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(review, id: review.id, kind: "tripReview")
        let route = RoadRouteReview(id: UUID(), proposalID: p[1], pathID: nil, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(route, id: route.id, kind: "roadReview")
        for kind in ["journalRevision", "journalDay", "clockRevision", "knowledgeRevision"] {
            try db.insert(Named(id: UUID(), note: kind), id: UUID(), kind: kind)
        }

        // What the screens read now, the old way, before anything is tidied.
        let before = try await library.tripSnapshot()
        let latestBefore = before.analyses.last { [r1.id, r2.id].contains($0.tripRevisionID) }
        #expect(latestBefore?.id == a[4])
        #expect(try await library.currentTrips() == before.trips)
        #expect(try await library.tripWorkspace(tripID: tripID).analysis == latestBefore)
        let owned = try kinds(db).filter { !["tripAnalysis", "roadProposal"].contains($0.key) }

        #expect(await library.takeDailySnapshotIfDue() != nil)
        let result = try await library.compactStorageIfNeeded()
        #expect(result.skipped == nil)
        #expect(result.removedAnalyses == 1 && result.removedRoadGuesses == 1)
        // Only the oldest analysis, which nothing names, and its guess are gone.
        #expect(try !has(a[0], db) && !has(p[0], db))
        for kept in [a[1], a[2], a[3], a[4], b1, p[1], p[2]] { #expect(try has(kept, db)) }
        #expect(try kinds(db).filter { !["tripAnalysis", "roadProposal"].contains($0.key) } == owned)
        // The copy made first still holds everything.
        let copy = try #require(ArchiveSnapshots.newest(in: library.snapshotsURL))
        let copied = try Database(url: copy, create: false, readOnly: true)
        #expect(try has(a[0], copied) && has(p[0], copied))

        // Reopened, the screens read the same trips and the same analysis.
        let reopened = try LibrarySession.open(at: f.library)
        await reopened.setKeepsAutomaticCopies(true)
        #expect(try await reopened.currentTrips() == before.trips)
        #expect(try await reopened.tripWorkspace(tripID: tripID).analysis == latestBefore)
        #expect(try await reopened.tripWorkspace(tripID: otherTripID).analysis?.id == b1)
        #expect(try await reopened.tripSnapshot().revisions.count == 3)
        // Nothing more to do the second time.
        #expect(try await reopened.compactStorageIfNeeded().skipped == .nothingToDo)
    }

    @Test func theNewestTripRecordsAreFoundThroughTheIndexAndMatchTheFullRead() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Index")
        await library.setKeepsAutomaticCopies(true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let tripID = UUID()
        let r1 = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "One"), createdAt: Date(), supersedesID: nil)
        let r2 = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "Two"), createdAt: Date(), supersedesID: r1.id)
        try db.insert(r1, id: r1.id, kind: "tripRevision")
        try db.insert(r2, id: r2.id, kind: "tripRevision")
        let analysis = UUID()
        try db.insert(Self.analysis(analysis, revision: r1.id), id: analysis, kind: "tripAnalysis")
        // A newer row that names the trip but cannot be read: the one before it stands in, as in the full read.
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)",
            [.text(UUID().uuidString), .text("tripRevision"), .data(Data("{\"trip\":{\"id\":\"\(tripID.uuidString)\"}}".utf8))])
        let full = try await library.tripSnapshot().trips
        #expect(full.map(\.id) == [r2.id])
        #expect(try await library.currentTrips() == full)
        #expect(try await library.currentTrip(id: tripID) == r2)
        #expect(try await library.tripWorkspace(tripID: tripID).analysis?.id == analysis)
        #expect(try await library.tripWorkspace(tripID: tripID, analysisID: analysis).revision == r1)

        // A library made before the indexes gets them in the first tidying, after the copy.
        try db.execute("DROP INDEX entities_trip_revision_trip")
        try db.execute("DROP INDEX entities_trip_analysis_revision")
        #expect(!db.hasHistoryIndexes)
        #expect(try await library.currentTrips() == full)
        #expect(await library.takeDailySnapshotIfDue() != nil)
        _ = try await library.compactStorageIfNeeded()
        #expect(db.hasHistoryIndexes)
        let plans = [
            "SELECT payload FROM entities\(db.indexedBy("entities_trip_analysis_revision")) WHERE kind='tripAnalysis' AND \(Database.revisionOfAnalysis) IN (SELECT value FROM json_each('[]'))",
            "SELECT max(rowid) FROM entities\(db.indexedBy("entities_trip_revision_trip")) WHERE kind='tripRevision' AND \(Database.tripOfRevision) IS NOT NULL GROUP BY \(Database.tripOfRevision)"
        ].map { queryPlan($0, in: f.library.appendingPathComponent("Archive.sqlite")) }
        #expect(plans[0].contains("entities_trip_analysis_revision"))
        #expect(plans[1].contains("entities_trip_revision_trip"))
    }

    /// The details SQLite gives for how it would run a query.
    private func queryPlan(_ sql: String, in url: URL) -> String {
        var handle: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, "EXPLAIN QUERY PLAN " + sql, -1, &statement, nil) == SQLITE_OK else { return "" }
        var details: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { details.append(sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? "") }
        return details.joined(separator: "\n")
    }

    @Test func fetchedRoadAreasMoveToTheRoadCacheAndStillRead() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Roads")
        await library.setKeepsAutomaticCopies(true)
        let old = f.root.appendingPathComponent("Old.osm"), mine = f.root.appendingPathComponent("Mine.osm")
        let fresh = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
        let oldBytes = Data(Self.xml(nodes: 6_000).utf8), mineBytes = Data(Self.xml(nodes: 20, offset: 100_000).utf8)
        let freshBytes = Data(Self.xml(nodes: 30, offset: 200_000).utf8)
        try oldBytes.write(to: old); try mineBytes.write(to: mine); try freshBytes.write(to: fresh)
        let oldSet = try await library.importNetwork(at: old, origin: .openStreetMap)
        let mineSet = try await library.importNetwork(at: mine, origin: .openStreetMap)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        // An area fetched by an earlier version: named as automatic, its bytes inside the library.
        try db.execute("UPDATE entities SET payload=CAST(json_set(CAST(payload AS TEXT),'$.title',?) AS BLOB) WHERE id=?",
            [.text("\(LibrarySession.autoStreetsTitle) · earlier"), .text(oldSet.id.uuidString)])
        #expect(!FileManager.default.fileExists(atPath: f.library.appendingPathComponent(Database.roadCacheName).path))

        // A new fetch goes straight to the road cache.
        let freshSet = try await library.importNetwork(at: fresh, origin: .openStreetMap)
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(freshSet.id.uuidString)]).isEmpty)
        #expect(try await library.rawNetwork(datasetID: freshSet.id) == freshBytes)
        #expect(try await library.retainedNetworkSummaries().first { $0.id == freshSet.id }?.bytes == Int64(freshBytes.count))

        #expect(await library.takeDailySnapshotIfDue() != nil)
        let result = try await library.compactStorageIfNeeded()
        #expect(result.movedRoadAreas == 1 && result.movedRoadBytes == Int64(oldBytes.count))
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(oldSet.id.uuidString)]).isEmpty)
        // The owner's own file stays in the library.
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(mineSet.id.uuidString)]).first == mineBytes)
        if let room = ArchiveSnapshots.freeBytes(at: f.library), room > ArchiveSnapshots.spareBytes + 1_000_000_000 {
            #expect(result.vacuumed && result.bytesAfter < result.bytesBefore)
        }

        let reopened = try LibrarySession.open(at: f.library)
        await reopened.setKeepsAutomaticCopies(true)
        #expect(try await reopened.rawNetwork(datasetID: oldSet.id) == oldBytes)
        #expect(try await reopened.rawNetwork(datasetID: mineSet.id) == mineBytes)
        #expect(try await reopened.networkDatasets().count == 3)
        // A backup carries the road cache along.
        let backup = f.root.appendingPathComponent("Backup.journeylibrary")
        try await reopened.backup(to: backup)
        #expect(FileManager.default.fileExists(atPath: backup.appendingPathComponent(Database.roadCacheName).path))
        #expect(try await LibrarySession.open(at: backup).rawNetwork(datasetID: oldSet.id) == oldBytes)
        // Removing an area removes its cached bytes.
        try await reopened.deleteAutomaticNetwork(datasetID: freshSet.id)
        #expect(try await reopened.networkDatasets().count == 2)

        // Without the road cache the fetched areas are simply not there; the next 동선 계산 fetches them again.
        try FileManager.default.removeItem(at: f.library.appendingPathComponent(Database.roadCacheName))
        let withoutCache = try LibrarySession.open(at: f.library)
        await withoutCache.setKeepsAutomaticCopies(true)
        #expect(try await withoutCache.networkDatasets().map(\.id) == [mineSet.id])
    }

    @Test func analysesNewerThanTheOneInUseThatCannotBeReadDoNotPushItOut() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Unreadable")
        await library.setKeepsAutomaticCopies(true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let tripID = UUID()
        let revision = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "Trip"), createdAt: Date(), supersedesID: nil)
        try db.insert(revision, id: revision.id, kind: "tripRevision")
        let readable = [UUID(), UUID()]
        for id in readable { try db.insert(Self.analysis(id, revision: revision.id), id: id, kind: "tripAnalysis") }
        // Two newer rows for the same revision that this version cannot read.
        let unreadable = [UUID(), UUID()]
        for id in unreadable {
            try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)",
                [.text(id.uuidString), .text("tripAnalysis"), .data(Data("{\"tripRevisionID\":\"\(revision.id.uuidString)\"}".utf8))])
        }
        #expect(try await library.tripWorkspace(tripID: tripID).analysis?.id == readable[1])

        #expect(await library.takeDailySnapshotIfDue() != nil)
        _ = try await library.compactStorageIfNeeded()
        for id in readable + unreadable { #expect(try has(id, db)) }
        #expect(try await library.tripWorkspace(tripID: tripID).analysis?.id == readable[1])
    }

    @Test func aRoadCacheThatCanNeverBeUsedIsSetAsideAndMadeAgain() async throws {
        // Not a database, an empty file, and one left half made (its mark set, no table yet).
        let halfMade: (URL) throws -> Void = { url in
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            #expect(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
            #expect(sqlite3_exec(handle, "PRAGMA application_id=\(Database.roadCacheApplicationID)", nil, nil, nil) == SQLITE_OK)
        }
        let makers: [(URL) throws -> Void] = [
            { try Data("not a road cache".utf8).write(to: $0) }, { try Data().write(to: $0) }, halfMade
        ]
        for make in makers {
            let f = try ArchiveFixture(); defer { f.clean() }
            let library = try LibrarySession.create(at: f.library, title: "Damaged cache")
            let cache = f.library.appendingPathComponent(Database.roadCacheName)
            try make(cache)
            let left = try Data(contentsOf: cache)
            let reopened = try LibrarySession.open(at: f.library)
            let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
            let bytes = Data(Self.xml(nodes: 40).utf8)
            try bytes.write(to: file)
            let set = try await reopened.importNetwork(at: file, origin: .openStreetMap)
            // The fetch went to a fresh cache; what was there is kept, byte for byte, under another name.
            let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
            #expect(db.hasRoadCache && Database.roadCacheIsUnusable(at: cache) == false)
            #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(set.id.uuidString)]).isEmpty)
            let aside = try FileManager.default.contentsOfDirectory(atPath: f.library.path).filter { $0.hasPrefix("RoadCache-unusable-") }
            #expect(aside.count == 1)
            if let name = aside.first { #expect(try Data(contentsOf: f.library.appendingPathComponent(name)) == left) }
            #expect(try await LibrarySession.open(at: f.library).rawNetwork(datasetID: set.id) == bytes)
            _ = library
        }
    }

    @Test func aUsableRoadCacheIsNeverSetAside() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try LibrarySession.create(at: f.library, title: "Cache")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        #expect(db.prepareRoadCache())
        let cache = f.library.appendingPathComponent(Database.roadCacheName)
        #expect(Database.roadCacheIsUnusable(at: cache) == false)
        // A good cache is never set aside.
        let again = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        #expect(again.hasRoadCache && again.prepareRoadCache())
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.library.path).filter { $0.hasPrefix("RoadCache-unusable-") }.isEmpty)
    }

    @Test func withoutACopyNothingIsChanged() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "No copy")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let tripID = UUID()
        let revision = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "Trip"), createdAt: Date(), supersedesID: nil)
        try db.insert(revision, id: revision.id, kind: "tripRevision")
        let analyses = (0..<4).map { _ in UUID() }
        for id in analyses { try db.insert(Self.analysis(id, revision: revision.id), id: id, kind: "tripAnalysis") }
        // A file where the copies folder should be: no copy can be made.
        try Data("not a folder".utf8).write(to: library.snapshotsURL)
        let result = try await library.compactStorageIfNeeded()
        #expect(result.skipped == .noCopy)
        for id in analyses { #expect(try has(id, db)) }
    }

    /// Without a fresh copy, and with too few free pages to give back, the library is not looked through
    /// for what could be tidied: a record that cannot be read, which that look would stop at, is never
    /// reached, and nothing changes, as before.
    @Test func withoutACopyTheLibraryIsNotLookedThrough() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "No copy, no look")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let revision = TripRevision(id: UUID(), trip: Self.trip(UUID(), title: "Trip"), createdAt: Date(), supersedesID: nil)
        try db.insert(revision, id: revision.id, kind: "tripRevision")
        let analyses = (0..<4).map { _ in UUID() }
        for id in analyses { try db.insert(Self.analysis(id, revision: revision.id), id: id, kind: "tripAnalysis") }
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(UUID().uuidString), .text("networkDataset"), .data(Data("{not json".utf8))])
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let result = try await library.compactStorageIfNeeded()
        #expect(result.skipped == .noCopy && result.removedAnalyses == 0 && !result.vacuumed)
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        // Behind a fresh copy it looks, and stops at the record it cannot read.
        await library.setKeepsAutomaticCopies(true)
        #expect(await library.takeDailySnapshotIfDue() != nil)
        await #expect(throws: (any Error).self) { try await library.compactStorageIfNeeded() }
    }

    @Test func compactionMakesNoCopyOfItsOwnAndWaitsForAFreshDailyOne() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Fresh copy")
        await library.setKeepsAutomaticCopies(true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let revision = TripRevision(id: UUID(), trip: Self.trip(UUID(), title: "Trip"), createdAt: Date(), supersedesID: nil)
        try db.insert(revision, id: revision.id, kind: "tripRevision")
        let analyses = (0..<4).map { _ in UUID() }
        for id in analyses { try db.insert(Self.analysis(id, revision: revision.id), id: id, kind: "tripAnalysis") }
        let start = Date()
        // No copy yet: nothing is changed and no copy is made.
        #expect(try await library.compactStorageIfNeeded(now: start).skipped == .noCopy)
        #expect(ArchiveSnapshots.copies(in: library.snapshotsURL).isEmpty)
        // The day's copy, now an hour old, no longer covers this pass.
        #expect(await library.takeDailySnapshotIfDue(now: start) != nil)
        #expect(try await library.compactStorageIfNeeded(now: start.addingTimeInterval(3_600)).skipped == .noCopy)
        for id in analyses { #expect(try has(id, db)) }
        // Behind a copy made a few minutes ago it runs, and still adds none.
        let result = try await library.compactStorageIfNeeded(now: start.addingTimeInterval(600))
        #expect(result.skipped == nil && result.removedAnalyses == 2)
        #expect(ArchiveSnapshots.copies(in: library.snapshotsURL).count == 1)
    }

    /// An area fetched by an earlier version: named as automatic, its bytes inside the library.
    private static func earlierArea(_ library: LibrarySession, _ db: Database, at file: URL, nodes: Int, offset: Int) async throws -> (NetworkDataset, Data) {
        let bytes = Data(xml(nodes: nodes, offset: offset).utf8)
        try bytes.write(to: file)
        let set = try await library.importNetwork(at: file, origin: .openStreetMap)
        try db.execute("UPDATE entities SET payload=CAST(json_set(CAST(payload AS TEXT),'$.title',?) AS BLOB) WHERE id=?",
            [.text("\(LibrarySession.autoStreetsTitle) · earlier \(offset)"), .text(set.id.uuidString)])
        return (set, bytes)
    }

    @Test func areasTheOwnersRecordsPointToStayInTheLibraryOrComeBackToIt() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Kept areas")
        await library.setKeepsAutomaticCopies(true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let (reviewed, reviewedBytes) = try await Self.earlierArea(library, db, at: f.root.appendingPathComponent("A.osm"), nodes: 20, offset: 0)
        let (pinned, _) = try await Self.earlierArea(library, db, at: f.root.appendingPathComponent("B.osm"), nodes: 20, offset: 100_000)
        let (free, _) = try await Self.earlierArea(library, db, at: f.root.appendingPathComponent("C.osm"), nodes: 20, offset: 200_000)
        // Two areas fetched now, straight into the road cache; a photo's map place will name one of them.
        let fetched = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
        let placeBytes = Data(Self.xml(nodes: 30, offset: 300_000).utf8)
        try placeBytes.write(to: fetched)
        let placed = try await library.importNetwork(at: fetched, origin: .openStreetMap)
        try Data(Self.xml(nodes: 30, offset: 400_000).utf8).write(to: fetched)
        let unnamed = try await library.importNetwork(at: fetched, origin: .openStreetMap)
        func inLibrary(_ set: NetworkDataset) throws -> Bool {
            try !db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(set.id.uuidString)]).isEmpty
        }
        #expect(try !inLibrary(placed) && !inLibrary(unnamed))

        // A reviewed road route on one area, a pinned route naming another, and photo location evidence
        // whose map place names the third, as the records do.
        let proposal = UUID()
        try db.insert(Guess(id: proposal, tripID: UUID(), analysisID: UUID(), datasetID: reviewed.id, movementID: UUID()), id: proposal, kind: "roadProposal")
        let review = RoadRouteReview(id: UUID(), proposalID: proposal, pathID: nil, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(review, id: review.id, kind: "roadReview")
        try db.insert(Named(id: pinned.id, note: "pinned route"), id: UUID(), kind: "recallPinnedRoute")
        let evidence = UUID()
        let raw = Data("{\"mapPlace\":{\"datasetID\":\"\(placed.id.uuidString)\",\"name\":\"Museum\"}}".utf8)
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(evidence.uuidString), .text("evidenceSource"), .data(Data("{}".utf8))])
        try db.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(evidence.uuidString), .text(FileDigest.sha256(raw)), .data(raw)])
        #expect(try await library.ownerKeptRoadAreas(among: Set([reviewed, pinned, free, placed, unnamed].map(\.id.uuidString)))
            == Set([reviewed, pinned, placed].map(\.id.uuidString)))

        #expect(await library.takeDailySnapshotIfDue() != nil)
        let result = try await library.compactStorageIfNeeded()
        #expect(result.movedRoadAreas == 1 && result.returnedRoadAreas == 1)
        #expect(try inLibrary(reviewed) && inLibrary(pinned) && inLibrary(placed))
        #expect(try !inLibrary(free) && !inLibrary(unnamed))
        let attached = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        #expect(try attached.rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(placed.id.uuidString)]).isEmpty)
        #expect(try await library.rawNetwork(datasetID: placed.id) == placeBytes)

        // Without the road cache, the areas the owner's records point to are all still there.
        try FileManager.default.removeItem(at: f.library.appendingPathComponent(Database.roadCacheName))
        let withoutCache = try LibrarySession.open(at: f.library)
        #expect(Set(try await withoutCache.networkDatasets().map(\.id)) == [reviewed.id, pinned.id, placed.id])
        #expect(try await withoutCache.rawNetwork(datasetID: reviewed.id) == reviewedBytes)
    }

    @Test func aPhotoMapPlaceWhoseAreaIsNoLongerKeptDoesNotKeepTheTripFromOpening() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Missing area")
        let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
        let xml = "<osm><node id='1' lat='0.001' lon='0.001'><tag k='name' v='Museum'/><tag k='tourism' v='museum'/></node>"
            + "<node id='2' lat='0.002' lon='0.001'/><way id='9'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/></way></osm>"
        try Data(xml.utf8).write(to: file)
        let set = try await library.importNetwork(at: file, origin: .openStreetMap)
        let node = try #require(try await library.network(datasetID: set.id).nodes[1])
        let place = try #require(PhotoMapPlaceReference.make(node: node, dataset: set))
        try await library.verifyPhotoMapPlaceReferences([place])

        try FileManager.default.removeItem(at: f.library.appendingPathComponent(Database.roadCacheName))
        let reopened = try LibrarySession.open(at: f.library)
        // A new link to the place needs the map data; reading what was saved does not.
        await #expect(throws: LibraryError.self) { try await reopened.verifyPhotoMapPlaceReferences([place]) }
        try await reopened.verifyPhotoMapPlaceReferences([place], bytesMayBeMissing: true)
        // A place that no longer matches the area's record is still refused.
        let changed = try #require(PhotoMapPlaceReference.make(node: node, dataset: NetworkDataset(id: set.id, title: set.title,
            contentDigest: String(repeating: "0", count: 64), importedAt: set.importedAt, origin: set.origin, attribution: set.attribution,
            licenseURL: set.licenseURL, nodeCount: set.nodeCount, wayCount: set.wayCount, warnings: set.warnings)))
        await #expect(throws: LibraryError.self) { try await reopened.verifyPhotoMapPlaceReferences([changed], bytesMayBeMissing: true) }
    }

    private func userVersion(_ f: ArchiveFixture) -> String? {
        var handle: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(handle) }
        guard sqlite3_open_v2(f.library.appendingPathComponent("Archive.sqlite").path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_text(statement, 0).map { String(cString: $0) }
    }
    private func setUserVersion(_ version: Int, _ f: ArchiveFixture) {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        #expect(sqlite3_open_v2(f.library.appendingPathComponent("Archive.sqlite").path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        #expect(sqlite3_exec(handle, "PRAGMA user_version=\(version)", nil, nil, nil) == SQLITE_OK)
    }

    @Test func theLibraryBecomesVersion3WhenItHoldsWhatOlderVersionsCannotRead() async throws {
        // Road area bytes moved into the road cache.
        do {
            let f = try ArchiveFixture(); defer { f.clean() }
            let library = try LibrarySession.create(at: f.library, title: "Format")
            await library.setKeepsAutomaticCopies(true)
            let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
            _ = try await Self.earlierArea(library, db, at: f.root.appendingPathComponent("A.osm"), nodes: 20, offset: 0)
            #expect(userVersion(f) == "2")
            #expect(await library.takeDailySnapshotIfDue() != nil)
            #expect(try await library.compactStorageIfNeeded().movedRoadAreas == 1)
            #expect(userVersion(f) == "3")
            // The copy made before still says 2: it holds the bytes itself.
            let copy = try #require(ArchiveSnapshots.copies(in: library.snapshotsURL).last?.url)
            #expect(try Database(url: copy, create: false, readOnly: true).scalar("PRAGMA user_version") == "2")
            // A library this version wrote before it said so is raised on opening.
            setUserVersion(2, f)
            _ = try LibrarySession.open(at: f.library)
            #expect(userVersion(f) == "3")
            // Opened read-only it is accepted and left as it is.
            setUserVersion(2, f)
            _ = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
            #expect(userVersion(f) == "2")
            setUserVersion(4, f)
            #expect(throws: LibraryError.self) { try LibrarySession.open(at: f.library) }
        }
        // A fetch that goes straight to the road cache.
        do {
            let f = try ArchiveFixture(); defer { f.clean() }
            let library = try LibrarySession.create(at: f.library, title: "Format")
            await library.setKeepsAutomaticCopies(true)
            let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
            try Data(Self.xml(nodes: 30).utf8).write(to: file)
            _ = try await library.importNetwork(at: file, origin: .openStreetMap)
            #expect(userVersion(f) == "3")
        }
        // A deleted trip.
        do {
            let f = try ArchiveFixture(); defer { f.clean() }
            let library = try LibrarySession.create(at: f.library, title: "Format")
            await library.setKeepsAutomaticCopies(true)
            let trip = try await library.saveTrip(title: "여행", start: Date(timeIntervalSince1970: 1_781_161_600),
                end: Date(timeIntervalSince1970: 1_781_248_000), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
            _ = try await library.saveTrip(title: "남길 여행", start: Date(timeIntervalSince1970: 1_781_161_600),
                end: Date(timeIntervalSince1970: 1_781_248_000), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
            #expect(userVersion(f) == "2")
            try await library.deleteTrip(tripID: trip.trip.id)
            #expect(userVersion(f) == "3")
            setUserVersion(2, f)
            let reopened = try LibrarySession.open(at: f.library)
            await reopened.setKeepsAutomaticCopies(true)
            #expect(userVersion(f) == "3")
            #expect(try await reopened.currentTrips().map(\.trip.title) == ["남길 여행"])
        }
    }

    @Test func aVersion2LibraryOpensBesideADamagedRoadCache() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        do {
            let library = try LibrarySession.create(at: f.library, title: "Damaged cache")
            let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
            try Data(Self.xml(nodes: 30).utf8).write(to: file)
            _ = try await library.importNetwork(at: file, origin: .openStreetMap)
        }
        // Page 1 stays whole, so the cache still attaches; the root pages of the table and its index are zeroed.
        let cache = f.library.appendingPathComponent(Database.roadCacheName)
        var handle: OpaquePointer?, statement: OpaquePointer?
        #expect(sqlite3_open_v2(cache.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        #expect(sqlite3_prepare_v2(handle, "SELECT rootpage, (SELECT page_size FROM pragma_page_size) FROM sqlite_schema WHERE tbl_name='network_bytes'",
            -1, &statement, nil) == SQLITE_OK)
        var roots: [(page: Int, size: Int)] = []
        while sqlite3_step(statement) == SQLITE_ROW { roots.append((Int(sqlite3_column_int64(statement, 0)), Int(sqlite3_column_int64(statement, 1)))) }
        sqlite3_finalize(statement); sqlite3_close(handle)
        #expect(!roots.isEmpty && roots.allSatisfy { $0.page > 1 && $0.size > 0 })
        let writer = try FileHandle(forWritingTo: cache)
        for root in roots {
            try writer.seek(toOffset: UInt64((root.page - 1) * root.size))
            try writer.write(contentsOf: Data(count: root.size))
        }
        try writer.close()
        setUserVersion(2, f)
        _ = try LibrarySession.open(at: f.library)
        #expect(userVersion(f) == "2")
    }

    @Test func roadAreasMoveOnlyWhenTheLibraryCanBeCompactedAfterwards() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Room")
        await library.setKeepsAutomaticCopies(true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let (set, bytes) = try await Self.earlierArea(library, db, at: f.root.appendingPathComponent("A.osm"), nodes: 6_000, offset: 0)
        #expect(await library.takeDailySnapshotIfDue() != nil)
        // Room for the cache to take the area, not for VACUUM afterwards: nothing moves.
        ArchiveSnapshots.setRoomForTests(ArchiveSnapshots.spareBytes + Int64(bytes.count) + 10_000, under: f.root)
        let refused = try await library.compactStorageIfNeeded()
        #expect(refused.movedRoadAreas == 0 && !refused.vacuumed)
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(set.id.uuidString)]).first == bytes)
        // With room for both, the area moves and the library gets smaller.
        ArchiveSnapshots.setRoomForTests(ArchiveSnapshots.spareBytes + Int64(bytes.count) * 4, under: f.root)
        let moved = try await library.compactStorageIfNeeded()
        #expect(moved.movedRoadAreas == 1 && moved.vacuumed && moved.bytesAfter < moved.bytesBefore)
    }

    @Test func vacuumNeedsRoomForTheLiveDataNotTheWholeFile() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Free pages")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let filler = UUID()
        try db.insert(Named(id: filler, note: String(repeating: "x", count: 4_000_000)), id: filler, kind: "knowledgeBlob")
        try db.execute("DELETE FROM entities WHERE id=?", [.text(filler.uuidString)])
        // Less room than twice the file, more than twice what it holds.
        ArchiveSnapshots.setRoomForTests(ArchiveSnapshots.spareBytes + 2_000_000, under: f.root)
        let result = try await library.compactStorageIfNeeded()
        #expect(result.vacuumed && result.bytesBefore > 4_000_000 && result.bytesAfter < 1_000_000)
    }

    /// The library looked through side by side, in slices of rows on connections of their own, finds what
    /// one statement after another finds: the same kept areas, the same calculations to remove.
    @Test func recordsLookedThroughSideBySideFindWhatTheyFindInTurn() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Side by side")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        var generator = SystemRandomNumberGenerator()
        func id() -> String { UUID().uuidString }
        let areas = (0..<60).map { _ in id() }
        let tripIDs = (0..<3).map { _ in UUID() }
        var analyses: [String] = []
        func put(_ id: String, _ kind: String, _ payload: String) throws {
            try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(id), .text(kind), .data(Data(payload.utf8))])
        }
        try db.execute("BEGIN IMMEDIATE")
        for trip in tripIDs {
            let revision = TripRevision(id: UUID(), trip: Self.trip(trip, title: "Synthetic"), createdAt: Date(), supersedesID: nil)
            try db.insert(revision, id: revision.id, kind: "tripRevision")
            for _ in 0..<6 {
                let analysis = UUID()
                try db.insert(Self.analysis(analysis, revision: revision.id), id: analysis, kind: "tripAnalysis")
                analyses.append(analysis.uuidString)
            }
        }
        // Road guesses for every analysis, some unreadable, some reviewed, mixed with records of the owner.
        var proposals: [String] = []
        for index in 0..<6_000 {
            let proposal = id()
            proposals.append(proposal)
            if index % 97 == 0 { try put(proposal, "roadProposal", "generated unreadable guess \(index)"); continue }
            let other = areas[Int.random(in: 20..<40, using: &generator)]
            try put(proposal, "roadProposal", """
                {"id":"\(proposal)","analysisID":"\(analyses[index % analyses.count])","datasetID":"\(areas[20 + index % 20])","otherAreas":[{"id":"\(other)"}],"filler":"\(String(repeating: "r", count: index % 300))"}
                """)
            if index % 3 == 0 {
                try put(id(), "clockRevision", "{\"photoID\":\"\(id())\",\"note\":\"\(String(repeating: "c", count: index % 500))\"}")
            }
        }
        for index in stride(from: 5, to: 6_000, by: 211) { try put(id(), "roadReview", "{\"proposalID\":\"\(proposals[index])\"}") }
        try put(id(), "roadReview", "{\"proposalID\":\"\(id())\"}")
        try put(id(), "roadReview", "generated unreadable review")
        // The owner's records naming areas, analyses and guesses; kept evidence naming areas.
        for index in 0..<40 {
            try put(id(), "journalRevision", "{\"route\":\"\(areas[10 + index % 10])\",\"analysis\":\"\(analyses[(index % 3) * 6])\"}")
        }
        try put(id(), "recallPin", "{\"guess\":\"\(proposals[1_234])\"}")
        for index in 0..<12 {
            let source = id()
            try put(source, "evidenceSource", "{\"id\":\"\(source)\"}")
            let bytes = Data((0..<(index + 1) * 50).map { "\"\(areas[($0 + index) % 10])\" lat \($0) " }.joined().utf8)
            try db.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(source), .text(FileDigest.sha256(bytes)), .data(bytes)])
        }
        let pointed = analyses[1]
        try db.execute("INSERT INTO track_points(id,source_id,time,payload) VALUES(?,?,?,?)", [.text(id()), .text(pointed), .real(1), .data(Data("{}".utf8))])
        // Gaps in the rowids.
        try db.execute("DELETE FROM entities WHERE rowid % 13 = 0 AND kind IN ('roadProposal','clockRevision')")
        try db.execute("COMMIT")

        let candidates = Set(areas.dropLast(5))
        let keptInTurn = try await library.ownerKeptRoadAreas(among: candidates, width: 1)
        let keptSideBySide = try await library.ownerKeptRoadAreas(among: candidates, width: 6)
        #expect(!keptInTurn.isEmpty && keptInTurn.count < candidates.count)
        #expect(keptSideBySide == keptInTurn)
        // What the statements before `+kind` find.
        var before = Set<String>()
        for sql in ["""
            SELECT json_extract(CAST(payload AS TEXT),'$.datasetID'), x'' FROM entities WHERE kind='roadProposal'
              AND json_valid(CAST(payload AS TEXT)) AND id IN (SELECT json_extract(CAST(payload AS TEXT),'$.proposalID') FROM entities
                         WHERE kind='roadReview' AND json_valid(CAST(payload AS TEXT)))
            """, """
            SELECT json_extract(area.value,'$.id'), x'' FROM entities, json_each(CAST(entities.payload AS TEXT),'$.otherAreas') AS area
            WHERE entities.kind='roadProposal' AND json_valid(CAST(entities.payload AS TEXT))
              AND entities.id IN (SELECT json_extract(CAST(payload AS TEXT),'$.proposalID') FROM entities
                                  WHERE kind='roadReview' AND json_valid(CAST(payload AS TEXT)))
            """, """
            SELECT id, payload FROM entities
            WHERE kind NOT IN ('networkDataset','roadProposal','roadReview','recallRailLine','osmAreaRequest','tripAnalysis')
            """, "SELECT source_id, bytes FROM evidence_raw WHERE source_id IN (SELECT id FROM entities WHERE kind='evidenceSource')"].enumerated() {
            try db.forEachRow(sql.element) { first, payload in
                if sql.offset < 2 { if candidates.contains(first) { before.insert(first) } }
                else { LibrarySession.forEachQuotedUUID(in: payload) { if candidates.contains($0) { before.insert($0) } } }
            }
        }
        #expect(keptInTurn == before)

        let removedInTurn = try await library.supersededCalculations(width: 1)
        let removedSideBySide = try await library.supersededCalculations(width: 6)
        #expect(!removedInTurn.analyses.isEmpty && !removedInTurn.proposals.isEmpty && !removedInTurn.analyses.contains(pointed))
        #expect(removedSideBySide.analyses == removedInTurn.analyses && removedSideBySide.proposals == removedInTurn.proposals)

        // The slices were read side by side, in more than one part; in turn and inside a transaction that
        // wrote, each read is one part, and the row written there is seen.
        let reads: [Database.SlicedRead] = [
            .init(sql: { "SELECT id, payload FROM entities WHERE kind='roadProposal'\($0)" },
                  rowids: "SELECT rowid, 1 FROM entities WHERE kind='roadProposal' ORDER BY rowid"),
            .init(sql: { _ in "SELECT source_id, x'' FROM track_points" }),
        ]
        func count(_ width: Int) throws -> [[Int]] {
            try db.foldSideBySide(reads, width: width, start: 0) { total, _, _, _ in total += 1 }
        }
        let sliced = try count(6)
        #expect(sliced[0].count == 6 && sliced[1] == [1])
        let plain = try count(1)
        #expect(plain.map { $0.count } == [1, 1] && sliced[0].reduce(0, +) == plain[0][0])
        try db.execute("BEGIN IMMEDIATE")
        try put(id(), "roadProposal", "{}")
        let written = try count(6)
        try db.execute("ROLLBACK")
        #expect(written.map { $0.count } == [1, 1] && written[0][0] == plain[0][0] + 1)
    }

    @Test func findsEveryQuotedIdentifierInARecord() {
        let a = UUID(), b = UUID()
        let payload = Data("{\"a\":\"\(a.uuidString)\",\"list\":[\"\(b.uuidString)\"],\"text\":\"not-an-id\"}".utf8)
        var found: [String] = []
        LibrarySession.forEachQuotedUUID(in: payload) { found.append($0) }
        #expect(found == [a.uuidString, b.uuidString])
    }
}
