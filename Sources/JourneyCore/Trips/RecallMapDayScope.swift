import Foundation

/// Sorted disjoint civil-day intervals; filtering never changes event timestamps.
public struct RecallMapDayScope: Sendable {
  private let intervals: [DateInterval]
  public init(days: [TripRecallDay], included: Set<String>?) {
    let sorted = days.filter { included?.contains($0.id) ?? true }.map(\.interval).sorted {
      $0.start < $1.start
    }
    var merged: [DateInterval] = []
    for next in sorted {
      if let last = merged.last, next.start <= last.end {
        merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, next.end))
      } else { merged.append(next) }
    }
    intervals = merged
  }
  public func contains(_ date: Date) -> Bool {
    let index = firstEnding(after: date)
    return index < intervals.count && intervals[index].start <= date
  }
  public func overlaps(start: Date, end: Date) -> Bool {
    guard start <= end else { return false }
    if start == end { return contains(start) }
    let index = firstEnding(after: start)
    return index < intervals.count && intervals[index].start < end
  }
  /// Every instant in the path must be covered before displaying an unsplit polyline.
  public func covers(start: Date, end: Date) -> Bool {
    guard start < end else { return start == end && contains(start) }
    let index = firstEnding(after: start)
    return index < intervals.count && intervals[index].start <= start && end <= intervals[index].end
  }
  private func firstEnding(after date: Date) -> Int {
    var low = 0
    var high = intervals.count
    while low < high {
      let middle = (low + high) / 2
      if intervals[middle].end <= date { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
