import Foundation
import Testing
@testable import JourneyCore

struct JournalAIDraftIntegrationTests {
    func reviewed(_ fixture: ArchiveFixture) async throws -> (LibrarySession, AIJournalInput, AIJournalReviewRevision) {
        let (library, input, prepared, report) = try await AIJournalPersistenceTests().setup(fixture)
        let job = try await library.enqueueAIJournal(input: input, prepared: prepared, report: report)
        _ = try await library.claimAIRequest(reservationID: job.reservationID, request: job.request)
        let result = try await library.recordAIJournalResponse(jobID: job.id, raw: AIJournalPersistenceTests().raw(input))
        let review = try await library.reviewAIJournal(resultID: result.id, decision: .edit, text: "직접 대조하고 고친 합성 초안입니다.", reason: "Human reviewed draft fixture")
        return (library, input, review)
    }
    @Test func explicitSaveRetainsExistingWordsAndAIProvenanceAcrossEditsRefreshAndRestore() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, human) = try await reviewed(fixture)
        let before = try await library.journalWorkspace(journalID: input.context.journalID).revision
        let preview = try await library.prepareAIJournalAppend(journalID: input.context.journalID, reviewID: human.id)
        #expect(preview.text == human.text && preview.expectedJournalRevisionID == before.id)
        #expect(try await library.journalWorkspace(journalID: input.context.journalID).revision.id == before.id)
        let words = before.narrative + "\n\n" + preview.text + "\n편집기에서 더 쓴 내 문장."
        let saved = try await library.saveJournalDay(journalID: input.context.journalID, expectedRevisionID: before.id, title: before.title, narrative: words,
            photoIDs: before.photoIDs, knowledgeIDs: before.knowledgeIDs, visitIDs: before.visitIDs, routeIDs: before.routeIDs, addingAIReviewIDs: [human.id])
        #expect(saved.narrative == words && saved.aiReferences?.first?.humanReviewID == human.id)
        #expect(saved.aiReferences?.first?.inputFingerprint == input.fingerprint)
        #expect(saved.aiReferences?.first?.reviewedTextSHA256 == AIContentDigest.sha256(Data(human.text.utf8)))
        let edited = try await library.saveJournalDay(journalID: input.context.journalID, expectedRevisionID: saved.id, title: saved.title, narrative: words + " 또 편집.",
            photoIDs: saved.photoIDs, knowledgeIDs: saved.knowledgeIDs, visitIDs: saved.visitIDs, routeIDs: saved.routeIDs)
        #expect(edited.aiReferences == saved.aiReferences)
        let refresh = try await library.previewJournalSourceRefresh(journalID: input.context.journalID)
        let refreshed = try await library.refreshJournalSources(journalID: input.context.journalID, expectedRevisionID: edited.id, expectedSourceSignature: refresh.sourceSignature)
        #expect(refreshed.aiReferences == saved.aiReferences)
        let restored = try await library.restoreJournalRevision(revisionID: before.id, expectedRevisionID: refreshed.id)
        #expect(restored.aiReferences == nil && restored.narrative == before.narrative)
        let returned = try await library.restoreJournalRevision(revisionID: saved.id, expectedRevisionID: restored.id)
        #expect(returned.aiReferences == saved.aiReferences && returned.narrative == words)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.journalWorkspace(journalID: input.context.journalID).revision.aiReferences == saved.aiReferences)
        #expect(try await reopened.aiJournalReferencedReview(preview.reference).text == human.text)
        let original = try #require(try await reopened.journalSnapshot().revisions.first { $0.id == before.id })
        #expect(original.narrative == before.narrative && original.aiReferences == nil)
    }
    @Test func changedSourcesForeignJournalDuplicateOrDismissedReviewCannotBeApplied() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, human) = try await reviewed(fixture)
        let before = try await library.journalWorkspace(journalID: input.context.journalID).revision
        let otherTrip = try await library.saveTrip(title: "다른 합성 여행", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let other = try await library.startJournalDay(tripID: otherTrip.trip.id, day: input.context.day)
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalAppend(journalID: other.day.id, reviewID: human.id) }
        await #expect(throws: (any Error).self) { try await library.saveJournalDay(journalID: input.context.journalID, expectedRevisionID: before.id, title: before.title, narrative: before.narrative,
            photoIDs: before.photoIDs, knowledgeIDs: before.knowledgeIDs, visitIDs: before.visitIDs, addingAIReviewIDs: [human.id, human.id]) }
        let source = try #require(input.context.research.first)
        _ = try await library.reviseKnowledge(itemID: source.id, expectedRevisionID: source.revisionID, title: "나중에 바뀐 조사", notes: "수정", classification: .researched,
            tripID: input.context.tripID, day: input.context.day, reason: "Changed while editor was open")
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalAppend(journalID: input.context.journalID, reviewID: human.id) }
        await #expect(throws: (any Error).self) { try await library.saveJournalDay(journalID: input.context.journalID, expectedRevisionID: before.id, title: before.title, narrative: before.narrative + " 새초안",
            photoIDs: before.photoIDs, knowledgeIDs: before.knowledgeIDs, visitIDs: before.visitIDs, addingAIReviewIDs: [human.id]) }
        #expect(try await library.journalWorkspace(journalID: input.context.journalID).revision.id == before.id)
    }
    @Test func oldJournalPayloadDecodesWithoutRewritingAndPreviewRejectsWithdrawnHumanText() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, input, human) = try await reviewed(fixture)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let bytes = try #require(db.rows("SELECT payload FROM entities WHERE id=?", [.text(input.context.journalRevisionID.uuidString)]).first)
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any]); object.removeValue(forKey: "aiReferences")
        #expect(try JSONDecoder().decode(JournalRevision.self, from: JSONSerialization.data(withJSONObject: object)).aiReferences == nil)
        _ = try await library.reviewAIJournal(resultID: human.resultID, decision: .dismiss, text: "", reason: "Withdrawn human draft")
        await #expect(throws: (any Error).self) { try await library.prepareAIJournalAppend(journalID: input.context.journalID, reviewID: human.id) }
        #expect(try db.rows("SELECT payload FROM entities WHERE id=?", [.text(input.context.journalRevisionID.uuidString)]).first == bytes)
    }
}
