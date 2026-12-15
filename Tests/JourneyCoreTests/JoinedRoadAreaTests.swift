import Foundation
import Testing
@testable import JourneyCore

/// Long hops routed move by move, or by the owner's mode, over every stored area across their rectangle
/// joined: a road that leaves the one area holding both ends and comes back is not cut there.
struct JoinedRoadAreaTests {
    private func area(_ f: ArchiveFixture, _ s: LibrarySession, _ name: String, nodes: [(Int, Double, Double)],
                      ways: [(Int, String, [Int])]) async throws -> NetworkDataset {
        let file = f.root.appendingPathComponent(name + ".osm")
        // A degree north of the equator, clear of the null island no photo is read at.
        let n = nodes.map { "<node id='\($0.0)' lat='\($0.1 + 1)' lon='\($0.2)'/>" }.joined()
        let w = ways.map { way in
            "<way id='\(way.0)'>" + way.2.map { "<nd ref='\($0)'/>" }.joined() + "<tag k='highway' v='\(way.1)'/></way>"
        }.joined()
        try Data("<osm>\(n)\(w)</osm>".utf8).write(to: file)
        return try await s.importNetwork(at: file, origin: .synthetic)
    }

    private func candidates(_ session: LibrarySession, _ tripID: UUID) async throws -> RecallMapSnapshot {
        try await session.recallPresentation(tripID: tripID).map.map
    }

    /// The one area that holds both ends lacks the motorway's bend outside its box, so on its own the road
    /// takes the longer side road; a second area holds the bend and neither end. Joined, the owner's
    /// drive stays on the motorway, also when no road fits the photo times (the hop the plan leaves out).
    @Test func anOwnersDriveStaysOnAMotorwayThatLeavesTheAreaHoldingBothEnds() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        // About 11 km in two minutes: too fast for any road.
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:02:00", coordinate: (1, 0.1))
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let narrow = try await area(f, s, "Narrow",
            nodes: [(1, 0, 0), (2, 0, 0.01), (3, 0, 0.02), (4, 0, 0.03), (5, 0, 0.04),
                    (21, 0, 0.06), (22, 0, 0.07), (23, 0, 0.08), (24, 0, 0.09), (25, 0, 0.1), (31, -0.03, 0.03), (32, -0.03, 0.07)],
            ways: [(100, "motorway", [1, 2, 3, 4, 5]), (101, "motorway", [21, 22, 23, 24, 25]), (102, "tertiary", [4, 31, 32, 22])])
        let bend = try await area(f, s, "Bend", nodes: [(5, 0, 0.04), (11, 0.02, 0.04), (12, 0.02, 0.06), (21, 0, 0.06)],
            ways: [(110, "motorway", [5, 11, 12, 21])])
        _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        let saved = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: movement.id))
        let option = try #require(saved.options.min { $0.path.distanceMeters < $1.path.distanceMeters })
        #expect(option.path.wayIDs.contains(110) && !option.path.wayIDs.contains(102))
        #expect(saved.datasetID == narrow.id && saved.otherAreas?.map(\.id) == [bend.id])
        // Drawn from both areas, dashed, as the owner's mode.
        let line = try #require(try await candidates(s, tid).layers.first { $0.roadProposalID == saved.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.ownerChoseMode)
        #expect(line.roadTiming?.distanceMeters == option.path.distanceMeters)
        // Found under the joined areas' rules: not looked for again on the next open.
        #expect(try await LibrarySession.open(at: f.library).movesMissingOwnerRoad(tripID: tid).isEmpty)
    }

    /// About 11 km in half an hour, time enough for the side road: the area holding both ends has only the
    /// side road where the motorway bends out of it, and a second area holds the bend.
    private func bendTrip(_ f: ArchiveFixture) async throws
        -> (session: LibrarySession, tripID: UUID, movementID: UUID, narrow: NetworkDataset, bend: NetworkDataset) {
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:30:00", coordinate: (1, 0.1))
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let narrow = try await area(f, s, "Narrow",
            nodes: [(1, 0, 0), (2, 0, 0.03), (3, 0, 0.04), (21, 0, 0.06), (22, 0, 0.07), (25, 0, 0.1), (31, -0.03, 0.03), (32, -0.03, 0.07)],
            ways: [(100, "motorway", [1, 2, 3]), (101, "motorway", [21, 22, 25]), (102, "tertiary", [2, 31, 32, 22])])
        let bend = try await area(f, s, "Bend", nodes: [(3, 0, 0.04), (11, 0.02, 0.04), (12, 0.02, 0.06), (21, 0, 0.06)],
            ways: [(110, "motorway", [3, 11, 12, 21])])
        return (s, tid, movement.id, narrow, bend)
    }

    /// A road that fits on the area holding both ends but is a wrinkle there is matched again over the
    /// areas across the hop joined, and the motorway through the other area is the road kept.
    @Test func aWrinkleOnTheAreaHoldingBothEndsIsMatchedAgainOverTheJoinedAreas() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID, narrow, bend) = try await bendTrip(f)
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID: tid, movementID: movementID)
        let assignment = try #require(plan.assignments.first { $0.task.movementID == movementID && $0.task.mode == .driving })
        #expect(assignment.datasetIDs.first == narrow.id && Set(assignment.joinedDatasetIDs) == [narrow.id, bend.id] && !assignment.matchesJoinedFirst)
        let road = try #require(try await s.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: narrow.id, tasks: [assignment.task]).first)
        let option = try #require(road.options.first { $0.path.feasibleUnderProfile == true })
        #expect(road.datasetID == narrow.id && road.otherAreas?.map(\.id) == [bend.id] && option.path.wayIDs.contains(110) && !option.path.wayIDs.contains(102))
        // The map draws the joined road, not the wrinkle.
        let line = try #require(try await candidates(s, tid).layers.first { $0.movementID == movementID && $0.roadMode == .driving })
        #expect(line.roadProposalID == road.id)
    }

    /// An area of the hop's rectangle whose kept bytes cannot be read leaves the hop matched on the area
    /// holding it alone, as before, rather than failing the whole calculation.
    @Test func anUnreadableAreaAcrossTheHopLeavesItOnTheAreaThatHoldsIt() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (_, tid, movementID, narrow, bend) = try await bendTrip(f)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("unreadable".utf8)), .text(bend.id.uuidString)])
        // A session that has not read the area since.
        let session = try LibrarySession.open(at: f.library)
        let plan = try await session.prepareRegionalRecallRoadRouting(tripID: tid, movementID: movementID)
        let assignment = try #require(plan.assignments.first { $0.task.movementID == movementID && $0.task.mode == .driving })
        #expect(assignment.datasetIDs.first == narrow.id && Set(assignment.joinedDatasetIDs) == [narrow.id, bend.id])
        let road = try #require(try await session.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: narrow.id, tasks: [assignment.task]).first)
        let option = try #require(road.options.first { $0.path.feasibleUnderProfile == true })
        #expect(road.datasetID == narrow.id && road.otherAreas == nil && option.path.wayIDs.contains(102))
    }

    /// The joined network is the same whatever this session held before: an area held for earlier hops
    /// whose graph the store lets go of while the others are kept (its budget is smaller than the join)
    /// is still joined, and no healthy area is left out of later joins.
    @Test func aJoinDoesNotDependOnWhichAreasWereHeld() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, _, _, narrow, bend) = try await bendTrip(f)
        let fresh = try await s.joinedForTest([narrow, bend], holding: nil)
        let sorted = [narrow, bend].sorted { $0.id.uuidString < $1.id.uuidString }
        // The area sorting last is held alone, in a store with room for it only.
        let held = try await s.joinedForTest([narrow, bend], holding: sorted[1])
        #expect(held.unjoinable.isEmpty && fresh.unjoinable.isEmpty)
        #expect(held.nodes == fresh.nodes && held.ways == fresh.ways && held.ways.isSuperset(of: [100, 101, 102, 110]))
        let first = try await s.joinedForTest([narrow, bend], holding: sorted[0])
        #expect(first.unjoinable.isEmpty && first.nodes == fresh.nodes && first.ways == fresh.ways)
    }

    /// A trial of one file matches each hop on that file alone, as its preview did, never over the areas
    /// across it joined.
    @Test func aHopMatchedWithoutJoiningKeepsTheRoadOfItsAreaAlone() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID, narrow, _) = try await bendTrip(f)
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID: tid, movementID: movementID)
        let assignment = try #require(plan.assignments.first { $0.task.movementID == movementID && $0.task.mode == .driving })
        let road = try #require(try await s.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: narrow.id, tasks: [assignment.task], joining: false).first)
        #expect(road.otherAreas == nil && road.options.contains { $0.path.wayIDs.contains(102) && !$0.path.wayIDs.contains(110) })
    }

    /// A hop the owner drove that the plan leaves out for its pace is asked for between its ends, which
    /// `proposeOwnerRoad` joins; the same hop without the owner's mode asks for nothing.
    @Test func anOwnersDriveTooFastForRoadsIsFetchedBetweenItsEnds() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        // About 11 km in two minutes.
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:02:00", coordinate: (1, 0.1))
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let a = try GeoCoordinate(latitude: 1, longitude: 0), b = try GeoCoordinate(latitude: 1, longitude: 0.1)
        let before = try #require(try await s.openStreetMapAreasToFetch(tripID: tid))
        #expect(!before.contains { $0.box.contains(a) && !$0.ferries })
        _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        let after = try #require(try await s.openStreetMapAreasToFetch(tripID: tid)).filter { !$0.ferries }
        #expect(after.contains { $0.box.contains(a) } && after.contains { $0.box.contains(b) })
    }

    /// An L-shaped motorway strays farther from the straight line than the areas fetched along it reach:
    /// the two chained areas hold one end each and a long side road between them, and the corner lies in
    /// a third area that holds no point of the line. The rectangle of the hop takes in all three.
    @Test func aLongHopFollowsAnLShapedMotorwayThroughAnAreaOffTheLine() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        // About 22 km by the motorway in half an hour.
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:30:00", coordinate: (1.1, 0.1))
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        // A side road zigzagging along the line, far longer than the motorway.
        let zigzag = (0...10).map { k -> (Int, Double, Double) in
            let side = k == 0 || k == 10 ? 0 : (k.isMultiple(of: 2) ? 0.014 : -0.014)
            return (k == 0 ? 1 : (k == 10 ? 6 : 40 + k), 0.01 * Double(k) + side, 0.01 * Double(k) - side)
        }
        let first = try await area(f, s, "First", nodes: [(1, 0, 0), (2, 0, 0.03), (3, 0, 0.06)] + zigzag[1...5],
            ways: [(200, "motorway", [1, 2, 3]), (210, "tertiary", zigzag[0...5].map(\.0))])
        let corner = try await area(f, s, "Corner", nodes: [(3, 0, 0.06), (4, 0, 0.1), (5, 0.04, 0.1)],
            ways: [(201, "motorway", [3, 4]), (202, "motorway", [4, 5])])
        let last = try await area(f, s, "Last", nodes: [(5, 0.04, 0.1), (6, 0.1, 0.1)] + zigzag[5...9],
            ways: [(203, "motorway", [5, 6]), (211, "tertiary", zigzag[5...10].map(\.0))])
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID: tid, movementID: movement.id)
        let assignment = try #require(plan.assignments.first { $0.task.movementID == movement.id && $0.task.mode == .driving })
        #expect(Set(assignment.joinedDatasetIDs) == [first.id, corner.id, last.id] && assignment.datasetIDs.count == 1)
        #expect(plan.datasetOrder.contains(try #require(assignment.datasetIDs.first)))
        let proposals = try await s.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: assignment.datasetIDs[0], tasks: [assignment.task])
        let road = try #require(proposals.first)
        let option = try #require(road.options.first { $0.path.feasibleUnderProfile == true })
        #expect(Set(option.path.wayIDs) == [200, 201, 202, 203])
        #expect(Set([road.datasetID] + (road.otherAreas ?? []).map(\.id)) == [first.id, corner.id, last.id])
        let line = try #require(try await candidates(s, tid).layers.first { $0.roadProposalID == road.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving)
    }

    /// When no area's road fits the photo times, the owner's drive keeps the shortest road found over
    /// all the areas tried, not the first, and the map draws that one.
    @Test func anOwnersUnfittingDriveKeepsTheShortestRoadOfTheAreasTried() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        // About 1 km in a minute; each area's road is longer than a car covers in that time.
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:01:00", coordinate: (1, 0.009))
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let shorter = try await area(f, s, "Shorter", nodes: [(1, 0, 0), (2, 0.01, 0), (3, 0.01, 0.009), (4, 0, 0.009)],
            ways: [(300, "primary", [1, 2, 3, 4])])
        // Saved later, so tried first.
        _ = try await area(f, s, "Longer", nodes: [(1, 0, 0), (12, 0.03, 0), (13, 0.03, 0.009), (4, 0, 0.009)],
            ways: [(310, "primary", [1, 12, 13, 4])])
        _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        let saved = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: movement.id))
        #expect(saved.datasetID == shorter.id && !saved.options.contains { $0.path.feasibleUnderProfile == true })
        #expect(saved.options.contains { Set($0.path.wayIDs) == [300] })
        let line = try #require(try await candidates(s, tid).layers.first { $0.movementID == movement.id && $0.roadMode == .driving })
        #expect(line.roadProposalID == saved.id)
    }

    /// The areas a long hop is joined over: those across its rectangle, the one holding both ends first,
    /// at most `maximumJoinedAreas` and `maximumJoinedNodes`; none for a short hop or a single area.
    @Test func theJoinedAreasAreBoundedAndHoldEveryPosition() throws {
        func box(_ south: Double, _ west: Double, _ north: Double, _ east: Double) throws -> NetworkCoverageExtent {
            try NetworkCoverageExtent(coordinates: [GeoCoordinate(latitude: south, longitude: west), GeoCoordinate(latitude: north, longitude: east)])
        }
        let a = try GeoCoordinate(latitude: 0, longitude: 0), b = try GeoCoordinate(latitude: 0, longitude: 0.2)
        let lead = UUID(), far = UUID()
        var areas: [RecallRegionalRoadSources.StoredArea] = [.init(id: lead, nodes: 1_000, extent: try box(-0.01, -0.01, 0.01, 0.21)),
            .init(id: far, nodes: 1_000, extent: try box(5, 5, 5.1, 5.1))]
        for index in 0..<(RecallRegionalRoadSources.maximumJoinedAreas + 4) {
            areas.append(.init(id: UUID(), nodes: 1_000, extent: try box(-0.05, 0.009 * Double(index), 0.05, 0.009 * Double(index) + 0.02)))
        }
        let joined = RecallRegionalRoadSources.joined(points: [a, b], areas: areas, lead: lead)
        #expect(joined.first == lead && joined.count == RecallRegionalRoadSources.maximumJoinedAreas && !joined.contains(far))
        // A node budget leaves out what does not fit, never the lead.
        var heavy = areas; heavy[2] = .init(id: heavy[2].id, nodes: RecallRegionalRoadSources.maximumJoinedNodes, extent: heavy[2].extent)
        #expect(!RecallRegionalRoadSources.joined(points: [a, b], areas: heavy, lead: lead).contains(heavy[2].id))
        // A short hop is routed on the area holding it.
        let near = try GeoCoordinate(latitude: 0, longitude: 0.02)
        #expect(RecallRegionalRoadSources.joined(points: [a, near], areas: areas, lead: lead).isEmpty)
        // A position no area holds: nothing to join.
        let outside = try GeoCoordinate(latitude: 1, longitude: 0.2)
        #expect(RecallRegionalRoadSources.joined(points: [a, outside], areas: areas, lead: nil).isEmpty)
        // A lead that holds every road of the whole rectangle with its margin needs no other area: one the
        // owner imported, by its extent, or an automatic one, by the rectangle it was asked for.
        let wide = UUID(), asked = UUID()
        let covering = areas + [.init(id: wide, nodes: 1_000, extent: try box(-0.5, -0.5, 0.5, 0.7)),
            .init(id: asked, nodes: 1_000, extent: try box(-0.01, -0.01, 0.01, 0.21),
                  asked: .init(south: -0.5, west: -0.5, north: 0.5, east: 0.7))]
        #expect(RecallRegionalRoadSources.joined(points: [a, b], areas: covering, lead: wide).isEmpty)
        #expect(RecallRegionalRoadSources.joined(points: [a, b], areas: covering, lead: asked).isEmpty)
        // An automatic lead asked for less than the rectangle is joined, whatever its roads' extent.
        let narrow = covering.map { $0.id == asked ? .init(id: asked, nodes: 1_000, extent: try! box(-0.5, -0.5, 0.5, 0.7),
            asked: .init(south: -0.01, west: -0.01, north: 0.01, east: 0.21)) : $0 }
        #expect(RecallRegionalRoadSources.joined(points: [a, b], areas: narrow, lead: asked).first == asked)
    }

    /// The areas fetched for a hop the owner gave a road mode are asked for even when the photo times
    /// make it faster than any road: the hop routed is the hop fetched.
    @Test func aHopTheOwnerDroveIsFetchedAtAnyPace() throws {
        let from = try GeoCoordinate(latitude: 10.6, longitude: 20.6), to = try GeoCoordinate(latitude: 10.0, longitude: 19.9)
        let fast = OpenStreetMapAreas.Hop(from: from, to: to, seconds: 700)
        #expect(OpenStreetMapAreas.areas(for: [fast]) { _, _, _ in false }.isEmpty)
        let owned = OpenStreetMapAreas.Hop(from: from, to: to, seconds: 700, ownerRoad: true)
        let areas = OpenStreetMapAreas.areas(for: [owned]) { _, _, _ in false }
        #expect(areas.contains { !$0.allStreets } && areas.contains(where: \.allStreets))
        #expect(areas.contains { $0.box.contains(from) } && areas.contains { $0.box.contains(to) })
    }
}

extension LibrarySession {
    /// Joins these areas from a session that holds only `holding` (in a joined-areas store with room for
    /// it alone) or nothing, and tells the joined network's nodes and ways and the areas left out since.
    fileprivate func joinedForTest(_ areas: [NetworkDataset], holding: NetworkDataset?) throws
        -> (nodes: Int, ways: Set<Int64>, unjoinable: Set<UUID>) {
        releaseOpenTripCaches(); networkCache = nil; networkSnapCache = nil
        if let holding {
            let graph = try network(source: holding)
            joinedRoadAreas = RouteFirstNetworks(datasets: [], maximumMerged: 1, maximumHeldNodes: graph.nodes.count)
            joinedRoadAreas.adopt(holding, graph)
            networkCache = nil
        }
        _ = try joinedRoadSnapIndex(areas, mode: .driving)
        let joined = try #require(joinedRoadCache.last).network
        return (joined.nodes.count, Set(joined.ways.map(\.id)), unjoinableAreas)
    }
}
