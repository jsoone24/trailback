import Foundation

/// Local-only preview; it never puts photo names or archive IDs in a model request.
public struct AIChapterMaterialLink: Sendable, Equatable {
    public let photoIDs: [UUID]
    public let isCurrent: Bool
}

extension LibrarySession {
    public func previewAIChapterMaterialLinks(journalID: UUID, expectedRevisionID: UUID) throws -> [UUID: AIChapterMaterialLink] {
        try database.execute("BEGIN DEFERRED")
        do {
            let journals = try readJournals()
            guard let day = journals.days.first(where: { $0.id == journalID }),
                  let revision = journals.revision(for: journalID), revision.id == expectedRevisionID else { throw JournalError.changed }
            let links = try latestKnowledgeEvidenceLinks(for: Set(revision.knowledgeIDs))
            var summaries: [UUID: AIChapterMaterialLink] = [:]
            if links.contains(where: { !$0.value.photoIDs.isEmpty }) {
                let currentTrip = try? journalSources(tripID: day.tripID, day: day.day, zoneID: day.timeZoneID,
                                                      travelScope: day.travelScope).tripRevisionID
                for (itemID, link) in links where !link.photoIDs.isEmpty {
                    let associated = Set(link.photoIDs)
                    summaries[itemID] = .init(photoIDs: revision.photoIDs.filter(associated.contains),
                        isCurrent: Self.matchesChapterTrip(link, current: currentTrip, saved: revision.sources.tripRevisionID))
                }
            }
            try database.execute("COMMIT")
            return summaries
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func latestKnowledgeEvidenceLinks(for itemIDs: Set<UUID>) throws -> [UUID: KnowledgeEvidenceLink] {
        guard !itemIDs.isEmpty else { return [:] }
        var latest: [UUID: KnowledgeEvidenceLink] = [:]
        for link in try database.entities("knowledgeEvidenceLink", as: KnowledgeEvidenceLink.self) where itemIDs.contains(link.itemID) {
            latest[link.itemID] = link
        }
        return latest
    }

    static func matchesChapterTrip(_ link: KnowledgeEvidenceLink, current: UUID?, saved: UUID) -> Bool {
        link.tripRevisionID == current && link.tripRevisionID == saved
    }

    /// Earlier requests did not record the link revision. Preserve their bytes
    /// and existing notebook references, but do not make a new edit from them
    /// if any selected document has acquired photo-specific evidence.
    func assertCurrentAIChapterInput(_ input: AIJournalInput) throws {
        try assertCurrentAIJournalInput(input)
        if input.context.version != AIJournalContext.photoAssociationVersion {
            let selected = Set(input.context.research.map(\.id))
            if !selected.isEmpty,
               try database.entities("knowledgeEvidenceLink", as: KnowledgeEvidenceLink.self)
                    .contains(where: { selected.contains($0.itemID) && !$0.photoIDs.isEmpty }) {
                throw AIJournalError.staleInput
            }
        }
    }
}
