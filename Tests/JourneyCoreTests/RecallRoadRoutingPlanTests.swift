import Foundation
import Testing
@testable import JourneyCore

struct RecallRoadRoutingPlanTests {
    @Test func untaggedResidentialRoadCannotFitMotorwayTimesAndDirectionalTagsKeepTheirUnits() throws {
        let graph = try OSMNetworkParser.parse(Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.012"/>
        <way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way></osm>
        """.utf8))
        let path = try #require(RoadRouter.matchedCandidates(in: graph, waypointChoices: [[1: 0], [2: 0]],
            mode: .driving, elapsedSeconds: 30).first)
        #expect(path.wayIDs == [10] && path.minimumDurationUnderProfile > 90)
        #expect(path.feasibleUnderProfile == false)
        let tagged = ["highway": "primary", "maxspeed": "50", "maxspeed:forward": "20 mph", "maxspeed:backward": "invalid"]
        // The tagged limit, with the margin a real drive may keep above it.
        let margin = DrivingTimingProfile.marginOverPostedSpeed
        #expect(abs(DrivingTimingProfile.speed(for: tagged, forward: true).metersPerSecond - 8.9408 * margin) < 0.0001)
        #expect(abs(DrivingTimingProfile.speed(for: tagged, forward: false).metersPerSecond - 50 * margin / 3.6) < 0.0001)
        #expect(DrivingTimingProfile.speed(for: ["highway": "service", "maxspeed": "signals"], forward: true).estimated)
    }

    @Test func destinationGuidedSearchDoesNotSpendItsBudgetOnNearbyDeadEnds() throws {
        let branch = (4...84).map { "<node id='\($0)' lat='\(Double($0 - 3) * 0.0001)' lon='0'/>" }.joined()
        let branchRefs = (4...84).map { "<nd ref='\($0)'/>" }.joined()
        let graph = try OSMNetworkParser.parse(Data("""
        <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.015'/><node id='3' lat='0' lon='0.03'/>
        \(branch)
        <way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='primary'/></way>
        <way id='11'><nd ref='1'/>\(branchRefs)<tag k='highway' v='residential'/></way>
        </osm>
        """.utf8))
        let paths = try RoadRouter.boundedMatchedCandidates(in: graph, waypointChoices: [[1: 0], [2: 0], [3: 0]],
            mode: .driving, legDurations: [300, 300], limit: 1, maximumVisitedStates: 24)
        let route = try #require(paths.first)
        #expect(route.waypointNodeIDs == [1, 2, 3])
        #expect(route.wayIDs == [10, 10] && route.feasibleUnderProfile == true)
    }

    @Test func attachmentCheckSeparatesDirectionsTurnsTimingAndBoundedUnknown() throws {
        let base = """
        <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/>
        <node id='3' lat='0' lon='0.002'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='primary'/><tag k='oneway' v='yes'/></way>
        <way id='20'><nd ref='2'/><nd ref='3'/><tag k='highway' v='primary'/><tag k='oneway' v='yes'/></way>
        """
        let restriction = """
        <relation id='30'><member type='way' ref='10' role='from'/><member type='node' ref='2' role='via'/>
        <member type='way' ref='20' role='to'/><tag k='type' v='restriction'/><tag k='restriction' v='no_right_turn'/></relation>
        """
        let graph = try OSMNetworkParser.parse(Data((base + "</osm>").utf8))
        let limited = try OSMNetworkParser.parse(Data((base + restriction + "</osm>").utf8))
        let a = try GeoCoordinate(latitude: 0, longitude: 0)
        let b = try GeoCoordinate(latitude: 0, longitude: 0.002)
        func check(_ points: [GeoCoordinate], _ graph: RoadNetwork, seconds: Double, budget: Int = 24_000) throws
            -> RecallRoadAttachmentDiagnostic.PathCheck {
            let attachment = try NetworkSnapper.attach(points, to: graph, mode: .driving,
                maximumDistance: 1, selection: .componentCoverage)
            return try RoadRouter.checkAttachment(attachment, mode: .driving, legDurations: [seconds], budget: budget)
        }
        #expect(try check([b, a], graph, seconds: 90) == .directedConnectionMissing)
        #expect(try check([a, b], limited, seconds: 90) == .turnRestriction)
        #expect(try check([a, b], graph, seconds: 1) == .timeConflict)
        #expect(try check([a, b], graph, seconds: 90) == .fitsRecordedTime)
        #expect(try check([a, b], graph, seconds: 90, budget: 1) == .searchLimit)
        #expect(try check([a, a], graph, seconds: 90) == .sameLocation)
    }

    @Test func timeBudgetFindsFasterRouteBeyondOrdinaryAlternativesAndHonorsTurns() throws {
        let xml = """
        <osm>
          <node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/>
          <node id='3' lat='0' lon='0.002'/><node id='4' lat='0.0015' lon='0.0005'/>
          <node id='5' lat='0' lon='0.003'/>
          <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='maxspeed' v='5'/></way>
          <way id='11'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='maxspeed' v='6'/></way>
          <way id='12'><nd ref='1'/><nd ref='4'/><nd ref='2'/><tag k='highway' v='primary'/><tag k='maxspeed' v='60'/></way>
          <way id='20'><nd ref='2'/><nd ref='3'/><nd ref='5'/><tag k='highway' v='primary'/><tag k='maxspeed' v='60'/></way>
        </osm>
        """
        let graph = try OSMNetworkParser.parse(Data(xml.utf8))
        let choices: [[Int64: Double]] = [[1: 0], [3: 0], [5: 0]]
        let ordinary = try RoadRouter.matchedCandidates(in: graph, waypointChoices: choices, mode: .driving,
            elapsedSeconds: 43, legDurations: [35, 8])
        #expect(!ordinary.isEmpty && ordinary.allSatisfy { $0.feasibleUnderProfile == false })
        let recovered = try #require(RoadRouter.matchedCandidates(in: graph, waypointChoices: choices, mode: .driving,
            elapsedSeconds: 43, legDurations: [35, 8], preferLessRepeatedRoad: true).first)
        #expect(recovered.feasibleUnderProfile == true && recovered.wayIDs == [12, 12, 20, 20])
        #expect(recovered.waypointNodeIDs == [1, 3, 5])
        #expect(recovered.minimumLegDurations[0] <= 35 && recovered.minimumLegDurations[1] <= 8)
        let blocked = xml.replacingOccurrences(of: "</osm>", with: """
        <relation id='101'><member type='way' ref='12' role='from'/><member type='node' ref='2' role='via'/>
        <member type='way' ref='20' role='to'/><tag k='type' v='restriction'/><tag k='restriction' v='no_right_turn'/></relation>
        </osm>
        """)
        let restricted = try OSMNetworkParser.parse(Data(blocked.utf8))
        let rejected = try RoadRouter.matchedCandidates(in: restricted, waypointChoices: choices, mode: .driving,
            elapsedSeconds: 43, legDurations: [35, 8], preferLessRepeatedRoad: true)
        #expect(rejected.allSatisfy { $0.feasibleUnderProfile == false })
    }

    @Test func repeatedRoadAfterLongApproachGetsAlternativesWithoutDroppingRequiredWaypoints() throws {
        let nodes = (1...15).map { "<node id='\($0)' lat='0' lon='\(Double($0 - 1) / 1_000)'/>" }.joined()
        let approach = (1...14).map { "<nd ref='\($0)'/>" }.joined()
        let xml = """
        <osm>\(nodes)<node id='16' lat='0.0001' lon='0.014'/><node id='17' lat='0.0002' lon='0.0135'/>
        <way id='10'>\(approach)<tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>
        <way id='11'><nd ref='14'/><nd ref='15'/><nd ref='16'/><nd ref='14'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>
        <way id='12'><nd ref='14'/><nd ref='17'/><nd ref='15'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way></osm>
        """
        let graph = try OSMNetworkParser.parse(Data(xml.utf8))
        let choices: [[Int64: Double]] = [[1: 0], [16: 0, 15: 65], [15: 0]]
        let legacy = try #require(RoadRouter.matchedCandidates(in: graph, waypointChoices: choices,
            mode: .driving, legDurations: [300, 300]).first)
        #expect(legacy.repeatedDirectedEdgeCount == 1 && legacy.waypointNodeIDs == [1, 16, 15])
        let improved = try #require(RoadRouter.matchedCandidates(in: graph, waypointChoices: choices,
            mode: .driving, legDurations: [300, 300], preferLessRepeatedRoad: true).first)
        #expect(improved.repeatedDirectedEdgeCount == 0 && improved.waypointNodeIDs == [1, 15, 15])
        #expect(improved.feasibleUnderProfile == true && improved.distanceMeters < legacy.distanceMeters)
        let required = try #require(RoadRouter.matchedCandidates(in: graph, waypointChoices: [[1: 0], [16: 0], [15: 0]],
            mode: .driving, legDurations: [300, 300], preferLessRepeatedRoad: true).first)
        #expect(required.waypointNodeIDs == [1, 16, 15] && required.repeatedDirectedEdgeCount > 0)
    }

    @Test func impossibleRoadDurationDoesNotRequestMoreNetworkData() async throws {
        for (longitude, conflicts) in [(2.35, true), (0.11, false)] {
            let fixture = try ArchiveFixture()
            defer { fixture.clean() }
            let photos = PhotoGPSEvidenceTests()
            _ = try photos.photo(fixture, "A.jpg", coordinate: (0, 0.00002))
            _ = try photos.photo(fixture, "B.jpg", time: "2026:06:14 00:50:00", coordinate: (0, longitude))
            let (library, trip) = try await photos.trip(fixture)
            let tripID = trip.trip.id
            let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
            let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
            let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
            let coverage = try await library.recallRouteCoverage(tripID: tripID)
            let record = try #require(coverage.records.first { $0.id == movement.id })
            #expect(plan.missingNetworkMovementIDs.contains(movement.id) == !conflicts)
            #expect(record.state == (conflicts ? .needsEvidence : .missingNetwork))
            if conflicts { #expect(record.detail.contains("직선거리")) }
            #expect(try await library.routingSnapshot().proposals.isEmpty)
        }
    }

    @Test func searchExhaustionIsAnUnknownResultButIntegrityAndCancellationStillThrow() throws {
        let graph = try OSMNetworkParser.parse(Data(RoutingPersistenceTests.xml.utf8))
        let exhausted = try RoadRouter.captureSearch {
            try RoadRouter.boundedMatchedCandidates(in: graph, waypointChoices: [[1:0],[3:0]], mode: .walking, maximumVisitedStates: 1)
        }
        #expect(exhausted.paths.isEmpty && exhausted.unknownReason?.contains("탐색 한도") == true)
        #expect(throws: CancellationError.self) {
            try RoadRouter.captureSearch { throw CancellationError() }
        }
        #expect(throws: (any Error).self) {
            try RoadRouter.captureSearch { throw LibraryError.temporal("Invalid retained source") }
        }
        let normal = try RoadRouter.captureSearch {
            try RoadRouter.matchedCandidates(in: graph, waypointChoices: [[1:0],[3:0]], mode: .walking)
        }
        #expect(!normal.paths.isEmpty && normal.unknownReason == nil)
    }

    @Test func parallelApproachesDoNotUseUpWalkingBudgetOrBypassTurnAtMatchedWaypoint() throws {
        let ways = (10...30).map { "<way id='\($0)'><nd ref='1'/><nd ref='2'/><tag k='highway' v='footway'/></way>" }.joined()
        let head = "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0.001' lon='0'/><node id='3' lat='0.002' lon='0.001'/>"
        let exit = "<way id='40'><nd ref='2'/><nd ref='3'/><tag k='highway' v='footway'/></way>"
        let g = try OSMNetworkParser.parse(Data((head + ways + exit + "</osm>").utf8))
        let path = try #require(RoadRouter.boundedMatchedCandidates(in: g, waypointChoices: [[1:0], [3:0]],
            mode: .walking, elapsedSeconds: 360, limit: 1, maximumVisitedStates: 8).first)
        #expect(path.nodeIDs == [1,2,3] && path.feasibleUnderProfile == true)
        let restricted = "<relation id='70'><member type='way' ref='10' role='from'/><member type='node' ref='2' role='via'/><member type='way' ref='40' role='to'/><tag k='type' v='restriction'/><tag k='restriction:foot' v='no_right_turn'/></relation>"
        let r = try OSMNetworkParser.parse(Data((head + ways + exit + restricted + "</osm>").utf8))
        let legal = try #require(RoadRouter.boundedMatchedCandidates(in: r, waypointChoices: [[1:0], [2:0], [3:0]],
            mode: .walking, elapsedSeconds: 360, limit: 1, maximumVisitedStates: 10).first)
        #expect(legal.wayIDs.count == 2 && legal.wayIDs.first != 10 && legal.wayIDs.last == 40)
    }

    @Test func optionalSearchLimitDoesNotDiscardAKnownFeasiblePath() throws {
        let xml = """
        <osm>
          <node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/>
          <node id='3' lat='0.01' lon='0'/><node id='4' lat='0.02' lon='0'/>
          <node id='5' lat='0.03' lon='0'/><node id='6' lat='0.04' lon='0'/><node id='7' lat='0.05' lon='0'/>
          <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>
          <way id='11'><nd ref='1'/><nd ref='3'/><nd ref='4'/><nd ref='5'/><nd ref='6'/><nd ref='7'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>
        </osm>
        """
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        let feasible = try RoadRouter.boundedMatchedCandidates(in: network, waypointChoices: [[1:0], [2:0]],
            mode: .driving, legDurations: [12], maximumVisitedStates: 5)
        let path = try #require(feasible.first)
        #expect(feasible.count == 1 && path.wayIDs == [10] && path.feasibleUnderProfile == true)
        #expect(path.assumptions.contains(where: { $0.contains("work limit") }))
        let unknown = try RoadRouter.captureSearch {
            try RoadRouter.boundedMatchedCandidates(in: network, waypointChoices: [[1:0], [2:0]],
                mode: .driving, legDurations: [1], maximumVisitedStates: 5)
        }
        #expect(unknown.paths.isEmpty && unknown.unknownReason?.contains("탐색 한도") == true)
        // For a move the owner gave this mode, no path fits and the alternatives are cut short: the
        // shortest path found is still kept, judged not to fit, rather than thrown away for an unknown result.
        let unfitting = try RoadRouter.captureSearch {
            try RoadRouter.boundedMatchedCandidates(in: network, waypointChoices: [[1:0], [2:0]],
                mode: .driving, legDurations: [1], maximumVisitedStates: 5, keepingUnfinishedShortest: true)
        }
        let kept = try #require(unfitting.paths.first)
        #expect(unfitting.unknownReason == nil && kept.wayIDs == [10] && kept.feasibleUnderProfile == false)
        #expect(kept.assumptions.contains(where: { $0.contains("work limit") }))
    }

    /// The first search for an owner's road may go past the usual ceiling, up to its own; every other
    /// search, and every search for an alternative, keeps the usual one.
    @Test func onlyTheOwnersFirstSearchMayGoPastTheUsualCeiling() throws {
        let nodes = (0..<40).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * 0.001)'/>" }.joined()
        let way = "<way id='10'>" + (1...40).map { "<nd ref='\($0)'/>" }.joined() + "<tag k='highway' v='residential'/></way>"
        let network = try OSMNetworkParser.parse(Data("<osm>\(nodes)\(way)</osm>".utf8))
        let usual = try RoadRouter.captureSearch {
            try RoadRouter.boundedMatchedCandidates(in: network, waypointChoices: [[1:0], [40:0]], mode: .driving, maximumVisitedStates: 10)
        }
        #expect(usual.paths.isEmpty && usual.unknownReason?.contains("탐색 한도") == true)
        let owner = try RoadRouter.captureSearch {
            try RoadRouter.boundedMatchedCandidates(in: network, waypointChoices: [[1:0], [40:0]], mode: .driving, maximumVisitedStates: 10,
                firstSearchStates: 1_000, keepingUnfinishedShortest: true)
        }
        #expect(owner.unknownReason == nil && owner.paths.first?.wayIDs.first == 10)
        #expect(throws: LibraryError.self) {
            try RoadRouter.boundedMatchedCandidates(in: network, waypointChoices: [[1:0], [40:0]], mode: .driving, maximumVisitedStates: 10,
                firstSearchStates: RoadRouter.ownerFirstSearchStates + 1)
        }
    }

    @Test func candidateLimitKeepsTheLongerPathThatFitsTheRecordedTime() throws {
        let xml = """
        <osm>
          <node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.001'/>
          <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='maxspeed' v='5'/></way>
          <way id='11'><nd ref='1'/><nd ref='3'/><nd ref='2'/><tag k='highway' v='primary'/><tag k='maxspeed' v='60'/></way>
        </osm>
        """
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        let ranked = try RoadRouter.candidates(in: network, waypoints: [1, 2], mode: .driving, legDurations: [40])
        #expect(ranked.map(\.feasibleUnderProfile) == [true, false])
        #expect(ranked.first?.wayIDs == [11, 11] && ranked.last?.wayIDs == [10])
    }
    @Test func boundedBatchMatchesIndividualRequestsAndReusesPersistedCandidates() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", coordinate: (0, 0.001))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0.001, 0.002))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let plan = try RecallRoadRoutingPlan(workspace: await library.tripWorkspace(tripID: trip.trip.id))
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let batch = try await library.proposeRecallRoadRoutes(tripID: trip.trip.id, datasetID: dataset.id, tasks: plan.tasks)
        #expect(batch.count == plan.tasks.count && !batch.isEmpty)
        for proposal in batch {
            let single = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: proposal.movementID,
                datasetID: dataset.id, mode: proposal.mode)
            #expect(single.id == proposal.id && single.points == proposal.points)
            #expect(single.options.map(\.path.geometry) == proposal.options.map(\.path.geometry))
        }
        let repeated = try await library.proposeRecallRoadRoutes(tripID: trip.trip.id, datasetID: dataset.id, tasks: plan.tasks)
        #expect(repeated.map(\.id) == batch.map(\.id))
        let task = try #require(plan.tasks.first)
        await #expect(throws: (any Error).self) {
            try await library.proposeRecallRoadRoutes(tripID: trip.trip.id, datasetID: dataset.id, tasks: Array(repeating: task, count: LibrarySession.roadBatchLimit + 1))
        }
        let graph = try await library.network(datasetID: dataset.id)
        let index = try NetworkSnapper.Index(network: graph, mode: .walking)
        let coords = try [GeoCoordinate(latitude: 0, longitude: 0.001), GeoCoordinate(latitude: 0.001, longitude: 0.002)]
        let cached = try index.attach(coords, maximumDistance: 100)
        let direct = try NetworkSnapper.attach(coords, to: graph, mode: .walking)
        #expect(cached.snaps == direct.snaps)
        let distant = try index.attach([GeoCoordinate(latitude: 45, longitude: 45)], maximumDistance: 100)
        #expect(distant.snaps == [[]])
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt".utf8)), .text(dataset.id.uuidString)])
        await #expect(throws: (any Error).self) {
            try await library.proposeRecallRoadRoutes(tripID: trip.trip.id, datasetID: dataset.id, tasks: plan.tasks)
        }
    }
    @Test func overnightMissingHistoryIsNotAutomaticallyFilledWithADirectRoadTrip() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 23:00:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let plan = try RecallRoadRoutingPlan(workspace: await library.tripWorkspace(tripID: trip.trip.id))
        #expect(plan.tasks.isEmpty && plan.unresolvedIntervalCount > 0)
    }
    @Test func photoTravelProducesModeAlternativesButNearbyNoiseDoesNotBecomeARoadTrip() async throws {
        for (longitude, expected) in [(0.002, 2), (0.0001, 0)] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let helper = PhotoGPSEvidenceTests()
            _ = try helper.photo(fixture, "A.jpg")
            _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:02:00", coordinate: (0, longitude))
            let (library, trip) = try await helper.trip(fixture)
            _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
            let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
            let plan = try RecallRoadRoutingPlan(workspace: workspace)
            #expect(plan.tasks.count == expected)
            #expect(plan.assumptions == RecallRoadRoutingPlan.selectionAssumptions)
            if expected > 0 { #expect(Set(plan.tasks.map(\.mode)) == Set([.walking,.driving])) }
            else { #expect(plan.nearbyIntervalCount > 0) }
        }
    }
    @Test func staleOrHistoricalEvidenceCannotStartFreshRoadReconstruction() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let historical = try await library.tripWorkspace(tripID: trip.trip.id, analysisID: analysis.id)
        #expect(throws: (any Error).self) { try RecallRoadRoutingPlan(workspace: historical) }
        _ = try await library.correctClock(photoIDs: [try #require(historical.photos.first?.photoID)], parameters: ClockParameters(offsetSeconds: 60), reason: "Generated change")
        let stale = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(throws: (any Error).self) { try RecallRoadRoutingPlan(workspace: stale) }
    }
}
