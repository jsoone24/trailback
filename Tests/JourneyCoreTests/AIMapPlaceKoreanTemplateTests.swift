import Foundation
import Testing
@testable import JourneyCore

struct AIMapPlaceKoreanTemplateTests {
    private struct Fixture {
        let input: AIPhotoInput, legacyInput: AIPhotoInput
        let scene: AIVisualScene
        let report: OllamaCapabilityReport
        let v1: Data, v2: Data
    }
    private func fixture() throws -> Fixture {
        let data = try #require(Data(base64Encoded:AIMapPlaceLegacyGolden.encoded,options:.ignoreUnknownCharacters))
        let object = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let decoder = JSONDecoder()
        func decoded<T:Decodable>(_ key:String,as type:T.Type) throws -> T {
            let value = try #require(object[key])
            return try decoder.decode(type,from:JSONSerialization.data(withJSONObject:value))
        }
        let imageString = try #require(object["imageJPEG"] as? String)
        let image = try #require(Data(base64Encoded:imageString))
        let context = try decoded("mapContext",as:AIPhotoContext.self), legacy = try decoded("legacyContext",as:AIPhotoContext.self)
        let v1String = try #require(object["v1_body"] as? String), v2String = try #require(object["v2_body"] as? String)
        let v1 = try #require(Data(base64Encoded:v1String)), v2 = try #require(Data(base64Encoded:v2String))
        #expect(FileDigest.sha256(v1) == object["v1_body_SHA256"] as? String)
        #expect(FileDigest.sha256(v2) == object["v2_body_SHA256"] as? String)
        #expect(object["authored_synthetic_only"] as? Bool == true && object["model_execution"] as? Bool == false)
        return Fixture(input:try AIPhotoInput(imageJPEG:image,context:context),legacyInput:try AIPhotoInput(imageJPEG:image,context:legacy),
            scene:try decoded("scene",as:AIVisualScene.self),report:try decoded("report",as:OllamaCapabilityReport.self),v1:v1,v2:v2)
    }
    @Test func authoredLegacyBodiesCapturedBeforeTheUpgradeRemainExact() throws {
        let f = try fixture(), endpoint = URL(string:"http://127.0.0.1:11434")!
        let legacy = try OllamaPhotoAnalysis.prepareCorrelation(input:f.legacyInput,scene:f.scene,report:f.report,endpoint:endpoint,templateVersion:"photo-correlation-v1")
        let map = try OllamaPhotoAnalysis.prepareMapPlaceCorrelation(input:f.input,scene:f.scene,report:f.report,endpoint:endpoint,
            templateVersion:OllamaPhotoAnalysis.legacyMapPlaceCorrelationTemplateVersion)
        #expect(legacy.body == f.v1)
        #expect(map.body == f.v2)
    }
    @Test func ordinaryCorrelationAliasesBindToRetainedObservations() throws {
        let f = try fixture()
        var value = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(f.legacyInput.context)) as? [String: Any])
        let id = UUID()
        let observation = AIPhotoContext.Observation(id: id, sourceID: UUID(), segmentSHA256: String(repeating: "a", count: 64),
            timestamp: Date(timeIntervalSince1970: 100), coordinate: try .init(latitude: 10, longitude: 20),
            accuracyMeters: 5, origin: .recordedTrack)
        value["observations"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([observation]))
        value["coordinate"] = ["latitude": 10.0, "longitude": 20.0]
        let context = try JSONDecoder().decode(AIPhotoContext.self, from: JSONSerialization.data(withJSONObject: value))
        let input = try AIPhotoInput(imageJPEG: f.legacyInput.imageJPEG, context: context)
        let request = try OllamaPhotoAnalysis.prepareCorrelation(input: input, scene: f.scene, report: f.report,
            endpoint: URL(string: "http://127.0.0.1:11434")!)
        let body = String(decoding: request.body, as: UTF8.self)
        #expect(body.contains("track-1"))
        #expect(!body.contains(id.uuidString))
        #expect(!body.contains(context.photoID.uuidString))
        func decode(_ aliases: [String], in scope: AIPhotoContext? = nil) throws -> AIPhotoCorrelation {
            let model = OllamaPhotoAnalysisTests().report().model.name
            let data = try OllamaPhotoAnalysisTests().envelope(content: ["hypotheses": [
                ["title": "기록 대조", "reason": "두 기록을 대조할 수 있습니다.", "evidenceIDs": aliases, "uncertainty": "tentative"]
            ], "contradictions": [], "questions": []])
            return try OllamaPhotoAnalysis.decodeCorrelation(data, expectedModel: model, context: scope ?? context,
                templateVersion: request.request.templateVersion)
        }
        #expect(try decode(["target", "track-1"]).hypotheses.first?.evidenceIDs == [context.photoID, id])
        value.removeValue(forKey: "coordinate")
        let withoutPosition = try JSONDecoder().decode(AIPhotoContext.self, from: JSONSerialization.data(withJSONObject: value))
        #expect(throws: AIPhotoError.invalidResponse) { try decode(["target", "track-1"], in: withoutPosition) }
        for bad in [["target", "track-2"], ["target", "target"], ["track-1", id.uuidString]] {
            #expect(throws: AIPhotoError.invalidResponse) { try decode(bad) }
        }
    }
    @Test func newMapRequestsExplicitlyAskForKoreanExplanations() throws {
        let f = try fixture()
        let request = try OllamaPhotoAnalysis.prepareMapPlaceCorrelation(input:f.input,scene:f.scene,report:f.report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        #expect(request.request.templateVersion == "photo-correlation-v3-map-places-ko")
        #expect(request.body != f.v2)
        let body = try #require(JSONSerialization.jsonObject(with:request.body) as? [String:Any])
        let messages = try #require(body["messages"] as? [[String:Any]])
        let system = try #require(messages.first?["content"] as? String)
        #expect(system.contains("한국어"))
        #expect(messages.allSatisfy { $0["images"] == nil })
    }
    @Test func oldAndKoreanMapJobsKeepIndependentBodiesConsentAndReadableHistory() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library,original,sceneRequest,report) = try await AIPhotoPersistenceTests().setup(f)
        let sceneJob = try await library.enqueueAIPhoto(input:original,prepared:sceneRequest,report:report)
        _ = try await library.claimAIRequest(reservationID:sceneJob.reservationID,request:sceneRequest.request)
        let sceneRaw = try OllamaPhotoAnalysisTests().envelope(content:["scene":"작성한 합성 카페 설명","visibleText":["Test Café"],"clues":[],"uncertainties":["실제 모델 실행이 아닌 테스트 응답"]])
        let sceneResult = try await library.recordAIPhotoResponse(jobID:sceneJob.id,raw:sceneRaw)
        let scene = try #require(sceneResult.scene)
        let map = f.root.appendingPathComponent("Generated.osm");try Data(LocalPhotoPlaceCatalogTests.xml.utf8).write(to:map)
        let dataset = try await library.importNetwork(at:map,origin:.synthetic)
        let candidates = try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test cafe").matches
        let input = try await library.prepareAIPhotoInput(photoID:original.context.photoID,mapPlaceCandidates:candidates)
        let endpoint = URL(string:"http://127.0.0.1:11434")!
        _ = try await library.setAIFeaturePolicy(feature:.evidenceCorrelation,policy:.local,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Authored language/history fixture")
        var jobs:[AIPhotoJob] = [], requests:[AIPreparedPhotoRequest] = [], responses:[Data] = []
        for version in [OllamaPhotoAnalysis.legacyMapPlaceCorrelationTemplateVersion,OllamaPhotoAnalysis.mapPlaceCorrelationTemplateVersion] {
            let prepared = try OllamaPhotoAnalysis.prepareMapPlaceCorrelation(input:input,scene:scene,report:report,endpoint:endpoint,templateVersion:version)
            let job = try await library.enqueueAIPhoto(input:input,prepared:prepared,report:report,sourceResultID:sceneResult.id)
            _ = try await library.claimAIRequest(reservationID:job.reservationID,request:prepared.request)
            let content:[String:Any] = ["hypotheses":[],"contradictions":[],"questions":[],"mapPlaceMatches":[["candidateID":"place-1","reason":"작성한 표지판 문구와 제공된 후보 이름을 대조한 합성 추정입니다.","evidenceIDs":[input.context.photoID.uuidString],"uncertainty":"tentative"]]]
            let raw = try OllamaPhotoAnalysisTests().envelope(content:content)
            let result = try await library.recordAIPhotoResponse(jobID:job.id,raw:raw)
            #expect(result.validationIssue == nil && result.correlation?.mapPlaceMatches?.count == 1)
            let review = try await library.reviewAIPhoto(resultID:result.id,decision:.keep,text:"작성한 검토 기록이며 실제 방문 확정이 아님",reason:"합성 원문과 후보 비교")
            _ = try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:review.id)
            var invalid = content
            invalid["mapPlaceMatches"] = [["candidateID":"place-99","reason":"허용하지 않은 후보","evidenceIDs":[input.context.photoID.uuidString],"uncertainty":"tentative"]]
            let malformed = try OllamaPhotoAnalysisTests().envelope(content:invalid)
            #expect(throws:(any Error).self) { try OllamaPhotoAnalysis.decodeCorrelation(malformed,expectedModel:report.model.name,context:input.context,templateVersion:version) }
            jobs.append(job);requests.append(prepared);responses.append(raw)
        }
        #expect(jobs[0].id != jobs[1].id && requests[0].body != requests[1].body && requests[0].request.fingerprint != requests[1].request.fingerprint)
        let reopened = try LibrarySession.open(at:f.library)
        let state = try await reopened.aiPhotoSnapshot()
        for (n,job) in jobs.enumerated() {
            #expect(try await reopened.aiPhotoBody(job:job) == requests[n].body)
            let result = try #require(state.results.first { $0.jobID == job.id })
            #expect(try await reopened.aiPhotoRawResponse(resultID:result.id) == responses[n])
            try await reopened.validateCurrentAIPhotoInput(jobID:job.id)
        }
        _ = try await reopened.setAIFeaturePolicy(feature:.evidenceCorrelation,policy:.ask,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Version-specific one-use consent")
        let grant = try await reopened.grantAIConsent(for:requests[0].request,expiresAt:Date(timeIntervalSinceNow:60),maximumCostMicros:0)
        await #expect(throws:(any Error).self) { try await reopened.enqueueAIPhoto(input:input,prepared:requests[1],report:report,sourceResultID:sceneResult.id,consentID:grant.id,forceNew:true) }
        #expect(OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(jobs[0].request.templateVersion))
        #expect(OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(jobs[1].request.templateVersion))
        #expect(!OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(nil) && !OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate("photo-correlation-v1"))
        #expect(throws:AIPhotoError.invalidContext) { try OllamaPhotoAnalysis.prepareMapPlaceCorrelation(input:input,scene:scene,report:report,endpoint:endpoint,templateVersion:"photo-correlation-v99") }
    }

}
