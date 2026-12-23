import Foundation
import Testing
@testable import JourneyCore

extension LibrarySession {
    func stampForTests() throws -> Database.CacheStamp { try database.cacheStamp() }
    func executeForTests(_ sql: String, _ values: [Database.Value] = []) throws { try database.execute(sql, values) }
    func insertForTests<T: Encodable>(_ record: T, id: UUID, kind: String) throws { try database.insert(record, id: id, kind: kind) }
    func routingReads(_ slot: PartialKeyPath<RoutingMemo>) -> Int { routingMemo.reads[slot] ?? 0 }
    func areasParsedAhead() -> Int { roadGraphs.parsed }
    func proposalLedgerStampForTests() -> Database.CacheStamp? { database.proposalLedger?.stamp }
    func bytesNotedVerified(_ dataset: NetworkDataset) -> Bool { routingMemo.verifiedBytes[RetainedRoadNetworkKey(dataset)] != nil }
    func matchesTakenAhead() -> Int { routeFirstMatchesTakenAhead }
    /// How many areas the hop-by-hop matching keeps for its next hop.
    /// How many graphs and indexes the areas parsed ahead still hold, once every parse started is done.
    func roadSlotsParsedAhead() -> Int { roadGraphs.waitUntilIdle(); return roadGraphs.slotCount }
    func hopRoadAreasHeld() -> Int { (networkCache == nil ? 0 : 1) + (networkSnapCache == nil ? 0 : 1) + joinedRoadCache.count }
    func waitForQueuedMatchesAhead() { routeFirstWaitsForQueuedAhead = true }
    func movementsSelectedAhead() -> Int { routeFirstMovementsSelectedAhead }
    func replayPiecesAhead() -> Int { routeFirstReplayPiecesAhead }
    func tripReviewRowsForTests() throws -> [TripReviewRevision] { try database.entities("tripReview", as: TripReviewRevision.self) }
    func proposalPayloadsForTests(movements: Set<String>, ids: Set<String>) throws -> (ledger: [Data], query: [Data]) {
        (try database.roadProposalPayloads(movements: movements, ids: ids), try database.roadProposalPayloadsByQuery(movements: movements, ids: ids))
    }
}

/// The parallel and kept work of the routing steps gives what the plain, one-at-a-time order gives.
struct ParallelWorkTests {
    /// Network digests checked ahead side by side mark the files whose bytes match, and leave a file
    /// whose bytes changed or are gone for its own check, without failing the rest.
    @Test func networkDigestsCheckedAheadMarkOnlyTheFilesThatMatch() async throws {
        let scene = try await RoadSideCorrectionTests.scene(RoadSideCorrectionTests.wrongSide); defer { scene.fixture.clean() }
        var datasets: [NetworkDataset] = []
        for (index, gap) in [0.0003, 0.0004, 0.0005, 0.0006].enumerated() {
            let url = scene.fixture.root.appendingPathComponent("Area\(index).osm")
            try Data(RoadSideCorrectionTests.roads(gap: gap).utf8).write(to: url)
            datasets.append(try await scene.library.importNetwork(at: url, origin: .synthetic))
        }
        try await scene.library.executeForTests("UPDATE evidence_raw SET bytes=x'00' WHERE source_id=?", [.text(datasets[1].id.uuidString)])
        try await scene.library.executeForTests("DELETE FROM evidence_raw WHERE source_id=?", [.text(datasets[2].id.uuidString)])
        try await scene.library.checkNetworkBytesAhead(datasets, always: true)
        var marked: [Bool] = []
        // The memo itself: under test the self-check reads every file again whatever it holds.
        for dataset in datasets { marked.append(await scene.library.bytesNotedVerified(dataset)) }
        #expect(marked == [true, false, false, true], "\(marked)")
    }

    struct Failure: Error, Equatable { let index: Int }

    @Test func rowsAddedToASortedListAreMergedInItsOrder() {
        var list = [(1, "a"), (3, "a"), (3, "c"), (7, "b")]
        let added = [(0, "z"), (3, "b"), (9, "a")]
        let order: ((Int, String), (Int, String)) -> Bool = { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        let all = list + added
        let merged = Database.merged(&list, added, by: order)
        #expect(merged.map { "\($0.0)\($0.1)" } == all.sorted(by: order).map { "\($0.0)\($0.1)" })
        #expect(list.isEmpty)
    }

    @Test func aWriteIsToldApartByTheListItChanges() {
        let list = Database.writtenList
        #expect(list("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text("a"), .text("clockRevision"), .data(Data())]) == "entities clockRevision")
        #expect(list("DELETE FROM entities WHERE kind=? AND id=?", [.text("tripAnalysis"), .text("a")]) == "entities tripAnalysis")
        #expect(list("DELETE FROM entities WHERE id=? AND kind=?", [.text("a"), .text("photoScene")]) == "entities photoScene")
        #expect(list("UPDATE entities SET payload=? WHERE id=? AND kind=?", [.data(Data()), .text("a"), .text("tripReview")]) == "entities tripReview")
        #expect(list("DELETE FROM entities WHERE kind='roadProposal'", []) == "entities roadProposal")
        #expect(list("DELETE FROM entities WHERE +kind=? AND id IN (SELECT value FROM json_each(?))", [.text("photoScene"), .text("[]")]) == "entities photoScene")
        #expect(list("INSERT INTO photos(id,source_id,path,payload) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", []) == "photos")
        #expect(list("INSERT INTO track_points(id,source_id,time,payload) VALUES(?,?,?,?)", []) == "track_points")
        // Rows that cannot be told apart change every list.
        #expect(list("DELETE FROM entities WHERE id=?", [.text("a")]) == nil)
        #expect(list("DELETE FROM entities WHERE kind=? OR kind=?", [.text("a"), .text("b")]) == nil)
        #expect(list("ROLLBACK", []) == nil)
        #expect(list("CREATE INDEX i ON entities(kind)", []) == nil)
    }

    @Test func aSelfCheckTakesAChangeFromOutsideForNoFault() async {
        // What was read changed after the parallel run and before the first run in turn: both runs in
        // turn agree with each other, and the parallel run made again agrees with them.
        var plainRuns = 0, parallelRuns = 0
        RoutingTuning.expectAgreement(1, parallel: { parallelRuns += 1; return 2 }, plain: { plainRuns += 1; return 2 }, "differ")
        #expect(parallelRuns == 1 && plainRuns == 2)
        // The same answer in turn: nothing is run again.
        plainRuns = 0; parallelRuns = 0
        RoutingTuning.expectAgreement(2, parallel: { parallelRuns += 1; return 2 }, plain: { plainRuns += 1; return 2 }, "differ")
        #expect(parallelRuns == 0 && plainRuns == 1)
        // Still changing while it is checked (the runs in turn disagree), a run that cannot be compared
        // (a drive gone) or one that throws: no fault.
        var value = 0
        RoutingTuning.expectAgreement(-1, parallel: { 100 }, plain: { value += 1; return value }, "differ")
        RoutingTuning.expectAgreement(1, parallel: { nil }, plain: { 2 }, "differ")
        RoutingTuning.expectAgreement(1, parallel: { 2 }, plain: { throw CancellationError() }, "differ")
        // A cancelled task compares nothing.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var runs = 0
            RoutingTuning.expectAgreement(1, parallel: { runs += 1; return 3 }, plain: { runs += 1; return 2 }, "differ")
            return runs
        }
        #expect(await task.value == 0)
    }

    @Test func resultsComeBackInTheOrderOfTheItems() throws {
        let items = Array(0..<200)
        for width in [1, 2, 3, 8, 32] {
            let results = try ParallelWork.orderedMap(items, width: width) { item -> Int in
                // Later items finish first.
                usleep(useconds_t((200 - item) % 7 * 50))
                return item * item
            }
            #expect(results == items.map { $0 * $0 })
        }
        #expect(try ParallelWork.orderedMap([Int](), width: 4) { $0 }.isEmpty)
    }

    @Test func theFirstFailingItemInOrderIsThrownWhicheverFailsFirst() {
        for width in [1, 2, 4, 8] {
            #expect(throws: Failure(index: 3)) {
                _ = try ParallelWork.orderedMap(Array(0..<40), width: width) { item -> Int in
                    if item == 3 { usleep(20_000); throw Failure(index: 3) }
                    if item == 9 || item == 20 { throw Failure(index: item) }
                    return item
                }
            }
        }
    }

    @Test func aSetFlagStopsTheWorkWithCancellation() {
        let flag = CancelFlag()
        let started = Counter()
        #expect(throws: CancellationError.self) {
            _ = try ParallelWork.orderedMap(Array(0..<1_000), width: 4, cancel: flag) { item -> Int in
                started.add()
                if item == 10 { flag.set() }
                usleep(500)
                return item
            }
        }
        #expect(started.value < 1_000)
    }

    @Test func cancellingTheCallingTaskStopsTheWork() async {
        let started = Counter()
        // Items past the first 20 wait here, so the work cannot finish before the cancel however slow
        // this machine is; the cancel opens the gate and each waiting item passes it on.
        let gate = DispatchSemaphore(value: 0)
        let task = Task {
            try ParallelWork.orderedMap(Array(0..<10_000), width: 4) { item -> Int in
                started.add()
                if item >= 20 { gate.wait(); gate.signal() }
                return item
            }
        }
        while started.value < 20 { try? await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel()
        gate.signal()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(started.value < 10_000)
    }

    @Test func aCancellationThrownByAnItemWinsOverAnEarlierFailure() {
        #expect(throws: CancellationError.self) {
            _ = try ParallelWork.orderedMap(Array(0..<20), width: 4) { item -> Int in
                if item == 5 { usleep(10_000); throw Failure(index: 5) }
                if item == 2 { throw CancellationError() }
                return item
            }
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var count = 0
        func add() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }
}

struct RoutingMemoTests {
    struct Payload: Codable { let movementID: UUID; let tripID: UUID }
    struct OddPayload: Codable { let movementID: Int }
    struct Unnamed: Codable { let tripID: UUID }

    @Test func everyKeptReadIsCheckedUnderTest() {
        #if DEBUG
        #expect(RoutingTuning.verifies)
        #endif
    }

    @Test func rowsDecodedInPartsAreTheRowsInOrder() throws {
        struct Row: Codable, Equatable { let n: Int }
        let rows = (0..<5_000).map { try! JSONEncoder().encode(Row(n: $0)) }
        let f = try ArchiveFixture(); defer { f.clean() }
        let database = try Database(url: f.root.appendingPathComponent("parts.sqlite"), create: true)
        #expect(try database.decodeAll(rows, as: Row.self) == (0..<5_000).map(Row.init))
        // The first unreadable row in order is the one reported, wherever its part is.
        var broken = rows; broken[4_000] = Data("x".utf8); broken[1_234] = Data("{}".utf8)
        do { _ = try database.decodeAll(broken, as: Row.self); Issue.record("decoded unreadable rows") }
        catch let error as DecodingError {
            guard case .keyNotFound = error else { Issue.record("not the first unreadable row: \(error)"); return }
        }
        let readable = database.decodeReadable(broken, as: Row.self, kind: "test")
        #expect(readable == (0..<5_000).filter { $0 != 1_234 && $0 != 4_000 }.map(Row.init))
        #expect(database.unreadableRows["test"] == 2)
    }

    /// A few large rows (a trip's analysis) are shared out by size, in order, and decode as one pass does.
    @Test func fewLargeRowsAreDecodedInPartsInOrder() throws {
        struct Row: Codable, Equatable { let n: Int; let pad: String }
        let rows = (0..<12).map { try! JSONEncoder().encode(Row(n: $0, pad: String(repeating: "a", count: ($0 % 3 + 1) << 20))) }
        let parts = Database.decodingParts(rows)
        if RoutingTuning.workers > 1 { #expect(parts.count > 1) }
        #expect(parts.flatMap { Array($0) } == Array(0..<12))
        #expect(Database.decodingParts(rows.prefix(3).map { $0 }, perPartBytes: 1 << 30) == [0..<3])
        #expect(Database.decodingParts([Data]()).isEmpty)
        let f = try ArchiveFixture(); defer { f.clean() }
        let database = try Database(url: f.root.appendingPathComponent("large.sqlite"), create: true)
        let serial = try rows.map { try JSONDecoder().decode(Row.self, from: $0) }
        #expect(try database.decodeAll(rows, as: Row.self) == serial)
        var broken = rows; broken[7] = Data("{}".utf8)
        #expect(database.decodeReadable(broken, as: Row.self, kind: "large") == serial.filter { $0.n != 7 })
        #expect(database.unreadableRows["large"] == 1)
    }

    @Test func rowsReadSideBySideComeInTheOrderOfOneRead() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let database = try Database(url: f.root.appendingPathComponent("order.sqlite"), create: true)
        let sources = [UUID(), UUID()]
        try database.execute("BEGIN IMMEDIATE")
        do {
            for source in sources {
                try database.execute("INSERT INTO sources(id,path,payload) VALUES(?,?,?)", [.text(source.uuidString), .text(source.uuidString), .data(Data("{}".utf8))])
                try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(source.uuidString), .text("evidenceSource"), .data(Data("{}".utf8))])
            }
            // Paths and times out of rowid order, with ties between rows.
            for index in 0..<9_000 {
                let source = sources[index / 4_500], tie = (index * 7_919) % 4_500
                try database.execute("INSERT INTO photos(id,source_id,path,payload) VALUES(?,?,?,?)",
                    [.text(UUID().uuidString), .text(source.uuidString), .text("p\(tie)"), .data(Data("\(index)".utf8))])
                try database.execute("INSERT INTO track_points(id,source_id,time,payload) VALUES(?,?,?,?)",
                    [.text(UUID().uuidString), .text(source.uuidString), .real(Double(tie)), .data(Data("\(index)".utf8))])
            }
        }
        try database.execute("COMMIT")
        #expect(try database.orderedPayloadsSideBySide(table: "photos", order: "path, rowid") == database.rows("SELECT payload FROM photos ORDER BY path"))
        #expect(try database.orderedPayloadsSideBySide(table: "track_points", order: "time, id") == database.rows("SELECT payload FROM track_points ORDER BY time,id"))
    }

    @Test func trackPointsAddedAfterTheTrackWasReadAreReadInTheTablesOrder() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let database = try Database(url: f.root.appendingPathComponent("track.sqlite"), create: true)
        let source = UUID()
        try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(source.uuidString), .text("evidenceSource"), .data(Data("{}".utf8))])
        func add(_ times: [Double]) throws {
            for time in times {
                let point = TrackObservation(sourceID: source, segmentID: "s", timestamp: Date(timeIntervalSince1970: time),
                                             coordinate: try GeoCoordinate(latitude: 10, longitude: 20), accuracyMeters: nil, origin: .recordedTrack, sourcePath: "t")
                try database.execute(Database.addsTrackPoint, [.text(point.id.uuidString), .text(source.uuidString), .real(time), .data(try JSONEncoder().encode(point))])
            }
        }
        try add([5, 1, 9, 3])
        _ = try database.trackPoints()
        // Earlier, later and tied times, inside a transaction as an import adds them.
        try database.execute("BEGIN IMMEDIATE")
        try add([0, 4, 9, 9, 12, 3])
        let inside = try database.trackPoints()
        try database.execute("COMMIT")
        let fresh = try database.rows("SELECT payload FROM track_points ORDER BY time, id").map { try JSONDecoder().decode(TrackObservation.self, from: $0) }
        #expect(inside == fresh && fresh.count == 10)
        #expect(try database.trackPoints() == fresh)
    }

    @Test func theStampHoldsForReadsAndAppendedProposalsAndMovesForEveryOtherChange() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, _, _) = try await RecallRouteStagePreviewTests().setup(f)
        let first = try await library.stampForTests()
        _ = try await library.tripWorkspace(tripID: workspace.revision.trip.id)
        _ = try await library.routingSnapshot()
        #expect(try await library.stampForTests() == first)
        // A road proposal or an answered area is only ever added, and no kept read reads it.
        try await library.insertForTests(Payload(movementID: UUID(), tripID: UUID()), id: UUID(), kind: "roadProposal")
        try await library.insertForTests(Payload(movementID: UUID(), tripID: UUID()), id: UUID(), kind: "osmAreaRequest")
        #expect(try await library.stampForTests() == first)
        // Any other row, an update, a delete.
        let other = UUID()
        try await library.insertForTests(Payload(movementID: UUID(), tripID: UUID()), id: other, kind: "tripTravelFacts")
        let afterInsert = try await library.stampForTests()
        #expect(afterInsert != first)
        try await library.executeForTests("UPDATE entities SET payload=payload WHERE id=?", [.text(other.uuidString)])
        let afterUpdate = try await library.stampForTests()
        #expect(afterUpdate != afterInsert)
        try await library.executeForTests("DELETE FROM entities WHERE id=?", [.text(other.uuidString)])
        let afterDelete = try await library.stampForTests()
        #expect(afterDelete != afterUpdate)
        // A transaction that writes nothing changes nothing, however it takes its lock.
        let quiet = try await library.stampForTests()
        try await library.executeForTests("BEGIN IMMEDIATE")
        try await library.executeForTests("COMMIT")
        try await library.executeForTests("BEGIN DEFERRED")
        try await library.executeForTests("COMMIT")
        #expect(try await library.stampForTests() == quiet)
        // A transaction that is undone: what was read inside it no longer holds.
        try await library.executeForTests("BEGIN IMMEDIATE")
        let inside = try await library.stampForTests()
        try await library.executeForTests("ROLLBACK")
        #expect(try await library.stampForTests() != inside)
        // Another connection's commit.
        let before = try await library.stampForTests()
        let second = try LibrarySession.open(at: f.library)
        try await second.insertForTests(Payload(movementID: UUID(), tripID: UUID()), id: UUID(), kind: "roadProposal")
        #expect(try await library.stampForTests() != before)
    }

    @Test func aPhotosSceneLeavesTheTripsRoadsAndTheProposalLedgerAsTheyWere() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, movement, _, _) = try await RecallRouteStagePreviewTests().setup(f)
        let tripID = workspace.revision.trip.id, analysisID = workspace.analysis?.id
        let moves: Set<String> = [movement.id.uuidString]
        let opened = try await library.routingSnapshot(tripID: tripID, analysisID: analysisID)
        _ = try await library.proposalPayloadsForTests(movements: moves, ids: [])
        let reads = await library.routingReads(\RoutingMemo.tripRouting)
        let ledger = try #require(await library.proposalLedgerStampForTests())
        // The local model reads a photo's scene: the library changed, the roads did not.
        let stamp = try await library.stampForTests()
        try await library.recordPhotoScene(photoID: UUID(), setting: "vehicle", model: "test")
        #expect(try await library.stampForTests() != stamp)
        let again = try await library.routingSnapshot(tripID: tripID, analysisID: analysisID)
        #expect(again.proposals == opened.proposals && again.reviews == opened.reviews && again.datasets == opened.datasets)
        #expect(await library.routingReads(\RoutingMemo.tripRouting) == reads)
        let answer = try await library.proposalPayloadsForTests(movements: moves, ids: [])
        #expect(answer.ledger == answer.query)
        #expect(await library.proposalLedgerStampForTests() == ledger)
        // A review of a road is read afresh.
        try await library.insertForTests(Payload(movementID: movement.id, tripID: tripID), id: UUID(), kind: "roadReview")
        _ = try? await library.routingSnapshot(tripID: tripID, analysisID: analysisID)
        #expect(await library.routingReads(\RoutingMemo.tripRouting) == reads + 1)
        _ = try await library.proposalPayloadsForTests(movements: moves, ids: [])
        #expect(await library.proposalLedgerStampForTests() != ledger)
    }

    @Test func aRoadSavedInTheRowOfAReplacedSceneIsInTheTripsKeptRoads() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, movement, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let tripID = workspace.revision.trip.id, analysisID = workspace.analysis?.id
        // The newest row is a photo's scene; the trip's roads are kept; the scene is replaced by none.
        let photo = UUID()
        try await library.recordPhotoScene(photoID: photo, setting: "vehicle", model: "test")
        let opened = try await library.routingSnapshot(tripID: tripID, analysisID: analysisID)
        try await library.executeForTests("DELETE FROM entities WHERE kind='photoScene' AND id=?", [.text(photo.uuidString)])
        // A road saved now may take the row number the scene had.
        let road = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: network.id,
            mode: .walking, maximumSnapDistance: 200)
        let again = try await library.routingSnapshot(tripID: tripID, analysisID: analysisID)
        #expect(again.proposals.map(\.id) == opened.proposals.map(\.id) + [road.id])
    }

    @Test func aKeptWorkspaceIsReadAgainOnlyOnceTheLibraryChanged() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, _, _) = try await RecallRouteStagePreviewTests().setup(f)
        let tripID = workspace.revision.trip.id, trip = workspace.revision.trip
        let first = try await library.tripWorkspace(tripID: tripID)
        let reads = await library.routingReads(\RoutingMemo.workspace)
        #expect(try await library.tripWorkspace(tripID: tripID) == first)
        // Adding road proposals (every slice does) keeps it.
        try await library.insertForTests(Payload(movementID: UUID(), tripID: tripID), id: UUID(), kind: "roadProposal")
        #expect(try await library.tripWorkspace(tripID: tripID) == first)
        #expect(await library.routingReads(\RoutingMemo.workspace) == reads)

        // The owner renames the trip: read again.
        _ = try await library.saveTrip(id: tripID, title: "새 이름", start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs)
        #expect(try await library.tripWorkspace(tripID: tripID).revision.trip.title == "새 이름")
        #expect(await library.routingReads(\RoutingMemo.workspace) == reads + 1)

        // Another session renames it: read again.
        let other = try LibrarySession.open(at: f.library)
        _ = try await other.saveTrip(id: tripID, title: "다른 이름", start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs)
        #expect(try await library.tripWorkspace(tripID: tripID).revision.trip.title == "다른 이름")

        // A rename that is undone leaves the workspace as the library has it.
        try await library.executeForTests("BEGIN IMMEDIATE")
        _ = try await library.saveTrip(id: tripID, title: "되돌릴 이름", start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs)
        #expect(try await library.tripWorkspace(tripID: tripID).revision.trip.title == "되돌릴 이름")
        try await library.executeForTests("ROLLBACK")
        #expect(try await library.tripWorkspace(tripID: tripID).revision.trip.title == "다른 이름")
    }

    @Test func slicesAfterTheFirstReadNeitherTheWorkspaceNorTheProposalsAgain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (tripID, url) = try await ParallelRegionalRoutingTests.makeTrip(f)
        let library = try LibrarySession.open(at: url)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        let datasetID = try #require(plan.datasetOrder.first)
        let tasks = plan.assignments.filter { $0.datasetIDs.contains(datasetID) }.map { $0.task }
        try #require(tasks.count >= 2)
        _ = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: [tasks[0]])
        let reads = await library.routingReads(\RoutingMemo.workspace)
        let opened = try await library.routingSnapshot(tripID: tripID, analysisID: plan.analysisID).proposals.count
        let saved = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: Array(tasks.dropFirst()))
        #expect(await library.routingReads(\RoutingMemo.workspace) == reads)
        // The trip's kept snapshot takes in the rows saved since.
        let after = try await library.routingSnapshot(tripID: tripID, analysisID: plan.analysisID).proposals
        #expect(after.count == opened + saved.filter { proposal in !after.prefix(opened).contains { $0.id == proposal.id } }.count)
        #expect(Set(saved.map(\.id)).isSubset(of: Set(after.map(\.id))))
    }

    @Test func theProposalLedgerAnswersAsTheQueryDid() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let tripID = workspace.revision.trip.id
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        let tasks = plan.assignments.filter { $0.datasetIDs.contains(network.id) }.map(\.task)
        try #require(!tasks.isEmpty)
        let saved = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: tasks)
        let a = UUID(), b = UUID(), named = UUID()
        // Rows the query keeps for diagnosis: not JSON (in every answer), no move (in every answer for a
        // move), a move that is not text (in none), and a move given as JSON null.
        try await library.executeForTests("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)",
            [.text(UUID().uuidString), .text("roadProposal"), .data(Data("not json".utf8))])
        try await library.insertForTests(Unnamed(tripID: tripID), id: UUID(), kind: "roadProposal")
        try await library.insertForTests(OddPayload(movementID: 7), id: UUID(), kind: "roadProposal")
        try await library.executeForTests("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)",
            [.text(UUID().uuidString), .text("roadProposal"), .data(Data("{\"movementID\":null}".utf8))])
        try await library.insertForTests(Payload(movementID: a, tripID: tripID), id: named, kind: "roadProposal")
        try await library.insertForTests(Payload(movementID: b, tripID: tripID), id: UUID(), kind: "roadProposal")
        let moves = Set(saved.map(\.movementID.uuidString))
        let questions: [(Set<String>, Set<String>)] = [([], []), (moves, []), ([a.uuidString], []), ([], [named.uuidString]),
            ([b.uuidString, "7"], [named.uuidString, UUID().uuidString]), (moves.union([a.uuidString, b.uuidString]), [saved[0].id.uuidString])]
        for (movements, ids) in questions {
            let answer = try await library.proposalPayloadsForTests(movements: movements, ids: ids)
            #expect(answer.ledger == answer.query)
        }
        // Rows added after the ledger was made are in it.
        try await library.insertForTests(Payload(movementID: a, tripID: tripID), id: UUID(), kind: "roadProposal")
        try await library.insertForTests(Unnamed(tripID: tripID), id: UUID(), kind: "roadProposal")
        for (movements, ids) in questions {
            let answer = try await library.proposalPayloadsForTests(movements: movements, ids: ids)
            #expect(answer.ledger == answer.query)
        }
        #expect(try await library.proposalPayloadsForTests(movements: [a.uuidString], ids: []).ledger.count == 6)
    }
}

/// A trip of several walks between stays over a street grid, routed in two copies of one library: one
/// hop after another and on several threads. Both save the same roads, row for row.
struct ParallelRegionalRoutingTests {
    static func makeTrip(_ f: ArchiveFixture) async throws -> (tripID: UUID, library: URL) {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z")!
        let formatter = ISO8601DateFormatter()
        var points: [String] = [], time = start
        var position = (0.0, 0.0)
        func record() {
            points.append("<trkpt lat='\(position.0)' lon='\(position.1)'><time>\(formatter.string(from: time))</time><hdop>1</hdop></trkpt>")
        }
        // Six walks of four blocks, each followed by half an hour in one place.
        let legs: [(Double, Double)] = [(0, 0.0005), (0.0005, 0), (0, 0.0005), (0.0005, 0), (0, -0.0005), (0.0005, 0)]
        for leg in legs {
            for _ in 0..<4 { record(); time += 60; position = (position.0 + leg.0, position.1 + leg.1) }
            for _ in 0..<7 { record(); time += 300 }
        }
        record()
        let gpx = f.root.appendingPathComponent("Generated-walks.gpx")
        try Data(("<gpx><trk><trkseg>" + points.joined() + "</trkseg></trk></gpx>").utf8).write(to: gpx)
        let library = try LibrarySession.create(at: f.library, title: "Generated walks")
        let evidence = try await library.importEvidence(at: gpx)
        let trip = try await library.saveTrip(title: "걷기", start: start, end: time.addingTimeInterval(60),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        // A grid of streets every 0.0005°, rows and columns, over two overlapping areas.
        for (title, range) in [("Generated-grid-a", 0..<9), ("Generated-grid-b", 2..<12)] {
            var nodes = "", ways = ""
            func node(_ row: Int, _ column: Int) -> Int { row * 100 + column + 1 }
            for row in range { for column in -2..<10 {
                nodes += "<node id='\(node(row, column + 2))' lat='\(Double(row) * 0.0005)' lon='\(Double(column) * 0.0005)'/>"
            } }
            for row in range {
                ways += "<way id='\(1_000 + row)'>" + (0..<12).map { "<nd ref='\(node(row, $0))'/>" }.joined() + "<tag k='highway' v='residential'/></way>"
            }
            for column in 0..<12 {
                ways += "<way id='\(2_000 + column)'>" + range.map { "<nd ref='\(node($0, column))'/>" }.joined() + "<tag k='highway' v='footway'/></way>"
            }
            let file = f.root.appendingPathComponent(title + ".osm")
            try Data(("<osm>" + nodes + ways + "</osm>").utf8).write(to: file)
            _ = try await library.importNetwork(at: file, origin: .synthetic)
        }
        return (trip.trip.id, f.library)
    }

    /// The app's loop: every area in plan order, the hops still without a road, sixteen at a time.
    static func route(_ library: LibrarySession, tripID: UUID, sliceSize: Int = 16) async throws -> [RoadRouteProposal] {
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        var pending = Set(plan.assignments.map { $0.task.id }), all: [RoadRouteProposal] = []
        for datasetID in plan.datasetOrder {
            let requests = plan.assignments.filter { $0.datasetIDs.contains(datasetID) && pending.contains($0.task.id) }.map(\.task)
            for offset in stride(from: 0, to: requests.count, by: sliceSize) {
                let slice = Array(requests[offset..<min(offset + sliceSize, requests.count)])
                let proposals = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: slice)
                for proposal in proposals where proposal.unknownReason == nil && proposal.options.contains(where: { $0.path.feasibleUnderProfile == true }) {
                    pending.remove("\(proposal.movementID):\(proposal.mode.rawValue)")
                }
                all += proposals
            }
        }
        return all
    }

    /// A proposal without what differs from one run to the next: its id, its time, its paths' ids.
    static func normalized(_ payload: Data) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return payload }
        object["id"] = nil; object["createdAt"] = nil
        if let options = object["options"] as? [[String: Any]] {
            object["options"] = options.map { option -> [String: Any] in
                var option = option
                if var path = option["path"] as? [String: Any] { path["id"] = nil; option["path"] = path }
                return option
            }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    @Test func matchingOnSeveralThreadsSavesWhatOneAfterAnotherSaves() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (tripID, url) = try await Self.makeTrip(f)
        let copy = f.root.appendingPathComponent("Copy.journeylibrary")
        try FileManager.default.copyItem(at: url, to: copy)
        let plain = try LibrarySession.open(at: url), parallel = try LibrarySession.open(at: copy)
        await plain.useRoutingWorkers(1); await parallel.useRoutingWorkers(8)
        let plan = try await plain.prepareRegionalRecallRoadRouting(tripID: tripID)
        try #require(plan.assignments.count >= 6)
        // Small slices, so a slice holds hops of several moves and of one move's modes.
        for size in [16, 3] {
            let one = try await Self.route(plain, tripID: tripID, sliceSize: size)
            let many = try await Self.route(parallel, tripID: tripID, sliceSize: size)
            #expect(one.count == many.count)
            #expect(try one.map { try Self.normalized(JSONEncoder().encode($0)) } == many.map { try Self.normalized(JSONEncoder().encode($0)) })
            #expect(one.contains { !$0.options.isEmpty })
        }
        let rows = { (url: URL) throws -> [Data] in
            let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
            return try database.rows("SELECT payload FROM entities WHERE kind='roadProposal' ORDER BY rowid").map(Self.normalized)
        }
        let saved = try rows(url)
        #expect(!saved.isEmpty)
        #expect(saved == (try rows(copy)))
        // The second area was parsed ahead while the first was matched; one after another parses none ahead.
        #expect(await parallel.areasParsedAhead() >= 1)
        #expect(await plain.areasParsedAhead() == 0)
    }

    @Test func aCancelledSliceSavesNothing() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (tripID, url) = try await Self.makeTrip(f)
        let library = try LibrarySession.open(at: url)
        await library.useRoutingWorkers(8)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        let datasetID = try #require(plan.datasetOrder.first)
        let tasks = Array(plan.assignments.filter { $0.datasetIDs.contains(datasetID) }.map { $0.task }.prefix(16))
        let task = Task { try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: tasks) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
    }
}

struct RoadGraphStoreTests {
    static func area(_ ways: Int) -> Data {
        let nodes = (0...ways).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * 0.001)'/>" }.joined()
        let lines = (0..<ways).map { "<way id='\($0 + 1)'><nd ref='\($0 + 1)'/><nd ref='\($0 + 2)'/><tag k='highway' v='residential'/></way>" }.joined()
        return Data(("<osm>" + nodes + lines + "</osm>").utf8)
    }
    static func key(_ n: Int) -> RetainedRoadNetworkKey {
        RetainedRoadNetworkKey(id: UUID(), digest: String(repeating: "\(n % 10)", count: 64), includesTransportWays: false)
    }

    @Test func anAreaParsedAheadIsTheAreaParsedHere() throws {
        let store = RoadGraphStore(width: 4)
        let bytes = Self.area(40), key = Self.key(1)
        store.parseAhead(key, bytes: bytes, nodeCount: 41, modes: [.walking, .driving])
        let ahead = try #require(store.graph(key))
        let here = try OSMNetworkParser.parse(bytes, includeTransportWays: false)
        #expect(ahead.nodes == here.nodes && ahead.ways == here.ways)
        #expect(store.index(key, mode: .walking) != nil)
        // A mode not asked for, or an area never parsed ahead, is the session's to build.
        #expect(store.index(key, mode: .cycling) == nil)
        #expect(store.graph(Self.key(2)) == nil)
        store.release(key)
        #expect(!store.holds(key))
    }

    @Test func bytesReadAndCheckedByTheStoreCountAsCheckedOnlyWhenRead() throws {
        let store = RoadGraphStore(width: 2)
        let stamp = Database.CacheStamp(main: 3, cache: nil, epoch: 1, readings: 0)
        let bytes = Self.area(30), read = Self.key(8), missing = Self.key(9)
        store.parseAhead(read, read: { bytes }, checkedAt: stamp, nodeCount: 31, modes: [])
        store.parseAhead(missing, read: { nil }, checkedAt: stamp, nodeCount: 31, modes: [])
        #expect(store.checkedStamp(read) == stamp)
        let ahead = try #require(store.graph(read))
        let here = try OSMNetworkParser.parse(bytes, includeTransportWays: false)
        #expect(ahead.nodes == here.nodes && ahead.ways == here.ways)
        // Bytes missing or not matching their digest: nothing built, nothing counted as checked.
        #expect(store.checkedStamp(missing) == nil && store.graph(missing) == nil)
        // An area let go of no longer counts as checked here.
        store.release(read)
        #expect(store.checkedStamp(read) == nil)
    }

    @Test func bytesThatDoNotParseAreLeftToTheSession() {
        let store = RoadGraphStore(width: 2)
        let key = Self.key(3)
        store.parseAhead(key, bytes: Data("not a map".utf8), nodeCount: 1, modes: [.walking])
        #expect(store.graph(key) == nil)
        #expect(store.index(key, mode: .walking) == nil)
    }

    @Test func anAreaLetGoOfWhileItsIndexesAreBuiltLeavesNothingHeld() {
        let store = RoadGraphStore(width: 2)
        let key = Self.key(7)
        store.parseAhead(key, bytes: Self.area(20_000), nodeCount: 20_001, modes: [.walking, .cycling, .driving], journeyModes: [.walking, .driving])
        // Taken and let go of as soon as the graph is there, before the indexes of the other modes are.
        _ = store.graph(key)
        store.release(key)
        store.waitUntilIdle()
        #expect(!store.holds(key))
        #expect(store.slotCount == 0)
        #expect(store.index(key, mode: .driving) == nil)
    }

    @Test func areasNeverTakenMakeRoomOldestFirst() {
        let store = RoadGraphStore(width: 2, budget: 100)
        let first = Self.key(4), second = Self.key(5), third = Self.key(6)
        store.parseAhead(first, bytes: Self.area(10), nodeCount: 60, modes: [])
        _ = store.graph(first)
        store.parseAhead(second, bytes: Self.area(10), nodeCount: 30, modes: [])
        _ = store.graph(second)
        store.parseAhead(third, bytes: Self.area(10), nodeCount: 50, modes: [])
        _ = store.graph(third)
        #expect(!store.holds(first) && store.holds(second) && store.holds(third))
        store.clear()
        #expect(!store.holds(second) && !store.holds(third))
    }

    @Test func areasTheNextJourneysNeedMakeRoomOnlyForSoonerOnes() {
        let store = RoadGraphStore(width: 2, budget: 100)
        let soon = Self.key(1), later = Self.key(2), latest = Self.key(3), passed = Self.key(4)
        store.retainAreas([passed])
        store.parseAhead(passed, bytes: Self.area(10), nodeCount: 40, modes: [])
        _ = store.graph(passed)
        store.retainAreas([soon, later, latest])
        store.parseAhead(soon, bytes: Self.area(10), nodeCount: 40, modes: [])
        _ = store.graph(soon)
        // An area no journey needs any more makes room first, though a needed one is older.
        store.parseAhead(later, bytes: Self.area(10), nodeCount: 40, modes: [])
        _ = store.graph(later)
        #expect(!store.holds(passed) && store.holds(soon) && store.holds(later))
        // One needed after both finds no room: neither is dropped to parse it.
        store.parseAhead(latest, bytes: Self.area(10), nodeCount: 40, modes: [])
        #expect(!store.holds(latest) && store.holds(soon) && store.holds(later))
        // Needed first once the journeys move on, it takes the room of the one needed last.
        store.retainAreas([latest, soon, later])
        store.parseAhead(latest, bytes: Self.area(10), nodeCount: 40, modes: [])
        _ = store.graph(latest)
        #expect(store.holds(latest) && store.holds(soon) && !store.holds(later))
    }

    @Test func anAreaNoJourneyRanksMakesRoomFromTheOneNeededLast() {
        let store = RoadGraphStore(width: 2, budget: 100)
        let soon = Self.key(1), later = Self.key(2), other = Self.key(3)
        store.retainAreas([soon, later])
        for key in [soon, later] { store.parseAhead(key, bytes: Self.area(10), nodeCount: 50, modes: []); _ = store.graph(key) }
        // Another caller's area, which no journey ranks, is not turned away by a full store.
        #expect(store.hasRoom(other, nodeCount: 50))
        store.parseAhead(other, bytes: Self.area(10), nodeCount: 50, modes: [])
        _ = store.graph(other)
        #expect(store.holds(other) && store.holds(soon) && !store.holds(later))
    }

    @Test func roomIsToldBeforeAnyBytesAreRead() {
        let store = RoadGraphStore(width: 2, budget: 100)
        let soon = Self.key(1), later = Self.key(2), latest = Self.key(3)
        store.retainAreas([soon, later, latest])
        #expect(store.hasRoom(later, nodeCount: 60))
        store.parseAhead(later, bytes: Self.area(10), nodeCount: 60, modes: [])
        _ = store.graph(later)
        // Held already, or needed after the only area that could make room: not started, so not read.
        #expect(!store.hasRoom(later, nodeCount: 10))
        #expect(!store.hasRoom(latest, nodeCount: 50))
        // Needed sooner, it may take that area's room, as parseAhead then does.
        #expect(store.hasRoom(soon, nodeCount: 50))
        store.parseAhead(soon, bytes: Self.area(10), nodeCount: 50, modes: [])
        _ = store.graph(soon)
        #expect(store.holds(soon) && !store.holds(later))
    }

    @Test func areasJoinedAheadAreTheAreasJoinedHere() throws {
        let store = RoadGraphStore(width: 4)
        let first = Self.area(30), second = Self.area(60), parsedKey = Self.key(8)
        let held = try OSMNetworkParser.parse(first, includeTransportWays: false)
        store.parseAhead(parsedKey, bytes: second, nodeCount: 61, modes: [])
        store.prepareJoinedAhead("a+b:walking", parts: [(Self.key(9), held), (parsedKey, nil)], mode: .walking)
        // A part neither held nor parsed ahead leaves nothing built.
        store.prepareJoinedAhead("a+c:walking", parts: [(Self.key(9), held), (Self.key(0), nil)], mode: .walking)
        let ahead = try #require(store.takeJoined("a+b:walking"))
        let here = try RouteFirstMatcher.prepare(network: RouteFirstNetworks.join([held, OSMNetworkParser.parse(second, includeTransportWays: false)]), mode: .walking)
        #expect(ahead.nodeCount == here.nodeCount && ahead.index.indexedNetwork.nodes == here.index.indexedNetwork.nodes)
        #expect(store.takeJoined("a+c:walking") == nil)
        // Taken once: the session keeps it from then on.
        #expect(!store.holdsJoined("a+b:walking") && store.readyJoined("a+b:walking") == nil)
    }

    /// Elements of one file with equal tags share one dictionary; each still has exactly its own tags.
    @Test func elementsWithEqualTagsShareThemAndKeepTheirOwn() throws {
        var xml = "<osm>"
        for id in 1...40 {
            let tag = id.isMultiple(of: 4) ? "<tag k='highway' v='crossing'/>" : (id.isMultiple(of: 7) ? "<tag k='barrier' v='gate'/><tag k='access' v='no'/>" : "")
            xml += "<node id='\(id)' lat='0' lon='\(Double(id) * 0.001)'>\(tag)</node>"
        }
        var expected: [Int64: [String: String]] = [:]
        for id in 1...39 {
            let tags: [String: String]
            switch id % 3 {
            case 0: tags = ["highway": "residential", "name": "First Street"]
            case 1: tags = ["name": "First Street", "highway": "residential", "oneway": "yes"]
            default: tags = ["highway": "footway"]
            }
            expected[Int64(id)] = tags
            // The same set written in another order is the same set.
            let written = id.isMultiple(of: 2) ? tags.sorted { $0.key < $1.key } : tags.sorted { $0.key > $1.key }
            xml += "<way id='\(id)'><nd ref='\(id)'/><nd ref='\(id + 1)'/>" + written.map { "<tag k='\($0.key)' v='\($0.value)'/>" }.joined() + "</way>"
        }
        let graph = try OSMNetworkParser.parse(Data((xml + "</osm>").utf8), includeTransportWays: false)
        #expect(graph.ways.count == 39)
        for way in graph.ways { #expect(way.tags == expected[way.id]) }
        for (id, node) in graph.nodes {
            let tags: [String: String] = id.isMultiple(of: 4) ? ["highway": "crossing"] : (id.isMultiple(of: 7) ? ["barrier": "gate", "access": "no"] : [:])
            #expect(node.tags == tags)
        }
    }

    /// Counts the copies of itself still alive: stands for what a queued parse or join captured.
    private final class Kept: @unchecked Sendable {
        nonisolated(unsafe) static var alive = 0
        static let lock = NSLock()
        init() { Self.lock.lock(); Self.alive += 1; Self.lock.unlock() }
        deinit { Self.lock.lock(); Self.alive -= 1; Self.lock.unlock() }
        static var count: Int { lock.lock(); defer { lock.unlock() }; return alive }
    }

    @Test func aFinishedParseOrJoinKeepsNothingItWasGiven() throws {
        let store = RoadGraphStore(width: 2)
        let bytes = Self.area(30), read = Self.key(5), joinedPart = Self.key(6)
        let held = try OSMNetworkParser.parse(Self.area(20), includeTransportWays: false)
        // The store must not leave the finished work in the starting thread's autorelease pool.
        func start() {
            let kept = Kept()
            store.parseAhead(read, read: { _ = kept; return bytes }, checkedAt: nil, nodeCount: 31, modes: [.walking], journeyModes: [.walking])
            store.prepareJoinedAhead("a+b:walking", parts: [(joinedPart, held), (read, nil)], mode: .walking)
        }
        // Started on a thread that then stays in the same call, like the session's thread in a long step.
        let started = DispatchSemaphore(value: 0), checked = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let begin = start
        let thread = Thread { begin(); started.signal(); checked.wait() }
        thread.start()
        started.wait()
        defer { checked.signal() }
        store.waitUntilIdle()
        // What was built is still held; what the work was started with is not.
        #expect(store.graph(read) != nil && store.readyJoined("a+b:walking") != nil)
        #expect(Kept.count == 0)
        // Bytes handed over are the parse's alone: asked again, the same area is not parsed twice.
        let again = Self.key(7)
        store.parseAhead(again, bytes: bytes, nodeCount: 31, modes: [])
        let ahead = try #require(store.graph(again))
        #expect(ahead.nodes == (try OSMNetworkParser.parse(bytes, includeTransportWays: false)).nodes)
    }

    @Test func areasJoinedSideBySideAreTheAreasJoinedInTurn() throws {
        func node(_ id: Int64, _ latitude: Double) throws -> NetworkNode { NetworkNode(id: id, coordinate: try GeoCoordinate(latitude: latitude, longitude: 1), tags: [:]) }
        func way(_ id: Int64, _ count: Int64, _ tag: String) -> NetworkWay { NetworkWay(id: id, nodeIDs: Array(1...count), tags: ["highway": tag]) }
        func restriction(_ id: Int64, _ tag: String) -> NetworkRelation { NetworkRelation(id: id, members: [], tags: ["restriction": tag]) }
        // Node 1 in both (the first part's wins), way 10 longer later, 11 longer first, 12 as long in both
        // (the first stays), restriction 20 in both (the last part's wins).
        let first = RoadNetwork(nodes: [1: try node(1, 0.1), 2: try node(2, 0.2)],
            ways: [way(12, 3, "first"), way(10, 2, "first"), way(11, 4, "first")], restrictions: [restriction(20, "first")], warnings: [])
        let second = RoadNetwork(nodes: [1: try node(1, 0.9), 3: try node(3, 0.3)],
            ways: [way(11, 2, "second"), way(10, 5, "second"), way(12, 3, "second")], restrictions: [restriction(20, "second"), restriction(21, "second")], warnings: [])
        func same(_ a: RoadNetwork, _ b: RoadNetwork) -> Bool { a.nodes == b.nodes && a.ways == b.ways && a.restrictions == b.restrictions && a.warnings == b.warnings }
        let plain = RouteFirstNetworks.join([first, second], width: 1, parallelFrom: 0)
        let sideBySide = RouteFirstNetworks.join([first, second], width: 4, parallelFrom: 0)
        #expect(same(plain, sideBySide))
        #expect(same(plain, RouteFirstNetworks.join([first, second])))
        #expect(plain.nodes[1]?.coordinate.latitude == 0.1 && plain.nodes.count == 3)
        #expect(plain.ways.map(\.id) == [10, 11, 12] && plain.ways.map { $0.tags["highway"] } == ["second", "first", "first"])
        #expect(plain.restrictions.map(\.id) == [20, 21] && plain.restrictions[0].tags["restriction"] == "second")
        let swapped = RouteFirstNetworks.join([second, first], width: 4, parallelFrom: 0)
        #expect(!same(plain, swapped) && same(swapped, RouteFirstNetworks.join([second, first], width: 1, parallelFrom: 0)))
    }

    @Test func aJoinAskedForSoonerTakesTheRoomOfOneAskedForLater() throws {
        let store = RoadGraphStore(width: 2, joins: 4, singles: 8)
        let held = try OSMNetworkParser.parse(Self.area(10), includeTransportWays: false)
        func join(_ key: String) { store.prepareJoinedAhead(key, parts: [(Self.key(1), held), (Self.key(2), held)], mode: .walking) }
        store.retainJoined(["k0", "failed", "k1", "k2", "k3", "k4", "k5"])
        // One that cannot be built takes no room.
        store.prepareJoinedAhead("failed", parts: [(Self.key(1), held), (Self.key(3), nil)], mode: .walking)
        for key in ["k1", "k2", "k3", "k5"] { join(key) }
        store.waitUntilIdle()
        join("k4")
        store.waitUntilIdle()
        #expect(!store.holdsJoined("k5") && store.readyJoined("k4") != nil && store.holdsJoined("failed"))
        // One no journey asks for, or asked for later than every one held, finds no room.
        join("elsewhere")
        #expect(!store.holdsJoined("elsewhere"))
        join("k0")
        store.waitUntilIdle()
        #expect(store.readyJoined("k0") != nil && !store.holdsJoined("k4"))
        #expect(["k1", "k2", "k3"].allSatisfy { store.readyJoined($0) != nil })
    }
}

/// A hop matched on its area's shared graph finds the paths it finds on a graph built for it alone.
struct SharedAreaGraphTests {
    /// A grid of streets every 0.0005°: rows two-way, every other column one-way, one street closed to
    /// cars, a no-left-turn in the middle, and a row whose id stands twice.
    static func grid(_ size: Int = 14) throws -> RoadNetwork {
        var nodes: [Int64: NetworkNode] = [:], ways: [NetworkWay] = []
        func id(_ row: Int, _ column: Int) -> Int64 { Int64(row * 100 + column + 1) }
        for row in 0..<size { for column in 0..<size {
            nodes[id(row, column)] = NetworkNode(id: id(row, column), coordinate: try GeoCoordinate(latitude: Double(row) * 0.0005, longitude: Double(column) * 0.0005),
                tags: row == 5 && column == 5 ? ["highway": "traffic_signals"] : [:])
        } }
        for row in 0..<size {
            let tags: [String: String] = row == 3 ? ["highway": "residential", "motor_vehicle": "no"] : ["highway": "residential", "maxspeed": "30"]
            ways.append(NetworkWay(id: Int64(1_000 + row), nodeIDs: (0..<size).map { id(row, $0) }, tags: tags))
        }
        for column in 0..<size {
            let tags: [String: String] = column.isMultiple(of: 2) ? ["highway": "tertiary", "oneway": "yes"] : ["highway": "footway"]
            ways.append(NetworkWay(id: Int64(2_000 + column), nodeIDs: (0..<size).map { id($0, column) }, tags: tags))
        }
        ways.append(NetworkWay(id: 1_002, nodeIDs: [id(2, size - 1), id(3, size - 1)], tags: ["highway": "service"]))
        let turn = NetworkRelation(id: 1, members: [.init(type: "way", ref: 1_006, role: "from"), .init(type: "node", ref: id(6, 6), role: "via"),
            .init(type: "way", ref: 2_006, role: "to")], tags: ["type": "restriction", "restriction": "no_left_turn"])
        return RoadNetwork(nodes: nodes, ways: ways, restrictions: [turn], warnings: [])
    }

    @Test func hopsOverTheSharedGraphFindThePathsOfAGraphOfTheirOwn() throws {
        let network = try Self.grid()
        var state: UInt64 = 0x243F6A8885A308D3
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        func comparable(_ paths: [NetworkPath]) -> [String] {
            paths.map { "\($0.nodeIDs) \($0.wayIDs) \($0.waypointNodeIDs) \($0.distanceMeters) \($0.matchingCost) \($0.minimumLegDurations) \(String(describing: $0.feasibleUnderProfile)) \($0.assumptions)" }
        }
        var found = 0
        for mode in [RoadMode.walking, .driving, .cycling] {
            let index = try NetworkSnapper.Index(network: network, mode: mode, selection: .componentCoverage)
            // Several threads at once, as the hops of one call are matched: the first to ask builds the graph.
            let hops = try (0..<24).map { _ in
                try (0..<(2 + Int(next() * 3))).map { _ in try GeoCoordinate(latitude: 0.0003 + next() * 0.006, longitude: 0.0003 + next() * 0.006) }
            }
            let both = try ParallelWork.orderedMap(hops, width: 6, observesTask: false) { points -> (shared: [String], own: [String]) in
                let attachment = try index.attach(points, maximumDistance: 100)
                guard attachment.snaps.allSatisfy({ !$0.isEmpty }) else { return ([], []) }
                #expect(attachment.base != nil)
                let choices = attachment.snaps.map { Dictionary($0.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
                let legs = Array(repeating: 600.0, count: points.count - 1)
                let shared = try RoadRouter.matchedCandidates(in: attachment.network, waypointChoices: choices, mode: mode, legDurations: legs,
                    preferLessRepeatedRoad: true, base: attachment.base)
                let own = try RoadRouter.matchedCandidates(in: attachment.network, waypointChoices: choices, mode: mode, legDurations: legs, preferLessRepeatedRoad: true)
                return (comparable(shared), comparable(own))
            }
            for pair in both { #expect(pair.shared == pair.own); found += pair.shared.count }
        }
        #expect(found >= 20)
        // An index that leaves an area out has no shared graph: its hops build their own, cut by the area.
        let area = try RouteExclusionArea(title: "Closed", vertices: [
            try GeoCoordinate(latitude: 0.001, longitude: 0.001), try GeoCoordinate(latitude: 0.001, longitude: 0.002),
            try GeoCoordinate(latitude: 0.002, longitude: 0.002), try GeoCoordinate(latitude: 0.002, longitude: 0.001)])
        let cut = try NetworkSnapper.Index(network: network, mode: .walking, excluding: [area])
        let attachment = try cut.attach([try GeoCoordinate(latitude: 0.0031, longitude: 0.0031), try GeoCoordinate(latitude: 0.0052, longitude: 0.0041)], maximumDistance: 100)
        #expect(attachment.base == nil)
    }
}

extension SharedAreaGraphTests {
    /// A hop's alternatives searched side by side give the paths, or the work-limit stop, that searching
    /// them one after another gives: also where the first search finishes and a later alternative reaches
    /// its limit and ends the list, for an owner's mode (its shortest path kept when an alternative is cut
    /// short), and with threads borrowed from a step whose
    /// other searches hold some of them.
    @Test func alternativesSearchedSideBySideFindThePathsOfOneAfterAnother() throws {
        let network = try Self.grid()
        var state: UInt64 = 0x13198A2E03707344
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        func outcome(_ work: () throws -> [NetworkPath]) -> [String] {
            do {
                return try work().map { "\($0.nodeIDs) \($0.wayIDs) \($0.waypointNodeIDs) \($0.distanceMeters) \($0.matchingCost) \(String(describing: $0.feasibleUnderProfile)) \($0.assumptions)" }
            } catch { return ["error: \(String(reflecting: error))"] }
        }
        var compared = 0, cutAfterFirst = 0, ownerCut = 0, borrowed = 0
        for mode in [RoadMode.walking, .driving, .cycling] {
            let index = try NetworkSnapper.Index(network: network, mode: mode, selection: .componentCoverage)
            for _ in 0..<16 {
                let points = try (0..<(2 + Int(next() * 3))).map { _ in try GeoCoordinate(latitude: 0.0003 + next() * 0.006, longitude: 0.0003 + next() * 0.006) }
                let attachment = try index.attach(points, maximumDistance: 100)
                guard attachment.snaps.allSatisfy({ !$0.isEmpty }) else { continue }
                let choices = attachment.snaps.map { Dictionary($0.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
                let timed = Array(repeating: next() < 0.5 ? 30.0 : 600.0, count: points.count - 1)
                // Untimed hops have no time-budget search after the alternatives, so a work-limit note or
                // stop there can only come from an alternative.
                for legs in [timed, nil] as [[TimeInterval]?] {
                    // Ceilings the first search passes and some alternatives reach, and the usual one.
                    for ceiling in [40, 150, 250_000] {
                        // The owner's mode first, its first search at the same ceiling: it throws only when
                        // that search does, and keeps its path when an alternative is cut short.
                        var firstFinished = false
                        for owner in [true, false] {
                            func run(_ width: Int, threads: RoadRouter.SearchThreads? = nil) -> [String] {
                                outcome { try RoadRouter.boundedMatchedCandidates(in: attachment.network, waypointChoices: choices, mode: mode,
                                    legDurations: legs, maximumVisitedStates: ceiling, firstSearchStates: owner ? ceiling : nil,
                                    preferLessRepeatedRoad: true, keepingUnfinishedShortest: owner, base: attachment.base, width: width, threads: threads) }
                            }
                            let alone = run(1)
                            #expect(run(4) == alone)
                            // Two of three threads held by other searches: one is borrowed, or none.
                            let step = RoadRouter.SearchThreads(total: 3)
                            #expect(step.holding { run(4, threads: step) } == alone)
                            #expect(step.holding { step.holding { run(4, threads: step) } } == alone)
                            compared += 1
                            let cut = alone.contains { $0.contains("alternative search reached its work limit") }
                            if owner { firstFinished = alone.first?.hasPrefix("error") == false }
                            if legs == nil, ceiling < 250_000, owner, cut { ownerCut += 1 }
                            if legs == nil, ceiling < 250_000, !owner, firstFinished, cut || alone.first?.hasPrefix("error") == true { cutAfterFirst += 1 }
                        }
                    }
                }
            }
        }
        // The step's threads are all given back, and a lone search borrows up to what is free.
        let step = RoadRouter.SearchThreads(total: 3)
        step.holding { step.borrowing(upTo: 8) { borrowed = $0 } }
        #expect(borrowed == 2 && step.borrowing(upTo: 8) { $0 } == 2 && RoadRouter.SearchThreads(total: 12).borrowing(upTo: 1) { $0 } == 1)
        #expect(compared >= 200 && cutAfterFirst >= 1 && ownerCut >= 1)
    }
}

/// Route-first matching with its areas parsed ahead saves what it saves with every area parsed in turn.
struct ParallelRouteFirstTests {
    /// Matching journeys lets go of the areas the hop-by-hop matching kept, and saves what a session
    /// that never held them saves.
    @Test func journeysMatchedAfterHopsLetGoOfTheHopsAreasAndSaveTheSameRoads() async throws {
        let f = try ArchiveFixture()
        defer { f.clean() }
        let made = try await ParallelRegionalRoutingTests.makeTrip(f)
        let copy = f.root.appendingPathComponent("Copy.journeylibrary")
        try FileManager.default.copyItem(at: made.library, to: copy)
        func plainSummary(_ summary: RouteFirstRoadSummary?) -> RouteFirstRoadSummary? {
            // Times, and which areas the session read before the read-ahead reached them, follow the machine's speed.
            summary.map { var s = $0; s.matchSeconds = 0; s.prepareSeconds = 0; s.wallSeconds = 0; s.aheadSkipped = 0; return s }
        }
        let kept = try LibrarySession.open(at: made.library)
        let hops = try await kept.computeMovementRoads(tripID: made.tripID)
        #expect(hops.fitting >= 1)
        #expect(await kept.hopRoadAreasHeld() >= 1)
        let one = plainSummary(try await kept.computeRouteFirstRoads(tripID: made.tripID))
        #expect(await kept.hopRoadAreasHeld() == 0)
        // The same two steps, the second in a session opened afresh, which holds nothing of the first.
        let first = try LibrarySession.open(at: copy)
        let sameHops = try await first.computeMovementRoads(tripID: made.tripID)
        #expect(sameHops == hops)
        let fresh = try LibrarySession.open(at: copy)
        let other = plainSummary(try await fresh.computeRouteFirstRoads(tripID: made.tripID))
        #expect(one == other)
        // A hop asked for again after the journeys reads its area again and finds its road as saved.
        #expect(try await kept.computeMovementRoads(tripID: made.tripID).fitting == hops.fitting)
        let rows = { (url: URL) throws -> [Data] in
            let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
            return try database.rows("SELECT payload FROM entities WHERE kind='roadProposal' ORDER BY rowid").map(ParallelRegionalRoutingTests.normalized)
        }
        #expect(try rows(made.library).prefix(rows(copy).count) == rows(copy)[...])
    }

    /// The areas parsed ahead for the hops, the last of them taken by the session, are let go of as
    /// well when journeys begin: none of them waits in the store beside the journeys' own.
    @Test func journeysBegunAfterHopsLetGoOfTheAreasParsedAheadForTheHops() async throws {
        let f = try ArchiveFixture()
        defer { f.clean() }
        let made = try await ParallelRegionalRoutingTests.makeTrip(f)
        let session = try LibrarySession.open(at: made.library)
        await session.useRoutingWorkers(4)
        #expect(try await session.computeMovementRoads(tripID: made.tripID).fitting >= 1)
        #expect(await session.areasParsedAhead() >= 1)
        #expect(await session.roadSlotsParsedAhead() >= 1)
        #expect(try await session.beginRouteFirstRoads(tripID: made.tripID) != nil)
        #expect(await session.roadSlotsParsedAhead() == 0)
    }

    /// A join one of whose parts cannot be read leaves out that part alone from then on, however few
    /// road nodes are held: a part read and let go of again to make room for the next is not taken for
    /// one that could not be read.
    @Test func aJoinWithAPartThatCannotBeReadLeavesOutThatPartAloneHoweverLittleIsHeld() throws {
        struct Gone: Error {}
        func area() -> NetworkDataset {
            NetworkDataset(id: UUID(), title: "fixture", contentDigest: "", importedAt: Date(timeIntervalSince1970: 1_700_000_000), origin: .synthetic,
                           attribution: "", licenseURL: nil, nodeCount: 31, wayCount: 30, warnings: [])
        }
        let first = area(), second = area(), gone = area(), last = area()
        for held in [1_500_000, 1] {
            let networks = RouteFirstNetworks(datasets: [], maximumHeldNodes: held)
            var read: [UUID] = []
            let built = try networks.prepared([first, second, gone, last], .walking, bytes: {
                read.append($0.id)
                if $0.id == gone.id { throw Gone() }
                return RoadGraphStoreTests.area(30)
            })
            #expect(built == nil)
            #expect(networks.settled([gone], .walking))
            #expect(!networks.settled([first], .walking) && !networks.settled([second], .walking))
            // The part after the one that failed was never read: it is not left out either.
            #expect(!read.contains(last.id) && !networks.settled([last], .walking))
            // The parts that can be read are still matched over, alone and joined.
            #expect(try networks.prepared([first, second, last], .walking, bytes: { _ in RoadGraphStoreTests.area(30) }) != nil)
            #expect(try networks.prepared([gone], .walking, bytes: { _ in RoadGraphStoreTests.area(30) }) == nil)
        }
    }

    @Test func journeysMatchedWithAreasParsedAheadSaveTheSameRoads() async throws {
        typealias Wiring = RouteFirstWiringTests
        let trip = try await Wiring.trip(Wiring.drive() + Wiring.drive(from: 1.0).map { ($0.seconds + 3_600, $0.latitude, $0.longitude) })
        defer { trip.fixture.clean() }
        _ = try await trip.importArea(Wiring.osm(Wiring.road()), named: "Road.osm")
        _ = try await trip.importArea(Wiring.osm(Wiring.road(from: 0.99, to: 1.03, way: 20, firstNode: 100)), named: "West.osm")
        let copy = trip.fixture.root.appendingPathComponent("Copy.journeylibrary")
        try FileManager.default.copyItem(at: trip.fixture.library, to: copy)
        let plain = trip.session, parallel = try LibrarySession.open(at: copy)
        await plain.useRoutingWorkers(1); await parallel.useRoutingWorkers(8)
        await parallel.useRoadAccessCache(at: trip.fixture.root.appendingPathComponent("RoadAccessCopy"))
        func plainSummary(_ summary: RouteFirstRoadSummary?) -> RouteFirstRoadSummary? {
            // Times, and which areas the session read before the read-ahead reached them, follow the machine's speed.
            summary.map { var s = $0; s.matchSeconds = 0; s.prepareSeconds = 0; s.wallSeconds = 0; s.aheadSkipped = 0; return s }
        }
        let one = plainSummary(try await plain.computeRouteFirstRoads(tripID: trip.tripID))
        let many = plainSummary(try await parallel.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(one != nil && one == many)
        #expect((one?.pieces ?? 0) >= 1)
        let rows = { (url: URL) throws -> [Data] in
            let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
            return try database.rows("SELECT payload FROM entities WHERE kind='roadProposal' ORDER BY rowid").map(ParallelRegionalRoutingTests.normalized)
        }
        #expect(try rows(trip.fixture.library) == rows(copy))
        #expect(await parallel.areasParsedAhead() >= 1)
        #expect(await plain.areasParsedAhead() == 0)
    }

    /// Holding little of the road areas at once (every area parsed, joined and indexed again when it is
    /// next needed) saves the roads that holding as much as before saves.
    @Test func journeysMatchedHoldingLittleSaveTheSameRoads() async throws {
        typealias Wiring = RouteFirstWiringTests
        let photos = (0..<4).flatMap { drive in
            Wiring.drive(from: drive % 2 == 0 ? 1.004 : 0.99).map { (seconds: drive * 25_200 + $0.seconds, latitude: $0.latitude, longitude: $0.longitude) }
        }
        let trip = try await Wiring.trip(photos)
        defer { trip.fixture.clean() }
        _ = try await trip.importArea(Wiring.osm(Wiring.road()), named: "Road.osm")
        _ = try await trip.importArea(Wiring.osm(Wiring.road(from: 0.99, to: 1.03, way: 20, firstNode: 100)), named: "West.osm")
        var sessions: [(session: LibrarySession, library: URL)] = []
        let little = RoadHolding(parsedAheadNodes: 1, joinsAhead: 1, singlesAhead: 1, hopAreasAhead: 1, journeysAhead: 1,
            journeyAreasAhead: 1, journeyAreaNodes: 1, journeyJoinedNetworks: 1, journeyPreparedNodes: 1)
        for (name, holding, workers) in [("Wide", RoadHolding.wide, 8), ("Standard", .standard, 8), ("Little", little, 8), ("LittleInTurn", little, 1)] {
            let copy = trip.fixture.root.appendingPathComponent(name + ".journeylibrary")
            try FileManager.default.copyItem(at: trip.fixture.library, to: copy)
            let session = try LibrarySession.open(at: copy)
            await session.useRoutingWorkers(workers); await session.useRoadHolding(holding)
            await session.useRoadAccessCache(at: trip.fixture.root.appendingPathComponent("RoadAccess" + name))
            sessions.append((session, copy))
        }
        // How often an index and graph were built is the only thing the limits may change.
        func plainSummary(_ summary: RouteFirstRoadSummary?) -> RouteFirstRoadSummary? {
            summary.map { var s = $0; s.matchSeconds = 0; s.prepareSeconds = 0; s.wallSeconds = 0; s.preparedGraphs = 0; return s }
        }
        let rows = { (url: URL) throws -> [Data] in
            let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
            return try database.rows("SELECT payload FROM entities WHERE kind='roadProposal' ORDER BY rowid").map(ParallelRegionalRoutingTests.normalized)
        }
        var summaries: [RouteFirstRoadSummary?] = [], saved: [[Data]] = [], built: [Int] = []
        for entry in sessions {
            _ = try await entry.session.computeMovementRoads(tripID: trip.tripID)
            let summary = try await entry.session.computeRouteFirstRoads(tripID: trip.tripID)
            built.append(summary?.preparedGraphs ?? 0)
            summaries.append(plainSummary(summary)); saved.append(try rows(entry.library))
        }
        #expect(summaries[0] != nil && (summaries[0]?.pieces ?? 0) >= 2)
        #expect(summaries.allSatisfy { $0 == summaries[0] })
        #expect(saved.allSatisfy { $0 == saved[0] } && !saved[0].isEmpty)
        // The drives go by turns over one area and over two joined: holding one node's worth, each is
        // indexed again every time the journeys come back to it.
        #expect(built[2] > built[0] && built[3] == built[2])
    }

    /// Drives on one road seven hours apart (no journey crosses that gap): the journeys after the first
    /// are matched ahead together, and the roads saved are the ones matched one after another.
    @Test func journeysMatchedAheadSaveTheSameRoads() async throws {
        typealias Wiring = RouteFirstWiringTests
        let photos = (0..<4).flatMap { drive in
            Wiring.drive().map { photo in
                (seconds: drive * 25_200 + photo.seconds, latitude: photo.latitude,
                 longitude: drive % 2 == 0 ? photo.longitude : 2.0495 - photo.longitude)
            }
        }
        let trip = try await Wiring.trip(photos)
        defer { trip.fixture.clean() }
        _ = try await trip.importArea(Wiring.osm(Wiring.road()), named: "Road.osm")
        let copy = trip.fixture.root.appendingPathComponent("Copy.journeylibrary")
        try FileManager.default.copyItem(at: trip.fixture.library, to: copy)
        let plain = trip.session, parallel = try LibrarySession.open(at: copy)
        await plain.useRoutingWorkers(1); await parallel.useRoutingWorkers(8)
        // The driver waits for the matches queued ahead, so the count below holds however busy the machine is.
        await parallel.waitForQueuedMatchesAhead()
        await parallel.useRoadAccessCache(at: trip.fixture.root.appendingPathComponent("RoadAccessCopy"))
        func plainSummary(_ summary: RouteFirstRoadSummary?) -> RouteFirstRoadSummary? {
            // Times, and which areas the session read before the read-ahead reached them, follow the machine's speed.
            summary.map { var s = $0; s.matchSeconds = 0; s.prepareSeconds = 0; s.wallSeconds = 0; s.aheadSkipped = 0; return s }
        }
        let one = plainSummary(try await plain.computeRouteFirstRoads(tripID: trip.tripID))
        let many = plainSummary(try await parallel.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(one != nil && one == many)
        #expect((one?.confidentJourneys ?? 0) >= 3)
        let rows = { (url: URL) throws -> [Data] in
            let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
            return try database.rows("SELECT payload FROM entities WHERE kind='roadProposal' ORDER BY rowid").map(ParallelRegionalRoutingTests.normalized)
        }
        #expect(try rows(trip.fixture.library) == rows(copy))
        #expect(await parallel.matchesTakenAhead() >= 2)
        #expect(await plain.matchesTakenAhead() == 0)
        // The rows were cut from movements worked out ahead on several threads (and, under the self-check,
        // compared with the rows cut one movement after another); one thread works out none ahead.
        #expect(await parallel.movementsSelectedAhead() >= 4)
        #expect(await plain.movementsSelectedAhead() == 0)
    }

    /// A replay takes the next journeys' areas and matches worked out ahead, as the app's computation
    /// does, and measures what it measures with every journey taken in turn.
    @Test func aReplayWithJourneysMatchedAheadMeasuresTheSame() async throws {
        typealias Wiring = RouteFirstWiringTests
        let photos = (0..<4).flatMap { drive in
            Wiring.drive().map { photo in
                (seconds: drive * 25_200 + photo.seconds, latitude: photo.latitude,
                 longitude: drive % 2 == 0 ? photo.longitude : 2.0495 - photo.longitude)
            }
        }
        let trip = try await Wiring.trip(photos)
        defer { trip.fixture.clean() }
        _ = try await trip.importArea(Wiring.osm(Wiring.road()), named: "Road.osm")
        _ = try await trip.importArea(Wiring.osm(Wiring.road(from: 0.99, to: 1.03, way: 20, firstNode: 100)), named: "West.osm")
        let copy = trip.fixture.root.appendingPathComponent("Copy.journeylibrary")
        try FileManager.default.copyItem(at: trip.fixture.library, to: copy)
        let plain = trip.session, parallel = try LibrarySession.open(at: copy)
        await plain.useRoutingWorkers(1); await parallel.useRoutingWorkers(8)
        await parallel.waitForQueuedMatchesAhead()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func measured(_ replay: RouteFirstReplay) throws -> Data {
            var replay = replay
            replay.routeFirst.matchSeconds = 0; replay.routeFirst.prepareSeconds = 0; replay.routeFirst.wallSeconds = 0
            return try encoder.encode(replay)
        }
        let one = try await plain.replayRouteFirst(tripID: trip.tripID)
        let many = try await parallel.replayRouteFirst(tripID: trip.tripID)
        #expect(one.routeFirst.confidentJourneys >= 3)
        #expect(try measured(one) == measured(many))
        #expect(await parallel.matchesTakenAhead() >= 2)
        #expect(await parallel.areasParsedAhead() >= 1)
        #expect(await plain.matchesTakenAhead() == 0)
        #expect(await plain.areasParsedAhead() == 0)
        // The movements' slices were worked out on several threads (and, under the self-check, compared
        // with those worked out one movement after another); one thread works out none ahead.
        #expect(await parallel.replayPiecesAhead() >= 4)
        #expect(await plain.replayPiecesAhead() == 0)
        // The journeys' pictures, drawn side by side with eight workers, are the files one worker writes.
        func pictures(_ session: LibrarySession, _ name: String) async throws -> [String: NSDictionary] {
            let folder = trip.fixture.root.appendingPathComponent(name, isDirectory: true)
            _ = try await session.replayRouteFirst(tripID: trip.tripID, pictureDirectory: folder, pictureLimit: 50,
                pictureJourneys: Set(0..<50), newPictureLimit: 50)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return try Dictionary(uniqueKeysWithValues: names.map { name in
                (name, try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))) as? NSDictionary))
            })
        }
        let onePicture = try await pictures(plain, "Pictures-1"), manyPictures = try await pictures(parallel, "Pictures-8")
        #expect(onePicture.count >= 3)
        #expect(onePicture == manyPictures)
    }
}

/// Analysing a trip again writes the owner's carried choices in the order of the moves, every time.
struct CarriedChoiceOrderTests {
    @Test func carriedChoicesAreWrittenInTheOrderOfTheMoves() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let trip = try await ParallelRegionalRoutingTests.makeTrip(fixture)
        let library = try LibrarySession.open(at: trip.library)
        let first = try #require(try await library.tripWorkspace(tripID: trip.tripID).analysis)
        #expect(first.movements.count >= 4)
        for (index, movement) in first.movements.enumerated() {
            _ = try await library.reviewTripCandidate(tripID: trip.tripID, analysisID: first.id, candidateID: movement.id,
                decision: .accepted, title: "이동", mode: index.isMultiple(of: 2) ? .walking : .road, reason: "직접 고른 이동 수단")
        }
        // A longer end changes the trip, so it is analysed again with new movement IDs.
        let revision = try await library.tripWorkspace(tripID: trip.tripID).revision.trip
        _ = try await library.saveTrip(id: trip.tripID, title: revision.title, start: revision.start, end: revision.end.addingTimeInterval(3600),
            timeZoneID: revision.timeZoneID, photoIDs: [], evidenceSourceIDs: revision.evidenceSourceIDs)
        let second = try await library.analyzeTrip(tripID: trip.tripID)
        #expect(second.id != first.id)
        let carried = try await library.tripReviewRowsForTests().filter { $0.analysisID == second.id }.map(\.candidateID)
        #expect(carried.count == first.movements.count)
        #expect(carried == second.movements.map(\.id).filter(carried.contains))
    }
}

extension RouteFirstWiringTests {
    /// A grid of two-way streets every 0.002° from (0, 1) to (0.04, 1.04), so a hop has alternatives.
    static func grid() -> String {
        var nodes = "", ways = ""
        func id(_ row: Int, _ column: Int) -> Int { row * 100 + column + 1 }
        for row in 0...20 { for column in 0...20 {
            nodes += "<node id='\(id(row, column))' lat='\(String(format: "%.4f", Double(row) * 0.002))' lon='\(String(format: "%.4f", 1 + Double(column) * 0.002))'/>"
        } }
        for line in 0...20 {
            ways += "<way id='\(10_000 + line)'>" + (0...20).map { "<nd ref='\(id(line, $0))'/>" }.joined() + "<tag k='highway' v='residential'/></way>"
            ways += "<way id='\(20_000 + line)'>" + (0...20).map { "<nd ref='\(id($0, line))'/>" }.joined() + "<tag k='highway' v='residential'/></way>"
        }
        return osm(nodes + ways)
    }

    /// Three drives with stays between them: east along a street, north up another, then back west.
    static func threeDrives() -> [(seconds: Int, latitude: Double, longitude: Double)] {
        var photos: [(seconds: Int, latitude: Double, longitude: Double)] = []
        for step in 0..<5 { photos.append((step * 60, 0.00418, 1.0042 + Double(step) * 0.0065)) }
        for wait in 1...4 { photos.append((240 + wait * 600, 0.00418, 1.0302)) }
        for step in 1..<5 { photos.append((2640 + step * 60, 0.0042 + Double(step) * 0.0065, 1.03018)) }
        for wait in 1...4 { photos.append((2880 + wait * 600, 0.0302, 1.03018)) }
        for step in 1..<5 { photos.append((5280 + step * 60, 0.03018, 1.0302 - Double(step) * 0.0065)) }
        return photos
    }

    /// The movements' roads matched as the route computation matches them, the hops of a round side by
    /// side and their alternatives on the threads the other hops leave free, are those matched one at a
    /// time: with one worker, two and eight. A lone drive is a round of one hop, whose alternatives always
    /// find threads free; for three drives, whether they do depends on how the hops' work falls.
    @Test(arguments: [false, true]) func movementRoadsMatchedSideBySideAreThoseMatchedOneAtATime(lone: Bool) async throws {
        func described(_ proposal: RoadRouteProposal) -> String {
            let options = proposal.options.map { "\($0.path.nodeIDs) \($0.path.wayIDs) \($0.path.distanceMeters) \($0.path.assumptions)" }
            return "\(proposal.mode) \(proposal.points.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" }) \(options) \(String(describing: proposal.unknownReason))"
        }
        var found: [[String]] = []
        var movements = 0, alternatives = 0
        for workers in [1, 2, 8] {
            let trip = try await Self.trip(lone ? Array(Self.threeDrives().prefix(5)) : Self.threeDrives()); defer { trip.fixture.clean() }
            await trip.session.useRoutingWorkers(workers)
            let area = try await trip.importArea(Self.grid(), named: "Grid.osm")
            let roads = try await trip.movementRoads(in: area)
            found.append(roads.map(described).sorted())
            movements = Set(roads.map(\.movementID)).count
            alternatives = roads.count { $0.options.count > 1 }
        }
        #expect(found[0] == found[1] && found[0] == found[2])
        #expect(movements >= (lone ? 1 : 2) && alternatives >= 1)
    }
}
