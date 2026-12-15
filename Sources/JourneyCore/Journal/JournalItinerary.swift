import Foundation

/// A trip day has one itinerary: the automatic one, made from photos, places, time zones and hops.
/// A saved day record adds the owner's blocks to it. A photo block the app made from the itinerary
/// (`isItineraryPhotos`) only carries photos; the itinerary decides where they show. A photo block the
/// owner made is a run of the day's photos in capture order (`JournalPhotoRuns`) and shows where its
/// first photo was taken. Every other block (a memo) goes in front of the photo that follows it in the record.
extension JournalCell {
    /// Made by the app from the day's itinerary and not written in since.
    public var followsItinerary: Bool { origin == .sourceDraft && text.isEmpty && chapterReviewID == nil && liveMemoSource == nil }
    /// The app's photo block: its photos show in the itinerary at their own time and place. Records saved
    /// before the itinerary kept its blocks' origin marked every block the owner touched as written by hand;
    /// a photo block with nothing written in it that still carries the itinerary's own name (its capture
    /// time or time range, "시각 미확인", "사진") is the itinerary's all the same, unless the owner cut it
    /// out of the day's photos as a block of their own (`ownerRun`).
    public var isItineraryPhotos: Bool {
        kind == .photoGroup && text.isEmpty && chapterReviewID == nil && liveMemoSource == nil && ownerRun != true &&
            (origin == .sourceDraft || Self.isItineraryTitle(title))
    }
    /// A name the itinerary gives its photo blocks: "09:05", "09:05–10:30", "시각 미확인" or "사진".
    static func isItineraryTitle(_ title: String) -> Bool {
        if title == "시각 미확인" || title == "사진" { return true }
        let parts = title.split(separator: "–", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy { part in
            let clock = part.split(separator: ":", omittingEmptySubsequences: false)
            guard clock.count == 2, (1...2).contains(clock[0].count), clock[1].count == 2,
                  let hour = Int(clock[0]), let minute = Int(clock[1]) else { return false }
            return clock.joined().allSatisfy(\.isASCII) && (0...24).contains(hour) && (0..<60).contains(minute)
        }
    }
    /// An app-made block with nothing of its own to show; the itinerary already shows its place or references.
    public var isHiddenInItinerary: Bool { followsItinerary && !isItineraryPhotos && photoIDs.isEmpty }
    /// A photo block with nothing of its own (no writing, references or source): shown without any of its
    /// photos it would be an empty block, which the itinerary never shows.
    public var isUnwrittenPhotoBlock: Bool {
        kind == .photoGroup && title.isEmpty && text.isEmpty && knowledgeIDs.isEmpty && visitIDs.isEmpty && routeIDs.isEmpty
            && chapterReviewID == nil && liveMemoSource == nil
    }
}

/// Where the owner's memos go in the automatic itinerary. Blocks of photos (the app's and the owner's)
/// show their photos where they were taken; a memo goes in front of the photo after it in the record.
public struct JournalItineraryLayout: Equatable, Sendable {
    public struct Slot: Equatable, Sendable {
        /// The owner's blocks without photos, in the record's order.
        public let cells: [JournalCell]
        /// Offset into `itineraryPhotoIDs` of the first photo after these blocks.
        public let photoOffset: Int
    }
    public let slots: [Slot]
    /// Every photo the record's blocks hold, in the record's order.
    public let itineraryPhotoIDs: [UUID]
    /// Photos held by the owner's blocks (`JournalPhotoRuns.isRun`); the app's groups leave them out.
    public let claimedPhotoIDs: Set<UUID>

    /// `shownPhotoIDs`: the photos the day shows, when known. A block of the owner's none of whose photos
    /// the day shows (all hidden, or all moved to another day) stands among the memos when it holds
    /// writing, so that writing still shows and it can still be taken apart; with nothing written it is
    /// left out, as is a photo block without photos or writing: no empty block is ever shown. `keeping`:
    /// blocks shown for writing just now, which stay while their words are deleted rather than vanish
    /// under the cursor.
    public init(cells: [JournalCell], shownPhotoIDs: Set<UUID>? = nil, keeping: Set<UUID> = []) {
        var slots: [Slot] = [], pending: [JournalCell] = [], photos: [UUID] = [], claimed = Set<UUID>()
        let unwritten = { (cell: JournalCell) in cell.isUnwrittenPhotoBlock && !keeping.contains(cell.id) }
        for cell in cells {
            if let shown = shownPhotoIDs, JournalPhotoRuns.isRun(cell), shown.isDisjoint(with: cell.photoIDs) {
                if !unwritten(cell) { pending.append(cell) }
                claimed.formUnion(cell.photoIDs)
            } else if !cell.photoIDs.isEmpty {
                if !pending.isEmpty { slots.append(.init(cells: pending, photoOffset: photos.count)); pending = [] }
                photos += cell.photoIDs
                if JournalPhotoRuns.isRun(cell) { claimed.formUnion(cell.photoIDs) }
            } else if !cell.isItineraryPhotos && !cell.isHiddenInItinerary && !unwritten(cell) {
                pending.append(cell)
            }
        }
        if !pending.isEmpty { slots.append(.init(cells: pending, photoOffset: photos.count)) }
        self.slots = slots; itineraryPhotoIDs = photos; claimedPhotoIDs = claimed
    }

    /// Where a memo stands among the memos shown together with it: its place and their number. Moving up
    /// or down and merging only ever step among these, never past a block of photos.
    public func run(of cellID: UUID) -> (index: Int, count: Int)? {
        for slot in slots { if let index = slot.cells.firstIndex(where: { $0.id == cellID }) { return (index, slot.cells.count) } }
        return nil
    }

    /// The memos to show before each itinerary row, and after the last one. `rowOf` gives the row
    /// showing a photo. A memo goes before the row of the first photo after it that is shown.
    public func placements(rowOf: [UUID: Int]) -> (before: [Int: [JournalCell]], end: [JournalCell]) {
        var before: [Int: [JournalCell]] = [:], end: [JournalCell] = []
        for slot in slots {
            if let row = itineraryPhotoIDs[slot.photoOffset...].lazy.compactMap({ rowOf[$0] }).first { before[row, default: []] += slot.cells }
            else { end += slot.cells }
        }
        return (before, end)
    }
}

extension JournalNotebook {
    /// The index where a memo placed in front of `photoID` goes: directly before that photo, whose app
    /// block is split there when needed, or before the owner's block that holds it. A photo the record
    /// does not hold stands for the next photo of the record by time; without one, or with no photo, the
    /// memo goes at the end.
    public mutating func itinerarySlot(before photoID: UUID?, times: [UUID: Date]) throws -> Int {
        guard let photoID else { return cells.count }
        var target = photoID
        if !cells.contains(where: { $0.photoIDs.contains(photoID) }) {
            guard let time = times[photoID] else { return cells.count }
            let later = cells.flatMap(\.photoIDs)
                .compactMap { id in times[id].map { (id, $0) } }.filter { $0.1 >= time }.min { $0.1 < $1.1 }
            guard let later else { return cells.count }
            target = later.0
        }
        if let index = cells.firstIndex(where: { JournalPhotoRuns.isRun($0) && $0.photoIDs.contains(target) }) { return index }
        guard let index = cells.firstIndex(where: { $0.isItineraryPhotos && $0.photoIDs.contains(target) }),
              let position = cells[index].photoIDs.firstIndex(of: target) else { return cells.count }
        guard position > 0 else { return index }
        var next = cells
        var head = next[index]
        let moved = Array(head.photoIDs[position...])
        head.photoIDs.removeSubrange(position...)
        let tail = JournalCell(kind: .photoGroup, title: head.title, photoIDs: moved,
            coverPhotoID: head.coverPhotoID.flatMap { moved.contains($0) ? $0 : nil } ?? moved.first, origin: .sourceDraft)
        if let cover = head.coverPhotoID, !head.photoIDs.contains(cover) { head.coverPhotoID = head.photoIDs.first }
        next[index] = head
        next.insert(tail, at: index + 1)
        self = try Self(cells: next)
        return index + 1
    }

    /// Adds the owner's block in front of `photoID` (at the end without one).
    public mutating func insertInItinerary(_ cell: JournalCell, before photoID: UUID?, times: [UUID: Date]) throws {
        var next = self
        try next.insert(cell, at: next.itinerarySlot(before: photoID, times: times))
        self = next
    }

    /// Moves one of the owner's memos in front of `photoID`. A block of photos stays where its photos
    /// were taken: it is never moved.
    public mutating func moveInItinerary(cellID: UUID, before photoID: UUID?, times: [UUID: Date]) throws {
        var next = self
        guard let cell = next.cells.first(where: { $0.id == cellID }), !cell.isItineraryPhotos else { throw JournalError.invalid(String(localized: "옮길 글을 찾을 수 없습니다.")) }
        guard cell.photoIDs.isEmpty else { throw JournalError.invalid(String(localized: "사진 묶음은 촬영 순서대로 놓입니다. 묶음 끝의 사진을 옆 묶음으로 옮기세요.")) }
        _ = try next.remove(cellID: cellID)
        try next.insert(cell, at: next.itinerarySlot(before: photoID, times: times))
        self = next
    }

    /// Moves one of the owner's blocks `offset` places among the blocks shown with it (see `run(of:)`).
    public mutating func moveInItinerary(cellID: UUID, by offset: Int) throws {
        let run = ownerRun(of: cellID)
        guard let position = run.firstIndex(of: cellID), run.indices.contains(position + offset), offset != 0 else {
            throw JournalError.invalid(String(localized: "더 옮길 수 없습니다. 사진 묶음 사이의 줄로 끌어 옮기세요."))
        }
        guard let target = cells.firstIndex(where: { $0.id == run[position + offset] }) else { throw JournalError.invalid(String(localized: "옮길 글이나 사진 묶음을 찾을 수 없습니다.")) }
        try move(cellID: cellID, to: target)
    }
    /// Merges one of the owner's blocks with the owner's block shown right after it. The itinerary's own
    /// photo groups are never merged in: their photos keep their time and place.
    public mutating func mergeInItinerary(cellID: UUID) throws {
        let run = ownerRun(of: cellID)
        guard let position = run.firstIndex(of: cellID), position + 1 < run.count,
              let nextCell = cells.first(where: { $0.id == run[position + 1] }) else {
            throw JournalError.invalid(String(localized: "바로 뒤에 합칠 사진 묶음이 없습니다."))
        }
        var next = self
        if let at = next.cells.firstIndex(where: { $0.id == cellID }), next.cells[at + 1].id != nextCell.id {
            try next.move(cellID: nextCell.id, to: at + 1)
        }
        try next.mergeWithNext(cellID: cellID)
        self = next
    }
    /// The ids of the owner's blocks shown together with `cellID`, in the record's order.
    private func ownerRun(of cellID: UUID) -> [UUID] {
        JournalItineraryLayout(cells: cells).slots.first { $0.cells.contains { $0.id == cellID } }?.cells.map(\.id) ?? []
    }

    /// The day back in capture order: the itinerary's photo blocks are rebuilt from `timeline`, the owner's
    /// photo blocks give their photos back (a block with writing in it stays as a memo), and every other
    /// block stays in front of the photo that followed it.
    public static func itineraryReset(_ current: [JournalCell], timeline: [JournalCell], photoIDs: [UUID]) throws -> JournalNotebook {
        let photos = Set(photoIDs)
        var groups = timeline.map { cell -> JournalCell in
            var kept = cell; kept.photoIDs = cell.photoIDs.filter(photos.contains)
            kept.coverPhotoID = kept.coverPhotoID.flatMap { kept.photoIDs.contains($0) ? $0 : nil } ?? kept.photoIDs.first
            kept.text = ""; kept.origin = .sourceDraft; kept.kind = .photoGroup; kept.chapterReviewID = nil
            return kept
        }.filter { !$0.photoIDs.isEmpty }
        let placed = Set(groups.flatMap(\.photoIDs))
        let leftover = photoIDs.filter { !placed.contains($0) }
        if !leftover.isEmpty { groups.append(.init(kind: .photoGroup, title: "사진", photoIDs: leftover, coverPhotoID: leftover.first, origin: .sourceDraft)) }
        var anchored: [UUID: [JournalCell]] = [:], unanchored: [JournalCell] = []
        for (index, cell) in current.enumerated() where !cell.isItineraryPhotos {
            var kept = cell
            if !kept.photoIDs.isEmpty {
                kept.photoIDs = []; kept.coverPhotoID = nil
                if kept.kind == .photoGroup {
                    guard !kept.text.isEmpty else { continue }
                    kept.kind = .note
                }
            } else if kept.kind == .photoGroup, kept.text.isEmpty, kept.origin == .human { continue }
            let anchor = cell.photoIDs.first ?? current[(index + 1)...].first { !$0.photoIDs.isEmpty }?.photoIDs.first
            if let anchor, photos.contains(anchor) { anchored[anchor, default: []].append(kept) } else { unanchored.append(kept) }
        }
        var result: [JournalCell] = []
        for group in groups {
            var part: [UUID] = [], first = true
            func flush() {
                guard !part.isEmpty else { return }
                let cover = group.coverPhotoID.flatMap { part.contains($0) ? $0 : nil } ?? part.first
                result.append(first ? { var cell = group; cell.photoIDs = part; cell.coverPhotoID = cover; return cell }()
                    : .init(kind: .photoGroup, title: group.title, photoIDs: part, coverPhotoID: cover, origin: .sourceDraft))
                part = []; first = false
            }
            for id in group.photoIDs {
                if let cells = anchored.removeValue(forKey: id) { flush(); result += cells }
                part.append(id)
            }
            flush()
        }
        result += unanchored
        return try JournalNotebook(cells: result)
    }

    /// The record without `photoIDs`: they leave every block. An app block left empty goes; a photo block
    /// of the owner's left empty stays as a memo when it holds writing, and goes when it holds nothing.
    public func removingPhotos(_ photoIDs: Set<UUID>) throws -> JournalNotebook {
        try JournalNotebook(cells: cells.compactMap { cell in
            guard !cell.photoIDs.isEmpty, !photoIDs.isDisjoint(with: cell.photoIDs) else { return cell }
            var kept = cell
            kept.photoIDs.removeAll { photoIDs.contains($0) }
            if let cover = kept.coverPhotoID, !kept.photoIDs.contains(cover) { kept.coverPhotoID = kept.photoIDs.first }
            guard kept.photoIDs.isEmpty else { return kept }
            if kept.isItineraryPhotos { return nil }
            // An owner's photo block left empty: its writing stays as a memo, never as an empty photo block.
            return kept.kind == .photoGroup ? JournalNotebook.emptied(kept) : kept
        })
    }
}
