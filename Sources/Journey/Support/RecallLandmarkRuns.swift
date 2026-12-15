import Foundation
import JourneyCore

/// Rows of the itinerary in a row the app guessed as the same landmark: its question
/// ("…일까요?") is asked once, on the first of them, and its answer is for all of them.
enum RecallLandmarkRuns {
    /// The run of rows `index` is in: the rows around it, without a gap, whose `key` is the same as its own.
    /// A row with no key (no guess, or one the owner answered) is a run of its own.
    static func run(at index: Int, count: Int, key: (Int) -> Int64?) -> Range<Int> {
        guard (0..<count).contains(index), let own = key(index) else { return index..<(index + 1) }
        var lower = index, upper = index + 1
        while lower > 0, key(lower - 1) == own { lower -= 1 }
        while upper < count, key(upper) == own { upper += 1 }
        return lower..<upper
    }
    /// Whether the row at `index` asks its run's question: it is the run's first row, and its run holds a
    /// visit (`visit`) no earlier row of the day asked about, as one cut in two by a row between would.
    static func asks(at index: Int, count: Int, key: (Int) -> Int64?, visit: (Int) -> UUID? = { _ in nil }) -> Bool {
        asking(count: count, key: key, visit: visit).contains(index)
    }
    /// Every row that asks its run's question (`asks(at:)`), worked out in one pass over the day.
    static func asking(count: Int, key: (Int) -> Int64?, visit: (Int) -> UUID? = { _ in nil }) -> Set<Int> {
        var result = Set<Int>(), earlier = Set<UUID>(), index = 0
        while index < count {
            let run = run(at: index, count: count, key: key)
            if key(index) == nil {
                result.insert(index)
            } else {
                if run.contains(where: { visit($0).map { !earlier.contains($0) } ?? true }) { result.insert(index) }
                earlier.formUnion(run.compactMap(visit))
            }
            index = run.upperBound
        }
        return result
    }
}

/// A day's landmark guesses by itinerary row, worked out once for the rows shown: each row's visit, the rows
/// that ask their run's question, and the visits each question answers.
struct RecallDayLandmarks {
    let visits: [RecallLandmarkVisit?]
    let asking: Set<Int>
    init(visits: [RecallLandmarkVisit?]) {
        self.visits = visits
        asking = RecallLandmarkRuns.asking(count: visits.count, key: { Self.pending(visits[$0]) }, visit: { visits[$0]?.id })
    }
    func visit(_ index: Int) -> RecallLandmarkVisit? { visits.indices.contains(index) ? visits[index] : nil }
    func asks(_ index: Int) -> Bool { asking.contains(index) }
    /// The visits the question of the run `index` is in answers, once each.
    func run(_ index: Int) -> [RecallLandmarkVisit] {
        var seen = Set<UUID>()
        return RecallLandmarkRuns.run(at: index, count: visits.count) { Self.pending(visits[$0]) }
            .compactMap { visits[$0] }.filter { seen.insert($0.id).inserted }
    }
    /// The landmark a row's guess is of, while the owner has not answered it.
    private static func pending(_ visit: RecallLandmarkVisit?) -> Int64? {
        guard let visit, !visit.isConfirmed else { return nil }
        return visit.landmarkKey
    }
}
