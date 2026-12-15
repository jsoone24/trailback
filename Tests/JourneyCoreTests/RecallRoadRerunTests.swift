import Foundation
import Testing
@testable import JourneyCore

extension LibrarySession {
    /// Whether this session has read an area's road graph or built a snap index from one.
    var hasLoadedRoadGraph: Bool { networkCache != nil || networkSnapCache != nil }
    /// Keeps areas' access summaries in `directory`, as the app keeps them in its caches folder.
    func keepRoadAccess(in directory: URL) { roadAccessDirectory = directory }
}

/// 동선 계산 pressed again on a trip whose roads are all matched goes on with only what is left: the hops
/// whose road is saved for the same request come back without the area's graph being read.
struct RecallRoadRerunTests {
    @Test func aRerunWhoseRoadsAreSavedReadsNoGraph() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let tripID = workspace.revision.trip.id
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        let tasks = plan.assignments.filter { $0.datasetIDs.contains(network.id) }.map(\.task)
        try #require(!tasks.isEmpty)
        let first = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: tasks)
        try #require(first.count == tasks.count)
        let saved = try await library.routingSnapshot().proposals.count

        // A new session, as after the app opens again: nothing is read into memory yet.
        let reopened = try LibrarySession.open(at: f.library)
        let again = try await reopened.prepareRegionalRecallRoadRouting(tripID: tripID)
        let rerun = try await reopened.proposeRegionalRecallRoadRoutes(plan: again, datasetID: network.id, tasks: tasks)
        #expect(rerun.map(\.id) == first.map(\.id))
        #expect(await reopened.hasLoadedRoadGraph == false)
        #expect(try await reopened.routingSnapshot().proposals.count == saved)
    }

    @Test func aHopStillToMatchReadsTheGraph() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (_, workspace, _, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let reopened = try LibrarySession.open(at: f.library)
        let plan = try await reopened.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id)
        let tasks = plan.assignments.filter { $0.datasetIDs.contains(network.id) }.map(\.task)
        try #require(!tasks.isEmpty)
        let proposals = try await reopened.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: tasks)
        #expect(proposals.count == tasks.count)
        #expect(await reopened.hasLoadedRoadGraph)
    }

    /// A saved walk on a road the walking profile allows is matched (feasible, no walkway comparison):
    /// rerunning it reads the area's walking rings from the summary kept on this Mac, not the graph.
    @Test func aRerunOfASavedWalkReadsTheKeptWalkingRingsNotTheGraph() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let start = ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z")!
        let coordinates = [(0.0, 0.0), (0.0, 0.0005), (0.0, 0.001), (0.0005, 0.001), (0.001, 0.001)]
        let formatter = ISO8601DateFormatter()
        let track = coordinates.enumerated().map { index, pair in
            "<trkpt lat='\(pair.0)' lon='\(pair.1)'><time>\(formatter.string(from: start.addingTimeInterval(Double(index) * 60)))</time><hdop>1</hdop></trkpt>"
        }.joined()
        let gpx = f.root.appendingPathComponent("Generated-walk.gpx")
        try Data(("<gpx><trk><trkseg>" + track + "</trkseg></trk></gpx>").utf8).write(to: gpx)
        let library = try LibrarySession.create(at: f.library, title: "Generated walk")
        let kept = f.root.appendingPathComponent("RoadAccess", isDirectory: true)
        await library.keepRoadAccess(in: kept)
        let evidence = try await library.importEvidence(at: gpx)
        let trip = try await library.saveTrip(title: "걷기", start: start, end: start.addingTimeInterval(600),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let nodes = coordinates.enumerated().map { index, pair in "<node id='\(index + 1)' lat='\(pair.0)' lon='\(pair.1)'/>" }.joined()
        let xml = "<osm>" + nodes + "<way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><nd ref='5'/><tag k='highway' v='residential'/></way></osm>"
        let osm = f.root.appendingPathComponent("Generated-walk.osm"); try Data(xml.utf8).write(to: osm)
        let network = try await library.importNetwork(at: osm, origin: .synthetic)

        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: trip.trip.id)
        let tasks = plan.assignments.filter { $0.datasetIDs.contains(network.id) && $0.task.mode == .walking }.map(\.task)
        try #require(!tasks.isEmpty)
        let first = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: tasks)
        let walk = try #require(first.first?.options.first { $0.path.feasibleUnderProfile == true })
        #expect(walk.pedestrianMatch == nil)
        let saved = try await library.routingSnapshot().proposals.count

        let reopened = try LibrarySession.open(at: f.library)
        await reopened.keepRoadAccess(in: kept)
        let again = try await reopened.prepareRegionalRecallRoadRouting(tripID: trip.trip.id)
        let rerun = try await reopened.proposeRegionalRecallRoadRoutes(plan: again, datasetID: network.id, tasks: tasks)
        #expect(rerun.map(\.id) == first.map(\.id))
        #expect(await reopened.hasLoadedRoadGraph == false)
        #expect(try await reopened.routingSnapshot().proposals.count == saved)

        // With nothing kept on this Mac the rings come from the graph, and the saved walk still stands.
        let uncached = try LibrarySession.open(at: f.library)
        await uncached.keepRoadAccess(in: f.root.appendingPathComponent("Empty", isDirectory: true))
        let third = try await uncached.prepareRegionalRecallRoadRouting(tripID: trip.trip.id)
        let fallback = try await uncached.proposeRegionalRecallRoadRoutes(plan: third, datasetID: network.id, tasks: tasks)
        #expect(fallback.map(\.id) == first.map(\.id))
        #expect(await uncached.hasLoadedRoadGraph)
    }
}
