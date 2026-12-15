import Foundation
import Testing
@testable import JourneyCore

struct AIJournalInputTests {
    @Test func journalInputKeepsHumanWordsAndEvidenceBasesWithoutPixelsCoordinatesOrWrites() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, source, photo, visit, day) = try await JournalTests().setup(fixture)
        let first = try await library.startJournalDay(tripID: trip, day: day)
        let text = String(repeating: "직접 쓴 합성 기억입니다. ", count: 100)
        let saved = try await library.saveJournalDay(journalID: first.day.id, expectedRevisionID: first.revision.id, title: "내가 쓴 하루", narrative: text,
            photoIDs: [photo], knowledgeIDs: [source], visitIDs: [visit])
        let originalURL = try await library.originalURL(for: photo)
        try FileManager.default.moveItem(at: originalURL, to: fixture.root.appendingPathComponent("TemporarilyDetached.jpg"))
        #expect(try await library.snapshot().unavailablePhotoIDs.contains(photo))
        let input = try await library.prepareAIJournalInput(journalID: first.day.id, question: "기억을 떠올릴 질문과 짧은 초안을 제안해주세요.")
        #expect(input.context.journalRevisionID == saved.id && input.context.memory?.excerpt == String(text.prefix(512)))
        #expect(input.context.memory?.excerptTruncated == true)
        #expect(input.context.photos.map(\.id) == [photo] && input.context.research.map(\.id) == [source] && input.context.visits.map(\.id) == [visit])
        #expect(input.context.research.first?.classification == .planned)
        #expect(input.context.visits.first?.associationState == .inferred)
        #expect(!input.context.sourceWasStale && input.context.currentSourceSignature != nil)
        let data = try input.context.canonicalData(), string = String(decoding: data, as: UTF8.self)
        #expect(data.count <= 6000 && AIContentDigest.sha256(data) == input.fingerprint)
        #expect(!string.contains("latitude") && !string.contains("longitude") && !string.contains("images") && !string.contains("file://"))
        #expect(try await library.journalWorkspace(journalID: first.day.id).revision.narrative == text)
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
    }
    @Test func changedSourcesRequireExplicitSavedSnapshotAndKeepTheFrozenResearchRevision() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, source, _, _, day) = try await JournalTests().setup(fixture)
        let saved = try await library.startJournalDay(tripID: trip, day: day)
        let original = try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토")
        let entry = try #require(try await library.knowledgeSnapshot().items().first { $0.id == source })
        let changed = try await library.reviseKnowledge(itemID: source, expectedRevisionID: entry.revision.id, title: "나중에 바뀐 제목", notes: "나중에 바뀐 메모",
            classification: .researched, tripID: trip, day: day, reason: "Source changed after journal")
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토") }
        let historical = try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토", allowSavedSources: true)
        #expect(historical.context.sourceWasStale && historical.fingerprint != original.fingerprint)
        #expect(historical.context.research.first?.revisionID == entry.revision.id)
        #expect(historical.context.research.first?.title == entry.revision.title)
        #expect(historical.context.research.first?.excerpt.contains("나중에 바뀐 메모") == false)
        #expect(try await library.journalWorkspace(journalID: saved.day.id).revision.id == saved.revision.id)
        _ = try await library.reviseKnowledge(itemID: source, expectedRevisionID: changed.id, title: changed.title, notes: "또 바뀐 메모", classification: .researched,
            tripID: trip, day: day, reason: "Second source change")
        let later = try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토", allowSavedSources: true)
        #expect(later.fingerprint != historical.fingerprint)
    }
    @Test func onlyCuratedNonDuplicateReferencesCanEnterTheSelectedScope() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, source, photo, _, day) = try await JournalTests().setup(fixture)
        let saved = try await library.startJournalDay(tripID: trip, day: day)
        for ids in [[UUID()], [photo, photo]] {
            await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토", photoIDs: ids) }
        }
        _ = try await library.saveJournalDay(journalID: saved.day.id, expectedRevisionID: saved.revision.id, title: saved.revision.title, narrative: "직접 쓰는 글",
            photoIDs: [], knowledgeIDs: [], visitIDs: [])
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토", knowledgeIDs: [source]) }
        let input = try await library.prepareAIJournalInput(journalID: saved.day.id, question: "검토", includeNarrative: false)
        #expect(input.context.photos.isEmpty && input.context.research.isEmpty && input.context.visits.isEmpty && input.context.memory == nil)
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: saved.day.id, question: "  ") }
    }
    @Test func refreshedBaselineStillNeedsAcknowledgementForSelectedHistoricalReferences() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, source, _, _, day) = try await JournalTests().setup(fixture)
        let saved = try await library.startJournalDay(tripID: trip, day: day)
        let entry = try #require(try await library.knowledgeSnapshot().items().first { $0.id == source })
        _ = try await library.reviseKnowledge(itemID: source, expectedRevisionID: entry.revision.id, title: "새 조사 제목", notes: "새 자료", classification: .researched,
            tripID: trip, day: day, reason: "Fresh baseline with retained selection")
        let preview = try await library.previewJournalSourceRefresh(journalID: saved.day.id)
        _ = try await library.refreshJournalSources(journalID: saved.day.id, expectedRevisionID: saved.revision.id, expectedSourceSignature: preview.sourceSignature)
        let workspace = try await library.journalWorkspace(journalID: saved.day.id)
        #expect(!workspace.isSourceStale && workspace.retainedReferenceCount > 0)
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: saved.day.id, question: "초안") }
        let input = try await library.prepareAIJournalInput(journalID: saved.day.id, question: "초안", allowSavedSources: true)
        #expect(input.context.sourceWasStale && input.context.research.first?.revisionID == entry.revision.id)
    }
    @Test func emptyNoGPSNoTimelineJournalNeedsNoPhotoAndLargeResearchRequiresExplicitReduction() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, _) = try await ItineraryTests().setup(fixture)
        let empty = try await library.startJournalDay(tripID: trip.trip.id, day: "2027-05-01")
        let input = try await library.prepareAIJournalInput(journalID: empty.day.id, question: "무엇부터 떠올리면 좋을까요?")
        #expect(input.context.photos.isEmpty && input.context.visits.isEmpty && input.context.routes.isEmpty && input.context.memory == nil)
        var ids: [UUID] = []
        for index in 0..<8 {
            let capture = try await library.captureKnowledge(title: "합성 조사 \(index)", text: String(repeating: "확인하지 않은 조사 메모 ", count: 1000), sourceURL: nil)
            let entry = try #require(try await library.knowledgeSnapshot().items().first { $0.id == capture.id })
            _ = try await library.reviseKnowledge(itemID: capture.id, expectedRevisionID: entry.revision.id, title: entry.revision.title, notes: "", classification: .researched,
                tripID: trip.trip.id, day: "2027-05-02", reason: "Large generated input")
            ids.append(capture.id)
        }
        let large = try await library.startJournalDay(tripID: trip.trip.id, day: "2027-05-02")
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: large.day.id, question: "검토") }
        let reduced = try await library.prepareAIJournalInput(journalID: large.day.id, question: "검토", knowledgeIDs: [ids[0]])
        #expect(reduced.context.research.count == 1 && reduced.context.research[0].excerptTruncated)
        #expect(try await library.snapshot().photos.isEmpty)
    }
    @Test func sceneNotesRequireSelectedPhotosLatestHumanReviewAndValidRetainedBytes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let journal = try await library.startJournalDay(tripID: trip, day: day)
        let image = try await library.prepareAIPhotoInput(photoID: photo), report = OllamaPhotoAnalysisTests().report()
        let request = try OllamaPhotoAnalysis.prepareScene(input: image, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Authored scene fixture")
        let job = try await library.enqueueAIPhoto(input: image, prepared: request, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["scene": "합성 장면", "visibleText": [], "clues": [], "uncertainties": ["모델을 실행하지 않은 테스트 응답"]])
        let result = try await library.recordAIPhotoResponse(jobID: job.id, raw: raw)
        let human = try await library.reviewAIPhoto(resultID: result.id, decision: .edit, text: "직접 검토한 합성 사진 설명", reason: "Authored human review")
        let input = try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억 질문", photoReviewIDs: [human.id])
        #expect(input.context.sceneNotes.first?.reviewID == human.id && input.context.sceneNotes.first?.photoID == photo)
        #expect(input.context.sceneNotes.first?.excerpt == human.text)
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억 질문", photoIDs: [], photoReviewIDs: [human.id]) }
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(result.rawID.uuidString)])
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억 질문", photoReviewIDs: [human.id]) }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw), .text(result.rawID.uuidString)])
        _ = try await library.reviewAIPhoto(resultID: result.id, decision: .dismiss, text: "", reason: "Withdrawn scene")
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억 질문", photoReviewIDs: [human.id]) }
    }
}
