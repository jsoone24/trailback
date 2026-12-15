import Foundation

public struct PhotoSimilaritySnapshot: Sendable {
    public let jobs: [PhotoSimilarityJob]
    public let results: [PhotoSimilarityResult]
    public let ledger: AILedgerSnapshot
    public func state(for jobID: UUID) -> AIPhotoSnapshot.State? {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return nil }
        if let result = results.last(where: { $0.jobID == jobID }) {
            switch result.outcome { case .completed: return .completed; case .failed: return .failed; case .cancelled: return .cancelled }
        }
        if let settlement = ledger.settlements.last(where: { $0.reservationID == job.reservationID }) {
            switch settlement.outcome { case .cancelled: return .cancelled; case .failed: return .failed; default: return .uncertain }
        }
        return ledger.claims.contains(where: { $0.reservationID == job.reservationID }) ? .uncertain : .queued
    }
}
