import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
import Testing
@testable import JourneyCore

struct ReviewedGeotagRouteEvidenceTests {
    @Test func reviewedPositionOverridesBadEXIFForNetworkRouteAndKeepsLegacyHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let first = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let second = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(5,5))
        let hashes = try [first,second].map { try FileDigest.sha256(of:$0) }
        let (library,trip) = try await helper.trip(fixture)
        let old = try await library.analyzeTrip(tripID:trip.trip.id,includePhotoGPS:true)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let track = fixture.root.appendingPathComponent("Support.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0.001' lon='0.002'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:track)
        let source = try await library.importEvidence(at:track)
        let geotag = try await library.proposeGeotag(photoID:target.id,sourceID:source.id)
        try await library.acceptGeotag(geotag)
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let corrected = try GeoCoordinate(latitude:0.001,longitude:0.002)
        #expect(workspace.observations.count == 2)
        #expect(workspace.observations.contains { $0.origin == .reviewedPhotoLocation && $0.coordinate == corrected })
        #expect(workspace.photos.first { $0.photoID == target.id }?.coordinate == corrected)
        #expect(try await library.snapshot().temporal.points.allSatisfy { !$0.origin.isPhotoEvidence })
        #expect(try FlightGeometryBuilder.fromTrack(workspace.observations,maximumGap:1000).segments.isEmpty)
        #expect(GeotagInterpolator.estimate(at:try #require(workspace.observations.last?.timestamp),points:workspace.observations) == nil)
        let file = fixture.root.appendingPathComponent("Network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let movement = try #require(analysis.movements.first)
        let route = try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10)
        #expect(route.options.first?.path.geometry.count == 3)
        #expect(route.points.last?.coordinate == corrected)
        let option = try #require(route.options.first)
        _ = try await library.reviewRoadRoute(proposalID:route.id,pathID:option.id,reason:"Generated reviewed-position network hypothesis")
        let goodFolder = fixture.root.appendingPathComponent("Verified-export")
        try FileManager.default.createDirectory(at:goodFolder,withIntermediateDirectories:false)
        let exported = try await library.exportReviewedRoadRoute(proposalID:route.id,to:goodFolder)
        let geoJSON = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:exported)) as? [String:Any])
        let properties = try #require((geoJSON["features"] as? [[String:Any]])?.first?["properties"] as? [String:Any])
        #expect((properties["sourceSHA256"] as? [String:String])?[source.id.uuidString] == source.contentDigest)
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        let raw = try Data(contentsOf:track)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("corrupt".utf8)),.text(source.id.uuidString)])
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id,analysisID:analysis.id) }
        await #expect(throws:(any Error).self) { try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10) }
        await #expect(throws:(any Error).self) { try await library.recallMapSnapshot(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.reviewRoadRoute(proposalID:route.id,pathID:option.id,reason:"Corrupt support must reject") }
        await #expect(throws:(any Error).self) { try await library.exportReviewedRoadRoute(proposalID:route.id,to:fixture.root) }
        await #expect(throws:(any Error).self) { try await library.acceptGeotag(geotag) }
        await #expect(throws:(any Error).self) { try await library.proposeGeotag(photoID:target.id,sourceID:source.id) }
        await #expect(throws:(any Error).self) { try await library.exportSidecar(photoID:target.id,to:fixture.root) }
        #expect(try await library.snapshot().temporal.locationRevisions.count == 1)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(raw),.text(source.id.uuidString)])
        #expect(try await library.tripWorkspace(tripID:trip.trip.id,analysisID:old.id).observations.contains { $0.coordinate.latitude == 5 })
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).observations == workspace.observations)
        #expect(try await reopened.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections).id == analysis.id)
        let saved = workspace.revision.trip
        _ = try await reopened.saveTrip(id:saved.id,title:saved.title,start:saved.start,end:saved.end,timeZoneID:saved.timeZoneID,
            photoIDs:saved.photoIDs,evidenceSourceIDs:saved.evidenceSourceIDs+[source.id])
        let linked = try await reopened.analyzeTrip(tripID:saved.id,photoEvidence:.exifGPSAndCorrections)
        let linkedMovement = try #require(linked.movements.first { $0.sourceID != source.id })
        let linkedRoute = try await reopened.proposeRoadRoute(tripID:saved.id,movementID:linkedMovement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10)
        #expect(linkedRoute.options.first?.path.geometry.count == 3)
        _ = try await reopened.correctClock(photoIDs:[target.id],parameters:ClockParameters(offsetSeconds:1),reason:"Generated later clock")
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        #expect(try [first,second].map { try FileDigest.sha256(of:$0) } == hashes)
    }

    @Test func staleAcceptedMiddleLocationRequiresReviewOrExplicitRestoration() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:05:00",coordinate:nil)
        _ = try helper.photo(fixture,"C.jpg",time:"2026:06:14 00:10:00",coordinate:(0.001,0.002))
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let file = fixture.root.appendingPathComponent("Middle.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0.001' lon='0.003'><time>2026-06-14T00:05:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:file)
        let source = try await library.importEvidence(at:file)
        let proposal = try await library.proposeGeotag(photoID:target.id,sourceID:source.id)
        try await library.acceptGeotag(proposal)
        let old = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        let before = try await library.tripSnapshot().analyses.count
        _ = try await library.correctClock(photoIDs:[target.id],parameters:ClockParameters(offsetSeconds:1),reason:"New generated clock evidence")
        #expect(try await library.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        await #expect(throws:(any Error).self) { try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections) }
        #expect(try await library.tripSnapshot().analyses.count == before)
        #expect(try await library.tripWorkspace(tripID:trip.trip.id,analysisID:old.id).observations.count == 3)
        try await library.restoreEmbeddedLocation(photoID:target.id)
        _ = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        #expect(try await library.tripSnapshot().analyses.count == before+1)
    }

    @Test func restoringMissingCaptureTimeDoesNotBypassReviewedMiddlePosition() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let missing = try helper.photo(fixture,"B.jpg",coordinate:nil)
        // Replace only generated fixture metadata before import; no original user photo is involved.
        let original = try Data(contentsOf:missing)
        let source = CGImageSourceCreateWithData(original as CFData,nil)!
        let image = CGImageSourceCreateImageAtIndex(source,0,nil)!
        let destination = CGImageDestinationCreateWithURL(missing as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,image,[kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFModel:"Generated test camera"]] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        _ = try helper.photo(fixture,"C.jpg",time:"2026:06:14 00:10:00",coordinate:(0.001,0.002))
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let time = try #require(ISO8601DateFormatter().date(from:"2026-06-14T00:05:00Z"))
        _ = try await library.correctClock(photoIDs:[target.id],parameters:ClockParameters(timeZoneID:"UTC",reportedCaptureTime:time),reason:"Generated explicit instant")
        let file = fixture.root.appendingPathComponent("Middle-time.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0.001' lon='0.003'><time>2026-06-14T00:05:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:file)
        let evidence = try await library.importEvidence(at:file)
        let proposal = try await library.proposeGeotag(photoID:target.id,sourceID:evidence.id)
        try await library.acceptGeotag(proposal)
        _ = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        let before = try await library.tripSnapshot().analyses.count
        _ = try await library.correctClock(photoIDs:[target.id],parameters:nil,reason:"Restore originally missing time")
        #expect(try await library.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        await #expect(throws:(any Error).self) { try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections) }
        #expect(try await library.tripSnapshot().analyses.count == before)
    }

    @Test func singleRecordedSupportMustActuallyMatchTheReviewedPhotoPosition() throws {
        let photoSource = UUID(), rawSource = UUID()
        let a = TrackObservation(sourceID:photoSource,segmentID:"photos",timestamp:Date(timeIntervalSince1970:0),coordinate:try GeoCoordinate(latitude:0,longitude:0),accuracyMeters:nil,origin:.photoGPS,sourcePath:"a")
        let b = TrackObservation(sourceID:photoSource,segmentID:"photos",timestamp:Date(timeIntervalSince1970:600),coordinate:try GeoCoordinate(latitude:0,longitude:0.001),accuracyMeters:25,origin:.reviewedPhotoLocation,sourcePath:"b")
        let conflict = TrackObservation(sourceID:rawSource,segmentID:"raw",timestamp:b.timestamp,coordinate:try GeoCoordinate(latitude:0,longitude:0.005),accuracyMeters:10,origin:.recordedTrack,sourcePath:"raw")
        let selection = try PhotoTrackRouteConstraints(observations:[a,b,conflict]).select(photoPoints:[a,b])
        #expect(selection.unknownReason != nil)
    }

    @Test func broadReviewedMiddlePositionCannotBeSilentlyBypassed() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:05:00",coordinate:nil)
        _ = try helper.photo(fixture,"C.jpg",time:"2026:06:14 00:10:00",coordinate:(0.001,0.002))
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let time = try #require(try CameraClock.resolve(target.metadata).corrected)
        let raw = try JSONSerialization.data(withJSONObject:["locations":[["timestampMs":String(Int64(time.timeIntervalSince1970*1000)),"latitudeE7":0,"longitudeE7":20000,"accuracy":500]]])
        let file = fixture.root.appendingPathComponent("Broad.json"); try raw.write(to:file)
        let source = try await library.importEvidence(at:file)
        let proposed = try await library.proposeGeotag(photoID:target.id,sourceID:source.id)
        try await library.acceptGeotag(proposed)
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let uncertain = try #require(workspace.observations.first { $0.origin == .reviewedPhotoLocation })
        #expect(uncertain.accuracyMeters == 500)
        let others = Set(workspace.observations.filter { $0.origin == .photoGPS }.map(\.id))
        #expect(!analysis.movements.contains { Set($0.pointIDs) == others })
        #expect(analysis.movements.contains { $0.kind == .gap && $0.pointIDs.contains(uncertain.id) })
        let plan = try RecallRoadRoutingPlan(workspace:workspace)
        #expect(plan.tasks.isEmpty && plan.unresolvedIntervalCount > 0)
    }

    @Test func noReviewedEstimateKeepsExistingGPSAndHumanPinSourceIdentities() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(0.001,0.002))
        let (library,trip) = try await helper.trip(fixture)
        let gps = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        #expect(try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections).id == gps.id)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:"Generated place",coordinate:GeoCoordinate(latitude:0.001,longitude:0.003),radiusMeters:50,reason:"Generated human pin")
        let human = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        #expect(try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections).id == human.id)
    }

    @Test func interpolationRetainsRecomputableParametersAndExactSupport() throws {
        let sourceID = UUID(), time = Date(timeIntervalSince1970:1)
        let points = try [0.0,2.0].map { t in
            TrackObservation(sourceID:sourceID,segmentID:"generated",timestamp:Date(timeIntervalSince1970:t),
                coordinate:try GeoCoordinate(latitude:0,longitude:t*0.00001),accuracyMeters:10,origin:.recordedTrack,sourcePath:"generated/\(t)")
        }
        let estimate = try #require(GeotagInterpolator.estimate(at:time,points:points,maximumGap:10,maximumSpeed:5))
        #expect(estimate.parameters?.maximumGap == 10 && estimate.parameters?.maximumSpeed == 5)
        let revision = PhotoLocationRevision(id:UUID(),photoID:UUID(),estimate:estimate,correctedTime:time,clockRevisionID:nil,createdAt:time,reason:"Generated accepted estimate",supersedesID:nil)
        let source = EvidenceSource(id:sourceID,title:"Generated GPX",kind:.gpx,contentDigest:String(repeating:"a",count:64),importedAt:time,pointCount:2,warnings:[])
        let proof = try PhotoGeotagRouteEvidence.prepare(revision:revision,time:time,clockRevisionID:nil,source:source,points:points)
        #expect(proof.points.map(\.id) == estimate.evidencePointIDs)
        try PhotoGeotagRouteEvidence.validate(proof,revision:revision,time:time,clockRevisionID:nil)
        #expect(throws:(any Error).self) { try PhotoGeotagRouteEvidence.validate(proof,revision:revision,time:time.addingTimeInterval(1),clockRevisionID:nil) }
        #expect(throws:(any Error).self) { try PhotoGeotagRouteEvidence.validate(proof,revision:revision,time:time,clockRevisionID:UUID()) }
        var changed = try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(estimate)) as? [String:Any])
        changed["radiusMeters"] = 1
        let wrongEstimate = try JSONDecoder().decode(LocationEstimate.self,from:JSONSerialization.data(withJSONObject:changed))
        let wrong = PhotoLocationRevision(id:revision.id,photoID:revision.photoID,estimate:wrongEstimate,correctedTime:time,clockRevisionID:nil,createdAt:time,reason:"Tampered uncertainty",supersedesID:nil)
        #expect(throws:(any Error).self) { try PhotoGeotagRouteEvidence.validate(proof,revision:wrong,time:time,clockRevisionID:nil) }
        changed.removeValue(forKey:"parameters")
        changed["radiusMeters"] = estimate.radiusMeters
        let legacy = try JSONDecoder().decode(LocationEstimate.self,from:JSONSerialization.data(withJSONObject:changed))
        let legacyRevision = PhotoLocationRevision(id:UUID(),photoID:revision.photoID,estimate:legacy,correctedTime:time,clockRevisionID:nil,createdAt:time,reason:"Legacy interpolation needs new proposal",supersedesID:nil)
        #expect(throws:(any Error).self) { try PhotoGeotagRouteEvidence.prepare(revision:legacyRevision,time:time,clockRevisionID:nil,source:source,points:points) }
    }

    @Test func legacyRecordedPointIsVerifiableButProviderSemanticLocationIsNot() throws {
        let time = Date(timeIntervalSince1970:1), id = UUID()
        let point = TrackObservation(sourceID:id,segmentID:"raw",timestamp:time,coordinate:try GeoCoordinate(latitude:0,longitude:0.001),accuracyMeters:nil,origin:.reportedLocation,sourcePath:"locations/0")
        let estimate = try #require(GeotagInterpolator.estimate(at:time,points:[point]))
        #expect(estimate.parameters == nil)
        #expect(!String(decoding:try JSONEncoder().encode(estimate),as:UTF8.self).contains("parameters"))
        let revision = PhotoLocationRevision(id:UUID(),photoID:UUID(),estimate:estimate,correctedTime:time,clockRevisionID:nil,createdAt:time,reason:"Generated exact support",supersedesID:nil)
        let source = EvidenceSource(id:id,title:"Generated Timeline raw location",kind:.googleTimeline,contentDigest:String(repeating:"b",count:64),importedAt:time,pointCount:1,warnings:[])
        _ = try PhotoGeotagRouteEvidence.prepare(revision:revision,time:time,clockRevisionID:nil,source:source,points:[point])
        var legacyJSON = try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(estimate)) as? [String:Any])
        legacyJSON.removeValue(forKey:"assumptions")
        let legacyEstimate = try JSONDecoder().decode(LocationEstimate.self,from:JSONSerialization.data(withJSONObject:legacyJSON))
        let legacyRevision = PhotoLocationRevision(id:revision.id,photoID:revision.photoID,estimate:legacyEstimate,correctedTime:time,clockRevisionID:nil,createdAt:time,reason:"Legacy optional assumptions absent",supersedesID:nil)
        _ = try PhotoGeotagRouteEvidence.prepare(revision:legacyRevision,time:time,clockRevisionID:nil,source:source,points:[point])
        let semantic = TrackObservation(sourceID:id,segmentID:point.segmentID,timestamp:time,coordinate:point.coordinate,accuracyMeters:nil,origin:.timelineDerived,sourcePath:point.sourcePath,id:point.id)
        #expect(throws:(any Error).self) { try PhotoGeotagRouteEvidence.prepare(revision:revision,time:time,clockRevisionID:nil,source:source,points:[semantic]) }
    }
}
