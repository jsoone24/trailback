import Foundation

/// Compare the same day's ledger by movement identity. A newly available road
/// hypothesis can explain a time window without confirming how the person traveled.
public struct RecallDrivingDayComparison: Sendable {
    public let recalculated: Int
    public let dayID: String
    public let after: RecallRouteCoverageSnapshot
    public let newCandidates: Set<UUID>
    public let previousConflicts: Int
    public let conflictsNowCandidates: Int
    public let remainingConflicts: Set<UUID>

    public init(day: TripRecallDay, before: RecallRouteCoverageSnapshot, after: RecallRouteCoverageSnapshot, recalculated: Int) throws {
        let prior = before.records.filter { day.overlaps(start: $0.start, end: $0.end) }
        let current = after.records.filter { day.overlaps(start: $0.start, end: $0.end) }
        let ids = Set(prior.map(\.id))
        guard before.analysisID != nil, before.analysisID == after.analysisID,
              before.tripRevisionID == after.tripRevisionID, prior.count == ids.count,
              current.count == prior.count, Set(current.map(\.id)) == ids,
              !(prior + current).contains(where: { $0.state == .staleEvidence || $0.state == .sourceInvalid }) else {
            throw LibraryError.temporal(String(localized: "같은 자료의 계산 전후 상태를 비교할 수 없습니다. 현재 일차의 동선을 다시 확인하세요."))
        }
        self.recalculated = recalculated
        dayID = day.id
        self.after = .init(tripRevisionID: after.tripRevisionID, analysisID: after.analysisID, records: current, warnings: after.warnings)
        let previous = Set(prior.filter { $0.state == .calculatedTimeConflict }.map(\.id))
        let candidates = Set(current.filter { $0.state == .candidate }.map(\.id))
        newCandidates = candidates.subtracting(prior.filter { $0.state == .candidate }.map(\.id))
        previousConflicts = previous.count
        conflictsNowCandidates = candidates.intersection(previous).count
        remainingConflicts = previous.intersection(current.filter { $0.state == .calculatedTimeConflict }.map(\.id))
    }
}
