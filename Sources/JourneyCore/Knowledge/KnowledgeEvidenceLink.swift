import Foundation

public struct KnowledgeVisitReference: Codable, Equatable, Sendable {
    public let analysisID: UUID
    public let visitID: UUID
    public let reviewID: UUID
}

/// A manually asserted relationship to existing evidence, never a new visit or geotag.
public struct KnowledgeEvidenceLink: Identifiable, Codable, Sendable {
    public let id: UUID
    public let itemID: UUID
    public let tripRevisionID: UUID
    public let photoIDs: [UUID]
    public let visit: KnowledgeVisitReference?
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}

public struct KnowledgeVisitOption: Identifiable, Sendable {
    public var id: UUID { reference.visitID }
    public let reference: KnowledgeVisitReference
    public let title: String
    public let start: Date
    public let end: Date
    public let method: String
}

public struct KnowledgeEvidenceWorkspace: Sendable {
    public let itemID: UUID
    public let tripRevision: TripRevision?
    public let photos: [PhotoRecord]
    public let visits: [KnowledgeVisitOption]
    public let link: KnowledgeEvidenceLink?
    public let history: [KnowledgeEvidenceLink]
    public let isCurrent: Bool
}
