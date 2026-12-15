import Foundation
import Testing
@testable import JourneyCore

/// An automatic long drive (no mode saved by the owner) whose road the areas kept along its line cannot
/// join in its time gets the wider ground the owner's drive gets: synthetic roads and synthetic offline
/// stores only.
@Suite(.serialized)
struct WiderGroundRoadTests {
    typealias Map = OfflineRoadStoreTests.Map

    /// Two photos `minutes` apart; the owner says nothing of how the move between them was made.
    static func automaticMove(_ f: ArchiveFixture, from: (Double, Double), to: (Double, Double), minutes: Int = 30) async throws
        -> (session: LibrarySession, tripID: UUID, movementID: UUID) {
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: from)
        _ = try h.photo(f, "B.jpg", time: String(format: "2026:06:14 %02d:%02d:00", 10 + minutes / 60, minutes % 60), coordinate: to)
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        return (s, tid, movement.id)
    }

    /// The automatic matching of every hop the plan routes, area by area, as a calculation does it.
    static func matchAutomatically(_ s: LibrarySession, _ tid: UUID) async throws {
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID: tid)
        for assignment in plan.assignments {
            for datasetID in assignment.datasetIDs {
                _ = try await s.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: [assignment.task])
            }
        }
    }

    static func newestDrive(_ s: LibrarySession, _ movementID: UUID) async throws -> RoadRouteProposal? {
        try await s.roadProposals(for: [movementID]).last { $0.mode == .driving && !$0.isRouteFirst }
    }

    /// Short stubs of street at each end, kept by the library: no road joins them.
    static func stubs(_ f: ArchiveFixture, _ s: LibrarySession, east: Double = 20.21) async throws {
        _ = try await OwnerRoadGapTests.area(f, s, "Stubs",
            nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, east, []), (4, 10.013, east, [])],
            ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
    }

    /// The store: a main road north from the first end, east, and back south to the second end, 4.4 km
    /// off the line at its farthest, which the narrow automatic ground does not hold.
    static func bendingStore(east: Int = 210) throws -> (OfflineRoadStore, OfflineRoadStoreTests.Folder) {
        var roads = Map()
        roads.way(1, [("highway", "primary")], [(10, 10), (50, 10), (50, east), (10, east)], firstNode: 100)
        let folder = OfflineRoadStoreTests.Folder()
        let (store, _) = try OfflineRoadStoreTests.build(roads.oplText, in: folder)
        return (store, folder)
    }

    // MARK: A. Cut in the narrow ground, joined in the ring

    /// The areas kept cut the road between the two photos; after the ring is taken from the store, the
    /// drive is matched again over it and saved as a whole row that the map draws (dashed, as an automatic
    /// guess), before and after the journeys' own matching. The move is not looked for again over the same
    /// store: a second pass takes no cell and writes no row.
    @Test func aDriveCutInTheNarrowGroundIsJoinedOverTheRing() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.automaticMove(f, from: (10.01, 20.01), to: (10.01, 20.21))
        try await Self.stubs(f, s)
        try await Self.matchAutomatically(s, tid)
        let narrow = try #require(try await Self.newestDrive(s, movementID))
        #expect(narrow.networkDiscontinuity == true && LibrarySession.wantsWiderGround(narrow))
        // The journeys matched first: their slice does not undo the road found afterwards.
        _ = try await s.computeRouteFirstRoads(tripID: tid)
        let (store, folder) = try Self.bendingStore(); _ = folder
        let build = LibrarySession.widenedGroundBuild(store)
        #expect(try await s.movesWantingWiderGround(tripID: tid, build: build) == [movementID])
        let saved = try await s.proposeMissingOwnerRoads(tripID: tid, pullingFrom: store)
        let road = try #require(saved.first { $0.movementID == movementID })
        #expect(LibrarySession.drawsFittingRoad(road) && !road.isPartial)
        #expect(road.joinedAreasVersion == RecallRegionalRoadSources.widenedJoinedVersion)
        #expect(road.options.contains { $0.path.wayIDs.contains(1) && $0.path.feasibleUnderProfile == true })
        #expect(try await !s.networkDatasets().filter { $0.title.hasPrefix(LibrarySession.autoMainTitle) }.isEmpty)
        func drawn() async throws -> RecallMapLayer? {
            try await s.recallPresentation(tripID: tid).map.map.layers.first { $0.roadProposalID == road.id }
        }
        let line = try #require(try await drawn())
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && !line.ownerChoseMode)
        // The journeys matched again over the ground now kept: the road still stands.
        _ = try await s.computeRouteFirstRoads(tripID: tid)
        let after = try await s.recallPresentation(tripID: tid).map.map.layers.filter { layer in
            layer.roadMode == .driving && layer.kind == .unreviewedHypothesis && layer.roadProposalID != nil
        }
        #expect(!after.isEmpty)
        // Once: nothing more to take, and a second pass writes nothing.
        #expect(try await s.movesWantingWiderGround(tripID: tid, build: build).isEmpty)
        #expect(try await s.ownerRoadAreasToPull(tripID: tid, movementID: movementID, store: store, automatic: true).isEmpty)
        let rows = try await s.roadProposals(for: [movementID]).count, areas = try await s.networkDatasets().count
        _ = try await s.proposeMissingOwnerRoads(tripID: tid, pullingFrom: store)
        #expect(try await s.roadProposals(for: [movementID]).count == rows)
        #expect(try await s.networkDatasets().count == areas)
    }

    // MARK: B. A detour that does not fit, and a road that does

    /// The area kept joins the two photos only by a slow detour far to the south, much longer than the line
    /// and too slow for the photo times; the store's road north of the line fits them once its ring is taken.
    @Test func aDriveOnlyASlowDetourJoinsFindsTheRoadThatFits() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.automaticMove(f, from: (10.01, 20.01), to: (10.01, 20.21))
        _ = try await OwnerRoadGapTests.area(f, s, "Detour",
            nodes: [(1, 10.012, 20.005, []), (2, 10.01, 20.01, []), (3, 9.86, 20.01, []), (4, 9.86, 20.21, []),
                    (5, 10.01, 20.21, []), (6, 10.012, 20.215, [])],
            ways: [(10, [("highway", "residential")], [1, 2, 3, 4, 5, 6])])
        try await Self.matchAutomatically(s, tid)
        let narrow = try #require(try await Self.newestDrive(s, movementID))
        #expect(narrow.networkDiscontinuity != true && !narrow.options.isEmpty)
        #expect(!narrow.options.contains { $0.path.feasibleUnderProfile == true })
        #expect(LibrarySession.wantsWiderGround(narrow))
        let (store, folder) = try Self.bendingStore(); _ = folder
        let road = try #require(try await s.proposeWiderGroundRoad(tripID: tid, movementID: movementID, store: store))
        #expect(LibrarySession.drawsFittingRoad(road))
        let line = try #require(try await s.recallPresentation(tripID: tid).map.map.layers.first { $0.roadProposalID == road.id })
        #expect(line.roadMode == .driving && line.kind == .unreviewedHypothesis)
        #expect(try await s.movesWantingWiderGround(tripID: tid, build: LibrarySession.widenedGroundBuild(store)).isEmpty)
    }

    /// The store's road does not reach the second end: the ring is read whole and the drive is still cut.
    /// The move is marked as looked for over this store, and a second pass takes no cell and writes no
    /// row; a store of another build is looked over once more.
    @Test func aDriveTheRingStillCannotJoinIsLookedForOncePerStore() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.automaticMove(f, from: (10.01, 20.01), to: (10.01, 20.21))
        try await Self.stubs(f, s)
        try await Self.matchAutomatically(s, tid)
        var roads = Map()
        roads.way(1, [("highway", "primary")], [(10, 10), (50, 10), (50, 60)], firstNode: 100)
        let folder = OfflineRoadStoreTests.Folder()
        let (store, _) = try OfflineRoadStoreTests.build(roads.oplText, in: folder)
        let build = LibrarySession.widenedGroundBuild(store)
        let first = LibrarySession.OwnerPullRun()
        #expect(try await s.proposeWiderGroundRoad(tripID: tid, movementID: movementID, store: store, run: first) == nil)
        #expect(first.pulled > 0 && first.skipped == 0 && first.failed.isEmpty)
        #expect(try await s.movesWantingWiderGround(tripID: tid, build: build).isEmpty)
        let rows = try await s.roadProposals(for: [movementID]).count, areas = try await s.networkDatasets().count
        let second = LibrarySession.OwnerPullRun()
        #expect(try await s.proposeWiderGroundRoad(tripID: tid, movementID: movementID, store: store, run: second) == nil)
        #expect(try await s.proposeMissingOwnerRoads(tripID: tid, pullingFrom: store).isEmpty)
        #expect(second.pulled == 0)
        #expect(try await s.roadProposals(for: [movementID]).count == rows)
        #expect(try await s.networkDatasets().count == areas)
        #expect(try await s.movesWantingWiderGround(tripID: tid, build: build + "-rebuilt") == [movementID])
    }

    // MARK: C. Moves that are left alone

    /// A move shorter than a street hop, a move at a walking pace, and a move whose drive the owner chose
    /// (`proposeOwnerRoad` looks for that one) take nothing from the store.
    @Test func shortSlowAndOwnersMovesAreLeftAlone() async throws {
        func untouched(from: (Double, Double), to: (Double, Double), minutes: Int, east: Double, storeEast: Int, owner: Bool = false) async throws {
            let f = try ArchiveFixture(); defer { f.clean() }
            let (s, tid, movementID) = try await Self.automaticMove(f, from: from, to: to, minutes: minutes)
            try await Self.stubs(f, s, east: east)
            if owner {
                let analysis = try #require(try await s.tripWorkspace(tripID: tid).analysis)
                _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movementID,
                    decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
            }
            try await Self.matchAutomatically(s, tid)
            let (store, folder) = try Self.bendingStore(east: storeEast); _ = folder
            #expect(try await s.movesWantingWiderGround(tripID: tid, build: LibrarySession.widenedGroundBuild(store)).isEmpty)
            if owner { #expect(try await s.ownerRoadAreasToPull(tripID: tid, movementID: movementID, store: store, automatic: true).isEmpty) }
            if let drive = try await Self.newestDrive(s, movementID), !owner { #expect(!LibrarySession.wantsWiderGround(drive)) }
            let areas = try await s.networkDatasets().count
            let road = try await s.proposeWiderGroundRoad(tripID: tid, movementID: movementID, store: store)
            #expect(road == nil)
            #expect(try await s.networkDatasets().count == areas)
        }
        // 3.3 km apart.
        try await untouched(from: (10.01, 20.01), to: (10.01, 20.04), minutes: 10, east: 20.04, storeEast: 40)
        // 22 km in six hours: a walk's pace.
        try await untouched(from: (10.01, 20.01), to: (10.01, 20.21), minutes: 360, east: 20.21, storeEast: 210)
        // The owner chose a drive.
        try await untouched(from: (10.01, 20.01), to: (10.01, 20.21), minutes: 30, east: 20.21, storeEast: 210, owner: true)
    }

    // MARK: D. Never the public server

    /// The store's drive gone while the ring is taken, with a source that would let the public server be
    /// asked: nothing is asked of it, the move is not marked as looked for, and it is looked for again
    /// (and drawn) once the drive is back.
    @Test func theRingIsNeverAskedOfThePublicServer() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.automaticMove(f, from: (10.01, 20.01), to: (10.01, 20.21))
        try await Self.stubs(f, s)
        try await Self.matchAutomatically(s, tid)
        let (store, folder) = try Self.bendingStore(); _ = folder
        let asked = Asked()
        let open = OpenStreetMapAreaSource(store: store, allowsPublicServer: true, fetch: { _ in
            asked.add(); throw URLError(.notConnectedToInternet)
        })
        let gone = store.url.deletingLastPathComponent().appending(path: "gone.sqlite")
        try FileManager.default.moveItem(at: store.url, to: gone)
        let run = LibrarySession.OwnerPullRun()
        let none = try await s.proposeWiderGroundRoad(tripID: tid, movementID: movementID, store: store, run: run, source: open)
        #expect(none == nil && asked.count == 0 && !run.failed.isEmpty)
        let build = LibrarySession.widenedGroundBuild(store)
        #expect(try await s.movesWantingWiderGround(tripID: tid, build: build) == [movementID])
        try FileManager.default.moveItem(at: gone, to: store.url)
        let road = try await s.proposeWiderGroundRoad(tripID: tid, movementID: movementID, store: store, run: .init(), source: open)
        #expect(road.map(LibrarySession.drawsFittingRoad) == true && asked.count == 0)
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        func add() { lock.withLock { asked += 1 } }
        var count: Int { lock.withLock { asked } }
    }
}
