import Foundation
import Testing
@testable import JourneyCore

struct AIJournalPersistenceTests {
    func setup(_ fixture: ArchiveFixture, endpoint: URL = URL(string: "http://127.0.0.1:11434")!) async throws -> (LibrarySession, AIJournalInput, AIPreparedJournalRequest, OllamaCapabilityReport) {
        let (library, trip, source, photo, visit, day) = try await JournalTests().setup(fixture)
        let first = try await library.startJournalDay(tripID: trip, day: day)
        _ = try await library.saveJournalDay(journalID: first.day.id, expectedRevisionID: first.revision.id, title: "합성 하루", narrative: "직접 남긴 합성 기억입니다.",
            photoIDs: [photo], knowledgeIDs: [source], visitIDs: [visit])
        let input = try await library.prepareAIJournalInput(journalID: first.day.id, question: "기억 질문과 짧은 초안"), report = OllamaPhotoAnalysisTests().report()
        _ = try await library.setAIFeaturePolicy(feature: .journal, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Authored journal fixture")
        return (library, input, try OllamaJournalAssistance.prepare(input: input, report: report, endpoint: endpoint), report)
    }
    func raw(_ input: AIJournalInput) throws -> Data { try OllamaPhotoAnalysisTests().envelope(content: OllamaJournalAssistanceTests().content(input)) }
    @Test func jobsRawHumanRevisionsAndCacheSurviveReopenWithoutChangingSavedWords() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let before = try await library.journalWorkspace(journalID: input.context.journalID).revision
        let job = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report)
        #expect(try await library.enqueueAIJournal(input: input, prepared: prepared, report: report).id == job.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.aiJournalInput(jobID: job.id).fingerprint == input.fingerprint)
        _ = try await reopened.claimAIRequest(reservationID: job.reservationID, request: job.request)
        #expect(try await library.aiJournalSnapshot().state(for: job.id) == .uncertain)
        let bytes = try raw(input), result = try await reopened.recordAIJournalResponse(jobID: job.id, raw: bytes)
        #expect(result.suggestion?.paragraphs.count == 1)
        let kept = try await library.reviewAIJournal(resultID: result.id, decision: .keep, text: "직접 확인한 초안", reason: "Keep fixture")
        let edited = try await library.reviewAIJournal(resultID: result.id, decision: .edit, text: "내가 고친 초안", reason: "Edit fixture")
        let dismissed = try await library.reviewAIJournal(resultID: result.id, decision: .dismiss, text: "", reason: "Dismiss fixture")
        let restored = try await reopened.reviewAIJournal(resultID: result.id, decision: kept.decision, text: kept.text, reason: "Restore fixture")
        #expect(edited.supersedesID == kept.id && dismissed.supersedesID == edited.id && restored.supersedesID == dismissed.id)
        #expect(try await reopened.aiJournalSnapshot().reviews.last?.text == kept.text)
        #expect(try await reopened.aiJournalRawResponse(resultID: result.id) == bytes)
        let after = try await reopened.journalWorkspace(journalID: input.context.journalID).revision
        #expect(after.id == before.id && after.narrative == before.narrative && after.sources == before.sources)
        #expect(try await library.enqueueAIJournal(input: input, prepared: prepared, report: report).id == job.id)
        await #expect(throws: (any Error).self) { try await library.recordAIJournalResponse(jobID: job.id, raw: bytes) }
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: job.reservationID, request: job.request) }
    }
    @Test func changedJournalBlocksPendingTransmissionAndReviewButRetainedRawStaysReadable() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let job = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let bytes = try raw(input), result = try await library.recordAIJournalResponse(jobID: job.id, raw: bytes)
        let pending = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report, forceNew: true)
        let saved = try await library.journalWorkspace(journalID: input.context.journalID).revision
        _ = try await library.saveJournalDay(journalID: input.context.journalID, expectedRevisionID: saved.id, title: saved.title, narrative: "새로 직접 쓴 기억",
            photoIDs: saved.photoIDs, knowledgeIDs: saved.knowledgeIDs, visitIDs: saved.visitIDs, routeIDs: saved.routeIDs)
        await #expect(throws: (any Error).self) { try await library.enqueueAIJournal(input: input, prepared: prepared, report: report) }
        await #expect(throws: (any Error).self) { try await library.reviewAIJournal(resultID: result.id, decision: .keep, text: "옛 초안", reason: "Stale fixture") }
        #expect(try await library.aiJournalRawResponse(resultID: result.id) == bytes)
        #expect(try await library.aiLedgerSnapshot().claims.count == 1)
    }
    @Test func queueFailureRollsBackConsentReservationAndBlobsAndInvalidRepliesStayRaw() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let rawBefore = try db.rows("SELECT source_id FROM evidence_raw").count
        try db.execute("CREATE TRIGGER ai_journal_fail BEFORE INSERT ON entities WHEN NEW.kind='aiJournalJob' BEGIN SELECT RAISE(ABORT, 'authored failure'); END")
        await #expect(throws: (any Error).self) { try await library.enqueueAIJournal(input: input, prepared: prepared, report: report) }
        #expect(try await library.aiLedgerSnapshot().reservations.isEmpty)
        #expect(try db.rows("SELECT source_id FROM evidence_raw").count == rawBefore)
        try db.execute("DROP TRIGGER ai_journal_fail")
        let job = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let bytes = Data("{\"bad\":true}".utf8), result = try await library.recordAIJournalResponse(jobID: job.id, raw: bytes)
        #expect(result.validationIssue != nil && result.suggestion == nil)
        #expect(try await library.aiJournalRawResponse(resultID: result.id) == bytes)
        await #expect(throws: (any Error).self) { try await library.reviewAIJournal(resultID: result.id, decision: .keep, text: "bad", reason: "Invalid fixture") }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("tampered".utf8)), .text(job.bodyRawID.uuidString)])
        await #expect(throws: (any Error).self) { try await library.aiJournalInput(jobID: job.id) }
    }
    @Test func askAndOffRemainIndependentFromOtherAIFeaturesAndConsentCannotBeReused() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, prepared, report) = try await setup(fixture)
        _ = try await library.setAIFeaturePolicy(feature: .journal, policy: .ask, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Ask journal fixture")
        await #expect(throws: (any Error).self) { try await library.enqueueAIJournal(input: input, prepared: prepared, report: report) }
        let grant = try await library.grantAIConsent(for: prepared.request, expiresAt: Date(timeIntervalSinceNow: 60), maximumCostMicros: 0)
        let job = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report, consentID: grant.id)
        await #expect(throws: (any Error).self) { try await library.enqueueAIJournal(input: input, prepared: prepared, report: report, consentID: grant.id, forceNew: true) }
        _ = try await library.setAIFeaturePolicy(feature: .journal, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Off journal fixture")
        #expect(try await library.aiLedgerSnapshot().policy(for: .planning) == nil)
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
    }
    @Test func questionOnlyResultCanBeReviewedWithoutInventingOrAppendingAnyNarrative() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, _) = try await ItineraryTests().setup(fixture)
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2027-05-01")
        let input = try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억 질문"), report = OllamaPhotoAnalysisTests().report()
        let prepared = try OllamaJournalAssistance.prepare(input: input, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
        _ = try await library.setAIFeaturePolicy(feature: .journal, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Question only fixture")
        let job = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let raw = try OllamaPhotoAnalysisTests().envelope(content: ["paragraphs": [], "questions": ["가장 먼저 기억나는 장면이 있나요?"], "limitations": ["저장한 하루 내용이 없습니다."]])
        let result = try await library.recordAIJournalResponse(jobID: job.id, raw: raw)
        let reviewed = try await library.reviewAIJournal(resultID: result.id, decision: .keep, text: "", reason: "Questions reviewed, no draft")
        #expect(reviewed.text.isEmpty && result.suggestion?.draftText.isEmpty == true)
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalAppend(journalID: journal.day.id, reviewID: reviewed.id) }
        #expect(try await library.journalWorkspace(journalID: journal.day.id).revision.id == journal.revision.id)
    }
}
