import Foundation
import Testing
@testable import JourneyCore

/// The route-first matcher wired into the library's route computation. Every road and position is
/// made up: a straight road along the equator, one degree east, with photos beside it.
struct RouteFirstWiringTests {
    // MARK: Fixtures

    /// A two-way road along latitude 0 from `west` to `east` (degrees of longitude), a node every 0.002°.
    static func road(from west: Double = 1.000, to east: Double = 1.060, way: Int = 10, firstNode: Int = 1) -> String {
        let count = Int(((east - west) / 0.002).rounded()) + 1
        let nodes = (0..<count).map { "<node id='\(firstNode + $0)' lat='0' lon='\(String(format: "%.4f", west + Double($0) * 0.002))'/>" }.joined()
        let refs = (0..<count).map { "<nd ref='\(firstNode + $0)'/>" }.joined()
        return nodes + "<way id='\(way)'>\(refs)<tag k='highway' v='secondary'/></way>"
    }
    static func osm(_ body: String) -> String { "<osm>" + body + "</osm>" }

    struct Trip {
        let fixture: ArchiveFixture
        let session: LibrarySession
        let tripID: UUID
        let analysis: TripAnalysis
        let files: [URL]
        var database: Database { get throws { try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false) } }
        func insert(_ proposal: RoadRouteProposal) throws {
            try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,'roadProposal',?)",
                [.text(proposal.id.uuidString), .data(try JSONEncoder().encode(proposal))])
        }
        func rows() async throws -> [RoadRouteProposal] { try await session.routingSnapshot().proposals }
        func slices() async throws -> [RoadRouteProposal] { try await rows().filter(\.isRouteFirst) }
        func layers(automatic: Bool = true, fallback: RouteFirstRoads.Fallback = .earlierRoad) async throws -> [RecallMapLayer] {
            let workspace = try await session.tripWorkspace(tripID: tripID)
            let modes = try await session.acceptedRecallMovementModes(workspace: workspace)
            return try await session.recallRoadCandidateLayers(workspace: workspace, acceptedModes: modes,
                automaticChoice: automatic, routeFirstFallback: fallback)
        }
        func observations() async throws -> [TrackObservation] {
            try await session.tripWorkspace(tripID: tripID).observations.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
        }
        func importArea(_ xml: String, named name: String) async throws -> NetworkDataset {
            let file = fixture.root.appendingPathComponent(name)
            try Data(xml.utf8).write(to: file)
            return try await session.importNetwork(at: file, origin: .synthetic)
        }
        /// The road matched for each movement alone, as the route computation saved them before.
        func movementRoads(in area: NetworkDataset) async throws -> [RoadRouteProposal] {
            let tasks = try RecallRoadRoutingPlan(workspace: await session.tripWorkspace(tripID: tripID)).tasks
            return try await session.proposeRecallRoadRoutes(tripID: tripID, datasetID: area.id, tasks: tasks)
        }
    }

    /// Photos `seconds` after midnight at degrees of latitude and longitude, in a new library.
    /// `camera` names the device of each photo by its time.
    static func trip(_ photos: [(seconds: Int, latitude: Double, longitude: Double)],
                     camera: (Int) -> String = { _ in "Synthetic camera" }) async throws -> Trip {
        let fixture = try ArchiveFixture()
        let helper = PhotoGPSEvidenceTests()
        var files: [URL] = []
        for (index, photo) in photos.enumerated() {
            let time = String(format: "2026:06:14 %02d:%02d:%02d", photo.seconds / 3600, photo.seconds / 60 % 60, photo.seconds % 60)
            files.append(try helper.photo(fixture, String(format: "P%02d.jpg", index), time: time, coordinate: (photo.latitude, photo.longitude),
                camera: camera(photo.seconds)))
        }
        let (session, trip) = try await helper.trip(fixture)
        await session.useRoadAccessCache(at: fixture.root.appendingPathComponent("RoadAccess"))
        let analysis = try await session.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        return Trip(fixture: fixture, session: session, tripID: trip.trip.id, analysis: analysis, files: files)
    }

    /// A drive east at 15 m/s, a photo a minute, each recorded 20 m north of the road; with `stale`, the
    /// fourth position is recorded again three seconds later while the car keeps going.
    static func drive(stale: Bool = false, from west: Double = 1.004) -> [(seconds: Int, latitude: Double, longitude: Double)] {
        var photos = (0..<6).map { (seconds: $0 * 60, latitude: 0.00018, longitude: west + Double($0) * 0.0081) }
        if stale { photos.insert((seconds: 183, latitude: 0.00018, longitude: west + 3 * 0.0081), at: 4) }
        return photos
    }

    static func length(_ line: [GeoCoordinate]) -> Double { zip(line, line.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) } }

    /// A road proposal as the per-movement computation saved one, with a path of the given shape.
    static func earlierRoad(_ trip: Trip, movement: MovementCandidate, points: [TrackObservation], area: NetworkDataset,
                            geometry: [GeoCoordinate], mode: RoadMode = .driving, fits: Bool = true) -> RoadRouteProposal {
        let path = NetworkPath(id: UUID(), mode: mode, waypointNodeIDs: [], nodeIDs: [], wayIDs: [], geometry: geometry,
            distanceMeters: length(geometry), matchingCost: 0, minimumDurationUnderProfile: fits ? 1 : 100_000, minimumLegDurations: [], feasibleUnderProfile: fits,
            method: "synthetic earlier road", assumptions: [])
        var proposal = RoadRouteProposal(id: UUID(), tripID: trip.tripID, analysisID: trip.analysis.id, analysisSignature: trip.analysis.inputSignature,
            movementID: movement.id, datasetID: area.id, datasetDigest: area.contentDigest, mode: mode, maximumSnapDistance: 100,
            requestSignature: "synthetic-earlier-road", points: points, isPartial: false, options: [RoadRouteOption(path: path, snaps: [])],
            unknownReason: nil, createdAt: Date(timeIntervalSince1970: 1_781_400_000))
        if mode == .driving { proposal.drivingTimingVersion = DrivingTimingProfile.version }
        return proposal
    }

    // MARK: One graph for many journeys

    @Test func aSpliceLaysTheSameGraphAsAWholeCopy() throws {
        var roads = RouteFirstTests.motorway()
        roads.way(5, ["highway": "residential"], [(10_000, 0), (10_000, -900), (12_000, -900), (12_000, 0)])
        let index = try RouteFirstMatcher.index(network: roads.network, mode: .driving)
        let shared = try RoadRouter.Navigator(network: index.indexedNetwork, mode: .driving)
        for stops in [[(1_000.0, 4.0), (9_000, 12), (20_000, -6)], [(2_500, 14), (11_000, -880), (12_010, -300), (27_000, 10)], [(500, 2), (600, 3)]] {
            let coordinates = stops.map { RouteFirstTests.Roads.coordinate($0.0, $0.1) }
            let radii = Dictionary(uniqueKeysWithValues: coordinates.indices.map { ($0, 250.0) })
            let whole = try index.attach(coordinates, maximumDistance: 80, wideningWays: radii, limit: 6)
            let splice = try index.splice(coordinates, maximumDistance: 80, wideningWays: radii, limit: 6)
            #expect(whole.snaps == splice.snaps)
            let rebuilt = try RoadRouter.Navigator(network: whole.network, mode: .driving)
            let laid = try shared.spliced(splice)
            // Told it is cancelled, as a rung on a helper thread is for its task: both stop.
            #expect(throws: CancellationError.self) {
                try index.splice(coordinates, maximumDistance: 80, wideningWays: radii, limit: 6, isCancelled: { true })
            }
            #expect(!splice.ways.isEmpty)
            #expect(throws: CancellationError.self) { try shared.spliced(splice, isCancelled: { true }) }
            #expect(rebuilt.fastest == laid.fastest)
            let choices = whole.snaps.map { group in Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
            for objective in [RoadRouter.Navigator.Objective.time, .distance] {
                let a = try rebuilt.route(through: choices, objective: objective, reversalMeters: 300, maximumVisitedStates: 400_000)
                let b = try laid.route(through: choices, objective: objective, reversalMeters: 300, maximumVisitedStates: 400_000)
                #expect(a != nil && a?.nodeIDs == b?.nodeIDs && a?.wayIDs == b?.wayIDs && a?.edgeMeters == b?.edgeMeters
                    && a?.edgeSeconds == b?.edgeSeconds && a?.chosen == b?.chosen && a?.cost == b?.cost)
                #expect(a?.nodeIDs.compactMap(rebuilt.coordinate) == b?.nodeIDs.compactMap(laid.coordinate))
            }
        }
    }

    @Test func theDriverGivesWhatOneMatchGives() throws {
        var points = RouteFirstTests.drive(count: 8)
        points.insert(RouteFirstTests.photo(100, at: 63, 2_800, 3), at: 4)
        let network = RouteFirstTests.motorway().network
        let journey = try RouteFirstTests.onlyJourney(points)
        let alone = try RouteFirstMatcher.match(journey, index: RouteFirstMatcher.index(network: network, mode: .driving))
        var driver = RouteFirstDriver<String>([journey])
        var built = 0
        var prepared: [RouteFirstMode: RouteFirstMatcher.Prepared] = [:]
        while !driver.isFinished {
            try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in
                if let held = prepared[mode] { return held }
                built += 1
                let made = try RouteFirstMatcher.prepare(network: network, mode: mode)
                prepared[mode] = made
                return made
            })
        }
        let result = try #require(driver.results[journey.id])
        #expect(driver.journeys.map(\.id) == [journey.id] && built == 1 && driver.sources[journey.id] == "roads")
        #expect(result.isConfident && result.route?.geometry == alone.route?.geometry && result.placements == alone.placements)
        let movement = RouteFirstTests.movement(Array(points[2...5]))
        #expect(driver.journey(holding: movement, firstPoint: points[2])?.id == journey.id)
        let piece = try #require(result.piece(for: movement))
        #expect(piece.minimumSeconds > 0 && piece.minimumSeconds <= 80)
        // Roads that cannot be read are passed over: the journey has no result, and nothing throws.
        var blind = RouteFirstDriver<String>([journey])
        try blind.step(offered: { _, _ in ["gone"] }, prepared: { _, _ in nil })
        #expect(blind.isFinished && blind.results.isEmpty && blind.counters.noNetworkJourneys == 1)
    }

    /// The driver taken to the end over the motorway, every journey offered the same roads.
    static func driven(_ journeys: [RouteFirstJourney]) throws -> RouteFirstDriver<String> {
        let network = RouteFirstTests.motorway().network
        var driver = RouteFirstDriver<String>(journeys)
        var prepared: [RouteFirstMode: RouteFirstMatcher.Prepared] = [:]
        while !driver.isFinished {
            try driver.step(offered: { _, _ in ["roads"] }, prepared: { _, mode in
                if let held = prepared[mode] { return held }
                let made = try RouteFirstMatcher.prepare(network: network, mode: mode)
                prepared[mode] = made
                return made
            })
        }
        return driver
    }

    @Test func aMovementThatBeginsOnABurstAtAStayExitStillHasItsSlice() throws {
        // Ten minutes at one spot, left on the later photo of a burst taken in one second; the movement
        // begins on the earlier one, which the journey does not hold.
        var points = (0...10).map { RouteFirstTests.photo(100 + $0, at: Double($0) * 60, 1_000, 3) }
        let burst = RouteFirstTests.photo(111, at: 601, 1_000, 3)
        let drive = RouteFirstTests.drive(from: 1_600, count: 6, at: 621)
        let stay = RouteFirstTests.visit(points + [burst])
        points += [burst] + drive
        let plan = RouteFirstJourneys.plan(observations: points, visits: [stay], ownerPositions: [])
        let journey = try #require(plan.journeys.first { $0.points.contains(drive[0]) })
        #expect(journey.start.observation.id == burst.id && !journey.points.contains(points[10]))
        let driver = try Self.driven(plan.journeys)
        #expect(driver.results[journey.id]?.isConfident == true)
        let movement = RouteFirstTests.movement([points[10]] + drive)
        #expect(driver.journey(holding: movement, firstPoint: points[10])?.id == journey.id)
        let held = try #require(driver.slice(of: movement, firstPoint: points[10]))
        let piece = try #require(held.piece)
        #expect(held.first.id == journey.id && held.last.id == journey.id && piece.movementID == movement.id)
        #expect(abs(piece.distanceMeters - 3_600) < 60 && piece.geometry.count >= 2)
    }

    @Test func aMovementCutAtItsMiddlePhotoByTwoConfidentJourneysHasOneSlice() throws {
        let points = RouteFirstTests.drive(count: 9)
        let whole = try RouteFirstTests.onlyJourney(points)
        let before = try #require(whole.between(points[0].id, points[4].id, id: 0))
        let after = try #require(whole.between(points[4].id, points[8].id, id: 1))
        let driver = try Self.driven([before, after])
        #expect(driver.results.values.allSatisfy(\.isConfident) && driver.results.count == 2)
        let movement = RouteFirstTests.movement(Array(points[3...5]))
        // Neither journey holds the movement whole.
        #expect(driver.journey(holding: movement, firstPoint: points[3]) == nil)
        let parts = try #require(driver.parts(holding: movement, firstPoint: points[3]))
        #expect(parts.map(\.journey.id) == [0, 1] && parts[0].to == points[4].id && parts[1].from == points[4].id)
        let held = try #require(driver.slice(of: movement, firstPoint: points[3]))
        let piece = try #require(held.piece)
        #expect(held.first.id == 0 && held.last.id == 1 && piece.movementID == movement.id)
        // One line, 1.2 km from the first photo to the last, joined at the shared photo.
        #expect(abs(piece.distanceMeters - 1_200) < 30)
        #expect(abs(Self.length(piece.geometry) - piece.distanceMeters) < 5)
        #expect(Set(piece.placements.map(\.observationID)) == Set(movement.pointIDs) && piece.placements.count == 3)
        // The whole journey's own slice of the same movement is the same road.
        let alone = try Self.driven([whole])
        let single = try #require(alone.slice(of: movement, firstPoint: points[3])?.piece)
        #expect(abs(single.distanceMeters - piece.distanceMeters) < 30)
        // A movement whose part has no confident road is held by none of them.
        var blind = RouteFirstDriver<String>([before, after])
        try blind.step(offered: { _, _ in ["gone"] }, prepared: { _, _ in nil })
        #expect(blind.parts(holding: movement, firstPoint: points[3]) == nil)
    }

    // MARK: Saved roads and the map's choice

    @Test func journeyRoadsAreSavedAndDrawnBeforeEachMovementsOwnRoad() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let earlier = try await trip.movementRoads(in: area)
        #expect(earlier.contains { $0.options.contains { $0.path.feasibleUnderProfile == true } })
        let before = try await trip.layers()
        #expect(!before.isEmpty && before.allSatisfy { layer in earlier.contains { $0.id == layer.roadProposalID } })

        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.confidentJourneys == 1 && summary.pieces >= 1 && summary.unrouted == 0 && !summary.alreadyCurrent && !summary.abandoned)
        let slices = try await trip.slices()
        #expect(slices.count == summary.pieces && summary.rowsWritten == slices.count)
        #expect(slices.allSatisfy { $0.mode == .driving && $0.hasCurrentTiming && $0.options.count == 1 && $0.unknownReason == nil })
        // Earlier roads stay in the library; they are only no longer the first choice.
        let rows = try await trip.rows()
        #expect(earlier.allSatisfy(rows.contains))
        let after = try await trip.layers()
        #expect(after.count == slices.count && after.allSatisfy { layer in slices.contains { $0.id == layer.roadProposalID } })
        // Drawn as the road guess the map already has: an unreviewed (dashed) line, never an observed one.
        #expect(after.allSatisfy { $0.kind == .unreviewedHypothesis && $0.roadMode == .driving && $0.geometry.count >= 2 })
        // The slices of one journey join end to end and add up to its road: 4.5 km between the first and last photo.
        let ordered = after.sorted { $0.start < $1.start }
        for (a, b) in zip(ordered, ordered.dropFirst()) where a.end == b.start {
            #expect(GeoMath.distance(a.geometry[a.geometry.count - 1], b.geometry[0]) < 1)
        }
        #expect(abs(ordered.reduce(0.0) { $0 + Self.length($1.geometry) } - 4_503) < 30)
        // Reading the roads as they were chosen before leaves the slices out.
        let old = try await trip.layers(automatic: false)
        #expect(!old.isEmpty && old.allSatisfy { layer in earlier.contains { $0.id == layer.roadProposalID } })
        // The whole presentation draws the same lines.
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map.map
        #expect(Set(map.layers.compactMap(\.roadProposalID)) == Set(slices.map(\.id)))
        #expect(try trip.database.scalar("PRAGMA quick_check") == "ok")
    }

    @Test func placesAreSavedAsInferredMovesAndRecordedPositionsStay() async throws {
        let trip = try await Self.trip(Self.drive(stale: true)); defer { trip.fixture.clean() }
        let digests = try trip.files.map { try FileDigest.sha256(of: $0) }
        let recorded = try await trip.observations()
        let photos = try await trip.session.tripWorkspace(tripID: trip.tripID).photos
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.confidentJourneys == 1 && summary.photosPlacedByTime >= 1)
        // Nothing recorded has changed: not the observations, the photos' positions or the files.
        #expect(try await trip.observations() == recorded)
        #expect(try await trip.session.tripWorkspace(tripID: trip.tripID).photos == photos)
        #expect(try trip.files.map { try FileDigest.sha256(of: $0) } == digests)

        let moves = try await trip.slices().flatMap { $0.positionAdjustments ?? [] }
        let byObservation = Dictionary(grouping: moves, by: \.observationID)
        // Every photo of the drive has a place on the road, the same from each movement that holds it.
        #expect(Set(byObservation.keys) == Set(recorded.map(\.id)))
        #expect(byObservation.values.allSatisfy { group in group.allSatisfy { $0.placed == group[0].placed && $0.basis == group[0].basis } })
        let stale = try #require(byObservation[recorded[4].id]?.first)
        #expect(recorded[4].coordinate == recorded[3].coordinate && stale.basis == .timeInterpolated && stale.recorded == recorded[4].coordinate)
        // Three seconds at 15 m/s past the position it repeats, 20 m south onto the road.
        #expect(abs(GeoMath.distance(stale.placed, try #require(byObservation[recorded[3].id]?.first).placed) - 45) < 10)
        for move in moves where move.basis != .timeInterpolated {
            #expect([.anchor, .projected, .via].contains(move.basis) && move.movedMeters <= 100 && abs(move.movedMeters - 20) < 5)
            #expect(abs(move.placed.latitude) < 1e-6)
        }
        // The map stands each photo on the drawn road and keeps the recorded position beside it.
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(map.photoPositionAdjustments.count == recorded.count)
        for point in recorded {
            let shown = try #require(point.recallPhotoID.flatMap { map.photoPositionAdjustments[$0] })
            #expect(shown.recorded == point.coordinate && byObservation[shown.observationID]?.first?.placed == shown.placed)
        }
    }

    @Test func aPhotoTheOwnerTrustsIsPassedAndNotMoved() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let recorded = try await trip.observations()
        let first = try await trip.slices()
        #expect(first.flatMap { $0.positionAdjustments ?? [] }.contains { $0.observationID == recorded[2].id })
        // Trusting a photo as recorded keeps the roads drawn; the photo itself goes back to where it recorded
        // at once, and the others stay on the line.
        try await trip.session.choosePhotoPlacement(tripID: trip.tripID, photoID: try #require(recorded[2].recallPhotoID), choice: .recorded)
        #expect(try await Set(trip.layers().compactMap(\.roadProposalID)) == Set(first.filter { !$0.options.isEmpty }.map(\.id)))
        let held = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(held.photoPositionAdjustments[try #require(recorded[2].recallPhotoID)] == nil)
        #expect(held.photoPositionAdjustments[try #require(recorded[1].recallPhotoID)] != nil)
        // The next computation plans the journeys again, through the trusted position.
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(!summary.alreadyCurrent && summary.confidentJourneys == 1 && summary.rowsWritten >= 1)
        let current = try await trip.slices().filter { slice in !first.contains { $0.id == slice.id } }
        #expect(!current.isEmpty && !current.flatMap { $0.positionAdjustments ?? [] }.contains { $0.observationID == recorded[2].id })
        let layers = try await trip.layers()
        #expect(!layers.isEmpty && layers.allSatisfy { layer in current.contains { $0.id == layer.roadProposalID } })
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(map.photoPositionAdjustments[try #require(recorded[2].recallPhotoID)] == nil)
        #expect(map.photoPositionAdjustments[try #require(recorded[1].recallPhotoID)] != nil)
    }

    @Test func anOwnersReviewAndAnOwnersModeStillWin() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let earlier = try await trip.movementRoads(in: area)
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let slices = try await trip.slices()
        let slice = try #require(slices.first)
        // The owner accepts the road matched for the movement alone: it is the one drawn, reviewed.
        let chosen = try #require(earlier.first { $0.movementID == slice.movementID && $0.options.contains { $0.path.feasibleUnderProfile == true } })
        let option = try #require(chosen.options.first { $0.path.feasibleUnderProfile == true })
        try await trip.session.reviewRoadRoute(proposalID: chosen.id, pathID: option.id, reason: "Synthetic review")
        #expect(try await !trip.layers().contains { $0.movementID == slice.movementID })
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map.map
        #expect(map.layers.contains { $0.roadProposalID == chosen.id && $0.kind == .reviewedHypothesis })
        #expect(!map.layers.contains { $0.roadProposalID == slice.id })
        // Matching again changes nothing about that.
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        #expect(try await !trip.layers().contains { $0.movementID == slice.movementID })
    }

    @Test func aMovementTheOwnerSaysWasWalkedDoesNotDrawTheDrive() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let driven = try await trip.slices()
        let slice = try #require(driven.first)
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: slice.movementID,
            decision: .accepted, title: "Synthetic", mode: .walking, reason: "Synthetic mode")
        // The owner's mode is part of what the journeys are planned from: the drive is no longer a choice.
        #expect(try await !trip.layers().contains { layer in driven.contains { $0.id == layer.roadProposalID } })
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let layers = try await trip.layers()
        #expect(!layers.contains { $0.movementID == slice.movementID && $0.roadMode == .driving })
    }

    @Test func aWrinkledEarlierRoadNeverStandsIn() async throws {
        // Two hops an hour apart, each a 15-minute walk of 890 m.
        let trip = try await Self.trip([(0, 0.00018, 1.004), (900, 0.00018, 1.012), (4_500, 0.00018, 1.030), (5_400, 0.00018, 1.038)])
        defer { trip.fixture.clean() }
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let points = try await trip.observations()
        let byID = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })
        let hops = trip.analysis.movements.filter { $0.pointIDs.count == 2 && $0.pointIDs.allSatisfy { byID[$0] != nil } }
            .filter { GeoMath.distance(byID[$0.pointIDs[0]]!.coordinate, byID[$0.pointIDs[1]]!.coordinate) < 1_000 }
        try #require(hops.count == 2)
        func ends(_ hop: MovementCandidate) -> [TrackObservation] { hop.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp } }
        // The first hop has a direct road; the second a road that goes 1.1 km north and back.
        let direct = Self.earlierRoad(trip, movement: hops[0], points: ends(hops[0]), area: area, geometry: ends(hops[0]).map(\.coordinate), mode: .walking)
        let far = ends(hops[1])
        let detour = Self.earlierRoad(trip, movement: hops[1], points: far, area: area,
            geometry: [far[0].coordinate, try GeoCoordinate(latitude: 0.010, longitude: 1.034), far[1].coordinate], mode: .walking)
        #expect(RouteFirstRoads.isWrinkle(roadMeters: Self.length(detour.options[0].path.geometry), straightMeters: RouteFirstRoads.straightMeters(far)))
        try trip.insert(direct); try trip.insert(detour)
        // As the roads were chosen before, both are drawn; now the wrinkle is not.
        #expect(Set(try await trip.layers(automatic: false).compactMap(\.roadProposalID)) == [direct.id, detour.id])
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [direct.id])
        // The owner comparing the modes of that hop by hand still sees the saved road.
        #expect(try await trip.session.recallRoadModeAlternatives(tripID: trip.tripID, displayedProposalID: detour.id).contains { $0.roadProposalID == detour.id })
        // A journey with no confident road leaves a record with no option. The earlier road stands in for
        // it when it is not a wrinkle; with no fallback, nothing does.
        let workspace = try await trip.session.tripWorkspace(tripID: trip.tripID)
        let inputs = try await trip.session.routeFirstInputs(workspace: workspace, analysis: trip.analysis, parameters: .init()).digest
        func record(_ hop: MovementCandidate, inputs: String) -> RoadRouteProposal {
            RoadRouteProposal(id: UUID(), tripID: trip.tripID, analysisID: trip.analysis.id, analysisSignature: trip.analysis.inputSignature,
                movementID: hop.id, datasetID: area.id, datasetDigest: area.contentDigest, mode: .walking, maximumSnapDistance: 100,
                requestSignature: RouteFirstRoads.signature(inputs: inputs, catalog: "synthetic"), points: ends(hop), isPartial: false,
                options: [], unknownReason: nil, createdAt: Date(timeIntervalSince1970: 1_781_400_100))
        }
        try trip.insert(record(hops[0], inputs: inputs)); try trip.insert(record(hops[1], inputs: inputs))
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [direct.id])
        #expect(try await trip.layers(fallback: .nothing).isEmpty)
        #expect(Set(try await trip.layers(automatic: false).compactMap(\.roadProposalID)) == [direct.id, detour.id])
        // A newer slice that is itself a wrinkle is not drawn either: the earlier road still stands in.
        var stale = record(hops[0], inputs: "other-inputs")
        stale = RoadRouteProposal(id: stale.id, tripID: stale.tripID, analysisID: stale.analysisID, analysisSignature: stale.analysisSignature,
            movementID: stale.movementID, datasetID: stale.datasetID, datasetDigest: stale.datasetDigest, mode: .walking, maximumSnapDistance: 100,
            requestSignature: stale.requestSignature, points: stale.points, isPartial: false,
            options: detour.options, unknownReason: nil, createdAt: stale.createdAt)
        try trip.insert(stale)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [direct.id])
        // The newest row of a movement is the one that counts, whatever inputs it was matched for.
        let current = LibrarySession.currentRouteFirstRows(try await trip.rows())
        #expect(current.count == 2 && current[hops[0].id]?.id == stale.id && current[hops[1].id]?.options.isEmpty == true)
    }

    @Test func aShortRoadThatPivotsWhereNoPhotoIsIsNotDrawnAutomatically() async throws {
        // Two walks an hour apart, each 335 m in six minutes.
        func at(_ east: Double, _ north: Double) -> (Double, Double) { (0.00018 + north / 111_195, 1.004 + east / 111_195) }
        let a = at(0, 0), b = at(330, -60), c = at(0, 2_000), d = at(330, 1_940)
        let trip = try await Self.trip([(0, a.0, a.1), (360, b.0, b.1), (4_000, c.0, c.1), (4_360, d.0, d.1)])
        defer { trip.fixture.clean() }
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let points = try await trip.observations()
        let byID = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })
        let hops = trip.analysis.movements.filter { $0.pointIDs.count == 2 && $0.pointIDs.allSatisfy { byID[$0] != nil } }
            .filter { GeoMath.distance(byID[$0.pointIDs[0]]!.coordinate, byID[$0.pointIDs[1]]!.coordinate) < 1_000 }
        try #require(hops.count == 2)
        func ends(_ hop: MovementCandidate) -> [TrackObservation] { hop.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp } }
        func line(_ points: [(Double, Double)], north: Double) throws -> [GeoCoordinate] {
            try points.map { let p = at($0.0, $0.1 + north); return try GeoCoordinate(latitude: p.0, longitude: p.1) }
        }
        // The first walk's road bends round a fork at 113° 105 m from both photos; the second turns a 90° block corner.
        let fork = Self.earlierRoad(trip, movement: hops[0], points: ends(hops[0]), area: area,
            geometry: try line([(0, 0), (140, -140), (170, -66), (330, -66)], north: 0), mode: .walking)
        let block = Self.earlierRoad(trip, movement: hops[1], points: ends(hops[1]), area: area,
            geometry: try line([(0, 0), (0, -60), (330, -60)], north: 2_000), mode: .walking)
        try trip.insert(fork); try trip.insert(block)
        #expect(Set(try await trip.layers(automatic: false).compactMap(\.roadProposalID)) == [fork.id, block.id])
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [block.id])
        // The owner comparing the modes of that hop by hand still sees it, and so does the owner's own mode.
        #expect(try await trip.session.recallRoadModeAlternatives(tripID: trip.tripID, displayedProposalID: fork.id).contains { $0.roadProposalID == fork.id })
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: hops[0].id,
            decision: .accepted, title: "Synthetic", mode: .walking, reason: "Synthetic mode")
        #expect(Set(try await trip.layers().compactMap(\.roadProposalID)) == [fork.id, block.id])
    }

    @Test func aSliceThatPivotsIsNotDrawnButAShortLoopBetweenPlacedPhotosIs() async throws {
        // Two walks an hour apart: 335 m in six minutes, then 100 m in two.
        func at(_ east: Double, _ north: Double) -> (Double, Double) { (0.00018 + north / 111_195, 1.004 + east / 111_195) }
        let a = at(0, 0), b = at(330, -60), c = at(0, 2_000), d = at(100, 2_000)
        let trip = try await Self.trip([(0, a.0, a.1), (360, b.0, b.1), (4_000, c.0, c.1), (4_120, d.0, d.1)])
        defer { trip.fixture.clean() }
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let points = try await trip.observations()
        let byID = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })
        let hops = trip.analysis.movements.filter { $0.pointIDs.count == 2 && $0.pointIDs.allSatisfy { byID[$0] != nil } }
            .filter { GeoMath.distance(byID[$0.pointIDs[0]]!.coordinate, byID[$0.pointIDs[1]]!.coordinate) < 1_000 }
            .sorted { $0.start < $1.start }
        try #require(hops.count == 2)
        func ends(_ hop: MovementCandidate) -> [TrackObservation] { hop.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp } }
        func line(_ points: [(Double, Double)], north: Double) throws -> [GeoCoordinate] {
            try points.map { let p = at($0.0, $0.1 + north); return try GeoCoordinate(latitude: p.0, longitude: p.1) }
        }
        // Slices of journeys other photos stand behind (`RouteFirstRoads.method` names no ends-only route).
        // The first bends round a fork at 113° 105 m from both its photos, drawn with a node every few metres.
        let forkLine = try line([(0, 0), (70, -70), (140, -140), (155, -103), (170, -66), (250, -66), (330, -66)], north: 0)
        let fork = try await Self.slice(trip, hop: hops[0], points: ends(hops[0]), area: area, geometry: forkLine)
        // The second goes 125 m north round a block and back down: 350 m for a 100 m line, 250 m more.
        let loopLine = try line([(0, 0), (0, 125), (100, 125), (100, 0)], north: 2_000)
        let loop = try await Self.slice(trip, hop: hops[1], points: ends(hops[1]), area: area, geometry: loopLine)
        #expect(abs(Self.length(loopLine) - 350) < 5 && RouteFirstRoads.isWrinkle(roadMeters: Self.length(loopLine), straightMeters: 100))
        try trip.insert(fork); try trip.insert(loop)
        // The loop passed the matcher's bound for a stretch between two placed photos and is drawn; the fork
        // is left to its photo order, a dashed line between its two photos.
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [loop.id])
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(!map.map.layers.contains { $0.roadProposalID == fork.id } && map.map.layers.contains { $0.roadProposalID == loop.id })
        // Nor does the same fork matched for the movement alone stand in for the slice.
        let earlier = Self.earlierRoad(trip, movement: hops[0], points: ends(hops[0]), area: area, geometry: forkLine, mode: .walking)
        try trip.insert(earlier)
        #expect(try await trip.layers(fallback: .earlierRoad).compactMap(\.roadProposalID) == [loop.id])
    }

    @Test func aJourneyWithNoRoadLeavesARecordAndTheEarlierRoadOrNothing() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        // The road is cut in two between the third and fourth photo: nothing joins the halves.
        let area = try await trip.importArea(Self.osm(Self.road(from: 1.000, to: 1.022) + Self.road(from: 1.026, to: 1.060, way: 11, firstNode: 100)), named: "Cut.osm")
        _ = area
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.journeys >= 1 && summary.movementsInJourneys >= 1)
        let slices = try await trip.slices()
        #expect(slices.count == summary.movementsInJourneys && slices.filter { $0.options.isEmpty }.count == summary.unrouted)
        // Whatever is drawn is a confident slice; a movement of a journey with no road draws no slice.
        let layers = try await trip.layers()
        #expect(layers.count == summary.pieces)
        #expect(slices.filter { $0.options.isEmpty }.allSatisfy { record in record.unknownReason == nil && !layers.contains { $0.roadProposalID == record.id } })
        // No road crosses the cut.
        for layer in layers {
            let east = layer.geometry.map(\.longitude)
            #expect(!(east.min()! < 1.0221 && east.max()! > 1.0259))
        }
    }

    // MARK: What stays true after the owner or a later run changes something

    /// Two walks of 890 m a quarter of an hour long, an hour apart, beside the road.
    static func twoWalks() async throws -> (trip: Trip, area: NetworkDataset, hops: [MovementCandidate], ends: [[TrackObservation]]) {
        let trip = try await Self.trip([(0, 0.00018, 1.004), (900, 0.00018, 1.012), (4_500, 0.00018, 1.030), (5_400, 0.00018, 1.038)])
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let byID = Dictionary(uniqueKeysWithValues: try await trip.observations().map { ($0.id, $0) })
        let hops = trip.analysis.movements.filter { $0.pointIDs.count == 2 && $0.pointIDs.allSatisfy { byID[$0] != nil } }
            .filter { GeoMath.distance(byID[$0.pointIDs[0]]!.coordinate, byID[$0.pointIDs[1]]!.coordinate) < 1_000 }
            .sorted { $0.start < $1.start }
        try #require(hops.count == 2)
        return (trip, area, hops, hops.map { hop in hop.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp } })
    }

    /// A route-first row as a matching of the trip as it is now would save it.
    static func slice(_ trip: Trip, hop: MovementCandidate, points: [TrackObservation], area: NetworkDataset, geometry: [GeoCoordinate]?,
                      mode: RoadMode = .walking, moves: [RoadPositionAdjustment] = []) async throws -> RoadRouteProposal {
        let workspace = try await trip.session.tripWorkspace(tripID: trip.tripID)
        let inputs = try await trip.session.routeFirstInputs(workspace: workspace, analysis: trip.analysis, parameters: .init()).digest
        let options = geometry.map { [RoadRouteOption(path: NetworkPath(id: UUID(), mode: mode, waypointNodeIDs: [], nodeIDs: [], wayIDs: [], geometry: $0,
            distanceMeters: length($0), matchingCost: 0, minimumDurationUnderProfile: 1, minimumLegDurations: [], feasibleUnderProfile: true,
            method: RouteFirstRoads.method, assumptions: RouteFirstRoads.assumptions), snaps: [])] } ?? []
        var row = RoadRouteProposal(id: UUID(), tripID: trip.tripID, analysisID: trip.analysis.id, analysisSignature: trip.analysis.inputSignature,
            movementID: hop.id, datasetID: area.id, datasetDigest: area.contentDigest, mode: mode, maximumSnapDistance: 100,
            requestSignature: RouteFirstRoads.signature(inputs: inputs, catalog: "synthetic"), points: points, isPartial: false,
            options: options, unknownReason: nil, createdAt: Date(timeIntervalSince1970: 1_781_400_200))
        if mode == .driving { row.drivingTimingVersion = DrivingTimingProfile.version }
        if !moves.isEmpty { row.positionAdjustments = moves }
        return row
    }

    @Test func aReviewedRoadKeepsItsPhotosOffTheSliceThatIsNotDrawn() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        let area = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let slices = try await trip.slices().filter { !$0.options.isEmpty }
        let slice = try #require(slices.max { ($0.positionAdjustments?.count ?? 0) < ($1.positionAdjustments?.count ?? 0) })
        let moved = Set((slice.positionAdjustments ?? []).map(\.observationID))
        #expect(!moved.isEmpty)
        // The owner accepts another road for that movement and mode: the same ends, 330 m north in between.
        let movement = try #require(trip.analysis.movements.first { $0.id == slice.movementID })
        let first = try #require(slice.points.first), last = try #require(slice.points.last)
        let own = Self.earlierRoad(trip, movement: movement, points: slice.points, area: area, geometry: [first.coordinate,
            try GeoCoordinate(latitude: 0.003, longitude: (first.coordinate.longitude + last.coordinate.longitude) / 2), last.coordinate])
        try trip.insert(own)
        try await trip.session.reviewRoadRoute(proposalID: own.id, pathID: own.options[0].id, reason: "Synthetic review")
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(map.map.layers.contains { $0.roadProposalID == own.id && $0.kind == .reviewedHypothesis })
        #expect(!map.map.layers.contains { $0.roadProposalID == slice.id })
        // No photo is stood on a road that is not drawn: only another drawn slice may still place one of them.
        let drawnElsewhere = Set(slices.filter { other in other.id != slice.id && map.map.layers.contains { $0.roadProposalID == other.id } }
            .flatMap { ($0.positionAdjustments ?? []).map(\.observationID) })
        for point in try await trip.observations() where moved.contains(point.id) && !drawnElsewhere.contains(point.id) {
            #expect(map.photoPositionAdjustments[try #require(point.recallPhotoID)] == nil)
        }
    }

    @Test func anOwnersChoiceForOneHopLeavesTheOtherJourneyRoadsDrawn() async throws {
        let (trip, _, hops, ends) = try await Self.twoWalks(); defer { trip.fixture.clean() }
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.pieces >= 2)
        let slices = try await trip.slices().filter { !$0.options.isEmpty }
        let kept = try #require(slices.first { $0.movementID == hops[0].id }), changed = try #require(slices.first { $0.movementID == hops[1].id })
        #expect(Set(try await trip.layers().compactMap(\.roadProposalID)) == Set(slices.map(\.id)))
        let others = Set(slices.map(\.id)).subtracting([changed.id])
        // The owner says the second hop was a drive. Only that hop's walk is no longer drawn.
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: hops[1].id,
            decision: .accepted, title: "Synthetic", mode: .road, reason: "Synthetic mode")
        #expect(try await Set(trip.layers().compactMap(\.roadProposalID)) == others)
        var map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(map.photoPositionAdjustments[try #require(ends[0][0].recallPhotoID)] != nil)
        // The owner trusts a photo of the second hop as recorded: the first hop's road is still drawn.
        try await trip.session.choosePhotoPlacement(tripID: trip.tripID, photoID: try #require(ends[1][1].recallPhotoID), choice: .recorded)
        #expect(try await Set(trip.layers().compactMap(\.roadProposalID)) == others)
        map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(map.photoPositionAdjustments[try #require(ends[0][0].recallPhotoID)] != nil)
        #expect(map.photoPositionAdjustments[try #require(ends[1][1].recallPhotoID)] == nil)
        // The next computation plans the journeys from the owner's choices; the first hop's road comes out the same.
        let again = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(!again.alreadyCurrent && again.matches > 0)
        let now = try await trip.layers()
        let first = try #require(now.first { $0.movementID == hops[0].id })
        let rows = try await trip.rows()
        #expect(RouteFirstRoads.sameContent(try #require(rows.first { $0.id == first.roadProposalID }), kept))
        #expect(!now.contains { $0.movementID == hops[1].id && $0.roadMode == .walking })
    }

    @Test func aChangeToOnePhotoKeepsTheSlicesOfTheUnchangedHops() async throws {
        let (trip, _, hops, ends) = try await Self.twoWalks(); defer { trip.fixture.clean() }
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let kept = try #require(try await trip.slices().first { $0.movementID == hops[0].id && !$0.options.isEmpty })
        #expect(kept.positionAdjustments?.isEmpty == false)
        // The owner pins the last photo of the second walk; the trip is analysed again for that photo.
        let photo = try #require(ends[1][1].recallPhotoID)
        _ = try await trip.session.setPhotoPlaceAnchor(photoID: photo, expectedRevisionID: nil, placeName: "Synthetic stop",
            coordinate: GeoCoordinate(latitude: 0.00018, longitude: 1.0385), radiusMeters: 10, reason: "Synthetic owner pin")
        let next = try await trip.session.analyzeTrip(tripID: trip.tripID, photoEvidence: .exifGPSAndCorrections, recalculatingPhoto: photo)
        try #require(next.id != trip.analysis.id)
        // The first walk's slice goes along with the new analysis as the slice it is, places and all.
        let rows = try await trip.rows().filter { $0.analysisID == next.id }
        let carried = try #require(rows.first { $0.carriedFromProposalID == kept.id })
        let movement = try #require(next.movements.first { $0.start == hops[0].start && $0.end == hops[0].end })
        #expect(carried.isRouteFirst && carried.movementID == movement.id && carried.options.map(\.path.geometry) == kept.options.map(\.path.geometry))
        #expect(carried.positionAdjustments?.map(\.placed) == kept.positionAdjustments?.map(\.placed))
        #expect(carried.positionAdjustments?.map(\.basis) == kept.positionAdjustments?.map(\.basis))
        // The walk that changed takes no slice along.
        let changed = try #require(next.movements.first { $0.start == hops[1].start && $0.end == hops[1].end })
        #expect(!rows.contains { $0.movementID == changed.id && $0.isRouteFirst })
        // It is drawn, and its photos stand on it, before anything is matched again.
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(map.map.layers.contains { $0.roadProposalID == carried.id })
        #expect(map.photoPositionAdjustments[try #require(ends[0][0].recallPhotoID)] != nil)
        // The next whole computation plans the journeys over the new analysis and leaves that row as it is.
        let again = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(!again.alreadyCurrent && again.matches > 0)
        #expect(try await trip.layers().contains { $0.roadProposalID == carried.id })
        #expect(try await trip.session.beginRouteFirstRoads(tripID: trip.tripID)?.isCurrent == true)
    }

    @Test func aPhotoWhoseFixRepeatsAnEarlierOneStandsWhereTheRoutePutItByItsTime() async throws {
        // The fourth position is recorded again nine seconds later, 135 m of driving on.
        var photos = Self.drive()
        photos.insert((seconds: 189, latitude: photos[3].latitude, longitude: photos[3].longitude), at: 4)
        let trip = try await Self.trip(photos); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.confidentJourneys == 1 && summary.photosPlacedByTime >= 1)
        let recorded = try await trip.observations()
        let moves = try await trip.slices().flatMap { $0.positionAdjustments ?? [] }
        // The matcher's place for it is kept with the slice, as an inference...
        let stale = try #require(moves.first { $0.observationID == recorded[4].id })
        #expect(stale.basis == .timeInterpolated && stale.movedMeters > 100 && stale.recorded == recorded[4].coordinate)
        // ...and the map stands it there, on the drawn route, as an inferred place: its own reading is the
        // earlier fix recorded again, not where it was taken.
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        let staleID = try #require(recorded[4].recallPhotoID)
        let shown = try #require(map.photoPositionAdjustments[staleID])
        #expect(shown.placed == stale.placed && shown.basis == .timeInterpolated)
        #expect(map.photoPositionAdjustments.values.allSatisfy { $0.movedMeters <= 100 || $0.basis == .timeInterpolated })
        #expect(map.photoPositionAdjustments[try #require(recorded[3].recallPhotoID)] != nil)
    }

    @Test func aWrinkledSliceIsNeverDrawn() async throws {
        let (trip, area, hops, ends) = try await Self.twoWalks(); defer { trip.fixture.clean() }
        // A slice of a journey that goes 1.1 km north and back between two photos 890 m apart.
        let far = ends[1]
        let detour = [far[0].coordinate, try GeoCoordinate(latitude: 0.010, longitude: 1.034), far[1].coordinate]
        #expect(RouteFirstRoads.isWrinkle(roadMeters: Self.length(detour), straightMeters: RouteFirstRoads.straightMeters(far)))
        let placed = try GeoCoordinate(latitude: 0, longitude: far[0].coordinate.longitude)
        let wrinkled = try await Self.slice(trip, hop: hops[1], points: far, area: area, geometry: detour,
            moves: [RoadPositionAdjustment(observationID: far[0].id, recorded: far[0].coordinate, placed: placed, basis: .anchor)])
        let straight = try await Self.slice(trip, hop: hops[0], points: ends[0], area: area, geometry: ends[0].map(\.coordinate))
        try trip.insert(straight); try trip.insert(wrinkled)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [straight.id])
        // Nor is a photo stood on it.
        let map = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(!map.map.layers.contains { $0.roadProposalID == wrinkled.id })
        #expect(map.photoPositionAdjustments[try #require(far[0].recallPhotoID)] == nil)
        // Also when the owner saved that hop as a walk: the wrinkle is the matcher's guess, not the owner's road.
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: hops[1].id,
            decision: .accepted, title: "Synthetic", mode: .walking, reason: "Synthetic mode")
        let again = try await Self.slice(trip, hop: hops[1], points: far, area: area, geometry: detour)
        try trip.insert(again)
        #expect(try await !trip.layers().contains { $0.roadProposalID == again.id || $0.roadProposalID == wrinkled.id })
    }

    @Test func aSliceIsHeldToTheMatchersWrinkleRatioAndAnEarlierRoadStandsInUpToIt() async throws {
        let (trip, area, hops, ends) = try await Self.twoWalks(); defer { trip.fixture.clean() }
        /// Out to a point north of the middle of a walk and back, `ratio` times the line between its photos.
        func detour(_ points: [TrackObservation], _ ratio: Double) throws -> [GeoCoordinate] {
            let a = points[0].coordinate, b = points[1].coordinate
            let north = RouteFirstRoads.straightMeters(points) / 2 * (ratio * ratio - 1).squareRoot() / (6_371_008.8 * Double.pi / 180)
            return [a, try GeoCoordinate(latitude: (a.latitude + b.latitude) / 2 + north, longitude: (a.longitude + b.longitude) / 2), b]
        }
        func ratio(_ line: [GeoCoordinate], _ points: [TrackObservation]) -> Double { Self.length(line) / RouteFirstRoads.straightMeters(points) }
        let within = try detour(ends[0], 1.8), beyond = try detour(ends[1], 2.2)
        #expect(abs(ratio(within, ends[0]) - 1.8) < 0.02 && abs(ratio(beyond, ends[1]) - 2.2) < 0.02)
        #expect(ratio(within, ends[0]) < RouteFirstParameters.confidentWrinkleRatio && RouteFirstParameters().wrinkleRatio == RouteFirstParameters.confidentWrinkleRatio)
        // A slice at 1.8 times the line passed the matcher's own test and is drawn; one at 2.2 times is not.
        let kept = try await Self.slice(trip, hop: hops[0], points: ends[0], area: area, geometry: within)
        let dropped = try await Self.slice(trip, hop: hops[1], points: ends[1], area: area, geometry: beyond)
        try trip.insert(kept); try trip.insert(dropped)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [kept.id])
        // A road matched for the movement alone at 1.8 times stands in for the dropped slice: nothing
        // within the stricter 1.5 times is there, so it is held to the matcher's ratio as the slice was.
        let earlier = Self.earlierRoad(trip, movement: hops[1], points: ends[1], area: area, geometry: try detour(ends[1], 1.8), mode: .walking)
        try trip.insert(earlier)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [kept.id, earlier.id])
        // Read as the roads were chosen before there were slices, it is drawn too.
        #expect(try await trip.layers(automatic: false).compactMap(\.roadProposalID) == [earlier.id])
    }

    /// The itinerary labels a move with the mode the app guessed from its speed; when only a road matched for
    /// the movement alone is saved for it, that road is drawn (dashed, inferred) as the owner's click on the
    /// mode would draw it, as long as it fits the time between the photos and is at most twice the line
    /// through them (`RouteFirstParameters.confidentWrinkleRatio`). A road within 1.5 times still comes first.
    @Test func aGuessedMovesEarlierRoadIsDrawnWhenItFitsTheTimeAndIsAtMostTwiceTheLine() async throws {
        let (trip, area, hops, ends) = try await Self.twoWalks(); defer { trip.fixture.clean() }
        func detour(_ points: [TrackObservation], _ ratio: Double) throws -> [GeoCoordinate] {
            let a = points[0].coordinate, b = points[1].coordinate
            let north = RouteFirstRoads.straightMeters(points) / 2 * (ratio * ratio - 1).squareRoot() / (6_371_008.8 * Double.pi / 180)
            return [a, try GeoCoordinate(latitude: (a.latitude + b.latitude) / 2 + north, longitude: (a.longitude + b.longitude) / 2), b]
        }
        // Each road is over a kilometre, so the short-pivot test does not apply: only the wrinkle and time rules do.
        let wrinkled = Self.earlierRoad(trip, movement: hops[0], points: ends[0], area: area, geometry: try detour(ends[0], 1.7), mode: .walking)
        let tooLong = Self.earlierRoad(trip, movement: hops[1], points: ends[1], area: area, geometry: try detour(ends[1], 2.3), mode: .walking)
        #expect(Self.length(wrinkled.options[0].path.geometry) > 1_000)
        try trip.insert(wrinkled); try trip.insert(tooLong)
        let drawn = try await trip.layers()
        #expect(drawn.compactMap(\.roadProposalID) == [wrinkled.id])
        let line = try #require(drawn.first)
        #expect(line.kind == .unreviewedHypothesis && !line.ownerChoseMode)
        // The map the app shows carries it too, as the guessed walk's inferred road.
        let shown = try await trip.session.recallPresentation(tripID: trip.tripID).map.map.layers
        #expect(shown.contains { $0.roadProposalID == wrinkled.id && $0.kind == .unreviewedHypothesis && $0.roadMode == .walking })
        // A road that does not fit the time between the photos is never drawn without the owner.
        let late = Self.earlierRoad(trip, movement: hops[1], points: ends[1], area: area, geometry: try detour(ends[1], 1.3), mode: .walking, fits: false)
        try trip.insert(late)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [wrinkled.id])
        // A road within the stricter 1.5 times is still preferred to the wrinkled one.
        let direct = Self.earlierRoad(trip, movement: hops[0], points: ends[0], area: area, geometry: try detour(ends[0], 1.1), mode: .driving)
        try trip.insert(direct)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [direct.id])
        // The owner's mode still overrides: a move the owner says was walked draws its own road, even one over twice the line.
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: hops[1].id,
            decision: .accepted, title: "Synthetic", mode: .walking, reason: "Synthetic mode")
        let owned = try await trip.layers()
        #expect(owned.compactMap(\.roadProposalID).first == direct.id)
        #expect(owned.contains { $0.movementID == hops[1].id && $0.ownerChoseMode })
    }

    @Test func aSliceUnderATrainLineStandsNoPhotoOnIt() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let before = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(!before.photoPositionAdjustments.isEmpty)
        // A train ride over the whole drive: the map draws the railway and hides the road guesses under it.
        let slices = try await trip.slices().filter { !$0.options.isEmpty }
        let starts = slices.compactMap { $0.points.first?.timestamp }, finishes = slices.compactMap { $0.points.last?.timestamp }
        let start = try #require(starts.min()), end = try #require(finishes.max())
        let recorded = try await trip.observations()
        let line = RecallRailLine(id: UUID(), tripID: trip.tripID, analysisID: trip.analysis.id, movementID: try #require(slices.first).movementID,
            start: start, end: end, geometry: [recorded[0].coordinate, recorded[recorded.count - 1].coordinate], datasetID: UUID(), basis: .nearRailway)
        try trip.database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,'recallRailLine',?)",
            [.text(line.id.uuidString), .data(try JSONEncoder().encode(line))])
        #expect(try await trip.session.recallRailLines(tripID: trip.tripID).count == 1)
        let after = try await trip.session.recallPresentation(tripID: trip.tripID).map
        #expect(after.photoPositionAdjustments.isEmpty)
    }

    @Test func aLaterMatchingThatHasNoRoadForAMovementTakesItsSliceBack() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        // The only stored area lies elsewhere: no journey of this trip can be navigated.
        let elsewhere = try await trip.importArea(Self.osm(Self.road(from: 3.000, to: 3.010)), named: "Elsewhere.osm")
        let movement = try #require(trip.analysis.movements.max { $0.pointIDs.count < $1.pointIDs.count })
        let byID = Dictionary(uniqueKeysWithValues: try await trip.observations().map { ($0.id, $0) })
        let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
        // A slice an earlier matching saved for it, when there still was a road.
        let old = try await Self.slice(trip, hop: movement, points: points, area: elsewhere, geometry: points.map(\.coordinate), mode: .driving)
        try trip.insert(old)
        #expect(try await trip.layers().compactMap(\.roadProposalID) == [old.id])
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(!summary.alreadyCurrent && summary.pieces == 0)
        // The matching found no road for the movement: its earlier slice is not this trip's road any more.
        #expect(try await trip.layers().isEmpty)
        #expect(try await trip.rows().contains { $0.id == old.id })
        let settled = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(settled.alreadyCurrent && settled.rowsWritten == 0)
    }

    // MARK: Line ends

    @Test func aRoadThatBeginsFarFromItsAnchorIsJoinedByAnUnconfirmedLink() async throws {
        // The first photo was taken 180 m west of where the road begins; the rest lie beside the road.
        var photos = Self.drive(from: 1.0124)
        photos[0].longitude = 1.0104 - 0.00162
        photos[0].latitude = 0
        let trip = try await Self.trip(photos); defer { trip.fixture.clean() }
        // (A lane a kilometre north makes the area hold the photo; it joins nothing.)
        _ = try await trip.importArea(Self.osm(Self.road(from: 1.0104, to: 1.070)
            + "<node id='900' lat='0.01' lon='1.0060'/><node id='901' lat='0.01' lon='1.0070'/>"
            + "<way id='90'><nd ref='900'/><nd ref='901'/><tag k='highway' v='service'/></way>"), named: "Road.osm")
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.confidentJourneys == 1)
        let recorded = try await trip.observations()
        let slices = try await trip.slices()
        // The anchor is too far to be stood on the road: it keeps its place, and the road begins without it.
        #expect(!slices.flatMap { $0.positionAdjustments ?? [] }.contains { $0.observationID == recorded[0].id })
        let presentation = try await trip.session.recallPresentation(tripID: trip.tripID)
        let layers = presentation.map.map.layers.filter { $0.roadProposalID != nil }.sorted { $0.start < $1.start }
        let first = try #require(layers.first)
        #expect(abs(GeoMath.distance(recorded[0].coordinate, first.geometry[0]) - 180) < 5)
        let points = presentation.workspace.photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard let time = photo.time, let coordinate = RecallPhotoDisplayPosition.coordinate(of: photo, adjustment: presentation.map.photoPositionAdjustments[photo.id]) else { return nil }
            return .init(time: time, coordinate: coordinate)
        }
        let connectors = RecallConnectorBuilder.connectors(points: points, covers: layers.map {
            .init(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1])
        })
        // One link, from the photo to where the road begins, and it is the unconfirmed kind: the 180 m are
        // not drawn as road or as an inferred way. Every other photo stands on its line.
        #expect(connectors.count == 1)
        let join = try #require(connectors.first)
        #expect(join.kind == .unknown && join.parts == [[recorded[0].coordinate, first.geometry[0]]])
    }

    @Test func aLongJoinIsUnconfirmedAndAShortOneInferred() throws {
        func point(_ minutes: Double, _ east: Double) throws -> RecallConnectorBuilder.Point {
            .init(time: Date(timeIntervalSince1970: 1_781_395_200 + minutes * 60), coordinate: try GeoCoordinate(latitude: 0, longitude: 1 + east / 111_195))
        }
        let a = try point(0, 0), b = try point(30, 3_000)
        // The line begins 150 m from the first photo and ends 60 m from the second.
        let cover = RecallConnectorBuilder.Cover(start: a.time, end: b.time, first: try point(0, 150).coordinate, last: try point(30, 2_940).coordinate)
        let joins = RecallConnectorBuilder.connectors(points: [a, b], covers: [cover])
        #expect(joins.count == 2)
        #expect(joins.first { $0.parts[0].first == a.coordinate }?.kind == .unknown)
        #expect(joins.first { $0.parts[0].last == b.coordinate }?.kind == .photoOrder)
        // At the limit a join is still the snap of a photo to its road.
        let near = RecallConnectorBuilder.Cover(start: a.time, end: b.time, first: try point(0, 99).coordinate, last: b.coordinate)
        #expect(RecallConnectorBuilder.connectors(points: [a, b], covers: [near]).map(\.kind) == [.photoOrder])
        // A line that begins ten minutes after the photo, 150 m on, is reached by a hop in time like any
        // other between two positions: inferred, as it was.
        let later = RecallConnectorBuilder.Cover(start: a.time.addingTimeInterval(600), end: b.time, first: try point(10, 150).coordinate, last: b.coordinate)
        #expect(RecallConnectorBuilder.connectors(points: [a, b], covers: [later]).map(\.kind) == [.photoOrder])
    }

    // MARK: Computing again

    @Test func computingAgainChoosesTheSameRowsAndAddsNone() async throws {
        let trip = try await Self.trip(Self.drive(stale: true)); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let first = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        let rows = try await trip.rows()
        let drawn = try await trip.layers().compactMap(\.roadProposalID)
        #expect(first.rowsWritten == rows.count && !drawn.isEmpty)
        // The same trip over the same areas: nothing is matched and nothing written.
        for _ in 0..<2 {
            let again = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
            #expect(again.alreadyCurrent && again.rowsWritten == 0 && again.matches == 0)
            #expect(try await trip.rows() == rows)
            #expect(try await trip.layers().compactMap(\.roadProposalID) == drawn)
        }
        // Another area around the first photo only: the journeys are matched again, come out the same,
        // and one row is written to say so. The roads drawn have the same content.
        _ = try await trip.importArea(Self.osm("<node id='900' lat='-0.001' lon='1.0030'/><node id='901' lat='0.001' lon='1.0030'/><node id='902' lat='0.001' lon='1.0050'/>"
            + "<way id='90'><nd ref='900'/><nd ref='901'/><nd ref='902'/><tag k='highway' v='service'/></way>"), named: "Corner.osm")
        let rematched = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(!rematched.alreadyCurrent && rematched.matches > 0 && rematched.rowsWritten == 1 && rematched.pieces == first.pieces)
        let grown = try await trip.rows()
        #expect(grown.count == rows.count + 1 && rows.allSatisfy(grown.contains))
        let redrawn = try await trip.layers()
        #expect(redrawn.count == drawn.count)
        for layer in redrawn {
            let now = try #require(grown.first { $0.id == layer.roadProposalID })
            #expect(rows.contains { RouteFirstRoads.sameContent($0, now) })
        }
        let settled = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(settled.alreadyCurrent && settled.rowsWritten == 0)
        #expect(try await trip.rows().count == rows.count + 1)
        // The same matching twice from nothing gives the same roads (ids and times aside).
        let other = try await Self.trip(Self.drive(stale: true)); defer { other.fixture.clean() }
        _ = try await other.importArea(Self.osm(Self.road()), named: "Road.osm")
        try await other.session.computeRouteFirstRoads(tripID: other.tripID)
        let a = rows.filter(\.isRouteFirst).sorted { $0.points[0].timestamp < $1.points[0].timestamp }
        let b = try await other.slices().sorted { $0.points[0].timestamp < $1.points[0].timestamp }
        #expect(a.count == b.count)
        for (x, y) in zip(a, b) {
            #expect(x.options.map(\.path.geometry) == y.options.map(\.path.geometry) && x.options.map(\.path.wayIDs) == y.options.map(\.path.wayIDs))
            #expect(x.positionAdjustments?.map(\.placed) == y.positionAdjustments?.map(\.placed))
        }
    }

    @Test func aMatchingTakenInStepsCanBeDroppedAndBegunAgain() async throws {
        let trip = try await Self.trip(Self.drive()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.osm(Self.road()), named: "Road.osm")
        let dropped = try #require(try await trip.session.beginRouteFirstRoads(tripID: trip.tripID))
        #expect(!dropped.isCurrent)
        await trip.session.endRouteFirstRoads(dropped)
        // A matching that was let go saves nothing, and says so instead of failing.
        #expect(try await trip.session.advanceRouteFirstRoads(dropped).summary?.abandoned == true)
        #expect(try await trip.slices().isEmpty)
        let ticket = try #require(try await trip.session.beginRouteFirstRoads(tripID: trip.tripID))
        var progress = try await trip.session.advanceRouteFirstRoads(ticket, forSeconds: 0)
        while progress.summary == nil { progress = try await trip.session.advanceRouteFirstRoads(ticket, forSeconds: 0) }
        #expect(progress.summary?.pieces ?? 0 >= 1 && progress.done == progress.total)
        #expect(try await trip.session.beginRouteFirstRoads(tripID: trip.tripID)?.isCurrent == true)
        // A cancelled task stops the matching without saving.
        let other = try await Self.trip(Self.drive()); defer { other.fixture.clean() }
        _ = try await other.importArea(Self.osm(Self.road()), named: "Road.osm")
        let session = other.session, id = other.tripID
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await session.computeRouteFirstRoads(tripID: id); return false } catch is CancellationError { return true } catch { return false }
        }
        #expect(await task.value)
        #expect(try await other.slices().isEmpty)
    }
}
