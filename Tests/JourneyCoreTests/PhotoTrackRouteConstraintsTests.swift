import Foundation
import Testing
@testable import JourneyCore

struct PhotoTrackRouteConstraintsTests {
    @Test(arguments:[false,true]) func photoRouteUsesLinkedTrackDetourThroughPersistedNetwork(useTimeline:Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate: (0, 0.00002))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(0,0.004))
        let (library,initial) = try await helper.trip(fixture)
        let gpx = "<gpx><trk><trkseg><trkpt lat='0' lon='0.00002'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.002' lon='0.002'><time>2026-06-14T00:05:00Z</time></trkpt><trkpt lat='0' lon='0.004'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>"
        let records = [(0.0,0.0,0.00002),(300.0,0.002,0.002),(600.0,0.0,0.004)].map { seconds,lat,lon in
            ["timestampMs":String(Int(TripTests.start.addingTimeInterval(seconds).timeIntervalSince1970*1000)),"latitudeE7":Int(lat*1e7),"longitudeE7":Int(lon*1e7),"accuracy":10] as [String:Any]
        }
        let file = fixture.root.appendingPathComponent(useTimeline ? "Generated.json" : "Generated.gpx")
        try (useTimeline ? JSONSerialization.data(withJSONObject:["locations":records]) : Data(gpx.utf8)).write(to:file)
        let source = try await library.importEvidence(at:file)
        _ = try await library.saveTrip(id:initial.trip.id,title:initial.trip.title,start:initial.trip.start,end:initial.trip.end,timeZoneID:"UTC",photoIDs:initial.trip.photoIDs,evidenceSourceIDs:[source.id])
        let analysis = try await library.analyzeTrip(tripID:initial.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:initial.trip.id)
        let photoSource = try #require(workspace.observations.first { $0.origin == .photoGPS }?.sourceID)
        let movement = try #require(analysis.movements.first { $0.sourceID == photoSource })
        let xml = "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0' lon='0.004'/><node id='4' lat='0.002' lon='0.002'/><way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way><way id='20'><nd ref='1'/><nd ref='4'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>"
        let networkFile = fixture.root.appendingPathComponent("Fork.osm"); try Data(xml.utf8).write(to:networkFile)
        let network = try await library.importNetwork(at:networkFile,origin:.synthetic)
        let proposal = try await library.proposeRoadRoute(tripID:initial.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:10)
        #expect(proposal.points.count == 3)
        #expect(proposal.points.contains { $0.sourceID == source.id && $0.coordinate.latitude == 0.002 })
        #expect(proposal.options.first?.path.geometry.contains { $0.latitude > 0.001 } == true)
        #expect(try await library.recallMapSnapshot(tripID:initial.trip.id,includeRoadCandidates:true).map.layers.contains { $0.roadProposalID == proposal.id })
        #expect(proposal.supportingTrackPoints?.count == 3)
        #expect(!proposal.isPartial)
        #expect(try await library.proposeRoadRoute(tripID:initial.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:10).id == proposal.id)
        let partial = try await library.proposeRoadRoute(tripID:initial.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:10,includedPointIDs:movement.pointIDs)
        #expect(partial.isPartial && partial.points.count == 2)
        let option = try #require(proposal.options.first)
        let retainedRaw = try #require(try await library.rawEvidence(sourceID:source.id))
        let database = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("corrupt generated support".utf8)),.text(source.id.uuidString)])
        await #expect(throws:(any Error).self) { try await library.proposeRoadRoute(tripID:initial.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:10) }
        await #expect(throws:(any Error).self) { try await library.recallMapSnapshot(tripID:initial.trip.id,includeRoadCandidates:true) }
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(retainedRaw),.text(source.id.uuidString)])
        try database.execute("DELETE FROM evidence_raw WHERE source_id=?",[.text(source.id.uuidString)])
        await #expect(throws:(any Error).self) { try await library.proposeRoadRoute(tripID:initial.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:10) }
        await #expect(throws:(any Error).self) { try await library.recallMapSnapshot(tripID:initial.trip.id,includeRoadCandidates:true) }
        try database.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)",[.text(source.id.uuidString),.text(source.contentDigest),.data(retainedRaw)])
        _ = try await library.reviewRoadRoute(proposalID:proposal.id,pathID:option.id,reason:"Generated detour evidence")
        let export = try await library.exportReviewedRoadRoute(proposalID:proposal.id,to:fixture.root)
        let json = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:export)) as? [String:Any])
        let properties = try #require((json["features"] as? [[String:Any]])?.first?["properties"] as? [String:Any])
        #expect((properties["supportingTrackObservationIDs"] as? [String])?.count == 3)
        #expect((properties["sourceSHA256"] as? [String:String])?[source.id.uuidString] == source.contentDigest)
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.routingSnapshot().proposals.first { $0.id == proposal.id } == proposal)
        let conflictingFile = fixture.root.appendingPathComponent("Other.gpx")
        try Data(gpx.replacingOccurrences(of:"0.002",with:"0.0021").utf8).write(to:conflictingFile)
        let conflictingSource = try await library.importEvidence(at:conflictingFile)
        let revision = try #require(try await library.snapshot().trips.trips.first)
        _ = try await library.saveTrip(id:initial.trip.id,title:revision.trip.title,start:revision.trip.start,end:revision.trip.end,timeZoneID:"UTC",photoIDs:revision.trip.photoIDs,evidenceSourceIDs:revision.trip.evidenceSourceIDs+[conflictingSource.id])
        #expect(try await library.tripWorkspace(tripID:initial.trip.id).isAnalysisStale)
        let newAnalysis = try await library.analyzeTrip(tripID:initial.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let newMovement = try #require(newAnalysis.movements.first { $0.sourceID == photoSource })
        let unknown = try await library.proposeRoadRoute(tripID:initial.trip.id,movementID:newMovement.id,datasetID:network.id,mode:.walking)
        #expect(unknown.options.isEmpty && unknown.unknownReason != nil)
        #expect(try await library.routingSnapshot().reviews.contains { $0.proposalID == proposal.id })
        await #expect(throws:(any Error).self) { try await library.exportReviewedRoadRoute(proposalID:proposal.id,to:fixture.root) }
    }
    let photoSource = UUID(), trackSource = UUID()
    func point(_ seconds: Double, _ lat: Double, _ lon: Double, origin: TrackObservation.Origin,
               source: UUID, segment: String = "one", accuracy: Double? = 10) throws -> TrackObservation {
        TrackObservation(sourceID: source, segmentID: segment, timestamp: TripTests.start.addingTimeInterval(seconds),
            coordinate: try GeoCoordinate(latitude: lat, longitude: lon), accuracyMeters: accuracy, origin: origin, sourcePath: "generated")
    }
    @Test func linkedRecordedDetourConstrainsPhotoPathAndRetainsSupport() throws {
        let a = try point(0,0,0,origin:.photoGPS,source:photoSource)
        let b = try point(300,0,0.004,origin:.humanPhotoPlace,source:photoSource)
        let raw = try [point(0,0,0,origin:.reportedLocation,source:trackSource),
            point(150,0.002,0.002,origin:.reportedLocation,source:trackSource),
            point(300,0,0.004,origin:.reportedLocation,source:trackSource)]
        let selection = try PhotoTrackRouteConstraints(observations:[a,b]+raw).select(photoPoints:[a,b])
        #expect(selection.unknownReason == nil)
        #expect(selection.points.map(\.id) == [a.id,raw[1].id,b.id])
        #expect(selection.supportingTrackPoints == raw)
    }
    @Test func semanticInterpretationsNeverBecomeMeasuredWaypoints() throws {
        let a = try point(0,0,0,origin:.photoGPS,source:photoSource)
        let b = try point(300,0,0.004,origin:.photoGPS,source:photoSource)
        let semantic = try point(150,1,1,origin:.timelineDerived,source:trackSource)
        let selection = try PhotoTrackRouteConstraints(observations:[a,b,semantic]).select(photoPoints:[a,b])
        #expect(selection.points == [a,b] && selection.supportingTrackPoints.isEmpty && selection.unknownReason == nil)
    }
    @Test func outsideEndpointSupportDoesNotExtendPhotoInterval() throws {
        let a = try point(0,0,0,origin:.photoGPS,source:photoSource)
        let b = try point(300,0,0.004,origin:.photoGPS,source:photoSource)
        let raw = try [point(-60,0,0,origin:.reportedLocation,source:trackSource),point(150,0.002,0.002,origin:.reportedLocation,source:trackSource),point(360,0,0.004,origin:.reportedLocation,source:trackSource)]
        let selection = try PhotoTrackRouteConstraints(observations:[a,b]+raw).select(photoPoints:[a,b])
        #expect(selection.unknownReason == nil && selection.supportingTrackPoints == raw)
        #expect(selection.points.map(\.id) == [a.id,raw[1].id,b.id])
        #expect(selection.points.first?.timestamp == a.timestamp && selection.points.last?.timestamp == b.timestamp)
    }
    @Test func conflictingTracksUncertainSamplesAndEndpointMismatchStayUnknown() throws {
        let a = try point(0,0,0,origin:.photoGPS,source:photoSource)
        let b = try point(300,0,0.004,origin:.photoGPS,source:photoSource)
        let valid = try [point(0,0,0,origin:.recordedTrack,source:trackSource),point(150,0.002,0.002,origin:.recordedTrack,source:trackSource),point(300,0,0.004,origin:.recordedTrack,source:trackSource)]
        let otherSource = UUID()
        let other = try valid.map { try point($0.timestamp.timeIntervalSince(TripTests.start),$0.coordinate.latitude,$0.coordinate.longitude,origin:.recordedTrack,source:otherSource) }
        #expect(try PhotoTrackRouteConstraints(observations:[a,b]+valid+other).select(photoPoints:[a,b]).unknownReason != nil)
        let wide = try point(150,0.002,0.002,origin:.recordedTrack,source:trackSource,accuracy:500)
        #expect(try PhotoTrackRouteConstraints(observations:[a,b,valid[0],wide,valid[2]]).select(photoPoints:[a,b]).unknownReason != nil)
        let mismatch = try point(0,1,1,origin:.recordedTrack,source:trackSource)
        #expect(try PhotoTrackRouteConstraints(observations:[a,b,mismatch,valid[2]]).select(photoPoints:[a,b]).unknownReason != nil)
    }
    @Test func ambiguousEndpointAndPointLimitCannotSilentlyDropConstraints() throws {
        let a = try point(0,0,0,origin:.photoGPS,source:photoSource)
        let b = try point(300,0,0.004,origin:.photoGPS,source:photoSource)
        let tie = try [point(-30,0,0,origin:.recordedTrack,source:trackSource),point(30,0.0005,0,origin:.recordedTrack,source:trackSource),point(300,0,0.004,origin:.recordedTrack,source:trackSource)]
        #expect(try PhotoTrackRouteConstraints(observations:[a,b]+tie).select(photoPoints:[a,b]).unknownReason != nil)
        var dense:[TrackObservation] = []
        for n in 0...2000 { dense.append(try point(Double(n)*0.15,0,Double(n)*0.000002,origin:.recordedTrack,source:trackSource)) }
        #expect(try PhotoTrackRouteConstraints(observations:[a,b]+dense).select(photoPoints:[a,b]).unknownReason != nil)
    }
    @Test func selectedTripBoundsExcludeOutsideSupportWithoutExtendingHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate: (0, 0.00002))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(0,0.004))
        let (library,initial) = try await helper.trip(fixture)
        let file = fixture.root.appendingPathComponent("Outside.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0.00002'><time>2026-06-13T23:59:00Z</time></trkpt><trkpt lat='0.002' lon='0.002'><time>2026-06-14T00:05:00Z</time></trkpt><trkpt lat='0' lon='0.004'><time>2026-06-14T00:11:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:file)
        let source = try await library.importEvidence(at:file)
        _ = try await library.saveTrip(id:initial.trip.id,title:initial.trip.title,start:initial.trip.start,end:initial.trip.start.addingTimeInterval(600),timeZoneID:"UTC",photoIDs:initial.trip.photoIDs,evidenceSourceIDs:[source.id])
        _ = try await library.analyzeTrip(tripID:initial.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:initial.trip.id)
        #expect(try await library.snapshot().temporal.points.count == 3)
        #expect(workspace.observations.filter { $0.origin.isTrackEvidence }.count == 1)
        let selection = try PhotoTrackRouteConstraints(observations:workspace.observations).select(photoPoints:workspace.observations.filter { $0.origin.isPhotoEvidence })
        #expect(selection.unknownReason != nil)
        #expect(selection.points.allSatisfy { $0.timestamp >= initial.trip.start && $0.timestamp <= initial.trip.start.addingTimeInterval(600) })
    }
}
