import Foundation

/// User organization is a self-report, never sensor evidence of a visit.
public enum KnowledgeClassification: String, Codable, CaseIterable, Sendable {
    case researched, planned, visited, experienced
}

/// Immutable original capture; edits live in a separate append-only revision stream.
public struct KnowledgeCapture: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let originalTitle: String
    public let originalText: String
    public let sourceURL: String?
    public let capturedAt: Date
}

public struct KnowledgeRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let itemID: UUID
    public let title: String
    public let notes: String
    public let classification: KnowledgeClassification
    public let tripID: UUID?
    /// A civil day in the associated trip's display timezone.
    public let day: String?
    public let place: String
    public let coordinate: GeoCoordinate?
    public let archived: Bool
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}

public struct KnowledgeEntry: Identifiable, Sendable {
    public var id: UUID { capture.id }
    public let capture: KnowledgeCapture
    public let revision: KnowledgeRevision
}

public struct KnowledgeSnapshot: Sendable {
    public let captures: [KnowledgeCapture]
    public let revisions: [KnowledgeRevision]

    public func items(tripID: UUID? = nil, day: String? = nil, place: String = "", search: String = "",
        classification: KnowledgeClassification? = nil, includeArchived: Bool = false) -> [KnowledgeEntry] {
        var latest: [UUID: KnowledgeRevision] = [:]
        for revision in revisions { latest[revision.itemID] = revision }
        return captures.reversed().compactMap { capture in
            guard let revision = latest[capture.id], includeArchived || !revision.archived,
                  tripID == nil || revision.tripID == tripID, day == nil || revision.day == day,
                  classification == nil || revision.classification == classification,
                  place.isEmpty || revision.place.localizedStandardContains(place) else { return nil }
            let text = [revision.title, revision.notes, revision.place, capture.originalTitle, capture.originalText, capture.sourceURL ?? ""].joined(separator: "\n")
            guard search.isEmpty || text.localizedStandardContains(search) else { return nil }
            return KnowledgeEntry(capture: capture, revision: revision)
        }
    }
}

public enum KnowledgeError: LocalizedError {
    case invalid(String)
    case changed
    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): detail
        case .changed: String(localized: "이 자료는 다른 편집에서 바뀌었습니다. 최신 기록을 연 뒤 다시 저장하세요.")
        }
    }
}
