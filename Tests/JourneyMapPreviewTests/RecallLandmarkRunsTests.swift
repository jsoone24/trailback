import Foundation
import Testing
@testable import Journey

/// A landmark guessed for rows in a row is asked about once, on the first of them.
struct RecallLandmarkRunsTests {
    @Test func rowsGuessedAsOneLandmarkAskOnceOnTheFirst() {
        // Rows: another place, three rows of landmark 7, an answered row, landmark 7 again, landmark 9.
        let keys: [Int64?] = [nil, 7, 7, 7, nil, 7, 9]
        let key = { (index: Int) in keys[index] }
        #expect(RecallLandmarkRuns.run(at: 2, count: keys.count, key: key) == 1..<4)
        #expect((0..<keys.count).filter { RecallLandmarkRuns.asks(at: $0, count: keys.count, key: key) && keys[$0] != nil } == [1, 5, 6])
        #expect(RecallLandmarkRuns.run(at: 0, count: keys.count, key: key) == 0..<1)
        #expect(RecallLandmarkRuns.run(at: 6, count: keys.count, key: key) == 6..<7)
    }
    @Test func aVisitCutByAnotherRowIsAskedAboutOnce() {
        // One visit's rows with a row of other photos between them; then another visit of the same landmark.
        let first = UUID(), second = UUID()
        let keys: [Int64?] = [7, nil, 7, 7, nil, 7]
        let visits: [UUID?] = [first, nil, first, first, nil, second]
        let asked = (0..<keys.count).filter { index in
            keys[index] != nil && RecallLandmarkRuns.asks(at: index, count: keys.count, key: { keys[$0] }, visit: { visits[$0] })
        }
        // The cut visit once; the other visit of the same landmark its own question.
        #expect(asked == [0, 5])
        // Without the visits, the row after the cut asks again.
        #expect((0..<keys.count).filter { keys[$0] != nil && RecallLandmarkRuns.asks(at: $0, count: keys.count, key: { keys[$0] }) } == [0, 2, 5])
    }
    @Test func theDaysAskingRowsAreTheRowsThatAsk() {
        let a = UUID(), b = UUID(), c = UUID()
        let keys: [Int64?] = [nil, 7, 7, nil, 7, 7, 9, 9, nil, 7, 9]
        let visits: [UUID?] = [nil, a, a, nil, a, b, c, c, nil, b, c]
        let asking = RecallLandmarkRuns.asking(count: keys.count, key: { keys[$0] }, visit: { visits[$0] })
        let one = Set((0..<keys.count).filter { index in
            let run = RecallLandmarkRuns.run(at: index, count: keys.count) { keys[$0] }
            guard run.lowerBound == index else { return false }
            guard keys[index] != nil else { return true }
            let earlier = Set((0..<index).filter { keys[$0] != nil }.compactMap { visits[$0] })
            return run.contains { visits[$0].map { !earlier.contains($0) } ?? true }
        })
        #expect(asking == one)
        #expect(asking.filter { keys[$0] != nil }.sorted() == [1, 4, 6])
    }
}
