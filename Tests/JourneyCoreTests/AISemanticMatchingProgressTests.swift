import Foundation
import Testing
@testable import JourneyCore

struct AISemanticMatchingProgressTests {
    func plan(excludedOnly: Bool = false) throws -> AISemanticMatchingPlan {
        let documents = excludedOnly ? [OllamaSemanticMatchingTests().document(text: String(repeating: "바다", count: 1000))] :
            (0..<4).map { number in OllamaSemanticMatchingTests().document(text: "합성 검토 \(number). " + String(repeating: "검토한 합성 설명이며 실제 여행이나 좌표를 확인한 기록이 아닙니다. ", count: 14)) }
        return try AISemanticMatchingPlan(query: "승강장 안내", documents: documents,
            report: OllamaPhotoAnalysisTests().report(name: "gemma4:12b"), endpoint: URL(string: "http://127.0.0.1:11434")!)
    }

    @Test func partialCoverageKeepsCandidatesAndResumeCompletesOnlyRemainingBatches() throws {
        let plan = try plan(); try #require(plan.batches.count == 2)
        var progress = try AISemanticMatchingProgress(plan: plan)
        #expect(progress.processedDescriptionCount == 0 && !progress.isComplete)
        let first = plan.batches[0], source = try #require(first.input.context.descriptions?.first)
        let match = AISemanticMatch(photoID: try #require(source.photoID), reviewID: try #require(source.reviewID), reason: "Authored relation")
        let job = UUID()
        try progress.accept(batchID: first.id, jobID: job, matches: [match])
        #expect(!progress.isComplete && progress.matches == [match.photoID: match])
        #expect(progress.processedDescriptionCount == first.input.context.descriptions?.count)
        #expect(progress.completedBatchIDs == [first.id] && progress.completedJobIDs == [job])
        var resumed = progress
        try resumed.accept(batchID: plan.batches[1].id, jobID: UUID(), matches: [])
        #expect(resumed.isComplete && resumed.processedDescriptionCount == 4)
        #expect(resumed.matches == progress.matches && resumed.matchedJobIDs[match.photoID] == job)
        #expect(!progress.isComplete) // A published value snapshot cannot mutate with the resumed draft.
    }

    @Test func noMatchesIsNotAnExhaustiveMissUntilEveryBatchCompletes() throws {
        let plan = try plan(); var progress = try AISemanticMatchingProgress(plan: plan)
        try progress.accept(batchID: plan.batches[0].id, jobID: UUID(), matches: [])
        #expect(progress.matches.isEmpty && !progress.isComplete)
        for batch in plan.batches.dropFirst() { try progress.accept(batchID: batch.id, jobID: UUID(), matches: []) }
        #expect(progress.isComplete && progress.matches.isEmpty && progress.eligibleDescriptionCount == 4)
    }

    @Test func wrongPairsDuplicatesAndReplayCannotAdvanceCoverage() throws {
        let plan = try plan(); var progress = try AISemanticMatchingProgress(plan: plan)
        let batch = plan.batches[0], source = try #require(batch.input.context.descriptions?.first)
        let photo = try #require(source.photoID), review = try #require(source.reviewID)
        for bad in [AISemanticMatch(photoID: UUID(), reviewID: review, reason: "Wrong photo"),
                    AISemanticMatch(photoID: photo, reviewID: UUID(), reason: "Wrong review")] {
            #expect(throws: LocalSemanticError.invalidScope) { try progress.accept(batchID: batch.id, jobID: UUID(), matches: [bad]) }
            #expect(progress.processedDescriptionCount == 0 && progress.completedBatchIDs.isEmpty)
        }
        let valid = AISemanticMatch(photoID: photo, reviewID: review, reason: "Authored")
        #expect(throws: LocalSemanticError.invalidScope) { try progress.accept(batchID: batch.id, jobID: UUID(), matches: [valid, valid]) }
        #expect(throws: LocalSemanticError.invalidScope) { try progress.accept(batchID: "foreign", jobID: UUID(), matches: []) }
        let job = UUID(); try progress.accept(batchID: batch.id, jobID: job, matches: [valid])
        let count = progress.processedDescriptionCount
        #expect(throws: LocalSemanticError.invalidScope) { try progress.accept(batchID: batch.id, jobID: UUID(), matches: []) }
        #expect(throws: LocalSemanticError.invalidScope) { try progress.accept(batchID: plan.batches[1].id, jobID: job, matches: []) }
        #expect(progress.processedDescriptionCount == count && !progress.isComplete)
    }

    @Test func excludedDescriptionsRemainSeparateFromCompletedEligibleCoverage() throws {
        let plan = try plan(excludedOnly: true), progress = try AISemanticMatchingProgress(plan: plan)
        #expect(plan.batches.isEmpty && progress.isComplete)
        #expect(progress.eligibleDescriptionCount == 0 && progress.excludedDescriptionCount == 1)
        #expect(progress.processedDescriptionCount == 0 && progress.matches.isEmpty)
    }
}
