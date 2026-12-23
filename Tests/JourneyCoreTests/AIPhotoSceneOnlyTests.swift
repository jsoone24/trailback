import Foundation
import Testing
@testable import JourneyCore

struct AIPhotoSceneOnlyTests {
    @Test func legacyRepetitiveOCRFailureRemainsBesideIndependentSceneOnlyResult() async throws {
        let fixture=try ArchiveFixture(); defer { fixture.clean() }
        let (library,input,legacy,report)=try await AIPhotoPersistenceTests().setup(fixture)
        let old=try await library.enqueueAIPhoto(input:input,prepared:legacy,report:report)
        _=try await library.claimAIRequest(reservationID:old.reservationID,request:legacy.request)
        let repeated=try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored old scene","visibleText":["100","100"],"clues":[],"uncertainties":[]])
        let failed=try await library.recordAIPhotoResponse(jobID:old.id,raw:repeated)
        #expect(failed.validationIssue != nil && failed.scene==nil)
        let prepared=try OllamaPhotoAnalysis.prepareSceneOnly(input:input,report:report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        let new=try await library.enqueueAIPhoto(input:input,prepared:prepared,report:report)
        #expect(new.id != old.id)
        _=try await library.claimAIRequest(reservationID:new.reservationID,request:prepared.request)
        let raw=try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored new scene","clues":[],"uncertainties":[]])
        let good=try await library.recordAIPhotoResponse(jobID:new.id,raw:raw)
        #expect(good.validationIssue==nil && good.scene?.textTranscriptionRequested==false)
        #expect(try await library.aiPhotoRawResponse(resultID:failed.id)==repeated)
        #expect(try await library.aiPhotoSnapshot().state(for:old.id) == .failed)
        await #expect(throws:AIPhotoError.invalidResponse) { try await library.reviewAIPhoto(resultID:failed.id,decision:.keep,text:"Must still reject",reason:"Do not normalize duplicate text") }
    }
    @Test func sceneOnlyScopeIsStrictAndDistinctFromLegacyTextRequests() async throws {
        let fixture=try ArchiveFixture(); defer { fixture.clean() }
        let (_,input,legacy,report)=try await AIPhotoPersistenceTests().setup(fixture)
        let prepared=try OllamaPhotoAnalysis.prepareSceneOnly(input:input,report:report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        #expect(prepared.request.templateVersion=="photo-scene-v3")
        #expect(prepared.request.fingerprint != legacy.request.fingerprint)
        let body=try #require(JSONSerialization.jsonObject(with:prepared.body) as? [String:Any])
        let schema=try #require(body["format"] as? [String:Any])
        #expect(Set(try #require(schema["required"] as? [String])) == ["scene","clues","uncertainties"])
        let messages=try #require(body["messages"] as? [[String:Any]])
        #expect(messages.count==2 && (messages[1]["images"] as? [String])==[input.imageJPEG.base64EncodedString()])
        let wire=String(decoding:prepared.body,as:UTF8.self)
        #expect(!wire.contains(input.context.photoID.uuidString) && !wire.contains("originalSHA256") && !wire.contains("correctedTime"))
        let raw=try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored scene","clues":["Synthetic shapes"],"uncertainties":["No location claim"]])
        let scene=try OllamaPhotoAnalysis.decodeScene(raw,expectedModel:report.model.name,templateVersion:"photo-scene-v3")
        #expect(scene.visibleText.isEmpty && scene.textTranscriptionRequested==false)
        #expect(throws:(any Error).self) { try OllamaPhotoAnalysis.decodeScene(raw,expectedModel:report.model.name) }
        let withText=try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored scene","visibleText":[],"clues":[],"uncertainties":[]])
        #expect(throws:(any Error).self) { try OllamaPhotoAnalysis.decodeScene(withText,expectedModel:report.model.name,templateVersion:"photo-scene-v3") }
        let oldScene=try OllamaPhotoAnalysis.decodeScene(withText,expectedModel:report.model.name)
        #expect(oldScene.textTranscriptionRequested==nil)
        #expect(!String(decoding:try JSONEncoder().encode(oldScene),as:UTF8.self).contains("textTranscriptionRequested"))
        #expect(throws:(any Error).self) { try OllamaPhotoAnalysis.decodeScene(withText,expectedModel:report.model.name,templateVersion:"unknown") }
    }

    @Test(.enabled(if: EngineAvailability.textRecognition)) func sceneOnlyHistoryReviewCorrelationAndPlaceReferenceSurviveReopen() async throws {
        let fixture=try ArchiveFixture(); defer { fixture.clean() }
        let (library,input,_,report)=try await AIPhotoPersistenceTests().setup(fixture)
        let prepared=try OllamaPhotoAnalysis.prepareSceneOnly(input:input,report:report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        let job=try await library.enqueueAIPhoto(input:input,prepared:prepared,report:report)
        _=try await library.claimAIRequest(reservationID:job.reservationID,request:prepared.request)
        let raw=try OllamaPhotoAnalysisTests().envelope(content:["scene":"Authored scene","clues":[],"uncertainties":["Authored response, not model execution"]])
        let result=try await library.recordAIPhotoResponse(jobID:job.id,raw:raw)
        #expect(result.validationIssue==nil && result.scene?.textTranscriptionRequested==false)
        let review=try await library.reviewAIPhoto(resultID:result.id,decision:.edit,text:"Authored human explanation",reason:"Synthetic test")
        let reference=try await library.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:review.id)
        #expect(reference.templateVersion=="photo-scene-v3")
        #expect(try await library.snapshot().photoContentIndex.count==1)
        await #expect(throws:NativeOCRError.invalidInput) { try await library.prepareNativeOCR(resultID:result.id) }
        let scene=try #require(result.scene)
        let correlation=try OllamaPhotoAnalysis.prepareCorrelation(input:input,scene:scene,report:report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        #expect(String(decoding:correlation.body,as:UTF8.self).contains("보지 못한 글자를 만들지 마세요"))
        _=try await library.setAIFeaturePolicy(feature:.evidenceCorrelation,policy:.local,providerID:"ollama",model:report.model.name,maximumOperationMicros:0,reason:"Synthetic no inference")
        let correlated=try await library.enqueueAIPhotoCorrelation(sceneResultID:result.id,report:report,endpoint:URL(string:"http://127.0.0.1:11434")!)
        let reopened=try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.aiPhotoBody(job:job)==prepared.body)
        #expect(try await reopened.aiPhotoBody(job:correlated)==correlation.body)
        #expect(try await reopened.aiPhotoSnapshot().results.first?.scene?.textTranscriptionRequested==false)
        #expect(try await reopened.prepareAIPhotoPlaceReference(photoID:input.context.photoID,reviewID:review.id)==reference)
        #expect(try await reopened.enqueueAIPhoto(input:input,prepared:prepared,report:report).id==job.id)
    }
}
