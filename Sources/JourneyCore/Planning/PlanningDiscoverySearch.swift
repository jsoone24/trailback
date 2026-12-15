import Foundation

enum PlanningDiscoverySearch {
    static let maximumResearch = 10_000
    static func candidates(_ entries: [KnowledgeEntry], excluding: Set<UUID>, query: String) throws -> [PlanningDiscoveryCandidate] {
        try entries.prefix(maximumResearch).compactMap { entry in
            try Task.checkCancellation()
            guard !excluding.contains(entry.id) else { return nil }
            let fields = [entry.revision.title, entry.revision.place, entry.revision.notes, entry.capture.originalText]
            let weights = [8, 4, 2, 1]
            let score = zip(fields, weights).reduce(0) { $0 + ($1.0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil ? $1.1 : 0) }
            guard score > 0 else { return nil }
            let text = [entry.capture.originalText, entry.revision.notes].filter { !$0.isEmpty }.joined(separator: "\n")
            // Preserve a bounded quote surrounding a body match instead of hiding the matched evidence.
            let start = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .map { text.index($0.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex } ?? text.startIndex
            let excerpt = String(text[start...].prefix(400))
            return PlanningDiscoveryCandidate(id: entry.id, revisionID: entry.revision.id, title: entry.revision.title,
                place: entry.revision.place, coordinate: entry.revision.coordinate, sourceURL: entry.capture.sourceURL,
                classification: entry.revision.classification, excerpt: excerpt, excerptTruncated: excerpt != text, score: score)
        }.sorted { $0.score == $1.score ? $0.id.uuidString < $1.id.uuidString : $0.score > $1.score }
    }
}
