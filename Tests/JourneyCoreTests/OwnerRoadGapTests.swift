import Foundation
import Testing
@testable import JourneyCore

/// A move the owner gave a walk, drive or ride whose road the library's areas cannot join: synthetic
/// roads and synthetic offline stores only.
@Suite(.serialized)
struct OwnerRoadGapTests {
    typealias Map = OfflineRoadStoreTests.Map

    /// A synthetic file of roads, imported as the owner imports one; coordinates are (latitude, longitude).
    static func area(_ f: ArchiveFixture, _ s: LibrarySession, _ name: String, nodes: [(Int, Double, Double, [(String, String)])],
                     ways: [(Int, [(String, String)], [Int])]) async throws -> NetworkDataset {
        let file = f.root.appendingPathComponent(name + ".osm")
        func tags(_ list: [(String, String)]) -> String { list.map { "<tag k='\($0.0)' v='\($0.1)'/>" }.joined() }
        let n = nodes.map { "<node id='\($0.0)' lat='\($0.1)' lon='\($0.2)'>\(tags($0.3))</node>" }.joined()
        let w = ways.map { way in "<way id='\(way.0)'>" + way.2.map { "<nd ref='\($0)'/>" }.joined() + tags(way.1) + "</way>" }.joined()
        try Data("<osm>\(n)\(w)</osm>".utf8).write(to: file)
        return try await s.importNetwork(at: file, origin: .synthetic)
    }

    /// Two photos half an hour apart, saved as a drive by the owner.
    static func ownerDrive(_ f: ArchiveFixture, from: (Double, Double), to: (Double, Double), minutes: Int = 30) async throws -> (session: LibrarySession, tripID: UUID, movementID: UUID) {
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: from)
        _ = try h.photo(f, "B.jpg", time: String(format: "2026:06:14 %02d:%02d:00", 10 + minutes / 60, minutes % 60), coordinate: to)
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        return (s, tid, movement.id)
    }

    // MARK: A. An end with a wide stated error

    /// A photo between two others states a 1.5 km error: it stays on the route (its neighbours lie far
    /// beyond that error), but no photo-by-photo match takes it as a position, so the plan cannot route the
    /// move into it. The road passes 700 m from where it was put. The owner's drive is joined by its two
    /// ends, the wide one within its stated error (bounded at 1 km), and drawn dashed.
    @Test func aDriveToAPhotoWithAWideStatedErrorIsJoinedByItsEnds() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(f, "W.jpg", time: "2026:06:14 10:20:00", coordinate: (1, 0.2), horizontalError: 1_500)
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 10:40:00", coordinate: (1, 0.4))
        let (s, trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
        let workspace = try await s.tripWorkspace(tripID: tid)
        let wide = try #require(workspace.observations.first { ($0.accuracyMeters ?? 0) > 200 })
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 && $0.pointIDs.last == wide.id })
        _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        _ = try await Self.area(f, s, "Road",
            nodes: [(1, 1.0, 0.0, []), (2, 1.003, 0.1, []), (3, 1.0063, 0.2, [])],
            ways: [(20, [("highway", "primary")], [1, 2, 3])])
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID: tid, movementID: movement.id)
        #expect(plan.evidenceBlockedMovementIDs.contains(movement.id))
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: movement.id))
        let option = try #require(road.options.first)
        #expect(option.path.wayIDs.contains(20) && road.points.count == 2)
        #expect(road.maximumSnapDistance > 500 && road.maximumSnapDistance <= LibrarySession.widestOwnerEndSnapMeters)
        let line = try #require(try await s.recallPresentation(tripID: tid).map.map.layers.first { $0.roadProposalID == road.id })
        #expect(line.kind == .unreviewedHypothesis && line.ownerChoseMode)
        // The wider radius is only for the end whose photo states that much error; the other keeps its own.
        let a = try GeoCoordinate(latitude: 1, longitude: 0), b = try GeoCoordinate(latitude: 1, longitude: 0.2)
        typealias Step = LibrarySession.OwnerSnapStep
        #expect(LibrarySession.ownerEndSnapSteps(a, b) == [100, 250, 500].map { Step(radius: $0, first: $0, last: $0) })
        #expect(LibrarySession.ownerEndSnapSteps(a, b, lastError: 1_500).last == Step(radius: 500, first: 500, last: 1_000))
        #expect(LibrarySession.ownerEndSnapSteps(a, b, firstError: 1_500).last == Step(radius: 500, first: 1_000, last: 500))
        #expect(LibrarySession.ownerEndSnapSteps(a, b, lastError: 30).count == 3)
        // On a 4 km move the radii stop at 250 m and the wide end's at a tenth of the move.
        let near = try GeoCoordinate(latitude: 1, longitude: 0.036)
        #expect(LibrarySession.ownerEndSnapSteps(a, near, lastError: 1_500).last == Step(radius: 250, first: 250, last: GeoMath.distance(a, near) / 10))
    }

    /// A drive from a precise photo to one stating a 1.5 km error: the wide end may be joined as far off
    /// as its error (at most 1 km), the precise one no farther than its own widest radius (500 m). A road
    /// 600 m from the precise photo is not taken for it; one 400 m from it is, the wide end 700 m off.
    @Test func aDriveWithOnePreciseEndKeepsThatEndsOwnRadius() async throws {
        for (nearStart, drawn) in [(1.0054, false), (1.0036, true)] {
            let f = try ArchiveFixture(); defer { f.clean() }
            let h = PhotoGPSEvidenceTests()
            _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
            _ = try h.photo(f, "W.jpg", time: "2026:06:14 10:20:00", coordinate: (1, 0.2), horizontalError: 1_500)
            _ = try h.photo(f, "C.jpg", time: "2026:06:14 10:40:00", coordinate: (1, 0.4))
            let (s, trip) = try await h.trip(f), tid = trip.trip.id
            let analysis = try await s.analyzeTrip(tripID: tid, includePhotoGPS: true)
            let workspace = try await s.tripWorkspace(tripID: tid)
            let wide = try #require(workspace.observations.first { ($0.accuracyMeters ?? 0) > 200 })
            let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 && $0.pointIDs.last == wide.id })
            _ = try await s.reviewTripCandidate(tripID: tid, analysisID: analysis.id, candidateID: movement.id,
                decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
            _ = try await Self.area(f, s, "Road",
                nodes: [(1, nearStart, -0.01, []), (2, nearStart, 0.02, []), (3, 1.0063, 0.1, []), (4, 1.0063, 0.45, [])],
                ways: [(20, [("highway", "primary")], [1, 2, 3, 4])])
            let road = try await s.proposeOwnerRoad(tripID: tid, movementID: movement.id)
            #expect((road.flatMap(LibrarySession.shortestDrawnMeters) != nil) == drawn)
            if drawn, let road {
                let snaps = try #require(road.options.first?.snaps)
                #expect(road.maximumSnapDistance == LibrarySession.widestOwnerEndSnapMeters)
                #expect(snaps.count == 2 && snaps[0].distanceMeters <= 500 && snaps[1].distanceMeters > 500)
            }
        }
    }

    // MARK: C. Which kept areas a long move is joined over

    static func box(_ south: Double, _ west: Double, _ north: Double, _ east: Double) throws -> NetworkCoverageExtent {
        try NetworkCoverageExtent(coordinates: [GeoCoordinate(latitude: south, longitude: west), GeoCoordinate(latitude: north, longitude: east)])
    }

    /// Each end takes an area of every street that holds it over a larger area of main roads only whose
    /// bounds also hold it (a photo there may be far from any of its roads); the rest of the budget goes
    /// to the areas along the line, not to the one covering most of the rectangle off to one side; and
    /// the number of areas follows the node budget, not a fixed few. Only for the owner's move: an
    /// automatic hop keeps its own rules (`theJoinedAreasAreBoundedAndHoldEveryPosition`).
    @Test func aLongMoveIsJoinedOverStreetsAtItsEndsAndTheAreasAlongItsLine() throws {
        let a = try GeoCoordinate(latitude: 0, longitude: 0), b = try GeoCoordinate(latitude: 0, longitude: 0.4)
        typealias Area = RecallRegionalRoadSources.StoredArea
        // Main roads over the whole rectangle and more, asked for less than the rectangle so it is joined.
        let main = Area(id: UUID(), nodes: 1_000, extent: try Self.box(-0.3, -0.1, 0.3, 0.5),
            asked: .init(south: -0.3, west: -0.1, north: 0.3, east: 0.3), allStreets: false)
        let streetsA = Area(id: UUID(), nodes: 1_000, extent: try Self.box(-0.01, -0.01, 0.01, 0.01),
            asked: .init(south: -0.01, west: -0.01, north: 0.01, east: 0.01))
        let streetsB = Area(id: UUID(), nodes: 1_000, extent: try Self.box(-0.01, 0.39, 0.01, 0.41),
            asked: .init(south: -0.01, west: 0.39, north: 0.01, east: 0.41))
        let joined = RecallRegionalRoadSources.joined(points: [a, b], areas: [main, streetsA, streetsB], lead: main.id, ownerRingMeters: 0)
        #expect(joined.first == main.id && Set(joined) == [main.id, streetsA.id, streetsB.id])
        // With room for one area besides the ends', the one along the line, not the wide one to the south.
        let budget = RecallRegionalRoadSources.maximumJoinedNodes
        let ends = [Area(id: streetsA.id, nodes: budget / 4, extent: streetsA.extent, asked: streetsA.asked),
                    Area(id: streetsB.id, nodes: budget / 4, extent: streetsB.extent, asked: streetsB.asked)]
        let south = Area(id: UUID(), nodes: budget / 3, extent: try Self.box(-0.2, -0.05, -0.02, 0.45), allStreets: false)
        let along = Area(id: UUID(), nodes: budget / 3, extent: try Self.box(-0.02, 0.1, 0.02, 0.3), allStreets: false)
        let picked = RecallRegionalRoadSources.joined(points: [a, b], areas: ends + [south, along], lead: nil, ownerRingMeters: 0)
        #expect(picked.contains(along.id) && !picked.contains(south.id))
        // An automatic area is placed by the rectangle it was asked for, not by the ways that run out of it:
        // this one's roads reach across the line, but it was asked for ground to the south.
        let reaching = Area(id: UUID(), nodes: budget / 3, extent: try Self.box(-0.2, -0.05, 0.05, 0.45),
            asked: .init(south: -0.2, west: -0.05, north: -0.05, east: 0.45), allStreets: false)
        let placed = RecallRegionalRoadSources.joined(points: [a, b], areas: ends + [reaching, along], lead: nil, ownerRingMeters: 0)
        #expect(placed.contains(along.id) && !placed.contains(reaching.id))
        // Forty small areas along the line: all joined, as their nodes fit.
        let chain = try (0..<40).map { index in
            Area(id: UUID(), nodes: 1_000, extent: try Self.box(-0.01, 0.01 * Double(index), 0.01, 0.01 * Double(index) + 0.012))
        }
        #expect(RecallRegionalRoadSources.joined(points: [a, b], areas: chain, lead: nil, ownerRingMeters: 0).count == 40)
        // An automatic hop over the same areas keeps the widest first and at most `maximumJoinedAreas`.
        #expect(RecallRegionalRoadSources.joined(points: [a, b], areas: chain, lead: nil).count == RecallRegionalRoadSources.maximumJoinedAreas)
        #expect(RecallRegionalRoadSources.joined(points: [a, b], areas: ends + [south, along], lead: nil).contains(south.id))
    }

    // MARK: D. Ends on a cut-off piece of road, or behind ways closed to the public

    /// Within 100 m of the last photo lies only a short piece of road joined to nothing; the road the
    /// drive came by ends 180 m away. The nearest radius snaps onto the piece and finds the network cut;
    /// the next radius is tried and joins the drive.
    @Test func aDriveWhoseEndSnapsOntoACutOffPieceTriesTheNextRadius() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.ownerDrive(f, from: (1, 0), to: (1, 0.04), minutes: 15)
        _ = try await Self.area(f, s, "Roads",
            nodes: [(1, 1.0, 0.0, []), (2, 1.0, 0.02, []), (3, 1.0016, 0.04, []), (4, 0.9996, 0.0395, []), (5, 0.9996, 0.0405, [])],
            ways: [(40, [("highway", "primary")], [1, 2, 3]), (41, [("highway", "service")], [4, 5])])
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: movementID))
        let option = try #require(road.options.first)
        #expect(option.path.wayIDs.contains(40) && road.maximumSnapDistance == 250)
    }

    /// The last photo is at a site whose only road in is closed to cars without a permit; a shortcut in
    /// the middle of the drive is closed the same way. The drive is joined with the access road at its end
    /// opened, and never by the shortcut in the middle.
    @Test func aDriveToASiteBehindAPermitRoadOpensItNearTheEndOnly() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.ownerDrive(f, from: (1, 0), to: (1, 0.108), minutes: 30)
        let permit: [(String, String)] = [("motor_vehicle", "permit")]
        _ = try await Self.area(f, s, "Site",
            nodes: [(1, 1.0, 0.0, []), (2, 1.0, 0.03, []), (3, 1.01, 0.054, []), (4, 1.0, 0.078, []), (5, 1.0, 0.09, []),
                    (6, 1.0, 0.1, []), (7, 1.0, 0.1075, []), (8, 1.0005, 0.108, []), (9, 1.0, 0.1085, []), (10, 0.9995, 0.108, [])],
            ways: [(30, [("highway", "primary")], [1, 2, 3, 4, 5]),
                   (31, [("highway", "primary")] + permit, [2, 4]),
                   (32, [("highway", "service")] + permit, [5, 6, 7]),
                   (33, [("highway", "service")], [7, 8, 9, 10, 7])])
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: movementID))
        let option = try #require(road.options.min { $0.path.distanceMeters < $1.path.distanceMeters })
        #expect(option.path.wayIDs.contains(32) && option.path.wayIDs.contains(30) && !option.path.wayIDs.contains(31))
        #expect(road.openedEndWayIDs == [32])
        let line = try #require(try await s.recallPresentation(tripID: tid).map.map.layers.first { $0.roadProposalID == road.id })
        #expect(line.kind == .unreviewedHypothesis && line.ownerChoseMode)
    }

    /// Only ways whose every node lies near an end are opened, and only those a permit, private or
    /// destination rule closes.
    @Test func onlyRestrictedWaysWhollyNearTheEndsAreOpened() throws {
        let xml = """
        <osm><node id='1' lat='1' lon='0'/><node id='2' lat='1' lon='0.01'/><node id='3' lat='1' lon='0.05'/><node id='4' lat='1' lon='0.06'/>
        <node id='5' lat='1' lon='0.011'><tag k='barrier' v='gate'/><tag k='access' v='private'/></node>
        <way id='1'><nd ref='1'/><nd ref='2'/><tag k='highway' v='service'/><tag k='access' v='private'/></way>
        <way id='2'><nd ref='2'/><nd ref='3'/><tag k='highway' v='service'/><tag k='motor_vehicle' v='permit'/></way>
        <way id='3'><nd ref='3'/><nd ref='4'/><tag k='highway' v='service'/><tag k='access' v='no'/></way>
        </osm>
        """
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        let end = try GeoCoordinate(latitude: 1, longitude: 0)
        let (opened, ways) = try #require(RoadNetwork.openingRestrictedAccess(network, near: [end], within: 2_000, mode: .driving))
        #expect(ways == [1])
        func open(_ id: Int64) -> Bool { !NetworkAccess.directions(tags: opened.ways.first { $0.id == id }!.tags, mode: .driving).isEmpty }
        #expect(open(1) && !open(2) && !open(3))
        #expect(NetworkAccess.nodeAllows(opened.nodes[5]!, mode: .driving))
        let far = try GeoCoordinate(latitude: 2, longitude: 0)
        #expect(RoadNetwork.openingRestrictedAccess(network, near: [far], within: 2_000, mode: .driving) == nil)
    }

    // MARK: E. A long drive's search kept within its limit

    /// Areas of every street joined for a drive keep their streets only near its photos; between them
    /// only main roads are joined, so the search stays small. A walk keeps every street.
    @Test func aLongDriveJoinsStreetsOnlyNearItsPhotos() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Roads")
        func streets(_ name: String, _ west: Double, _ first: Int) async throws -> NetworkDataset {
            let box = OpenStreetMapAreas.Box(south: 0.99, west: west, north: 1.01, east: west + 0.1)
            let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · \(box.overpass).osm")
            let nodes = (0..<4).map { "<node id='\(first + $0)' lat='1' lon='\(west + 0.03 * Double($0))'/>" }.joined()
            let ways = "<way id='\(first)'><nd ref='\(first)'/><nd ref='\(first + 1)'/><tag k='highway' v='residential'/></way>"
                + "<way id='\(first + 1)'><nd ref='\(first + 1)'/><nd ref='\(first + 2)'/><nd ref='\(first + 3)'/><tag k='highway' v='primary'/></way>"
            try Data("<osm>\(nodes)\(ways)</osm>".utf8).write(to: file)
            _ = name
            return try await s.importNetwork(at: file, origin: .openStreetMap, includeTransportWays: true)
        }
        let a = try await streets("A", 0, 100), middle = try await streets("Middle", 0.3, 200), b = try await streets("B", 0.6, 300)
        let photos = [try GeoCoordinate(latitude: 1, longitude: 0.01), try GeoCoordinate(latitude: 1, longitude: 0.69)]
        #expect(!RecallRegionalRoadSources.keepsOnlyMainRoads(a, positions: photos) && RecallRegionalRoadSources.keepsOnlyMainRoads(middle, positions: photos))
        let drive = try await s.joinedRoad([a, middle, b], mode: .driving, positions: photos).network
        let ways = Set(drive.ways.map(\.id))
        #expect(ways.isSuperset(of: [100, 101, 201, 300, 301]) && !ways.contains(200))
        let walk = try await s.joinedRoad([a, middle, b], mode: .walking, positions: photos).network
        #expect(Set(walk.ways.map(\.id)).contains(200))
        // The same areas joined for a drive with a photo in the middle area keep its streets: the network
        // cut for the first drive is not taken for it, and a road found over either is asked under its own.
        let cut = try await s.joinedRoad([a, middle, b], mode: .driving, positions: photos)
        let whole = try await s.joinedRoad([a, middle, b], mode: .driving, positions: photos + [try GeoCoordinate(latitude: 1, longitude: 0.33)])
        #expect(cut.mainRoadsOnly == [middle.id] && whole.mainRoadsOnly.isEmpty && Set(whole.network.ways.map(\.id)).contains(200))
        #expect(LibrarySession.ownerRules(mainRoadsOnly: cut.mainRoadsOnly, openedEnds: false)
            != LibrarySession.ownerRules(mainRoadsOnly: whole.mainRoadsOnly, openedEnds: false))
    }

    // MARK: B. Ground the library lacks, taken from the offline road store

    /// The library holds only a stub of road at each end; the offline store holds the main road between
    /// them, which bends a few kilometres off the line. The first search finds no road; the ground around
    /// the move is taken from the store (and nothing is asked of the public server), and the road is
    /// looked for once more and drawn dashed, as the owner's drive.
    @Test func aDriveTheKeptAreasCannotJoinIsJoinedAfterTheStoreFillsTheGap() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
        _ = try await Self.area(f, s, "Stubs",
            nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, 20.21, []), (4, 10.013, 20.21, [])],
            ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
        // Alone, the library joins nothing: the network is cut between the ends, which asks for ground.
        let alone = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID)
        #expect(alone.flatMap(LibrarySession.shortestDrawnMeters) == nil)
        #expect(try await s.ownerRoadWantsGround(tripID: tid, movementID: movementID))
        // The store: the main road north, east and back south, 4.4 km off the line at its farthest.
        var roads = Map()
        roads.way(1, [("highway", "primary")], [(10, 10), (50, 10), (50, 210), (10, 210)], firstNode: 100)
        let folder = OfflineRoadStoreTests.Folder()
        let (store, _) = try OfflineRoadStoreTests.build(roads.oplText, in: folder)
        let road = try #require(try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store))
        let option = try #require(road.options.min { $0.path.distanceMeters < $1.path.distanceMeters })
        #expect(option.path.wayIDs.contains(1))
        let pulled = try await s.networkDatasets().filter { $0.title.hasPrefix(LibrarySession.autoMainTitle) }
        #expect(!pulled.isEmpty)
        // Drawn from the pulled ground, dashed, as the owner's mode.
        let line = try #require(try await s.recallPresentation(tripID: tid).map.map.layers.first { $0.roadProposalID == road.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.ownerChoseMode)
        // Pulled once: a second search asks the store for nothing new.
        #expect(try await s.ownerRoadAreasToPull(tripID: tid, movementID: movementID, store: store).isEmpty)
    }

    /// Within one run the cells a store could not read are not read again for the next move, and no
    /// more than the run's cap of cells is taken across its moves; what the cap left is counted.
    @Test func aRunRemembersUnreadableCellsAndCapsItsPulls() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
        _ = try await Self.area(f, s, "Stubs",
            nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, 20.21, []), (4, 10.013, 20.21, [])],
            ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
        var roads = Map()
        roads.way(1, [("highway", "primary")], [(10, 10), (50, 10), (50, 210), (10, 210)], firstNode: 100)
        let folder = OfflineRoadStoreTests.Folder()
        let (store, _) = try OfflineRoadStoreTests.build(roads.oplText, in: folder)
        let ring = try await s.ownerRoadAreasToPull(tripID: tid, movementID: movementID, store: store)
        #expect(ring.count > 1)
        // The store's file goes away (its drive unplugged): the cells it could not read are remembered
        // for the run, and the next move of the run reads none of them again.
        let moved = store.url.deletingLastPathComponent().appending(path: "gone.sqlite")
        try FileManager.default.moveItem(at: store.url, to: moved)
        let run = LibrarySession.OwnerPullRun()
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: run)
        #expect(!run.failed.isEmpty)
        let pulled = run.pulled
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: run)
        #expect(run.pulled == pulled)
        // Back, with a cap of one cell: one is taken, the rest are counted as skipped.
        try FileManager.default.moveItem(at: moved, to: store.url)
        let capped = LibrarySession.OwnerPullRun(mostCells: 1)
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: capped)
        #expect(capped.pulled == 1 && capped.skipped == ring.count - 1)
    }

    /// A long drive's road saved under the automatic rules that drew nothing (a row from before the
    /// owner's rules, or the plan's own) lists the move once; the owner's search saves its row under its
    /// own rules, never taking the automatic row for its own, and the move is not listed again though
    /// that search drew nothing either, so the next open does not repeat it.
    @Test func anUndrawnLongDriveIsLookedForOnceUnderTheOwnersRules() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
        _ = try await Self.area(f, s, "Stubs",
            nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, 20.21, []), (4, 10.013, 20.21, [])],
            ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID: tid, movementID: movementID)
        let assignment = try #require(plan.assignments.first { $0.task.movementID == movementID })
        let lead = try #require(assignment.datasetIDs.first)
        let automatic = try #require(try await s.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: lead, tasks: [assignment.task]).first)
        #expect(automatic.joinedAreasVersion == RecallRegionalRoadSources.joinedVersion && LibrarySession.shortestDrawnMeters(automatic) == nil)
        #expect(try await s.movesMissingOwnerRoad(tripID: tid) == [movementID])
        #expect(try await s.proposeOwnerRoad(tripID: tid, movementID: movementID).flatMap(LibrarySession.shortestDrawnMeters) == nil)
        let rows = try await s.roadProposals(for: [movementID])
        let owner = try #require(rows.first { $0.joinedAreasVersion == RecallRegionalRoadSources.ownerJoinedVersion })
        #expect(owner.requestSignature != automatic.requestSignature)
        #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
    }

    /// A move whose road drew nothing while cells of its ring in the store were left unread (past the
    /// run's cap, or the store's file gone) is looked for again on the next open, and is no longer once a
    /// run took the rest; a move whose ring was read whole and still cannot be joined is not looked for again.
    @Test func aMoveWhoseRingWasLeftUnreadIsLookedForAgain() async throws {
        func gap(_ f: ArchiveFixture, joined: Bool) async throws -> (LibrarySession, UUID, UUID, OfflineRoadStore, OfflineRoadStoreTests.Folder) {
            let (s, tid, movementID) = try await Self.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
            _ = try await Self.area(f, s, "Stubs",
                nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, 20.21, []), (4, 10.013, 20.21, [])],
                ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
            var roads = Map()
            roads.way(1, [("highway", "primary")], joined ? [(10, 10), (50, 10), (50, 210), (10, 210)] : [(10, 10), (50, 10), (50, 60)], firstNode: 100)
            let folder = OfflineRoadStoreTests.Folder()
            let (store, _) = try OfflineRoadStoreTests.build(roads.oplText, in: folder)
            return (s, tid, movementID, store, folder)
        }
        // The store's file gone: its cells could not be read, so the move is listed again, and drawn
        // once the file is back.
        do {
            let f = try ArchiveFixture(); defer { f.clean() }
            let (s, tid, movementID, store, folder) = try await gap(f, joined: true); _ = folder
            let gone = store.url.deletingLastPathComponent().appending(path: "gone.sqlite")
            try FileManager.default.moveItem(at: store.url, to: gone)
            let run = LibrarySession.OwnerPullRun()
            let first = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: run)
            #expect(first.flatMap(LibrarySession.shortestDrawnMeters) == nil && !run.failed.isEmpty)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid) == [movementID])
            try FileManager.default.moveItem(at: gone, to: store.url)
            #expect(try await s.proposeMissingOwnerRoads(tripID: tid, pullingFrom: store).contains { LibrarySession.shortestDrawnMeters($0) != nil })
            #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
        }
        // Past the run's cap: listed again; once a run has read the whole ring and the store's road still
        // does not join the ends, it is not looked for again.
        do {
            let f = try ArchiveFixture(); defer { f.clean() }
            let (s, tid, movementID, store, folder) = try await gap(f, joined: false); _ = folder
            let capped = LibrarySession.OwnerPullRun(mostCells: 1)
            let first = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: capped)
            #expect(first.flatMap(LibrarySession.shortestDrawnMeters) == nil && capped.skipped > 0)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid) == [movementID])
            // Said again only when it changes, as a row added under a new id.
            let saved = try await s.roadProposals(for: [movementID]).count
            try await s.markOwnerGround(tripID: tid, movementID: movementID, unread: true)
            #expect(try await s.roadProposals(for: [movementID]).count == saved)
            try await s.markOwnerGround(tripID: tid, movementID: movementID, unread: false)
            try await s.markOwnerGround(tripID: tid, movementID: movementID, unread: false)
            #expect(try await s.roadProposals(for: [movementID]).count == saved + 1)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
            try await s.markOwnerGround(tripID: tid, movementID: movementID, unread: true)
            #expect(try await s.roadProposals(for: [movementID]).count == saved + 2)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid) == [movementID])
            let run = LibrarySession.OwnerPullRun()
            let road = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: run)
            #expect(road.flatMap(LibrarySession.shortestDrawnMeters) == nil && run.pulled > 0 && run.skipped == 0 && run.failed.isEmpty)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
            #expect(try await s.proposeMissingOwnerRoads(tripID: tid, pullingFrom: store).isEmpty)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
        }
        // Left unread, and drawn since over an area that joins its ends: not listed, and a search that
        // finds the drawn road writes nothing over it.
        do {
            let f = try ArchiveFixture(); defer { f.clean() }
            let (s, tid, movementID, store, folder) = try await gap(f, joined: false); _ = folder
            _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: .init(mostCells: 1))
            #expect(try await s.movesMissingOwnerRoad(tripID: tid) == [movementID])
            _ = try await Self.area(f, s, "Through", nodes: [(1, 10.01, 20.0, []), (2, 10.01, 20.22, [])],
                ways: [(30, [("highway", "primary")], [1, 2])])
            #expect(try await s.proposeOwnerRoad(tripID: tid, movementID: movementID).flatMap(LibrarySession.shortestDrawnMeters) != nil)
            #expect(try await s.movesMissingOwnerRoad(tripID: tid).isEmpty)
            let saved = try await s.roadProposals(for: [movementID]).count
            _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID, pullingFrom: store, run: .init(mostCells: 1))
            #expect(try await s.roadProposals(for: [movementID]).count == saved)
        }
    }

    /// A road the owner's search saved moved a photo onto the neighbouring way: the map takes that move
    /// from it, not from the automatic road saved before it for the same move and mode, though the owner's
    /// road was asked under its rules and each end's own radius. An automatic road alone keeps its moves.
    @Test func theOwnersRoadGivesTheMovesItMadeOverAnOlderAutomaticOne() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await Self.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
        _ = try await Self.area(f, s, "Stubs",
            nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, 20.21, []), (4, 10.013, 20.21, [])],
            ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID)
        let rows = try await s.roadProposals(for: [movementID])
        let automatic = try #require(rows.first { $0.joinedAreasVersion == RecallRegionalRoadSources.joinedVersion })
        let owner = try #require(rows.last { $0.joinedAreasVersion == RecallRegionalRoadSources.ownerJoinedVersion })
        #expect(automatic.ownerRequestDigest == nil && owner.ownerRequestDigest?.contains(RecallRegionalRoadSources.ownerJoinedVersion) == true)
        let workspace = try await s.tripWorkspace(tripID: tid)
        let analysis = try #require(workspace.analysis)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let photo = try #require(owner.points.first)
        func moved(_ row: RoadRouteProposal, by degrees: Double) throws -> RoadRouteProposal {
            var row = row
            row.positionAdjustments = [RoadPositionAdjustment(observationID: photo.id, recorded: photo.coordinate,
                placed: try GeoCoordinate(latitude: photo.coordinate.latitude + degrees, longitude: photo.coordinate.longitude))]
            return row
        }
        let older = try moved(automatic, by: 0.0001), newer = try moved(owner, by: 0.0002)
        func placed(_ saved: [RoadRouteProposal]) async throws -> GeoCoordinate? {
            try await s.roadPositionAdjustments(analysis: analysis, observations: byID, trustedPhotoIDs: [], saved: saved)[movementID]?[.driving]?[photo.id]
        }
        #expect(try await placed([older, newer]) == newer.positionAdjustments?.first?.placed)
        #expect(try await placed([older]) == older.positionAdjustments?.first?.placed)
        // An owner's search that drew nothing and moved nothing leaves the older road's moves standing.
        var undrawn = owner; undrawn.positionAdjustments = nil
        #expect(owner.options.isEmpty)
        #expect(try await placed([older, undrawn]) == older.positionAdjustments?.first?.placed)
        // An owner's road whose ends were each joined within their own radius is asked under those too.
        let h = PhotoGPSEvidenceTests()
        let g = try ArchiveFixture(); defer { g.clean() }
        _ = try h.photo(g, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (1, 0))
        _ = try h.photo(g, "W.jpg", time: "2026:06:14 10:20:00", coordinate: (1, 0.2), horizontalError: 1_500)
        _ = try h.photo(g, "B.jpg", time: "2026:06:14 10:40:00", coordinate: (1, 0.4))
        let (w, trip) = try await h.trip(g), wid = trip.trip.id
        let wideAnalysis = try await w.analyzeTrip(tripID: wid, includePhotoGPS: true)
        let wideSpace = try await w.tripWorkspace(tripID: wid)
        let wide = try #require(wideSpace.observations.first { ($0.accuracyMeters ?? 0) > 200 })
        let move = try #require(wideAnalysis.movements.first { $0.pointIDs.count == 2 && $0.pointIDs.last == wide.id })
        _ = try await w.reviewTripCandidate(tripID: wid, analysisID: wideAnalysis.id, candidateID: move.id,
            decision: .accepted, title: "차량", mode: .road, reason: "직접 고름")
        _ = try await Self.area(g, w, "Road", nodes: [(1, 1.0, 0.0, []), (2, 1.003, 0.1, []), (3, 1.0063, 0.2, [])],
            ways: [(20, [("highway", "primary")], [1, 2, 3])])
        let road = try #require(try await w.proposeOwnerRoad(tripID: wid, movementID: move.id))
        #expect(road.ownerRequestDigest?.contains("|snap:") == true)
        let start = try #require(road.points.first)
        var shifted = road
        shifted.positionAdjustments = [RoadPositionAdjustment(observationID: start.id, recorded: start.coordinate,
            placed: try GeoCoordinate(latitude: start.coordinate.latitude + 0.0001, longitude: start.coordinate.longitude))]
        let wideByID = Dictionary(uniqueKeysWithValues: wideSpace.observations.map { ($0.id, $0) })
        let found = try await w.roadPositionAdjustments(analysis: wideAnalysis, observations: wideByID, trustedPhotoIDs: [], saved: [shifted])
        #expect(found[move.id]?[.driving]?[start.id] == shifted.positionAdjustments?.first?.placed)
    }

    /// The ring of a long move reaches past the 15 km margin every hop gets, in cells of a fixed grid that
    /// each keep within the largest area fetched, nearest the line first and bounded in number.
    @Test func theOwnerRingWidensWithTheMoveAndStaysBounded() throws {
        let from = try GeoCoordinate(latitude: 10, longitude: 20), to = try GeoCoordinate(latitude: 10, longitude: 21.8)
        let meters = GeoMath.distance(from, to)
        #expect(OpenStreetMapAreas.ownerRingMargin(meters, latitude: 10) > OpenStreetMapAreas.mainRoadMargin(meters, latitude: 10))
        let ring = OpenStreetMapAreas.ownerRoadRing(from: from, to: to)
        #expect(!ring.isEmpty && ring.count <= OpenStreetMapAreas.mostOwnerRingCells)
        #expect(ring.allSatisfy { !$0.allStreets && $0.box.height <= OpenStreetMapAreas.largestMainRoadDegrees && $0.box.width <= OpenStreetMapAreas.largestMainRoadDegrees })
        #expect(ring.contains { $0.box.contains(from) } && ring.contains { $0.box.contains(to) })
        // A cell 40 km north of the line: past the 15 km margin, within the ring; the next row, 55 km off, is not.
        let north = try GeoCoordinate(latitude: 10.36, longitude: 20.9)
        #expect(ring.contains { $0.box.contains(north) } && !ring.contains { $0.box.south >= 10.5 })
        // A short move keeps its every street and gets no ring; the same cells come back each time.
        #expect(OpenStreetMapAreas.ownerRoadRing(from: from, to: try GeoCoordinate(latitude: 10, longitude: 20.02)).isEmpty)
        #expect(OpenStreetMapAreas.ownerRoadRing(from: from, to: to) == ring)
        // Widened for a second try, half the move wide: it takes in the cells 55 km off, still bounded.
        let wide = OpenStreetMapAreas.ownerRoadRing(from: from, to: to, widened: true)
        #expect(wide.count > ring.count && wide.count <= OpenStreetMapAreas.mostOwnerRingCells && wide.contains { $0.box.south >= 10.5 })
    }
}
