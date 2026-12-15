import Foundation

/// The period a trip editor that picks whole dates saves.
public enum TripPeriodDays {
    /// The whole days from `start`'s date to `end`'s date, from the start of the first to the last second
    /// of the last. The first date is read in `startZone`, where the trip's first day was spent, and the
    /// last in `endZone`, where its last day was: a trip that ends in a zone behind the one it set out
    /// from keeps its last evening. A date the owner did not change keeps the trip's saved instant, so
    /// saving only a new name leaves the period (and the route worked out for it) as it was.
    public static func period(start: Date, end: Date, startZone: TimeZone, endZone: TimeZone,
                              saved: (start: Date, end: Date)) -> (start: Date, end: Date) {
        var first = Calendar(identifier: .gregorian); first.timeZone = startZone
        var last = Calendar(identifier: .gregorian); last.timeZone = endZone
        let from = first.isDate(start, inSameDayAs: saved.start) ? saved.start : first.startOfDay(for: start)
        let lastDay = last.startOfDay(for: end)
        let to = last.isDate(end, inSameDayAs: saved.end) ? saved.end
            : (last.date(byAdding: .day, value: 1, to: lastDay)?.addingTimeInterval(-1) ?? end)
        return (from, max(from, to))
    }
}
