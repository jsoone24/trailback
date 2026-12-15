import Foundation
import JourneyCore

extension PhotoSemanticSearchController {
    func publishProgress(token: UUID) async throws {
        guard let current = draft else { throw CancellationError() }
        try ensure(current.key, token: token)
        guard let prepared = try await store?.prepareSnapshot(current.session) else { throw CancellationError() }
        try ensure(current.key, token: token)
        store?.install(prepared)
        try ensure(current.key, token: token)
        let ledger = try await current.session.aiLedgerSnapshot()
        guard ledger.policy(for: .photoSearch)?.id == current.policyID else { throw AILedgerError.staleReservation }
        try ensure(current.key, token: token)
        completedDescriptions = current.progress.processedDescriptionCount
        result = PhotoSemanticSearchResult(key: current.key, progress: current.progress)
        store?.clearHiddenSelection()
    }

    func requestRemainingConsent(token: UUID) async throws {
        guard let current = draft, !current.pendingBatches.isEmpty else { throw LocalSemanticError.invalidScope }
        try ensure(current.key, token: token)
        let history = try await current.session.aiSemanticTextSnapshot()
        guard let policy = history.ledger.policy(for: .photoSearch), policy.id == current.policyID, policy.policy == .ask else {
            throw AILedgerError.staleReservation
        }
        for batch in current.pendingBatches {
            try ensure(current.key, token: token)
            if let jobID = current.jobIDs[batch.id] {
                // A claimed request is uncertain, never an unsent operation to replace.
                guard history.state(for: jobID) == .queued else { throw AILedgerError.alreadyDispatched }
                try await current.session.cancelQueuedAISemanticTextJob(jobID: jobID)
                try ensure(current.key, token: token); draft?.jobIDs[batch.id] = nil
            }
        }
        try ensure(current.key, token: token)
        draft?.grants = [:]; draft?.grantExpirations = [:]
        phase = .confirming; resources = nil; error = ""
        notice = String(localized: "남은 검색을 계속하려면 다시 허용해 주세요. 완료한 결과는 유지됩니다.")
    }
}
