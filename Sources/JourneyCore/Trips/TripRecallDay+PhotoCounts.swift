import Foundation

extension TripRecallDay {
    /// How many of `times` fall on each day, keyed by day id. Days are in order and do not overlap, so
    /// each time finds its day by binary search: a trip of thousands of photos is counted in one pass.
    /// Every day has an entry, zero for a day without photos; a time outside every day is not counted.
    public static func photoCounts<S: Sequence>(times: S, days: [TripRecallDay]) -> [String: Int] where S.Element == Date {
        var counts = Dictionary(days.map { ($0.id, 0) }, uniquingKeysWith: { first, _ in first })
        for time in times {
            if let index = index(containing: time, in: days) { counts[days[index].id, default: 0] += 1 }
        }
        return counts
    }

    /// The index of the day `time` falls on, by binary search over days in order that do not overlap;
    /// nil for a time outside every day.
    public static func index(containing time: Date, in days: [TripRecallDay]) -> Int? {
        guard !days.isEmpty else { return nil }
        var low = 0, high = days.count - 1
        // The last day that starts at or before `time`.
        while low < high {
            let middle = (low + high + 1) / 2
            if days[middle].interval.start <= time { low = middle } else { high = middle - 1 }
        }
        return days[low].contains(time) ? low : nil
    }
}
