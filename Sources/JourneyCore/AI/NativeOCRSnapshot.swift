import Foundation

public struct NativeOCRSnapshot: Sendable {
    public let jobs: [NativeOCRJob]
    public let results: [NativeOCRResult]
    public let ledger: AILedgerSnapshot

    public func state(for jobID: UUID) -> AIPhotoSnapshot.State? {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return nil }
        if let result = results.last(where: { $0.jobID == jobID }) { return result.reading.failure == nil ? .completed : .failed }
        if ledger.claims.contains(where: { $0.reservationID == job.reservationID }) { return .uncertain }
        if ledger.settlements.contains(where: { $0.reservationID == job.reservationID }) { return .cancelled }
        return .queued
    }
}
