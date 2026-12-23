import Foundation
import Testing
@testable import JourneyCore

struct OllamaSemanticMatchingTests {
    func document(text: String = "파란 표지판에 PLATFORM 12가 적혀 있습니다. 위치와 방문 여부는 미확인입니다.") -> PhotoContentDocument {
        PhotoContentDocument(photoID: UUID(), jobID: UUID(), resultID: UUID(), reviewID: UUID(), originalSHA256: String(repeating: "a", count: 64),
            text: text, model: "authored-fixture", reviewedAt: Date(timeIntervalSince1970: 0))
    }
    func response(_ matches: [[String: Any]]) throws -> Data {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["matches": matches]), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: ["model": "gemma4:12b", "done": true, "done_reason": "stop",
            "message": ["role": "assistant", "content": text], "eval_count": 60, "prompt_eval_count": 700])
    }

    @Test func matchingKeepsOriginalKoreanAndBindsEveryCurrentReview() throws {
        let first = document(), second = document(text: "식당 메뉴판에 국수가 적혀 있습니다. 실제 식사 여부는 미확인입니다.")
        let input = try AISemanticTextInput(query: "승강장 안내 글씨", documents: [first, second])
        #expect(input.context.kind == .matching)
        #expect(input.matchesCurrentDescription(in: PhotoContentIndex(documents: [first, second], excludedDescriptionCount: 0)))
        #expect(!input.matchesCurrentDescription(in: PhotoContentIndex(documents: [first], excludedDescriptionCount: 0)))
        let prepared = try OllamaSemanticTextBridge.prepare(input: input, report: OllamaPhotoAnalysisTests().report(name: "gemma4:12b"), endpoint: URL(string: "http://127.0.0.1:11434")!)
        #expect(prepared.request.templateVersion == "semantic-match-v2" && prepared.request.feature == .photoSearch)
        #expect(prepared.request.contextSHA256 == AIContentDigest.sha256(prepared.body))
        #expect(String(decoding: prepared.body, as: UTF8.self).contains("식당 메뉴판"))
        #expect(throws: (any Error).self) { try AISemanticTextInput(query: "안내", documents: []) }
        #expect(throws: (any Error).self) { try AISemanticTextInput(query: "안내", documents: Array(repeating: first, count: 2)) }
        #expect(throws: (any Error).self) { try AISemanticTextInput(query: "안내", documents: (0..<9).map { _ in document() }) }
    }

    @Test func matchesRequireExactPairsAndEmptyMeansNoRelatedDescription() throws {
        let first = document(), second = document(text: "식당 메뉴판입니다.")
        let input = try AISemanticTextInput(query: "승강장 안내", documents: [first, second])
        let item: [String: Any] = ["photoID": first.photoID.uuidString, "reviewID": first.reviewID.uuidString, "reason": "검토한 설명의 PLATFORM 12가 승강장 안내와 관련됩니다."]
        let matches = try OllamaSemanticTextBridge.decodeMatches(response([item]), expectedModel: "gemma4:12b", input: input)
        #expect(matches.count == 1 && matches.first?.photoID == first.photoID && matches.first?.reviewID == first.reviewID)
        #expect(try OllamaSemanticTextBridge.decodeMatches(response([]), expectedModel: "gemma4:12b", input: input).isEmpty)
        for changed in [item.merging(["photoID": UUID().uuidString]) { _, new in new },
                        item.merging(["reviewID": second.reviewID.uuidString]) { _, new in new },
                        item.merging(["visited": true]) { _, new in new }, item.merging(["reason": " "]) { _, new in new }] {
            #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decodeMatches(response([changed]), expectedModel: "gemma4:12b", input: input) }
        }
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decodeMatches(response([item, item]), expectedModel: "gemma4:12b", input: input) }
        #expect(throws: (any Error).self) { try OllamaSemanticTextBridge.decodeMatches(response([item]), expectedModel: "other", input: input) }
    }

    @Test func fullTextPlanPartitionsAllScopedDescriptionsAndReportsOversizedExclusions() throws {
        let documents = (0..<17).map { document(text: "검토한 합성 설명 \($0)에 승강장 표시가 있습니다. 위치는 미확인입니다.") }
        let tooLong = document(text: String(repeating: "바다", count: 1000))
        let report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b"), endpoint = URL(string: "http://127.0.0.1:11434")!
        let plan = try AISemanticMatchingPlan(query: "승강장 안내", documents: documents + [tooLong], report: report, endpoint: endpoint)
        let included = plan.batches.flatMap { $0.input.context.descriptions ?? [] }
        #expect(Set(included.compactMap(\.photoID)) == Set(documents.map(\.photoID)))
        #expect(included.count == 17 && plan.excludedPhotoIDs == [tooLong.photoID])
        #expect(plan.batches.allSatisfy { (1...8).contains($0.input.context.descriptions?.count ?? 0) })
        #expect(included.allSatisfy { entry in entry.text == documents.first(where: { $0.photoID == entry.photoID })?.text })
        let reordered = try AISemanticMatchingPlan(query: "승강장 안내", documents: Array((documents + [tooLong]).reversed()), report: report, endpoint: endpoint)
        #expect(plan.batches.map(\.prepared.request.fingerprint) == reordered.batches.map(\.prepared.request.fingerprint))
    }

#if !os(Windows)
    @Test func matchingHistoryCachesValidatedPairsAndWithdrawalBlocksPendingUse() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, photoInput, photoPrepared, photoReport) = try await AIPhotoPersistenceTests().setup(fixture)
        let sourceJob = try await library.enqueueAIPhoto(input: photoInput, prepared: photoPrepared, report: photoReport)
        _ = try await library.claimAIRequest(reservationID: sourceJob.reservationID, request: sourceJob.request)
        let sourceResult = try await library.recordAIPhotoResponse(jobID: sourceJob.id, raw: OllamaPhotoAnalysisTests().envelope(content: [
            "scene": "Authored matching fixture, no model inference", "visibleText": [], "clues": [], "uncertainties": []]))
        _ = try await library.reviewAIPhoto(resultID: sourceResult.id, decision: .edit, text: "승강장을 안내하는 표지판입니다. 위치와 방문은 미확인입니다.", reason: "Authored reviewed text")
        let doc = try #require(try await library.snapshot().photoContentIndex.document(for: photoInput.context.photoID))
        let raw = try response([["photoID": doc.photoID.uuidString, "reviewID": doc.reviewID.uuidString, "reason": "승강장 안내와 관련됩니다."]])
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(raw)); defer { server.stop() }
        let endpoint = try await server.start(), report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        _ = try await library.setAIFeaturePolicy(feature: .photoSearch, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Authored matching policy")
        let input = try AISemanticTextInput(query: "기차 승강장 표시", documents: [doc])
        let prepared = try OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: endpoint)
        let job = try await library.enqueueAISemanticText(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let result = try await library.recordAISemanticTextResponse(jobID: job.id, raw: raw)
        #expect(result.englishText == nil && result.matches?.first?.reviewID == doc.reviewID)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.validatedAISemanticMatches(jobID: job.id) == result.matches)
        #expect(try await reopened.enqueueAISemanticText(input: input, prepared: prepared, report: report).id == job.id)
        await #expect(throws: (any Error).self) { try await reopened.validatedAISemanticText(jobID: job.id) }
        let pending = try await reopened.enqueueAISemanticText(input: input, prepared: prepared, report: report, forceNew: true)
        _ = try await reopened.reviewAIPhoto(resultID: sourceResult.id, decision: .dismiss, text: "", reason: "Withdraw matching source")
        await #expect(throws: (any Error).self) { try await reopened.startAISemanticTextJob(jobID: pending.id, report: report, resources: AIPhotoDispatchTests().resources(.critical), executionMode: .userAcknowledgedPressure) }
        await #expect(throws: (any Error).self) { try await reopened.validatedAISemanticMatches(jobID: job.id) }
        #expect(try await reopened.aiSemanticTextRawResponse(resultID: result.id) == raw)
        #expect(server.bodies.isEmpty)
        #expect(try await reopened.aiLedgerSnapshot().claims.count == 2)
    }
#endif
}
