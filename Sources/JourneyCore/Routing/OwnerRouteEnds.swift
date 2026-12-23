import Foundation

/// The two photos a route drawn by hand over a move runs between (`ArchiveStore.hopEndPhotos` on the Mac).
public enum OwnerRouteEnds {
    /// The ends of a move leaving at `start` and arriving at `end` among photos sorted by time: the last
    /// usable photo at or before `start` (the first after it, where none is), and the first usable one at
    /// or after `end` other than that. Read outward from the two times, so thousands of photos check only a few.
    public static func hopEnds(_ timed: [(id: UUID, time: Date)], start: Date, end: Date,
                                    usable: (UUID) -> Bool) -> (start: UUID?, end: UUID?) {
        let split = timed.firstIndex { $0.time > start } ?? timed.count
        guard let before = timed[..<split].reversed().lazy.first(where: { usable($0.id) }) ?? timed[split...].lazy.first(where: { usable($0.id) }) else {
            return (nil, nil)
        }
        let after = timed.lazy.first { $0.time >= end && $0.id != before.id && usable($0.id) }
        return (before.id, after?.id)
    }
}
