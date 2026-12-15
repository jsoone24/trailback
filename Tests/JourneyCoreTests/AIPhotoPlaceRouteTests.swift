import Foundation
import Testing
@testable import JourneyCore

struct AIPhotoPlaceRouteTests {
    @Test func reviewedExplanationCanConstrainNetworkRouteWithoutBecomingGPS() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let a = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let b = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(5,5))
        let originalHashes = try [a,b].map { try FileDigest.sha256(of:$0) }
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let review = try await reviewed(library,photoID:target.id)
        let reference = try await library.prepareAIPhotoPlaceReference(photoID:target.id,reviewID:review.id)
        let pin = try GeoCoordinate(latitude:0.001,longitude:0.002)
        let revision = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,
            placeName:"Generated reviewed place",coordinate:pin,radiusMeters:50,reason:"Human selected pin after reading the authored explanation",aiReviewID:review.id)
        #expect(revision.manualAnchor?.aiExplanation == reference)
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(workspace.observations.contains { $0.origin == .humanPhotoPlace && $0.coordinate == pin })
        let file = fixture.root.appendingPathComponent("Network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let movement = try #require(analysis.movements.first)
        let proposal = try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10)
        #expect(proposal.options.first?.path.geometry.count == 3)
        #expect(proposal.points.last?.coordinate == pin)
        let sourceID = try #require(workspace.observations.first?.sourceID)
        let sourceBytes = try #require(try await library.rawEvidence(sourceID:sourceID))
        #expect(try PhotoLocationEvidence.aiReferences(in:sourceBytes) == [reference])
        let sidecar = try await library.exportSidecar(photoID:target.id,to:fixture.root)
        #expect(try String(contentsOf:sidecar,encoding:.utf8).contains(reference.reviewID.uuidString))
        #expect(try FlightGeometryBuilder.fromTrack(workspace.observations,maximumGap:1000).segments.isEmpty)
        #expect(try await library.snapshot().temporal.points.isEmpty)
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.snapshot().temporal.locationRevision(for:target.id)?.manualAnchor?.aiExplanation == reference)
        #expect(try await reopened.retainedAIPhotoPlaceReview(reference).text == review.text)
        // Editing a saved human association retains its historical AI reference even though the pin changed AI context.
        let edited = try await reopened.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:revision.id,
            placeName:"Human refined place",coordinate:pin,radiusMeters:40,reason:"Refined human association",aiReviewID:review.id)
        #expect(edited.manualAnchor?.aiExplanation == reference)
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        #expect(try [a,b].map { try FileDigest.sha256(of:$0) } == originalHashes)
        let cleared = try await reopened.clearPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:edited.id)
        #expect(try await reopened.snapshot().temporal.locationRevisions.contains { $0.manualAnchor?.aiExplanation == reference })
        let restored = try await reopened.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:cleared.id,
            placeName:"Restored human association",coordinate:pin,radiusMeters:40,reason:"Explicit historical human pin restore",aiReviewID:review.id)
        #expect(restored.manualAnchor?.aiExplanation == reference)
    }

    @Test func rawAndReviewTamperingCannotCreateOrReusePlaceRouteEvidence() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,input,_,_) = try await AIPhotoPersistenceTests().setup(fixture)
        let review = try await reviewed(library,photoID:input.context.photoID)
        let reference = try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:review.id)
        _ = try await library.setPhotoPlaceAnchor(photoID:input.context.photoID,expectedRevisionID:nil,
            placeName:"Generated place",coordinate:GeoCoordinate(latitude:0,longitude:0.001),radiusMeters:50,reason:"Authored human pin",aiReviewID:review.id)
        let trip = try await library.saveTrip(title:"Generated route",start:TripTests.start,end:TripTests.start.addingTimeInterval(86400),timeZoneID:"UTC",photoIDs:[input.context.photoID],evidenceSourceIDs:[])
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        let old = try #require(db.rows("SELECT payload FROM entities WHERE id=?",[.text(review.id.uuidString)]).first)
        var altered = try #require(JSONSerialization.jsonObject(with:old) as? [String:Any]); altered["text"] = "Altered review"
        try db.execute("UPDATE entities SET payload=? WHERE id=?",[.data(JSONSerialization.data(withJSONObject:altered)),.text(review.id.uuidString)])
        await #expect(throws:(any Error).self) { try await library.retainedAIPhotoPlaceReview(reference) }
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id,analysisID:analysis.id) }
        await #expect(throws:(any Error).self) { try await library.exportSidecar(photoID:input.context.photoID,to:fixture.root) }
        try db.execute("UPDATE entities SET payload=? WHERE id=?",[.data(old),.text(review.id.uuidString)])
        let state = try await library.aiPhotoSnapshot()
        let result = try #require(state.results.first { $0.id == reference.resultID })
        // Same raw retention table as other AI workflows; preserve original data to prove recovery.
        let retained = try await library.aiPhotoRawResponse(resultID:result.id)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("corrupt".utf8)),.text(result.rawID.uuidString)])
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.exportSidecar(photoID:input.context.photoID,to:fixture.root) }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(retained),.text(result.rawID.uuidString)])
        #expect(try await library.tripWorkspace(tripID:trip.trip.id).analysis?.id == analysis.id)
    }

    @Test func legacyHumanAnchorEncodingOmitsAIReference() throws {
        let anchor = try ManualPhotoAnchor(placeName:"Generated",coordinate:nil,radiusMeters:nil,reason:"Human",originalSHA256:nil)
        let bytes = try JSONEncoder().encode(anchor)
        let fields = try #require(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        #expect(fields["aiExplanation"] == nil && fields["mapPlace"] == nil)
        #expect(try JSONDecoder().decode(ManualPhotoAnchor.self,from:bytes) == anchor)
    }

    @Test func sameContentForeignPhotoCannotBorrowAnotherPhotosAIReference() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let first = try fixture.photo("A.jpg")
        try FileManager.default.copyItem(at:first,to:fixture.source.appendingPathComponent("B.jpg"))
        let library = try LibrarySession.create(at:fixture.library,title:"Generated identical-content photos")
        _ = try await library.reference(folder:fixture.source)
        let photos = try await library.snapshot().photos
        let a = try #require(photos.first { $0.filename == "A.jpg" })
        let b = try #require(photos.first { $0.filename == "B.jpg" })
        #expect(a.contentDigest == b.contentDigest)
        let review = try await reviewed(library,photoID:a.id)
        let reference = try await library.prepareAIPhotoPlaceReference(photoID:a.id,reviewID:review.id)
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoPlaceReference(photoID:b.id,reviewID:review.id) }
        let anchor = try ManualPhotoAnchor(placeName:"Foreign explanation",coordinate:nil,radiusMeters:nil,reason:"Must reject name-only too",originalSHA256:a.contentDigest,aiExplanation:reference)
        let forged = PhotoLocationRevision(id:UUID(),photoID:b.id,estimate:nil,correctedTime:nil,clockRevisionID:nil,
            createdAt:Date(),reason:"Forged attachment",supersedesID:nil,manualAnchor:anchor)
        let bytes = try JSONEncoder().encode(forged)
        #expect(throws:(any Error).self) { try JSONDecoder().decode(PhotoLocationRevision.self,from:bytes) }
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.insert(forged,id:forged.id,kind:"locationRevision")
        await #expect(throws:(any Error).self) { try await library.exportSidecar(photoID:b.id,to:fixture.root) }
    }

    @Test func foreignStaleDismissedAndSupersededReviewsCannotSeedNewPins() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,input,_,_) = try await AIPhotoPersistenceTests().setup(fixture)
        let review = try await reviewed(library,photoID:input.context.photoID)
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoPlaceReference(photoID:UUID(),reviewID:review.id) }
        let changed = try await library.reviewAIPhoto(resultID:review.resultID,decision:.edit,text:"Revised authored explanation",reason:"Revision")
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:review.id) }
        _ = try await library.reviewAIPhoto(resultID:review.resultID,decision:.dismiss,text:"",reason:"Reject hypothesis")
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:changed.id) }
        let latest = try await library.reviewAIPhoto(resultID:review.resultID,decision:.keep,text:"Another authored explanation",reason:"Restore explanation")
        _ = try await library.correctClock(photoIDs:[input.context.photoID],parameters:ClockParameters(offsetSeconds:60),reason:"Changed context")
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:latest.id) }
        #expect(try await library.snapshot().temporal.locationRevisions.isEmpty)
    }

    func reviewed(_ library:LibrarySession,photoID:UUID) async throws -> AIPhotoReviewRevision {
        let report = OllamaPhotoAnalysisTests().report()
        _ = try await library.setAIFeaturePolicy(feature:.vision,policy:.local,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Authored fixture, no inference")
        let input = try await library.prepareAIPhotoInput(photoID:photoID)
        let prepared = try OllamaPhotoAnalysis.prepareScene(input:input,report:report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        let job = try await library.enqueueAIPhoto(input:input,prepared:prepared,report:report)
        _ = try await library.claimAIRequest(reservationID:job.reservationID,request:prepared.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored geometric test scene","visibleText":[],"clues":[],"uncertainties":["Authored fixture, not model execution"]])
        let result = try await library.recordAIPhotoResponse(jobID:job.id,raw:raw)
        return try await library.reviewAIPhoto(resultID:result.id,decision:.edit,text:"Authored explanation to check against a human-selected place",reason:"Generated test, no actual visit claim")
    }
}
