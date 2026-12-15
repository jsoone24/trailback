import Foundation
import JourneyCore

extension PhotoSemanticSearchController {
    func executeDraft(token: UUID, mode: AIResourceExecutionMode) async throws {
        guard let initial = draft else { return }
        phase = .running; error = ""; completedDescriptions = initial.progress.processedDescriptionCount
        do {
            for batch in initial.plan.batches {
                try ensure(initial.key, token: token)
                if draft?.progress.completedBatchIDs.contains(batch.id) == true { continue }
                if draft?.grantExpirations[batch.id].map({ $0 <= Date() }) == true {
                    try await requestRemainingConsent(token: token); return
                }
                let jobID: UUID
                if let existing = draft?.jobIDs[batch.id] { jobID = existing }
                else {
                    let job = try await initial.session.enqueueAISemanticText(input: batch.input, prepared: batch.prepared, report: initial.report,
                        consentID: draft?.grants[batch.id])
                    do { try ensure(initial.key, token: token) }
                    catch { try? await initial.session.cancelQueuedAISemanticTextJob(jobID: job.id); throw error }
                    draft?.jobIDs[batch.id] = job.id; jobID = job.id
                }
                let history = try await initial.session.aiSemanticTextSnapshot()
                guard history.ledger.policy(for: .photoSearch)?.id == initial.policyID else { throw AILedgerError.staleReservation }
                if history.state(for: jobID) != .completed {
                    notice = String(localized: "남은 설명을 대조하고 있습니다.")
                    do {
                        let result = try await initial.session.executeAISemanticTextJob(jobID: jobID, client: OllamaClient(), executionMode: mode)
                        guard result.validationIssue == nil else { throw LocalSemanticError.invalidResponse }
                    } catch let failure as AIPhotoError {
                        if case .resourceLimited(let reason) = failure {
                            try ensure(initial.key, token: token)
                            resources = await Task.detached { AIHostResources.current() }.value
                            phase = .blocked; notice = reason; return
                        }
                        throw failure
                    }
                }
                let matches = try await initial.session.validatedAISemanticMatches(jobID: jobID)
                try ensure(initial.key, token: token)
                try draft?.progress.accept(batchID: batch.id, jobID: jobID, matches: matches)
                try await publishProgress(token: token)
            }
        } catch AIPrivacyError.consentRequired {
            try await requestRemainingConsent(token: token); return
        } catch AILedgerError.consentUnavailable {
            try await requestRemainingConsent(token: token); return
        }
        try await publishProgress(token: token)
        guard let progress = draft?.progress, progress.isComplete else { throw LocalSemanticError.invalidScope }
        draft = nil; phase = .idle; resources = nil
        notice = ""
    }
}
