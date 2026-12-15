import Foundation
import Testing
@testable import JourneyCore

struct AIPhotoMapPlaceCorrelationTests {
    private let endpoint = URL(string:"http://127.0.0.1:11434")!
    @Test func boundedMapChoicesRebaseOnlyTheSameVisualInputAndPersistExactBytes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,original,prepared,report) = try await AIPhotoPersistenceTests().setup(fixture)
        let sceneJob = try await library.enqueueAIPhoto(input:original,prepared:prepared,report:report)
        _ = try await library.claimAIRequest(reservationID:sceneJob.reservationID,request:prepared.request)
        let sceneRaw = try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored synthetic cafe sign","visibleText":["Test Café"],"clues":[],"uncertainties":["Fixture only, not inference or a visit"]])
        let sceneResult = try await library.recordAIPhotoResponse(jobID:sceneJob.id,raw:sceneRaw)
        let file = fixture.root.appendingPathComponent("Map.osm")
        try Data(LocalPhotoPlaceCatalogTests.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let candidates = try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test cafe").matches
        #expect(candidates.count == 2)
        let input = try await library.prepareAIPhotoInput(photoID:original.context.photoID,mapPlaceCandidates:candidates)
        #expect(input.context.mapPlaceCandidates?.count == 2 && input.fingerprint != original.fingerprint)
        let request = try await library.prepareAIPhotoMapPlaceCorrelation(input:input,sceneResultID:sceneResult.id,report:report,endpoint:endpoint)
        #expect(request.request.templateVersion == OllamaPhotoAnalysis.mapPlaceCorrelationTemplateVersion)
        let body = try #require(JSONSerialization.jsonObject(with:request.body) as? [String:Any])
        #expect((body["messages"] as? [[String:Any]])?.allSatisfy { $0["images"] == nil } == true)
        _ = try await library.setAIFeaturePolicy(feature:.evidenceCorrelation,policy:.local,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Authored local map fixture")
        let job = try await library.enqueueAIPhoto(input:input,prepared:request,report:report,sourceResultID:sceneResult.id)
        _ = try await library.claimAIRequest(reservationID:job.reservationID,request:request.request)
        let response = try OllamaPhotoAnalysisTests().envelope(content:["hypotheses":[],"contradictions":[],"questions":[],"mapPlaceMatches":[["candidateID":"place-1","reason":"Authored visible label matches a provided map name","evidenceIDs":[input.context.photoID.uuidString],"uncertainty":"tentative"]]])
        let result = try await library.recordAIPhotoResponse(jobID:job.id,raw:response)
        #expect(result.validationIssue == nil && result.correlation?.mapPlaceMatches?.first?.candidateID == "place-1")
        let selected = try #require(input.context.mapPlace(for:"place-1"))
        #expect(candidates.contains(selected))
        let review = try await library.reviewAIPhoto(resultID:result.id,decision:.keep,text:"Synthetic map candidate remains unverified",reason:"Authored human comparison")
        let reference = try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:review.id)
        let before = try await library.snapshot()
        let photo = try #require(before.photos.first { $0.id == input.context.photoID })
        let unchosen = try #require(candidates.first { $0.id != selected.id })
        await #expect(throws: (any Error).self) {
            try await library.recordPhotoSubject(photo: photo, name: unchosen.name, mapPlace: unchosen, aiReviewID: review.id)
        }
        let subject = try await library.recordPhotoSubject(photo: photo, name: selected.name, mapPlace: selected, aiReviewID: review.id)
        #expect(subject.aiReview == reference && subject.mapPlace == selected)
        #expect(try await library.photoSubjects(for: photo.id) == [subject])
        #expect(try await library.snapshot().temporal.locationRevisions == before.temporal.locationRevisions)
        let saved = try await library.setPhotoPlaceAnchor(photoID:input.context.photoID,expectedRevisionID:nil,placeName:selected.name,
            coordinate:selected.coordinate,radiusMeters:50,reason:"Explicit synthetic source-backed choice",aiReviewID:review.id,mapPlace:selected)
        #expect(saved.manualAnchor?.aiExplanation == reference && saved.manualAnchor?.mapPlace == selected)
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.photoSubjects(for: photo.id) == [subject])
        #expect(try await reopened.aiPhotoBody(job:job) == request.body)
        #expect(try await reopened.aiPhotoRawResponse(resultID:result.id) == response)
        #expect(try await reopened.retainedAIPhotoPlaceReview(reference).text == review.text)
        #expect(try await reopened.aiPhotoBody(job:sceneJob) == prepared.body)
    }
    private func mapInput(_ library:LibrarySession,_ fixture:ArchiveFixture,photoID:UUID) async throws -> AIPhotoInput {
        let file = fixture.root.appendingPathComponent("Candidates.osm")
        try Data(LocalPhotoPlaceCatalogTests.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let candidates = try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test cafe").matches
        return try await library.prepareAIPhotoInput(photoID:photoID,mapPlaceCandidates:candidates)
    }
    @Test func strictCandidateGrammarAbstainsAndRejectsForeignOrInventedClaims() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,original,_,report) = try await AIPhotoPersistenceTests().setup(fixture)
        let input = try await mapInput(library,fixture,photoID:original.context.photoID)
        let template = OllamaPhotoAnalysis.mapPlaceCorrelationTemplateVersion
        let match:[String:Any] = ["candidateID":"place-1","reason":"Authored uncertain label comparison","evidenceIDs":[input.context.photoID.uuidString],"uncertainty":"tentative"]
        func raw(_ matches:Any, extra:[String:Any] = [:]) throws -> Data {
            var value:[String:Any] = ["hypotheses":[],"contradictions":[],"questions":[],"mapPlaceMatches":matches]
            for (key,item) in extra { value[key] = item }
            return try OllamaPhotoAnalysisTests().envelope(content:value)
        }
        func decode(_ data:Data) throws -> AIPhotoCorrelation {
            try OllamaPhotoAnalysis.decodeCorrelation(data,expectedModel:report.model.name,context:input.context,templateVersion:template)
        }
        #expect(try decode(raw([])).mapPlaceMatches?.isEmpty == true)
        #expect(try decode(raw([match])).mapPlaceMatches?.first?.candidateID == "place-1")
        for id in ["place-0","place-01","place-99","PLACE-1",""] {
            var altered = match; altered["candidateID"] = id
            #expect(throws:(any Error).self) { try decode(raw([altered])) }
        }
        for extra in [["visited":true] as [String:Any],["coordinate":["latitude":0,"longitude":0.001]]] {
            var altered = match; for (key,value) in extra { altered[key] = value }
            #expect(throws:(any Error).self) { try decode(raw([altered])) }
            #expect(throws:(any Error).self) { try decode(raw([match],extra:extra)) }
        }
        var foreign = match; foreign["evidenceIDs"] = [UUID().uuidString]
        #expect(throws:(any Error).self) { try decode(raw([foreign])) }
        var repeated = match; repeated["evidenceIDs"] = [input.context.photoID.uuidString,input.context.photoID.uuidString]
        #expect(throws:(any Error).self) { try decode(raw([repeated])) }
        #expect(throws:(any Error).self) { try decode(raw([match,match])) }
        #expect(throws:(any Error).self) { try decode(raw(NSNull())) }
        #expect(throws:(any Error).self) { try OllamaPhotoAnalysis.decodeCorrelation(raw([match]),expectedModel:report.model.name,context:input.context) }
        let oldRaw = try OllamaPhotoAnalysisTests().envelope(content:["hypotheses":[],"contradictions":[],"questions":[]])
        #expect(try OllamaPhotoAnalysis.decodeCorrelation(oldRaw,expectedModel:report.model.name,context:original.context).mapPlaceMatches == nil)
        #expect(throws:(any Error).self) { try decode(oldRaw) }
        var malformed = input.context; malformed.mapPlaceCandidates = []
        #expect(malformed.mapPlace(for:"place-1") == nil)
        #expect(throws:(any Error).self) { try OllamaPhotoAnalysis.decodeCorrelation(raw([]),expectedModel:report.model.name,context:malformed,templateVersion:template) }
        let selected = try #require(input.context.mapPlace(for:"place-1"))
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoInput(photoID:original.context.photoID,mapPlaceCandidates:[selected,selected]) }
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoInput(photoID:original.context.photoID,mapPlaceCandidates:Array(repeating:selected,count:21)) }
        #expect(try await library.prepareAIPhotoInput(photoID:original.context.photoID,mapPlaceCandidates:[]).fingerprint == original.fingerprint)
        let encoded = try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(original.context)) as? [String:Any])
        #expect(encoded["mapPlaceCandidates"] == nil)
    }
    @Test func currentContextMayChangeButForeignPhotoCannotBorrowTheSameScene() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,original,prepared,report) = try await AIPhotoPersistenceTests().setup(fixture)
        let job = try await library.enqueueAIPhoto(input:original,prepared:prepared,report:report)
        _ = try await library.claimAIRequest(reservationID:job.reservationID,request:prepared.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored same visual input","visibleText":["Test Café"],"clues":[],"uncertainties":["No actual model execution"]])
        let result = try await library.recordAIPhotoResponse(jobID:job.id,raw:raw)
        _ = try await library.correctClock(photoIDs:[original.context.photoID],parameters:ClockParameters(timeZoneID:"UTC",offsetSeconds:60),reason:"Generated current context")
        let input = try await mapInput(library,fixture,photoID:original.context.photoID)
        _ = try await library.prepareAIPhotoMapPlaceCorrelation(input:input,sceneResultID:result.id,report:report,endpoint:endpoint)
        _ = try await library.setAIFeaturePolicy(feature:.evidenceCorrelation,policy:.local,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Authored policy")
        await #expect(throws:(any Error).self) { try await library.enqueueAIPhotoCorrelation(sceneResultID:result.id,report:report,endpoint:endpoint) }
        try FileManager.default.copyItem(at:fixture.source.appendingPathComponent("Camera.jpg"),to:fixture.source.appendingPathComponent("Foreign.jpg"))
        _ = try await library.reference(folder:fixture.source,minimumAge:0)
        let photo = try #require(try await library.snapshot().photos.first { $0.filename == "Foreign.jpg" })
        let foreign = try await library.prepareAIPhotoInput(photoID:photo.id,mapPlaceCandidates:input.context.mapPlaceCandidates)
        #expect(foreign.context.originalSHA256 == original.context.originalSHA256 && foreign.context.imageSHA256 == original.context.imageSHA256)
        await #expect(throws:(any Error).self) { try await library.prepareAIPhotoMapPlaceCorrelation(input:foreign,sceneResultID:result.id,report:report,endpoint:endpoint) }
        let changed = try await library.prepareAIPhotoInput(photoID:original.context.photoID)
        #expect(changed.fingerprint != original.fingerprint)
        #expect(try await library.aiPhotoBody(job:job) == prepared.body)
    }

    @Test func mapSourceChangesBlockReuseButAnInflightResponseAndHistoricalBytesSurvive() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,original,prepared,report) = try await AIPhotoPersistenceTests().setup(fixture)
        let sceneJob = try await library.enqueueAIPhoto(input:original,prepared:prepared,report:report)
        _ = try await library.claimAIRequest(reservationID:sceneJob.reservationID,request:prepared.request)
        let sceneRaw = try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored cafe fixture","visibleText":["Test Café"],"clues":[],"uncertainties":["No actual inference"]])
        let scene = try await library.recordAIPhotoResponse(jobID:sceneJob.id,raw:sceneRaw)
        let input = try await mapInput(library,fixture,photoID:original.context.photoID)
        let request = try await library.prepareAIPhotoMapPlaceCorrelation(input:input,sceneResultID:scene.id,report:report,endpoint:endpoint)
        _ = try await library.setAIFeaturePolicy(feature:.evidenceCorrelation,policy:.ask,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Explicit generated candidate scope")
        await #expect(throws:(any Error).self) { try await library.enqueueAIPhoto(input:input,prepared:request,report:report,sourceResultID:scene.id) }
        let grant = try await library.grantAIConsent(for:request.request,expiresAt:Date(timeIntervalSinceNow:120),maximumCostMicros:0)
        let reduced = try await library.prepareAIPhotoInput(photoID:original.context.photoID,mapPlaceCandidates:[input.context.mapPlaceCandidates![0]])
        let reducedRequest = try await library.prepareAIPhotoMapPlaceCorrelation(input:reduced,sceneResultID:scene.id,report:report,endpoint:endpoint)
        await #expect(throws:(any Error).self) { try await library.enqueueAIPhoto(input:reduced,prepared:reducedRequest,report:report,sourceResultID:scene.id,consentID:grant.id) }
        let job = try await library.enqueueAIPhoto(input:input,prepared:request,report:report,sourceResultID:scene.id,consentID:grant.id)
        _ = try await library.claimAIRequest(reservationID:job.reservationID,request:request.request)
        let map = try #require(input.context.mapPlaceCandidates?.first)
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        let originalMap = try Data(contentsOf:fixture.root.appendingPathComponent("Candidates.osm"))
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("corrupt generated map".utf8)),.text(map.datasetID.uuidString)])
        await #expect(throws:(any Error).self) { try await library.validateCurrentAIPhotoInput(jobID:job.id) }
        await #expect(throws:(any Error).self) { try await library.enqueueAIPhoto(input:input,prepared:request,report:report,sourceResultID:scene.id) }
        let response = try OllamaPhotoAnalysisTests().envelope(content:["hypotheses":[],"contradictions":[],"questions":[],"mapPlaceMatches":[]])
        let result = try await library.recordAIPhotoResponse(jobID:job.id,raw:response)
        #expect(result.validationIssue == nil && result.correlation?.mapPlaceMatches == [])
        #expect(try await library.aiPhotoBody(job:job) == request.body)
        #expect(try await library.aiPhotoRawResponse(resultID:result.id) == response)
        await #expect(throws:(any Error).self) { try await library.reviewAIPhoto(resultID:result.id,decision:.keep,text:"Not a visit",reason:"Corrupt source must refuse") }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(originalMap),.text(map.datasetID.uuidString)])
        try await library.validateCurrentAIPhotoInput(jobID:job.id)
        let cache = try await library.enqueueAIPhoto(input:input,prepared:request,report:report,sourceResultID:scene.id)
        #expect(cache.id == job.id)
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.aiPhotoBody(job:job) == request.body)
        #expect(try await reopened.aiPhotoRawResponse(resultID:result.id) == response)
        _ = try await reopened.correctClock(photoIDs:[original.context.photoID],parameters:ClockParameters(timeZoneID:"UTC",offsetSeconds:60),reason:"Invalidate candidate context")
        await #expect(throws:(any Error).self) { try await reopened.enqueueAIPhoto(input:input,prepared:request,report:report,sourceResultID:scene.id) }
        #expect(try await reopened.aiPhotoRawResponse(resultID:result.id) == response)
    }

}
