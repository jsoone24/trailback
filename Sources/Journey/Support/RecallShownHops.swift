import Foundation
import JourneyCore

/// A day's hop lines where the itinerary shows them: in front of a row, by its index, or after the day's
/// last row. Each stands where `RecallHopPlacement` put it, except a move's line, which stands in front
/// of the photos taken during it (`RecallItineraryGroups.Layout.moved`). `from` and `to` are the photo
/// groups each joins, for its places; `to` stays the group it reaches wherever its line stands. In front of
/// a group's first row its head's line comes last of the lines that stand outside it. The other hops of
/// flights that meet have no line: the leading one's stands for them (`RecallItineraryGroups.Layout.folded`).
struct RecallShownHops<Hop> {
    struct Placed: Identifiable {
        let hop: Hop
        /// The line's row key in the day's itinerary.
        let id: String
        let from: Int?
        let to: Int?
    }
    var before: [Int: [Placed]] = [:]
    var after: [Placed] = []
    /// Every line by its key.
    var byKey: [String: Placed] = [:]
    /// The other hops each run's line stands for (earlier or later than its own), by the line's key, in time order.
    var legs: [String: [Placed]] = [:]

    init(_ hops: RecallHopPlacement.Result<Hop>, layout: RecallItineraryGroups.Layout, key: (Hop) -> String, start: (Hop) -> Date) {
        func put(_ hop: Hop, from: Int?, to: Int?) {
            let line = Placed(hop: hop, id: key(hop), from: from, to: to)
            if let head = layout.folded[line.id] { legs[head, default: []].append(line); return }
            byKey[line.id] = line
            if let at = layout.moved[line.id] ?? to { before[at, default: []].append(line) } else { after.append(line) }
        }
        for (index, run) in hops.before { for placed in run.placed { put(placed.hop, from: placed.from, to: index) } }
        if let run = hops.after { for placed in run.placed { put(placed.hop, from: placed.from, to: nil) } }
        // Outside any group, then the group's head; each in time order.
        func rank(_ line: Placed, at index: Int) -> Int {
            layout.rows[.move(hop: line.id)]?.lowerBound == index ? 1 : 0
        }
        for index in before.keys {
            before[index]?.sort { (rank($0, at: index), start($0.hop), $0.id) < (rank($1, at: index), start($1.hop), $1.id) }
        }
        after.sort { (start($0.hop), $0.id) < (start($1.hop), $1.id) }
        for head in legs.keys { legs[head]?.sort { (start($0.hop), $0.id) < (start($1.hop), $1.id) } }
    }

    /// Every line top to bottom, with the row it stands in front of (nil after the day's last row).
    var ordered: [(line: Placed, at: Int?)] {
        before.keys.sorted().flatMap { index in (before[index] ?? []).map { (line: $0, at: Optional(index)) } } + after.map { (line: $0, at: nil) }
    }
    /// The lines in front of each row, by key, as `RecallRowSlot.holding` finds them.
    var keysBefore: [Int: [String]] { before.mapValues { $0.map(\.id) } }
    /// The key of the line a hop is shown on: its own, or its run's for a folded leg.
    func shownKey(_ key: String) -> String { byKey[key] == nil ? legs.first { $0.value.contains { $0.id == key } }?.key ?? key : key }
}
