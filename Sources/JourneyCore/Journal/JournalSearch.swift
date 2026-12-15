import Foundation

public struct JournalSearchResult: Identifiable, Sendable {
    public var id: UUID { day.id }
    public let day: JournalDay
    public let revision: JournalRevision
}

extension JournalSnapshot {
    /// Literal folded text search of current revisions and their selected frozen references.
    /// No model, semantic embedding, photo-content analysis or superseded narrative is searched.
    public func matching(_ query: String, tripID: UUID? = nil) -> [JournalSearchResult] {
        let needle = Self.searchKey(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let latest = Dictionary(grouping: revisions, by: \.journalID).compactMapValues(\.last)
        return days.compactMap { day in
            guard tripID == nil || day.tripID == tripID, let revision = latest[day.id] else { return nil }
            let knowledge = revision.sources.knowledge.filter { revision.knowledgeIDs.contains($0.id) }
            let visits = revision.sources.visits.filter { revision.visitIDs.contains($0.id) }
            let routes = (revision.sources.routes ?? []).filter { (revision.routeIDs ?? []).contains($0.id) }
            let story = revision.cells.map { $0.flatMap { [$0.title,$0.text] } } ?? [revision.narrative]
            let text = [day.displayDate, revision.title, revision.sources.tripTitle] + story + knowledge.flatMap { [$0.title, $0.place] } + visits.map(\.title) + routes.map(\.title)
            guard needle.isEmpty || text.contains(where: { Self.searchKey($0).contains(needle) }) else { return nil }
            return JournalSearchResult(day: day, revision: revision)
        }.sorted { $0.day.chronologicalStart == $1.day.chronologicalStart ? $0.id.uuidString < $1.id.uuidString : $0.day.chronologicalStart > $1.day.chronologicalStart }
    }
    private static func searchKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "ko_KR"))
    }
}
