import Foundation

public enum ItineraryItemKind: String, CaseIterable, Codable, Sendable { case place, transport, reservation, note }

/// A user's intention. No observed visit or operational reservation is implied.
public struct ItineraryItemDraft: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var day: String
    public var kind: ItineraryItemKind
    public var title: String
    public var place: String
    public var coordinate: GeoCoordinate?
    public var start: Date?
    public var end: Date?
    public var isOptional: Bool
    public var notes: String
    public var knowledgeIDs: [UUID]
    public init(id: UUID = UUID(), day: String, kind: ItineraryItemKind, title: String, place: String = "", coordinate: GeoCoordinate? = nil,
                start: Date? = nil, end: Date? = nil, isOptional: Bool = false, notes: String = "", knowledgeIDs: [UUID] = []) {
        self.id = id; self.day = day; self.kind = kind; self.title = title; self.place = place; self.coordinate = coordinate
        self.start = start; self.end = end; self.isOptional = isOptional; self.notes = notes; self.knowledgeIDs = knowledgeIDs
    }
}

public struct ItineraryKnowledgeSource: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { itemID }
    public let itemID: UUID
    public let revisionID: UUID
    public let title: String
    public let classification: KnowledgeClassification
    public let place: String
    public let sourceURL: String?
}

public struct ItineraryItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { draft.id }
    public let draft: ItineraryItemDraft
    public let knowledgeSources: [ItineraryKnowledgeSource]
}
