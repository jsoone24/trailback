import Foundation
import Testing
@testable import JourneyCore

struct PhotoContentSearchTests {
    private func completeScene(_ library: LibrarySession, input: AIPhotoInput, prepared: AIPreparedPhotoRequest,
                               report: OllamaCapabilityReport, forceNew: Bool = false) async throws -> AIPhotoResult {
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report, forceNew: forceNew)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        return try await library.recordAIPhotoResponse(jobID: job.id, raw: OllamaPhotoAnalysisTests().envelope(content: [
            "scene": "Authored synthetic scene", "visibleText": [], "clues": [], "uncertainties": ["No model inference"]]))
    }

    @Test func reviewedWordsAreSearchableWithoutLeakingRawSceneOrOCR() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: [
            "scene": "검토 전 원문 장면", "visibleText": ["UNREVIEWED GATE B12"],
            "clues": ["검토하지 않은 단서"], "uncertainties": ["Authored fixture, no inference"]])
        let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: raw)
        #expect(try await library.snapshot().photoContentIndex.count == 0)
        let human = try await library.reviewAIPhoto(resultID: result.id, decision: .edit,
            text: "내가 검토한 바다 산책 사진 Café", reason: "Authored human review")
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .off, providerID: nil, model: nil,
            maximumOperationMicros: 0, reason: "Disable new inference, retain saved words")
        let reopened = try LibrarySession.open(at: fixture.library)
        let snapshot = try await reopened.snapshot()
        let index = snapshot.photoContentIndex
        #expect(index.count == 1)
        #expect(index.matches(photoID: input.context.photoID, query: "산책"))
        #expect(index.matches(photoID: input.context.photoID, query: "CAFE"))
        #expect(!index.matches(photoID: input.context.photoID, query: "UNREVIEWED"))
        #expect(!index.matches(photoID: input.context.photoID, query: "검토하지 않은"))
        #expect(!index.matches(photoID: input.context.photoID, query: "  "))
        let document = try #require(index.document(for: input.context.photoID))
        #expect(document.reviewID == human.id && document.resultID == result.id && document.jobID == job.id)
        #expect(document.originalSHA256 == input.context.originalSHA256)
        let state = try await reopened.aiPhotoSnapshot()
        #expect(state.jobs.count == 1 && state.ledger.claims.count == 1)
        #expect(try await reopened.aiPhotoRawResponse(resultID: result.id) == raw)
    }

    @Test func currentEditDismissAndRestoreAcrossResultsNeverResurrectOlderWords() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let first = try await completeScene(library, input: input, prepared: prepared, report: report)
        let old = try await library.reviewAIPhoto(resultID: first.id, decision: .keep, text: "옛 해변 설명", reason: "First reviewed scene")
        _ = try await library.reviewAIPhoto(resultID: first.id, decision: .edit, text: "기차역 승강장", reason: "Corrected words")
        var index = try await library.snapshot().photoContentIndex
        #expect(index.matches(photoID: input.context.photoID, query: "기차역"))
        #expect(!index.matches(photoID: input.context.photoID, query: "해변"))
        let second = try await completeScene(library, input: input, prepared: prepared, report: report, forceNew: true)
        #expect(try await library.snapshot().photoContentIndex.matches(photoID: input.context.photoID, query: "기차역"))
        _ = try await library.reviewAIPhoto(resultID: second.id, decision: .edit, text: "배가 있는 항구", reason: "New current interpretation")
        index = try await library.snapshot().photoContentIndex
        #expect(index.matches(photoID: input.context.photoID, query: "항구"))
        #expect(!index.matches(photoID: input.context.photoID, query: "기차역"))
        _ = try await library.reviewAIPhoto(resultID: second.id, decision: .dismiss, text: "", reason: "Withdraw current description")
        #expect(try await library.snapshot().photoContentIndex.count == 0)
        #expect(try await library.aiPhotoSnapshot().chapterSceneReviews(photoIDs: [input.context.photoID]).isEmpty)
        let restored = try await library.reviewAIPhoto(resultID: old.resultID, decision: old.decision, text: old.text, reason: "Explicit restore")
        let reopened = try LibrarySession.open(at: fixture.library)
        let doc = try #require(try await reopened.snapshot().photoContentIndex.document(for: input.context.photoID))
        #expect(doc.reviewID == restored.id && doc.matches("해변"))
        #expect(try await reopened.aiPhotoSnapshot().chapterSceneReviews(photoIDs: [input.context.photoID])[input.context.photoID]?.id == restored.id)
    }

    @Test func offlineDescriptionSurvivesButChangedOriginalIsExcluded() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let result = try await completeScene(library, input: input, prepared: prepared, report: report)
        _ = try await library.reviewAIPhoto(resultID: result.id, decision: .keep, text: "밤하늘의 별", reason: "Synthetic scene note")
        let original = fixture.source.appendingPathComponent("Camera.jpg")
        let offline = fixture.root.appendingPathComponent("Offline-Camera.jpg")
        try FileManager.default.moveItem(at: original, to: offline)
        let missing = try await library.snapshot()
        #expect(missing.unavailablePhotoIDs.contains(input.context.photoID))
        #expect(missing.photoContentIndex.matches(photoID: input.context.photoID, query: "별"))
        try FileManager.default.moveItem(at: offline, to: original)
        var changed = try Data(contentsOf: original); changed.append(0)
        try changed.write(to: original)
        let stale = try await library.snapshot()
        #expect(stale.changedPhotoIDs.contains(input.context.photoID))
        #expect(stale.photoContentIndex.count == 0 && stale.photoContentIndex.excludedDescriptionCount == 1)
    }

    @Test func brokenResponseOrReviewDoesNotPreventBrowsingPhotos() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let result = try await completeScene(library, input: input, prepared: prepared, report: report)
        let human = try await library.reviewAIPhoto(resultID: result.id, decision: .keep, text: "저장한 설명", reason: "Synthetic note")
        let raw = try await library.aiPhotoRawResponse(resultID: result.id)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(result.rawID.uuidString)])
        let snapshot = try await library.snapshot()
        #expect(snapshot.photos.count == 1 && snapshot.photoContentIndex.count == 0)
        #expect(snapshot.photoContentIndex.excludedDescriptionCount == 1)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw), .text(result.rawID.uuidString)])
        let job = try #require(try await library.aiPhotoSnapshot().jobs.first)
        let jobData = try JSONEncoder().encode(job)
        var alteredJob = try #require(JSONSerialization.jsonObject(with: jobData) as? [String: Any])
        alteredJob["inputFingerprint"] = String(repeating: "a", count: 64)
        try db.execute("UPDATE entities SET payload=? WHERE id=?", [.data(try JSONSerialization.data(withJSONObject: alteredJob)), .text(job.id.uuidString)])
        #expect(try await library.snapshot().photoContentIndex.excludedDescriptionCount == 1)
        try db.execute("UPDATE entities SET payload=? WHERE id=?", [.data(jobData), .text(job.id.uuidString)])
        try db.execute("UPDATE entities SET payload=? WHERE id=?", [.data(Data("invalid JSON".utf8)), .text(human.id.uuidString)])
        let malformed = try await library.snapshot()
        #expect(malformed.photos.count == 1 && malformed.photoContentIndex.count == 0)
        #expect(malformed.photoContentIndex.historyUnavailable)
    }

    /// Descriptions of many photos checked on all cores make the index checking them one at a time
    /// makes: the same documents in the same order, the same ones left out.
    @Test func descriptionsCheckedTogetherMatchDescriptionsCheckedInTurn() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for index in 0..<10 { _ = try fixture.photo("Camera-\(index).jpg", wallTime: "2026:06:14 2\(index % 4):1\(index):30") }
        let library = try LibrarySession.create(at: fixture.library, title: "AI history")
        _ = try await library.reference(folder: fixture.source)
        let report = OllamaPhotoAnalysisTests().report()
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "ollama", model: report.model.name,
            maximumOperationMicros: 0, reason: "Authored local fixture")
        let photos = try await library.snapshot().photos
        #expect(photos.count == 10)
        var tampered: UUID?
        for (index, photo) in photos.enumerated() {
            let input = try await library.prepareAIPhotoInput(photoID: photo.id)
            let prepared = try OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
            // A scene of its own for each photo, so that no two answers share their stored bytes.
            let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
            _ = try await library.claimAIRequest(reservationID: job.reservationID, request: prepared.request)
            let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: OllamaPhotoAnalysisTests().envelope(content: [
                "scene": "Authored synthetic scene \(index)", "visibleText": [], "clues": [], "uncertainties": ["No model inference"]]))
            _ = try await library.reviewAIPhoto(resultID: result.id, decision: index == 3 ? .dismiss : .edit,
                text: index == 3 ? "" : "검토한 장면 \(index)", reason: "Synthetic review")
            if index == 6 { tampered = result.rawID }
        }
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(try #require(tampered).uuidString)])
        let changed: Set<UUID> = [photos[8].id]
        let plain = try await library.readPhotoContentIndex(photos: photos, changedPhotoIDs: changed, width: 1)
        let together = try await library.readPhotoContentIndex(photos: photos, changedPhotoIDs: changed, width: 4)
        #expect(together == plain)
        // One dismissed; the changed original and the altered answer left out.
        #expect(plain.count == 7 && plain.excludedDescriptionCount == 2)    }

    @Test func correlationHypothesesDoNotBecomeVisualSearchFacts() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let scene = try await completeScene(library, input: input, prepared: prepared, report: report)
        _ = try await library.reviewAIPhoto(resultID: scene.id, decision: .keep, text: "읽을 수 있는 표지판", reason: "Reviewed visible scene")
        _ = try await library.setAIFeaturePolicy(feature: .evidenceCorrelation, policy: .local, providerID: "ollama",
            model: report.model.name, maximumOperationMicros: 0, reason: "Authored correlation fixture")
        let legacy = try OllamaPhotoAnalysis.prepareCorrelation(input: input, scene: try #require(scene.scene),
            report: report, endpoint: URL(string: "http://127.0.0.1:11434")!, templateVersion: "photo-correlation-v1")
        let job = try await library.enqueueAIPhoto(input: input, prepared: legacy, report: report, sourceResultID: scene.id)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["hypotheses": [["title": "가설로 연결한 발도라", "reason": "합성 가설",
            "evidenceIDs": [input.context.photoID.uuidString], "uncertainty": "tentative"]], "contradictions": [], "questions": []])
        let correlation = try await library.recordAIPhotoResponse(jobID: job.id, raw: raw)
        _ = try await library.reviewAIPhoto(resultID: correlation.id, decision: .keep, text: "발도라 종탑에 관한 가설", reason: "Reviewed hypothesis, not visual evidence")
        let index = try await library.snapshot().photoContentIndex
        #expect(index.count == 1 && index.matches(photoID: input.context.photoID, query: "표지판"))
        #expect(!index.matches(photoID: input.context.photoID, query: "종탑"))
    }

    @Test func matchingExcerptIsBoundedAndKeepsKoreanAndEmojiIntact() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await AIPhotoPersistenceTests().setup(fixture)
        let result = try await completeScene(library, input: input, prepared: prepared, report: report)
        let text = String(repeating: "앞쪽🙂", count: 200) + "별빛 해변\n모래사장" + String(repeating: "뒤쪽👨‍👩‍👧", count: 200)
        _ = try await library.reviewAIPhoto(resultID: result.id, decision: .edit, text: text, reason: "Long authored Unicode note")
        let document = try #require(try await library.snapshot().photoContentIndex.document(for: input.context.photoID))
        let quote = document.excerpt(matching: "별빛")
        #expect(quote.contains("별빛 해변 모래사장"))
        #expect(quote.hasPrefix("…") && quote.hasSuffix("…") && quote.count <= 162)
        #expect(!quote.contains("\n"))
    }
}
