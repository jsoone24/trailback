import Foundation
import Testing
@testable import JourneyCore

struct RegionalCandidateFallbackTests {
    @Test func failureInOneExtractDoesNotExhaustAnotherOrHideItsMapLine() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time:"2026:06:14 00:05:00", coordinate:(0,0.002))
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        var sources:[NetworkDataset] = [], original:[RoadRouteProposal] = []
        func put(_ proposal: RoadRouteProposal) throws {
            try db.execute("UPDATE entities SET payload=? WHERE id=?", [.data(JSONEncoder().encode(proposal)),.text(proposal.id.uuidString)])
        }
        for name in ["First","Second"] {
            let file = f.root.appendingPathComponent(name+".osm")
            let xml = RoutingPersistenceTests.xml.replacingOccurrences(of:"</way>",with:"<tag k='name' v='"+name+"'/></way>")
            try Data(xml.utf8).write(to:file)
            let dataset = try await s.importNetwork(at:file,origin:.synthetic)
            sources.append(dataset)
            var p = try await s.proposeRoadRoute(tripID:tid,movementID:movement.id,datasetID:dataset.id,mode:.driving)
            #expect(p.options.contains { $0.path.feasibleUnderProfile == true })
            p.drivingTimingVersion=nil;try put(p);original.append(p)
        }
        func plan() async throws -> RecallDrivingRecheckPlan {
            try await s.prepareMissingRoadDrivingRecheck(tripID:tid,revisionID:analysis.tripRevisionID,analysisID:analysis.id)
        }
        #expect(try await plan().count == 2)
        // A historical full-road search succeeded in both extracts; the latest
        // source has already been rechecked and no longer supports the time.
        var failed = try await s.proposeRoadRoute(tripID:tid,movementID:movement.id,datasetID:sources[1].id,mode:.driving)
        failed = RoadRouteProposal(id:failed.id,tripID:failed.tripID,analysisID:failed.analysisID,analysisSignature:failed.analysisSignature,
            movementID:failed.movementID,datasetID:failed.datasetID,datasetDigest:failed.datasetDigest,mode:.driving,
            maximumSnapDistance:failed.maximumSnapDistance,requestSignature:failed.requestSignature,points:failed.points,
            isPartial:false,options:[],unknownReason:"Synthetic failed check",createdAt:failed.createdAt)
        failed.drivingTimingVersion=DrivingTimingProfile.version;try put(failed)
        let remaining = try await plan()
        #expect(remaining.count == 1 && remaining.batches.first?.datasetID == sources[0].id)
        let result = try await s.recheckRecallDrivingBatch(try #require(remaining.batches.first),plan:remaining)
        #expect(result.candidates == 1)
        let reopened=try LibrarySession.open(at:f.library)
        var map = try await reopened.recallMapSnapshot(tripID:tid,includeRoadCandidates:true).map
        #expect(map.layers.contains { $0.roadSourceTitle == sources[0].title && $0.mapLineParts.first?.count ?? 0 >= 2 })
        #expect(try await plan().count == 0)
        // The last-saved walking candidate is preferred, but its source becomes unreadable.
        let summaries = f.root.appendingPathComponent("RoadAccess")
        await reopened.useRoadAccessCache(at:summaries)
        _ = try await reopened.proposeRoadRoute(tripID:tid,movementID:movement.id,datasetID:sources[1].id,mode:.walking)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("unreadable".utf8)),.text(sources[1].id.uuidString)])
        // Its access summary is known, so the saved walking line still draws without reading the area.
        map = try await reopened.recallMapSnapshot(tripID:tid,includeRoadCandidates:true).map
        #expect(map.layers.contains { $0.roadSourceTitle == sources[1].title && $0.roadMode == .walking })
        #expect(!map.warnings.contains { $0.contains(sources[1].title) })
        // Without a summary the area is read, fails, and the other area's line stands in.
        map = try await LibrarySession.open(at:f.library).recallMapSnapshot(tripID:tid,includeRoadCandidates:true).map
        #expect(map.layers.contains { $0.roadSourceTitle == sources[0].title })
        #expect(!map.layers.contains { $0.roadSourceTitle == sources[1].title })
        #expect(map.warnings.contains { $0.contains(sources[1].title) })
        let records = try await reopened.routingSnapshot()
        #expect(original.allSatisfy(records.proposals.contains) && records.reviews.isEmpty)
    }

    /// A trip with one photo hop and one synthetic area; the second photo's time sets how fast the hop is.
    private func hop(_ f: ArchiveFixture, secondPhoto time: String = "2026:06:14 00:05:00") async throws
        -> (session: LibrarySession, tripID: UUID, movementID: UUID, area: NetworkDataset) {
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time:time, coordinate:(0,0.002))
        let (s,trip) = try await h.trip(f)
        let analysis = try await s.analyzeTrip(tripID:trip.trip.id,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let file = f.root.appendingPathComponent("Area.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:file)
        return (s, trip.trip.id, movement.id, try await s.importNetwork(at:file,origin:.synthetic))
    }

    private func breakBytes(_ f: ArchiveFixture, of area: NetworkDataset) throws {
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("unreadable".utf8)),.text(area.id.uuidString)])
    }

    private func insertProposalRow(_ f: ArchiveFixture, payload: String) throws {
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,'roadProposal',?)", [.text(UUID().uuidString),.data(Data(payload.utf8))])
    }

    private func opened(_ f: ArchiveFixture, summaries: URL?) async throws -> LibrarySession {
        let session = try LibrarySession.open(at:f.library)
        await session.useRoadAccessCache(at:summaries)
        return session
    }

    private func candidates(_ session: LibrarySession, _ tripID: UUID) async throws -> RecallMapSnapshot {
        try await session.recallPresentation(tripID:tripID).map.map
    }

    @Test func presentationDrawsASavedRoadWithoutReadingItsArea() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let summaries = f.root.appendingPathComponent("RoadAccess")
        let (s,tid,movementID,area) = try await hop(f)
        await s.useRoadAccessCache(at:summaries)
        let proposal = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        try breakBytes(f, of:area)
        // Unreadable bytes would hide the line and name the area in a warning; a known summary reads nothing.
        let map = try await candidates(opened(f, summaries:summaries), tid)
        #expect(map.layers.contains { $0.roadProposalID == proposal.id && $0.kind == .unreviewedHypothesis })
        #expect(!map.warnings.contains { $0.contains(area.title) })
    }

    @Test func anAreaWithoutSummaryIsParsedOnceThenRemembered() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let summaries = f.root.appendingPathComponent("RoadAccess")
        let (s,tid,movementID,area) = try await hop(f)
        // Saved by a session that keeps no summaries, as an older build did.
        await s.useRoadAccessCache(at:nil)
        let proposal = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        let key = RetainedRoadNetworkKey(area)
        #expect(RoadAccessDiskCache.read(key, in:summaries) == nil)
        var map = try await candidates(opened(f, summaries:summaries), tid)
        #expect(map.layers.contains { $0.roadProposalID == proposal.id })
        #expect(RoadAccessDiskCache.read(key, in:summaries) != nil)
        try breakBytes(f, of:area)
        map = try await candidates(opened(f, summaries:summaries), tid)
        #expect(map.layers.contains { $0.roadProposalID == proposal.id })
        #expect(!map.warnings.contains { $0.contains(area.title) })
    }

    @Test func proposingARouteLeavesItsAccessSummaryOnDisk() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let summaries = f.root.appendingPathComponent("RoadAccess")
        let (s,tid,_,area) = try await hop(f)
        await s.useRoadAccessCache(at:summaries)
        let plan = try RecallRoadRoutingPlan(workspace: await s.tripWorkspace(tripID:tid))
        #expect(!plan.tasks.isEmpty)
        let saved = try await s.proposeRecallRoadRoutes(tripID:tid,datasetID:area.id,tasks:plan.tasks)
        #expect(saved.count == plan.tasks.count)
        #expect(RoadAccessDiskCache.read(RetainedRoadNetworkKey(area), in:summaries) != nil)
    }

    @Test func anotherTripsBrokenProposalDoesNotBlockOpening() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        let proposal = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        try insertProposalRow(f, payload:"{\"tripID\":\"\(UUID().uuidString)\",\"mode\":\"walking\"}")
        try insertProposalRow(f, payload:"not a proposal")
        let session = try LibrarySession.open(at:f.library)
        // The whole-library snapshot still fails on these rows; opening this trip does not read them.
        await #expect(throws: (any Error).self) { try await session.routingSnapshot() }
        let map = try await candidates(session, tid)
        #expect(map.layers.contains { $0.roadProposalID == proposal.id })
    }

    @Test func supersededAnalysisProposalsAreNotDecoded() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        let proposal = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        try insertProposalRow(f, payload:"{\"tripID\":\"\(tid.uuidString)\",\"analysisID\":\"\(UUID().uuidString)\",\"mode\":\"walking\"}")
        let map = try await candidates(LibrarySession.open(at:f.library), tid)
        #expect(map.layers.contains { $0.roadProposalID == proposal.id })
    }

    @Test func ownerChosenModeDrawsAnUnfittingRoad() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        // About 220 m in 30 s: faster than the walking profile allows.
        let (s,tid,movementID,area) = try await hop(f, secondPhoto:"2026:06:14 00:00:30")
        let proposal = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        #expect(!proposal.options.isEmpty && !proposal.options.contains { $0.path.feasibleUnderProfile == true })
        var map = try await candidates(s, tid)
        #expect(!map.layers.contains { $0.roadProposalID == proposal.id })
        let analysisID = try #require(try await s.tripWorkspace(tripID:tid).analysis?.id)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"도보",mode:.walking,reason:"직접 걸었음")
        map = try await candidates(s, tid)
        let line = try #require(map.layers.first { $0.roadProposalID == proposal.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .walking && line.geometry.count >= 2)
    }

    @Test func ownerChosenRoadFasterThanAFlightStaysDrawn() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        // About 6.7 km in one minute: a speed the map otherwise reads as a flight's straight join.
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time:"2026:06:14 00:01:00", coordinate:(0,0.06))
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let file = f.root.appendingPathComponent("Long.osm")
        let nodes = (0...12).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * 0.005)'/>" }.joined()
        let refs = (0...12).map { "<nd ref='\($0 + 1)'/>" }.joined()
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/></way></osm>".utf8).write(to:file)
        _ = try await s.importNetwork(at:file,origin:.synthetic)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let saved = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id))
        let line = try #require(try await candidates(s, tid).layers.first { $0.roadProposalID == saved.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.ownerChoseMode)
        // The owner's road is not hidden as a flight hop, also on a day's copy of the line.
        #expect(!line.isUnreviewedFlightHop && !line.displaying(dayKey:nil).isUnreviewedFlightHop)
        var unchosen = line; unchosen.ownerChoseMode = false
        #expect(unchosen.isUnreviewedFlightHop)
    }

    @Test func aModeSavedWithoutItsRoadIsListedForTheNextOpen() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        #expect(try await s.movesMissingOwnerRoad(tripID:tid).isEmpty)
        let analysisID = try #require(try await s.tripWorkspace(tripID:tid).analysis?.id)
        // The mode is saved, but its road search never ran (it waited behind other work and was dropped).
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let session = try LibrarySession.open(at:f.library)
        #expect(try await session.movesMissingOwnerRoad(tripID:tid) == [movementID])
        let restored = try await session.proposeMissingOwnerRoads(tripID:tid)
        let road = try #require(restored.first)
        #expect(restored.count == 1 && road.movementID == movementID && road.mode == .driving && road.datasetID == area.id)
        #expect(try await candidates(session, tid).layers.contains { $0.roadProposalID == road.id && $0.ownerChoseMode })
        // Looked for once: nothing is listed again.
        #expect(try await session.movesMissingOwnerRoad(tripID:tid).isEmpty)
    }

    @Test func anOwnersEmptyRoadFromEarlierNodeRulesIsLookedForAgain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        let analysisID = try #require(try await s.tripWorkspace(tripID:tid).analysis?.id)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let saved = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movementID))
        #expect(!saved.options.isEmpty && saved.nodeRulesVersion == NetworkAccess.nodeRulesVersion)
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        // An empty road saved under the current rules was looked for: it is not listed.
        try db.execute("UPDATE entities SET payload=CAST(json_set(CAST(payload AS TEXT),'$.options',json('[]')) AS BLOB) WHERE id=?",
            [.text(saved.id.uuidString)])
        #expect(try await LibrarySession.open(at:f.library).movesMissingOwnerRoad(tripID:tid).isEmpty)
        // The same empty road from before the rules were recorded, when passable barriers were closed.
        try db.execute("UPDATE entities SET payload=CAST(json_remove(CAST(payload AS TEXT),'$.nodeRulesVersion') AS BLOB) WHERE id=?",
            [.text(saved.id.uuidString)])
        let session = try LibrarySession.open(at:f.library)
        #expect(try await session.movesMissingOwnerRoad(tripID:tid) == [movementID])
        let restored = try await session.proposeMissingOwnerRoads(tripID:tid)
        let road = try #require(restored.first)
        #expect(restored.count == 1 && road.id != saved.id && road.movementID == movementID && road.datasetID == area.id)
        #expect(!road.options.isEmpty && road.nodeRulesVersion == NetworkAccess.nodeRulesVersion)
        #expect(try await candidates(session, tid).layers.contains { $0.roadProposalID == road.id && $0.ownerChoseMode })
        #expect(try await session.movesMissingOwnerRoad(tripID:tid).isEmpty)
    }

    @Test func ownerChosenModeKeepsAFittingRoadOverANewerUnfittingOne() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        let fitting = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        #expect(fitting.options.contains { $0.path.feasibleUnderProfile == true })
        let file = f.root.appendingPathComponent("Other.osm")
        try Data(RoutingPersistenceTests.xml.replacingOccurrences(of:"</way>",with:"<tag k='name' v='Other'/></way>").utf8).write(to:file)
        let other = try await s.importNetwork(at:file,origin:.synthetic)
        let unfitting = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:other.id,mode:.walking)
        #expect(unfitting.createdAt > fitting.createdAt && !unfitting.isPartial && !fitting.isPartial)
        // The newer whole-hop road from the other area no longer fits the photo times.
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        for index in unfitting.options.indices {
            try db.execute("UPDATE entities SET payload=CAST(json_set(CAST(payload AS TEXT),?,json('false')) AS BLOB) WHERE id=?",
                [.text("$.options[\(index)].path.feasibleUnderProfile"),.text(unfitting.id.uuidString)])
        }
        let analysisID = try #require(try await s.tripWorkspace(tripID:tid).analysis?.id)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"도보",mode:.walking,reason:"직접 걸었음")
        let session = try LibrarySession.open(at:f.library)
        let map = try await candidates(session, tid)
        #expect(map.layers.contains { $0.roadProposalID == fitting.id })
        #expect(!map.layers.contains { $0.roadProposalID == unfitting.id })
        let walking = try await session.recallRoadModeAlternatives(tripID:tid,displayedProposalID:fitting.id).filter { $0.roadMode == .walking }
        #expect(walking.map(\.roadProposalID) == [fitting.id])
    }

    @Test func anotherTripsReviewedBrokenProposalDoesNotBlockOpening() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        let proposal = try await s.proposeRoadRoute(tripID:tid,movementID:movementID,datasetID:area.id,mode:.walking)
        // Another trip reviewed a road whose saved row no longer decodes.
        let broken = UUID()
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,'roadProposal',?)", [.text(broken.uuidString),
            .data(Data("{\"tripID\":\"\(UUID().uuidString)\",\"mode\":\"walking\"}".utf8))])
        let review = RoadRouteReview(id:UUID(),proposalID:broken,pathID:nil,reason:"합성 검토",createdAt:Date(),supersedesID:nil)
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,'roadReview',?)", [.text(review.id.uuidString),.data(JSONEncoder().encode(review))])
        let map = try await candidates(LibrarySession.open(at:f.library), tid)
        #expect(map.layers.contains { $0.roadProposalID == proposal.id })
    }

    @Test func oneHopRecheckSavesARoadTheNextOpenDraws() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let summaries = f.root.appendingPathComponent("RoadAccess")
        let (s,tid,movementID,area) = try await hop(f)
        await s.useRoadAccessCache(at:summaries)
        let analysisID = try #require(try await s.tripWorkspace(tripID:tid).analysis?.id)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let saved = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movementID))
        #expect(saved.mode == .driving && saved.datasetID == area.id && saved.movementID == movementID)
        #expect(RoadAccessDiskCache.read(RetainedRoadNetworkKey(area), in:summaries) != nil)
        // The next open draws it from the library alone, as a dashed guess.
        let map = try await candidates(opened(f, summaries:summaries), tid)
        let line = try #require(map.layers.first { $0.roadProposalID == saved.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.geometry.count >= 2)
        #expect(!map.layers.contains { $0.roadMode == .walking })
    }

    @Test func aForcedHopModeSavesARoadTheMapDraws() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        // About 5.5 km in 20 s: too fast for any road, so the road plan leaves the move out.
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time:"2026:06:14 00:00:20", coordinate:(0,0.05))
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let file = f.root.appendingPathComponent("Long.osm")
        let nodes = (0...10).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * 0.005)'/>" }.joined()
        let refs = (0...10).map { "<nd ref='\($0 + 1)'/>" }.joined()
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/></way></osm>".utf8).write(to:file)
        let area = try await s.importNetwork(at:file,origin:.synthetic)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let workspace = try await s.tripWorkspace(tripID:tid)
        let plan = try RecallRoadRoutingPlan(workspace:workspace,acceptedModes:[movement.id:.road])
        #expect(plan.skipped.contains { $0.movementID == movement.id && $0.reason == .roadTimeConflict })
        let saved = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id))
        #expect(saved.datasetID == area.id && saved.points.count == 2 && saved.options.contains { $0.path.geometry.count >= 2 })
        // It cannot fit the photo times, and the owner's mode draws it anyway, dashed.
        let map = try await candidates(s, tid)
        let line = try #require(map.layers.first { $0.roadProposalID == saved.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving)
    }

    /// The app moved the first photo of a hop to a wide position (the plan leaves the hop out for it).
    /// The owner's mode still finds the road between the hop's two ends on this Mac.
    @Test func anOwnersModeFindsARoadFromAWidePositionTheAppMoved() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time:"2026:06:14 10:00:00", coordinate:(0.001,0), camera:"Phone", horizontalError:5)
        _ = try h.photo(f, "Guess.jpg", time:"2026:06:14 10:08:00", coordinate:(0.001,0.003), camera:"Phone", horizontalError:3_000)
        _ = try h.photo(f, "C.jpg", time:"2026:06:14 10:45:00", coordinate:(0.001,0.05), camera:"Phone", horizontalError:5)
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID:tid,photoEvidence:.exifGPS)
        let workspace = try await s.tripWorkspace(tripID:tid)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let movement = try #require(analysis.movements.first { movement in
            let points = movement.pointIDs.compactMap { byID[$0] }
            return points.count == 2 && TripAnalyzer.isUncertainPhotoCorrection(points[0]) && points[1].origin == .photoGPS
        })
        let file = f.root.appendingPathComponent("Long.osm")
        let nodes = (0...11).map { "<node id='\($0 + 1)' lat='0.001' lon='\(Double($0) * 0.005 - 0.002)'/>" }.joined()
        let refs = (0...11).map { "<nd ref='\($0 + 1)'/>" }.joined()
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/></way></osm>".utf8).write(to:file)
        let area = try await s.importNetwork(at:file,origin:.synthetic)
        let points = movement.pointIDs.compactMap { byID[$0] }
        #expect(RecallRoadRoutingPlan.drawnChoices(for:movement,points:points,choices:RecallUnknownHopText.choices).contains(.road))
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let plan = try RecallRoadRoutingPlan(workspace:try await s.tripWorkspace(tripID:tid),acceptedModes:[movement.id:.road])
        #expect(plan.skipped.contains { $0.movementID == movement.id && $0.reason == .uncertainLocation })
        let saved = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id))
        #expect(saved.datasetID == area.id && saved.mode == .driving && saved.points.map(\.id) == movement.pointIDs)
        #expect(saved.options.contains { $0.path.feasibleUnderProfile == true })
        #expect(saved.options.allSatisfy { $0.snaps.allSatisfy { $0.distanceMeters <= 100 } })
        // Drawn as a guess (dashed), never as the recorded route.
        let map = try await candidates(s, tid)
        let line = try #require(map.layers.first { $0.roadProposalID == saved.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.geometry.count >= 2)
    }

    /// An area kept for a long drive holds only its main roads: both photos lie about 170 m from the
    /// one road, outside the road's own bounds, so the plan finds no area for the hop. The owner's drive
    /// still joins its two ends on that road; a short hop the same distance off the road is not joined.
    @Test func anOwnersDriveFindsTheMainRoadAFewHundredMetresFromItsPhotos() async throws {
        func drive(to longitude: Double) async throws -> (RoadRouteProposal?, RecallMapSnapshot, NetworkDataset) {
            let f = try ArchiveFixture(); defer { f.clean() }
            let h = PhotoGPSEvidenceTests()
            _ = try h.photo(f, "A.jpg", time:"2026:06:14 10:00:00", coordinate:(0.0015,0))
            _ = try h.photo(f, "B.jpg", time:"2026:06:14 10:15:00", coordinate:(0.0015,longitude))
            let (s,trip) = try await h.trip(f), tid = trip.trip.id
            let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
            let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
            let file = f.root.appendingPathComponent("Main.osm")
            let nodes = (0...10).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * longitude / 10)'/>" }.joined()
            let refs = (0...10).map { "<nd ref='\($0 + 1)'/>" }.joined()
            try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/></way></osm>".utf8).write(to:file)
            let area = try await s.importNetwork(at:file,origin:.synthetic)
            _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
                decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
            let plan = try await s.prepareRegionalRecallRoadRouting(tripID:tid,movementID:movement.id)
            #expect(plan.missingNetworkMovementIDs.contains(movement.id) && plan.assignments.isEmpty && plan.skipped.isEmpty)
            return (try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id), try await candidates(s, tid), area)
        }
        // About 5.6 km in 15 minutes.
        let (road, map, area) = try await drive(to:0.05)
        let saved = try #require(road)
        #expect(saved.datasetID == area.id && saved.mode == .driving && saved.maximumSnapDistance == 250)
        #expect(saved.options.contains { $0.path.feasibleUnderProfile == true })
        #expect(saved.options.allSatisfy { $0.snaps.allSatisfy { (100...250).contains($0.distanceMeters) } })
        let line = try #require(map.layers.first { $0.roadProposalID == saved.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.geometry.count >= 2)
        // About 1.7 km: 170 m off is a tenth of the hop, too far to start its road.
        #expect(try await drive(to:0.015).0 == nil)
    }

    /// A drive the plan routes keeps its photo on the way when its road is found at the wider radii: a
    /// middle photo near the main road is matched with the two ends, and one far from every road leaves
    /// the hop with the line it had instead of a road that runs past the photo.
    @Test func anOwnersDriveKeepsItsMiddlePhotoOnTheMainRoad() async throws {
        func drive(middleLatitude: Double) async throws -> (RoadRouteProposal?, Int) {
            let f = try ArchiveFixture(); defer { f.clean() }
            let h = PhotoGPSEvidenceTests()
            _ = try h.photo(f, "A.jpg", time:"2026:06:14 10:00:00", coordinate:(0.0015,0))
            _ = try h.photo(f, "M.jpg", time:"2026:06:14 10:07:30", coordinate:(middleLatitude,0.025))
            _ = try h.photo(f, "B.jpg", time:"2026:06:14 10:15:00", coordinate:(0.0015,0.05))
            let (s,trip) = try await h.trip(f), tid = trip.trip.id
            let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
            let movement = try #require(analysis.movements.first { $0.pointIDs.count == 3 })
            let file = f.root.appendingPathComponent("Main.osm")
            let nodes = (0...10).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * 0.005)'/>" }.joined()
            let refs = (0...10).map { "<nd ref='\($0 + 1)'/>" }.joined()
            try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/></way></osm>".utf8).write(to:file)
            _ = try await s.importNetwork(at:file,origin:.synthetic)
            _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
                decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
            let plan = try await s.prepareRegionalRecallRoadRouting(tripID:tid,movementID:movement.id)
            #expect(plan.skipped.isEmpty)
            return (try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id), movement.pointIDs.count)
        }
        // The middle photo about 200 m from the road: all three photos are matched.
        let (near, count) = try await drive(middleLatitude:0.0018)
        let saved = try #require(near)
        #expect(saved.points.count == count && !saved.isPartial && saved.maximumSnapDistance == 250)
        #expect(saved.options.contains { $0.path.feasibleUnderProfile == true })
        // About 1.1 km from the road: no road is drawn past it.
        #expect(try await drive(middleLatitude:0.01).0 == nil)
    }

    /// A new analysis gives the hop new point IDs: the owner's mode follows it, the road saved for the
    /// old hop does not, and the plan still leaves the hop out. Its road is found again for the new one.
    @Test func anOwnersRoadIsFoundAgainAfterANewAnalysis() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg", time:"2026:06:14 10:00:00", coordinate:(0.001,0), camera:"Phone", horizontalError:5)
        _ = try h.photo(f, "Guess.jpg", time:"2026:06:14 10:08:00", coordinate:(0.001,0.003), camera:"Phone", horizontalError:3_000)
        _ = try h.photo(f, "C.jpg", time:"2026:06:14 10:45:00", coordinate:(0.001,0.05), camera:"Phone", horizontalError:5)
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        func wideHop(_ analysis: TripAnalysis) async throws -> MovementCandidate {
            let workspace = try await s.tripWorkspace(tripID:tid)
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            return try #require(analysis.movements.first { movement in
                let points = movement.pointIDs.compactMap { byID[$0] }
                return points.count == 2 && TripAnalyzer.isUncertainPhotoCorrection(points[0]) && points[1].origin == .photoGPS
            })
        }
        let analysis = try await s.analyzeTrip(tripID:tid,photoEvidence:.exifGPS)
        let movement = try await wideHop(analysis)
        let file = f.root.appendingPathComponent("Long.osm")
        let nodes = (0...11).map { "<node id='\($0 + 1)' lat='0.001' lon='\(Double($0) * 0.005 - 0.002)'/>" }.joined()
        let refs = (0...11).map { "<nd ref='\($0 + 1)'/>" }.joined()
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/></way></osm>".utf8).write(to:file)
        let area = try await s.importNetwork(at:file,origin:.synthetic)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        _ = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id))
        // Nothing is missing yet.
        #expect(try await s.proposeMissingOwnerRoads(tripID:tid).isEmpty)
        // An analysis made by older rules is made again.
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("UPDATE entities SET payload=CAST(json_set(CAST(payload AS TEXT),'$.ruleVersion',0) AS BLOB) WHERE id=?",
            [.text(analysis.id.uuidString)])
        let session = try LibrarySession.open(at:f.library)
        let fresh = try await session.analyzeTrip(tripID:tid,photoEvidence:.exifGPS)
        #expect(fresh.id != analysis.id)
        let moved = try await wideHop(fresh)
        let plan = try RecallRoadRoutingPlan(workspace:try await session.tripWorkspace(tripID:tid),acceptedModes:[moved.id:.road])
        #expect(plan.skipped.contains { $0.movementID == moved.id && $0.reason == .uncertainLocation })
        // The mode followed the hop; its road did not.
        let review = try await session.tripReviews().last { $0.analysisID == fresh.id && $0.candidateID == moved.id }
        #expect(review?.mode == .road)
        #expect(!(try await candidates(session, tid)).layers.contains { $0.movementID == moved.id && $0.roadProposalID != nil })
        let heard = RecallRailLineTests.Steps()
        let restored = try await session.proposeMissingOwnerRoads(tripID:tid) { heard.add($0, $1) }
        #expect(restored.count == 1)
        // The status line hears each move begin and the last one end.
        #expect(heard.all.map { "\($0.done)/\($0.total)" } == ["0/1", "1/1"])
        let road = try #require(restored.first)
        #expect(road.analysisID == fresh.id && road.movementID == moved.id && road.mode == .driving && road.datasetID == area.id)
        let line = try #require(try await candidates(session, tid).layers.first { $0.roadProposalID == road.id })
        #expect(line.kind == .unreviewedHypothesis && line.roadMode == .driving && line.geometry.count >= 2)
        // Found once: the next run has nothing to do.
        #expect(try await session.proposeMissingOwnerRoads(tripID:tid).isEmpty)
    }

    @Test func aModeSavedWhileTheTripIsRoutedLeavesTheRestOfTheSliceRunning() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s,tid,movementID,area) = try await hop(f)
        // The whole-trip 동선 계산 prepared its slices before the owner saved a mode for the hop.
        let plan = try await s.prepareRegionalRecallRoadRouting(tripID:tid)
        let tasks = plan.assignments.filter { $0.datasetIDs.contains(area.id) }.map(\.task)
        #expect(tasks.contains { $0.movementID == movementID })
        let analysisID = try #require(try await s.tripWorkspace(tripID:tid).analysis?.id)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        let driving = try await s.proposeRegionalRecallRoadRoutes(plan:plan,datasetID:area.id,tasks:tasks)
        #expect(driving.allSatisfy { $0.movementID == movementID && $0.mode == .driving })
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysisID,candidateID:movementID,
            decision:.accepted,title:"열차",mode:.rail,reason:"직접 고름")
        // A train has no road to find: the slice's old tasks for the hop are left out, nothing fails.
        let none = try await s.proposeRegionalRecallRoadRoutes(plan:plan,datasetID:area.id,tasks:tasks)
        #expect(none.isEmpty)
    }

    @Test func aForcedHopThatCannotFitReadsOnlyOneArea() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time:"2026:06:14 00:00:20", coordinate:(0,0.05))
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let nodes = (0...10).map { "<node id='\($0 + 1)' lat='0' lon='\(Double($0) * 0.005)'/>" }.joined()
        let refs = (0...10).map { "<nd ref='\($0 + 1)'/>" }.joined()
        for name in ["First","Second"] {
            let file = f.root.appendingPathComponent(name + ".osm")
            try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='highway' v='primary'/><tag k='name' v='\(name)'/></way></osm>".utf8).write(to:file)
            _ = try await s.importNetwork(at:file,origin:.synthetic)
        }
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
            decision:.accepted,title:"차량",mode:.road,reason:"직접 고름")
        _ = try #require(try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id))
        // No area can fit 5.5 km in 20 s, so the second one is neither read nor saved for it.
        // (Beside the record that no walk at its ends was wanted: `AccessLegs`.)
        let saved = try await s.routingSnapshot().proposals.filter { $0.movementID == movement.id && $0.accessLegsVersion == nil }
        #expect(saved.count == 1)
    }

    @Test func aHopWithoutAnAreaSavesNoRoad() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time:"2026:06:14 00:05:00", coordinate:(0,0.002))
        let (s,trip) = try await h.trip(f), tid = trip.trip.id
        let analysis = try await s.analyzeTrip(tripID:tid,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        // An area elsewhere: its bounds rule it out without reading it.
        let file = f.root.appendingPathComponent("Far.osm")
        try Data(RoutingPersistenceTests.xml.replacingOccurrences(of:"lat='0'",with:"lat='10'").replacingOccurrences(of:"lat='0.002'",with:"lat='10.002'").utf8).write(to:file)
        _ = try await s.importNetwork(at:file,origin:.synthetic)
        _ = try await s.reviewTripCandidate(tripID:tid,analysisID:analysis.id,candidateID:movement.id,
            decision:.accepted,title:"도보",mode:.walking,reason:"직접 고름")
        #expect(try await s.proposeOwnerRoad(tripID:tid,movementID:movement.id) == nil)
    }
}
