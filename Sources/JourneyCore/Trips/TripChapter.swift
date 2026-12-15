import Foundation

/// A named run of days inside one trip ("구간"): the days spent in one city of a longer trip, or the
/// days of one leg of it. Days are the trip's day numbers (1 is the first day). Chapters of a
/// trip never overlap and need not cover every day.
public struct TripChapter: Codable, Equatable, Identifiable, Sendable {
    public enum Origin: String, Codable, Sendable {
        /// Made, renamed, recoloured or accepted by the owner.
        case owner
        /// Proposed by the app; stays a proposal until the owner accepts or edits it.
        case suggested
    }
    public let id: UUID
    public let tripID: UUID
    public var title: String
    public var firstDay: Int
    public var lastDay: Int
    public var colorIndex: Int
    public var origin: Origin
    public var updatedAt: Date

    public init(id: UUID = UUID(), tripID: UUID, title: String, firstDay: Int, lastDay: Int,
                colorIndex: Int, origin: Origin, updatedAt: Date = Date()) {
        self.id = id; self.tripID = tripID; self.title = title
        self.firstDay = min(firstDay, lastDay); self.lastDay = max(firstDay, lastDay)
        self.colorIndex = colorIndex; self.origin = origin; self.updatedAt = updatedAt
    }

    /// How many colour indices chapters cycle through. The index is kept with the chapter, but neither
    /// the screen nor the book draws a chapter's colour: every line and mark takes its day's colour
    /// (`DayPalette`), so a chapter can never disagree with the days on the map.
    public static let paletteCount = 8
    public var days: ClosedRange<Int> { firstDay...lastDay }
    /// The name to show: the title, or for an unnamed chapter its days ("3–7일차"), which stay right
    /// when the chapter is split, joined or trimmed.
    public var displayTitle: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "\(String(describing: firstDay))–\(String(describing: lastDay))일차") : name
    }
    public func contains(day: Int) -> Bool { days.contains(day) }
}

/// Edits of a trip's chapters. Each takes the whole set and returns the whole new set, sorted and
/// without overlaps, so a change is saved (and undone) by replacing the set.
public enum TripChapterEdits {
    /// Sorted by first day, clamped to the trip's days and without overlaps. Owner chapters keep
    /// their days; a proposal keeps the longest part of its days that no earlier chapter holds.
    public static func normalized(_ chapters: [TripChapter], dayCount: Int) -> [TripChapter] {
        guard dayCount > 0 else { return [] }
        var taken = Set<Int>(), kept: [TripChapter] = []
        let ordered = chapters.sorted { ($0.origin == .owner ? 0 : 1, $0.firstDay, $0.lastDay, $0.id.uuidString) < ($1.origin == .owner ? 0 : 1, $1.firstDay, $1.lastDay, $1.id.uuidString) }
        for chapter in ordered {
            let first = max(1, chapter.firstDay), last = min(dayCount, chapter.lastDay)
            guard first <= last else { continue }
            // The longest run of free days inside the chapter's range; the earliest on a tie.
            var best: ClosedRange<Int>?, start: Int?
            for day in first...(last + 1) {
                let free = day <= last && !taken.contains(day)
                if free, start == nil { start = day }
                if !free, let open = start {
                    if (day - open) > (best.map { $0.count } ?? 0) { best = open...(day - 1) }
                    start = nil
                }
            }
            guard let range = best else { continue }
            var trimmed = chapter
            trimmed.firstDay = range.lowerBound; trimmed.lastDay = range.upperBound
            taken.formUnion(range); kept.append(trimmed)
        }
        return kept.sorted { $0.firstDay < $1.firstDay }
    }

    /// The chapter holding `day`, if any.
    public static func chapter(at day: Int, in chapters: [TripChapter]) -> TripChapter? {
        chapters.first { $0.contains(day: day) }
    }

    /// Starts a new chapter at `day`. Inside a chapter, that chapter ends the day before and the new
    /// one takes the rest of its days; on a free day, the new one runs until the next chapter or the
    /// trip's last day. Nothing changes on a chapter's first day. Returns the new set and new chapter.
    public static func startChapter(at day: Int, in chapters: [TripChapter], dayCount: Int, tripID: UUID,
                                    title: String, now: Date = Date()) -> (chapters: [TripChapter], started: TripChapter?) {
        var result = normalized(chapters, dayCount: dayCount)
        guard (1...max(1, dayCount)).contains(day), dayCount > 0 else { return (result, nil) }
        let last: Int
        if let index = result.firstIndex(where: { $0.contains(day: day) }) {
            guard result[index].firstDay < day else { return (result, nil) }
            last = result[index].lastDay
            result[index].lastDay = day - 1; result[index].updatedAt = now
        } else {
            last = (result.first { $0.firstDay > day }?.firstDay).map { $0 - 1 } ?? dayCount
        }
        let started = TripChapter(tripID: tripID, title: title, firstDay: day, lastDay: last,
                                  colorIndex: nextColor(after: result, before: day), origin: .owner, updatedAt: now)
        result.append(started)
        return (normalized(result, dayCount: dayCount), started)
    }

    /// Joins the chapter holding `day` to the chapter before it, with the days between them. The
    /// earlier chapter's name and colour stay.
    public static func mergeWithPrevious(day: Int, in chapters: [TripChapter], dayCount: Int, now: Date = Date()) -> [TripChapter] {
        var result = normalized(chapters, dayCount: dayCount)
        guard let index = result.firstIndex(where: { $0.contains(day: day) }), index > 0 else { return result }
        result[index - 1].lastDay = result[index].lastDay
        result[index - 1].origin = .owner; result[index - 1].updatedAt = now
        result.remove(at: index)
        return result
    }

    public static func canMergeWithPrevious(day: Int, in chapters: [TripChapter]) -> Bool {
        guard let chapter = chapter(at: day, in: chapters) else { return false }
        return chapters.contains { $0.lastDay < chapter.firstDay }
    }

    public static func remove(day: Int, from chapters: [TripChapter], dayCount: Int) -> [TripChapter] {
        normalized(chapters, dayCount: dayCount).filter { !$0.contains(day: day) }
    }

    /// Renames a chapter; an empty name keeps the old one. Editing a proposal accepts it.
    public static func rename(_ id: UUID, to title: String, in chapters: [TripChapter], now: Date = Date()) -> [TripChapter] {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return chapters }
        return chapters.map { chapter in
            guard chapter.id == id, chapter.title != name || chapter.origin != .owner else { return chapter }
            var edited = chapter; edited.title = String(name.prefix(60)); edited.origin = .owner; edited.updatedAt = now
            return edited
        }
    }

    public static func recolor(_ id: UUID, to colorIndex: Int, in chapters: [TripChapter], now: Date = Date()) -> [TripChapter] {
        chapters.map { chapter in
            guard chapter.id == id else { return chapter }
            var edited = chapter
            edited.colorIndex = ((colorIndex % TripChapter.paletteCount) + TripChapter.paletteCount) % TripChapter.paletteCount
            edited.origin = .owner; edited.updatedAt = now
            return edited
        }
    }

    /// Accepts every proposal as the owner's own.
    public static func acceptSuggestions(_ chapters: [TripChapter], now: Date = Date()) -> [TripChapter] {
        chapters.map { chapter in
            guard chapter.origin == .suggested else { return chapter }
            var accepted = chapter; accepted.origin = .owner; accepted.updatedAt = now
            return accepted
        }
    }

    /// Replaces the earlier proposals with new ones. The owner's chapters stay as they are; a
    /// proposal only takes days no owner chapter holds.
    public static func applySuggestions(_ suggestions: [TripChapter], to chapters: [TripChapter], dayCount: Int) -> [TripChapter] {
        normalized(chapters.filter { $0.origin == .owner } + suggestions.map { var s = $0; s.origin = .suggested; return s }, dayCount: dayCount)
    }

    /// A colour that differs from both neighbours of a chapter starting at `day`.
    static func nextColor(after chapters: [TripChapter], before day: Int) -> Int {
        let neighbours = Set([chapters.last { $0.firstDay < day }?.colorIndex, chapters.first { $0.firstDay > day }?.colorIndex].compactMap { $0 })
        let start = ((chapters.last { $0.firstDay < day }?.colorIndex ?? -1) + 1) % TripChapter.paletteCount
        return (0..<TripChapter.paletteCount).map { (start + $0) % TripChapter.paletteCount }.first { !neighbours.contains($0) } ?? start
    }
}
