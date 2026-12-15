import Foundation
import Testing
@testable import JourneyCore

struct RecallDrivingDayComparisonTests {
    @Test func comparesIntervalsByIdentityAndKeepsUnresolvedConflictsSeparate() throws {
        let start = Date(), revision = UUID(), analysis = UUID()
        let day = TripRecallDay(id: "local", number: 1, interval: DateInterval(start: start, duration: 60))
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID(), outside = UUID()
        func row(_ id: UUID, _ state: RecallRouteCoverage.State) -> RecallRouteCoverage {
            .init(id: id, start: id == a ? start.addingTimeInterval(-10) : id == outside ? day.interval.end : start,
                  end: id == outside ? day.interval.end : start.addingTimeInterval(5), kind: .movement, state: state,
                  detail: "", availableDatasetIDs: [], proposalID: nil)
        }
        func ledger(_ rows: [RecallRouteCoverage], id: UUID? = nil) -> RecallRouteCoverageSnapshot {
            .init(tripRevisionID: revision, analysisID: id ?? analysis, records: rows, warnings: [])
        }
        let before = ledger([row(a,.calculatedTimeConflict),row(b,.calculatedTimeConflict),row(c,.candidate),
                             row(d,.notCalculated),row(e,.calculatedTimeConflict),row(outside,.calculatedTimeConflict)])
        let after = ledger([row(d,.candidate),row(c,.candidate),row(e,.partial),row(a,.candidate),
                            row(b,.calculatedTimeConflict),row(outside,.candidate)])
        let result = try RecallDrivingDayComparison(day: day, before: before, after: after, recalculated: 4)
        #expect(result.previousConflicts == 3 && result.conflictsNowCandidates == 1)
        #expect(result.newCandidates == [a,d] && result.remainingConflicts == [b])
        #expect(!result.after.records.contains { $0.id == outside })
        for invalid in [ledger(after.records, id: UUID()), ledger(Array(after.records.dropFirst())),
                        ledger([row(d,.sourceInvalid)] + after.records.dropFirst())] {
            #expect(throws: LibraryError.self) { try RecallDrivingDayComparison(day: day, before: before, after: invalid, recalculated: 4) }
        }
    }
}
