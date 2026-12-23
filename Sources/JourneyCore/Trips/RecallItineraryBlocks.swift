import Foundation
import JourneyCore

/// A day's itinerary read as blocks: a 장소 block (a place's heading and the photo groups that follow at
/// that place) and a 경로 block (a move's line and the photo groups taken while it was under way), each
/// drawn as one bounded unit. Only a presentation of `RecallItineraryGroups.Layout`: the same rows in the
/// same order, nothing stored. Rows in no group stay loose, as before.
public enum RecallItineraryBlocks {
    public enum Kind: Equatable { case place, move }
    /// Which part of its block a row's piece is: the block's container is drawn piece by piece, joined.
    public enum Piece: Equatable { case whole, top, middle, bottom }
    /// What a block reads of a row: its time and how many photos it shows.
    public struct Row: Equatable {
        public let start: Date
        public let end: Date
        public let photos: Int
        public init(start: Date, end: Date, photos: Int) { self.start = start; self.end = end; self.photos = photos }
    }
    public struct Block: Equatable {
        public let head: RecallItineraryGroups.Head
        public let rows: ClosedRange<Int>
        /// From the first photo of its first row to the last of its last.
        public let start: Date
        public let end: Date
        public let photos: Int
        public var kind: Kind {
            if case .move = head { return .move }
            return .place
        }
        public init(head: RecallItineraryGroups.Head, rows: ClosedRange<Int>, start: Date, end: Date, photos: Int) { self.head = head; self.rows = rows; self.start = start; self.end = end; self.photos = photos }
    }
    public struct Table: Equatable {
        /// In the day's order, by first row.
        public var blocks: [Block] = []
        /// The block (by index in `blocks`) each row sits in.
        public var ofRow: [Int: Int] = [:]
        public func block(of row: Int) -> Block? { ofRow[row].map { blocks[$0] } }
        public func opens(_ row: Int) -> Bool { block(of: row)?.rows.lowerBound == row }
        public func closes(_ row: Int) -> Bool { block(of: row)?.rows.upperBound == row }
        public func piece(_ row: Int) -> Piece? {
            guard block(of: row) != nil else { return nil }
            switch (opens(row), closes(row)) {
            case (true, true): return .whole
            case (true, false): return .top
            case (false, true): return .bottom
            case (false, false): return .middle
            }
        }
        /// Whether what stands in front of row `row` in the itinerary (the gap's line, the owner's memos)
        /// is inside its block: in front of any row but a block's first; in front of a move's first row
        /// too, as its line stands above all of that. A place's heading starts its block, so what stands
        /// in front of its first row is between blocks.
        public func holdsFront(of row: Int) -> Bool {
            guard let block = block(of: row) else { return false }
            return block.rows.lowerBound != row || block.kind == .move
        }
        public init() {}
        public init(blocks: [Block] = [], ofRow: [Int: Int] = [:]) { self.blocks = blocks; self.ofRow = ofRow }
    }

    /// The blocks of `groups` over `rows`, the day's rows in itinerary order.
    public static func table(groups: RecallItineraryGroups.Layout, rows: [Row]) -> Table {
        var table = Table()
        let ordered = groups.rows.filter { $0.value.upperBound < rows.count }.sorted { $0.value.lowerBound < $1.value.lowerBound }
        for (head, range) in ordered {
            let members = range.map { rows[$0] }
            let block = Block(head: head, rows: range, start: members.map(\.start).min() ?? rows[range.lowerBound].start,
                              end: members.map(\.end).max() ?? rows[range.upperBound].end, photos: members.reduce(0) { $0 + $1.photos })
            for row in range { table.ofRow[row] = table.blocks.count }
            table.blocks.append(block)
        }
        return table
    }

    /// Where photos let go anywhere on a block land: in front of the block's last photo, between the
    /// latest two of its photos that stay with room for them (`times`, `count`), so they take a time
    /// inside it; else after its last photo that stays, before the day's next one (nil at the day's end).
    /// Nil when every photo let go is the block's own already (a drag let go where it began changes
    /// nothing), or none of its photos stays. `blockPhotos` and `dayOrder` are in capture order.
    public static func landing(blockPhotos: [UUID], dayOrder: [UUID], moving: [UUID], times: [UUID: Date] = [:]) -> (before: UUID, after: UUID?)? {
        let movingSet = Set(moving)
        guard !movingSet.isSubset(of: Set(blockPhotos)) else { return nil }
        return lastGap(of: blockPhotos, dayOrder: dayOrder, skipping: movingSet, times: times, count: moving.count)
    }
    /// The gap in front of the last of `photos` (those `skipping` left out) with room for `count` photos a
    /// second apart (`EditSlot.leastStep`): between the latest two that leave it, else after the last one,
    /// before the day's next photo not skipped. What the block's 사진 추가 puts in and estimates a time
    /// for, as photos let go on the block do. A photo without a time leaves room.
    public static func lastGap(of photos: [UUID], dayOrder: [UUID], skipping: Set<UUID> = [], times: [UUID: Date] = [:],
                        count: Int = 1) -> (before: UUID, after: UUID?)? {
        let staying = photos.filter { !skipping.contains($0) }
        guard let last = staying.last else { return nil }
        func roomy(_ a: UUID, _ b: UUID) -> Bool {
            guard let start = times[a], let end = times[b] else { return true }
            return end.timeIntervalSince(start) >= Double(count + 1) * EditSlot.leastStep
        }
        for index in stride(from: staying.count - 1, to: 0, by: -1) where roomy(staying[index - 1], staying[index]) {
            return (staying[index - 1], staying[index])
        }
        guard let at = dayOrder.firstIndex(of: last) else { return (last, nil) }
        return (last, dayOrder[(at + 1)...].first { !skipping.contains($0) })
    }
    /// How late photos put in after a block's last photo (`last`, when no two of its photos leave room for
    /// them) may land: a short step after it, so they stand in the block and not midway to the day's next
    /// photo (`next`), hours later in the next move or place. Before the first move leaving after `last`
    /// (`departs`) when it leaves room, else only seconds after `last`. Nil at the day's end with no move
    /// after: the photos then go an edge step apart after `last` (`EditSlot.slotTimes`).
    public static func afterBound(last: Date, next: Date?, departs: Date?, count: Int) -> Date? {
        guard next != nil || departs != nil else { return nil }
        let room = Double(count + 1)
        var end = last.addingTimeInterval(room * EditSlot.edgeStep)
        if let departs {
            end = min(end, departs.timeIntervalSince(last) >= room * EditSlot.leastStep ? departs : last.addingTimeInterval(room * EditSlot.leastStep))
        }
        return next.map { min(end, $0) } ?? end
    }
    /// Where photos put in a block with none of its own photos staying (a move with no photo taken on the
    /// way) go: between the day's photos either side of its time `window`, those `skipping` left out.
    public static func spanGap(_ window: DateInterval, dayOrder: [UUID], times: [UUID: Date], skipping: Set<UUID> = []) -> (before: UUID?, after: UUID?) {
        let staying = dayOrder.filter { !skipping.contains($0) }
        let at = staying.firstIndex { (times[$0] ?? .distantFuture) >= window.end } ?? staying.count
        return (at > 0 ? staying[at - 1] : nil, at < staying.count ? staying[at] : nil)
    }
    /// The times of such a gap (`before`, `after`) kept inside the block's `window` when it leaves room
    /// for `count` photos a second apart, so they take a time during the move; else as they are.
    public static func within(_ window: DateInterval, before: Date?, after: Date?, count: Int) -> (start: Date?, end: Date?) {
        let start = [before, window.start].compactMap { $0 }.max()!, end = [after, window.end].compactMap { $0 }.min()!
        guard end.timeIntervalSince(start) >= Double(count + 1) * EditSlot.leastStep else { return (before, after) }
        return (start, end)
    }
    /// A 위치 at the very start of a 장소 block (to the second) names the block: its heading shows the
    /// stop's name, and renaming the block names that stop. Renaming a block named only by its photos puts
    /// such a stop there.
    public static func namesBlock(stopAt time: Date, blockStart: Date) -> Bool {
        abs(time.timeIntervalSince(blockStart)) < 1
    }
}
