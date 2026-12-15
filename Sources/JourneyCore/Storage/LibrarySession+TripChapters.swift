import Foundation

extension LibrarySession {
    /// The chapters of one trip, sorted by first day.
    public func tripChapters(tripID: UUID) throws -> [TripChapter] {
        try database.entities("tripChapter", as: TripChapter.self).filter { $0.tripID == tripID }.sorted { $0.firstDay < $1.firstDay }
    }

    /// Replaces the trip's chapters with `chapters` in one transaction, so any edit (and its undo)
    /// is a whole set. Chapters of other trips are left alone.
    public func replaceTripChapters(tripID: UUID, with chapters: [TripChapter]) throws {
        guard chapters.allSatisfy({ $0.tripID == tripID }) else { throw LibraryError.invalidLibrary(String(localized: "다른 여행의 구간은 저장할 수 없습니다.")) }
        let sorted = chapters.sorted { $0.firstDay < $1.firstDay }
        guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.lastDay < $1.firstDay }) else {
            throw LibraryError.invalidLibrary(String(localized: "구간이 서로 겹칩니다."))
        }
        let existing = try tripChapters(tripID: tripID)
        try database.execute("BEGIN IMMEDIATE")
        do {
            for chapter in existing { try database.execute("DELETE FROM entities WHERE kind='tripChapter' AND id=?", [.text(chapter.id.uuidString)]) }
            for chapter in sorted { try database.insert(chapter, id: chapter.id, kind: "tripChapter") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}
