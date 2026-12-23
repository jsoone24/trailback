import Foundation
import Testing
@testable import JourneyCore

struct RegionalRecallRoutingTests {
    func source(_ f: ArchiveFixture, library: LibrarySession, longitude: Double, title: String) async throws -> NetworkDataset {
        let coordinates = [(0.0,longitude),(0.0,longitude+0.0005),(0.0,longitude+0.001),(0.0005,longitude+0.001),(0.001,longitude+0.001)]
        let nodes = coordinates.enumerated().map { "<node id='\($0.offset+1)' lat='\($0.element.0)' lon='\($0.element.1)'/>" }.joined()
        let file = f.root.appendingPathComponent(title+".osm")
        try Data(("<osm>"+nodes+"<way id='100'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><nd ref='5'/><tag k='highway' v='residential'/></way></osm>").utf8).write(to: file)
        return try await library.importNetwork(at: file, origin: .synthetic)
    }

    @Test func sourcePreparationIsReadOnlyAndTriesConnectedAlternativeAfterFailure() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, movement, disconnected, _) = try await RecallRouteStagePreviewTests().setup(f)
        let connected = try await source(f, library: library, longitude: 0, title: "Generated connected")
        let foreign = try await source(f, library: library, longitude: 120, title: "Generated foreign")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id, preferredDatasetID: disconnected.id)
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        let assignments = plan.assignments.filter { $0.task.movementID == movement.id }
        #expect(!assignments.isEmpty && assignments.allSatisfy { $0.datasetIDs == [disconnected.id, connected.id] })
        #expect(!assignments.contains { $0.datasetIDs.contains(foreign.id) })
        let requests = assignments.map(\.task)
        let failed = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: disconnected.id, tasks: requests)
        #expect(failed.allSatisfy { $0.options.isEmpty && $0.unknownReason != nil })
        let paths = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: connected.id, tasks: requests)
        #expect(paths.allSatisfy { $0.options.contains { $0.path.feasibleUnderProfile == true && Set($0.path.wayIDs) == [100] } })
        #expect(try await library.routingSnapshot().proposals.count == failed.count + paths.count)
        await #expect(throws: (any Error).self) {
            try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: foreign.id, tasks: requests)
        }
        // A foreign preferred source cannot hide an older suitable region either.
        let other = try await library.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id, preferredDatasetID: foreign.id)
        #expect(other.assignments.allSatisfy { !$0.datasetIDs.contains(foreign.id) })
    }

    @Test func aSavedManualPartitionInvalidatesPreparedWorkAndIsExcludedOnReprepare() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, movement, network, points) = try await RecallRouteStagePreviewTests().setup(f)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id)
        let preview = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id, movementID: movement.id,
            datasetID: network.id, boundaries: [.init(endObservationID: points[2].id, mode: .road), .init(endObservationID: points[4].id, mode: .walking)])
        let choices = preview.stages.map { RecallRouteStageChoice(stageID: $0.stage.id, pathID: $0.proposal?.options.first?.id) }
        _ = try await library.acceptRecallRouteStages(preview, choices: choices, reason: "Generated manual transfer")
        let before = try await library.routingSnapshot().proposals.count
        await #expect(throws: (any Error).self) {
            try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: plan.assignments.map(\.task))
        }
        let fresh = try await library.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id)
        #expect(fresh.preservedMovementIDs == [movement.id])
        #expect(!fresh.assignments.contains { $0.task.movementID == movement.id })
        #expect(try await library.routingSnapshot().proposals.count == before)
    }

    @Test func changedTripAndCorruptRetainedSourcesFailBeforeNewProposals() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id)
        let trip = workspace.revision.trip
        _ = try await library.saveTrip(id: trip.id, title: "Generated revised", start: trip.start, end: trip.end,
            timeZoneID: trip.timeZoneID, photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs)
        await #expect(throws: (any Error).self) {
            try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: plan.assignments.map(\.task))
        }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("Generated corruption".utf8)), .text(network.id.uuidString)])
        _ = try await library.analyzeTrip(tripID: trip.id)
        let blocked = try await library.prepareRegionalRecallRoadRouting(tripID: trip.id)
        #expect(blocked.assignments.isEmpty && !blocked.missingNetworkMovementIDs.isEmpty)
        #expect(blocked.warnings.count == 1)
    }
    /// The areas of other trips are not read for a whole trip either: one unreadable there says nothing here.
    @Test func aWholeTripReadsOnlyTheAreasItsMovesTouch() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let distant = try await source(f, library: library, longitude: 120, title: "Generated other trip")
        let tripID = workspace.revision.trip.id
        let before = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("Generated corruption".utf8)), .text(distant.id.uuidString)])
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        #expect(plan.warnings.isEmpty && !plan.datasetOrder.contains(distant.id))
        #expect(!plan.assignments.isEmpty && plan.assignments.map(\.datasetIDs) == before.assignments.map(\.datasetIDs))
        #expect(plan.assignments.allSatisfy { $0.datasetIDs == [network.id] })
    }
    @Test func distantDaysSelectTheirOwnSourcesAndLeaveUncoveredRegionUnknownOnReopen() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Generated three-region route")
        let formatter = ISO8601DateFormatter(), start = TripTests.start
        var segments: [String] = []
        for (day, longitude) in [0.0, 120.0, 60.0].enumerated() {
            let coordinates = [(0.0,longitude),(0.0,longitude+0.0005),(0.0,longitude+0.001),(0.0005,longitude+0.001),(0.001,longitude+0.001)]
            let samples = coordinates.enumerated().map { index, pair in
                "<trkpt lat='\(pair.0)' lon='\(pair.1)'><time>\(formatter.string(from: start.addingTimeInterval(Double(day)*86400+Double(index)*60)))</time></trkpt>"
            }.joined()
            segments.append("<trkseg>"+samples+"</trkseg>")
        }
        let file = f.root.appendingPathComponent("Generated three regions.gpx")
        try Data(("<gpx><trk>"+segments.joined()+"</trk></gpx>").utf8).write(to: file)
        let gps = try await library.importEvidence(at: file)
        let revision = try await library.saveTrip(title: "Generated only", start: start, end: start.addingTimeInterval(3*86400),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [gps.id])
        let analysis = try await library.analyzeTrip(tripID: revision.trip.id)
        let local = try await source(f, library: library, longitude: 0, title: "Generated first region")
        let distant = try await source(f, library: library, longitude: 120, title: "Generated second region")
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: revision.trip.id, preferredDatasetID: distant.id)
        #expect(plan.missingNetworkMovementIDs.count == 1)
        #expect(plan.assignments.contains { $0.datasetIDs == [local.id] })
        #expect(plan.assignments.contains { $0.datasetIDs == [distant.id] })
        let firstDay = try #require(TripRecallDay.days(for: revision.trip).first)
        let scoped = try await library.prepareRegionalRecallRoadRouting(tripID: revision.trip.id, restrictingTo: firstDay)
        #expect(!scoped.assignments.isEmpty)
        #expect(scoped.assignments.allSatisfy { $0.datasetIDs == [local.id] })
        #expect(scoped.missingNetworkMovementIDs.isEmpty)
        let outsideTasks = plan.assignments.filter { $0.datasetIDs == [distant.id] }.map(\.task)
        await #expect(throws: (any Error).self) {
            try await library.proposeRegionalRecallRoadRoutes(plan: scoped, datasetID: distant.id, tasks: outsideTasks)
        }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
        for datasetID in plan.datasetOrder {
            let tasks = plan.assignments.filter { $0.datasetIDs.contains(datasetID) }.map(\.task)
            if tasks.isEmpty { continue }
            let proposals = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: tasks)
            #expect(proposals.allSatisfy { $0.options.contains { $0.path.feasibleUnderProfile == true } })
        }
        let reopened = try LibrarySession.open(at: f.library)
        let proposals = try await reopened.routingSnapshot().proposals
        #expect(Set(proposals.map(\.datasetID)) == [local.id, distant.id])
        #expect(!proposals.contains { plan.missingNetworkMovementIDs.contains($0.movementID) })
        #expect(try await reopened.tripWorkspace(tripID: revision.trip.id).analysis?.id == analysis.id)
        let coverage = try await reopened.recallRouteCoverage(tripID: revision.trip.id)
        #expect(coverage.records.filter { $0.state == .missingNetwork }.count == 1)
        let firstCoverage = try await reopened.recallRouteCoverage(tripID: revision.trip.id, restrictingTo: firstDay)
        let expected = coverage.records.filter { firstDay.overlaps(start: $0.start, end: $0.end) }
        #expect(!expected.isEmpty && firstCoverage.records.map(\.id) == expected.map(\.id))
        #expect(firstCoverage.records.map(\.state) == expected.map(\.state))
    }

    @Test func photoEndpointCoverageCannotHideTheMiddleRecordedDetour() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "A.jpg", coordinate: (0, 0.00002))
        _ = try helper.photo(f, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0, 0.004))
        let (library, initial) = try await helper.trip(f)
        let gpx = f.root.appendingPathComponent("Generated detour.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0.00002'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.002' lon='0.002'><time>2026-06-14T00:05:00Z</time></trkpt><trkpt lat='0' lon='0.004'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
        let track = try await library.importEvidence(at: gpx)
        _ = try await library.saveTrip(id: initial.trip.id, title: initial.trip.title, start: initial.trip.start, end: initial.trip.end,
            timeZoneID: "UTC", photoIDs: initial.trip.photoIDs, evidenceSourceIDs: [track.id])
        _ = try await library.analyzeTrip(tripID: initial.trip.id, photoEvidence: .exifGPSAndHumanPlaces)
        let file = f.root.appendingPathComponent("Generated endpoint-only.osm")
        try Data("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.004'/><way id='1'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/></way></osm>".utf8).write(to: file)
        let network = try await library.importNetwork(at: file, origin: .synthetic)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: initial.trip.id, preferredDatasetID: network.id)
        let workspace = try await library.tripWorkspace(tripID: initial.trip.id)
        let photoSource = try #require(workspace.observations.first { $0.origin == .photoGPS }?.sourceID)
        let movement = try #require(workspace.analysis?.movements.first { $0.sourceID == photoSource })
        #expect(plan.missingNetworkMovementIDs.contains(movement.id))
        #expect(!plan.assignments.contains { $0.task.movementID == movement.id })
        #expect(try await library.routingSnapshot().proposals.isEmpty)
    }

    @Test func cancellationAndChangedRetainedBytesDoNotWriteProposals() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, _, network, _) = try await RecallRouteStagePreviewTests().setup(f)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: workspace.revision.trip.id)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: plan.assignments.map(\.task))
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("Generated corruption after prepare".utf8)), .text(network.id.uuidString)])
        await #expect(throws: (any Error).self) {
            try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: network.id, tasks: plan.assignments.map(\.task))
        }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
    }

}
