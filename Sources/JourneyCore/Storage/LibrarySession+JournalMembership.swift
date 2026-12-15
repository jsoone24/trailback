import Foundation

/// One day record rewritten because photos left its trip: the revision it replaced and the one written.
public struct JournalPhotoRemoval: Equatable, Sendable {
    public let journalID: UUID
    public let replacedRevisionID: UUID
    public let revisionID: UUID
}

extension LibrarySession {
    /// Takes photos that left a trip out of that trip's saved day records, all in one transaction, so the
    /// itinerary's blocks and the book never show them. Writing, other photos and frozen sources stay.
    @discardableResult public func removePhotosFromTripJournals(tripID: UUID, photoIDs: Set<UUID>) throws -> [JournalPhotoRemoval] {
        guard !photoIDs.isEmpty else { return [] }
        return try journalTransaction { try removingPhotosFromJournals(photoIDs, tripID: tripID) }
    }

    /// The same inside the caller's transaction. Without a trip, every day record holding the photos follows.
    func removingPhotosFromJournals(_ photoIDs: Set<UUID>, tripID: UUID?) throws -> [JournalPhotoRemoval] {
        guard !photoIDs.isEmpty else { return [] }
        let state = try readJournals()
        var removals: [JournalPhotoRemoval] = []
        for day in state.days where tripID == nil || day.tripID == tripID {
            guard let previous = state.revision(for: day.id),
                  !photoIDs.isDisjoint(with: previous.photoIDs) || previous.cells?.contains(where: { !photoIDs.isDisjoint(with: $0.photoIDs) }) == true else { continue }
            let notebook = try previous.cells.map { try JournalNotebook(cells: $0).removingPhotos(photoIDs) }
            let written = try persistJournal(journalID: day.id, previous: previous.id, title: previous.title, narrative: previous.narrative,
                photoIDs: notebook?.photoIDs ?? previous.photoIDs.filter { !photoIDs.contains($0) },
                knowledgeIDs: notebook?.knowledgeIDs ?? previous.knowledgeIDs, visitIDs: notebook?.visitIDs ?? previous.visitIDs,
                routeIDs: notebook.map(\.routeIDs) ?? previous.routeIDs, sources: previous.sources, sourceSignature: previous.sourceSignature,
                aiReferences: previous.aiReferences, cells: notebook?.cells, origin: .sourceRefresh, restoredFrom: nil,
                chapterReferences: previous.chapterReferences)
            removals.append(.init(journalID: day.id, replacedRevisionID: previous.id, revisionID: written.id))
        }
        return removals
    }

    /// Undoes `removePhotosFromTripJournals`: each record still at the revision written then gets its
    /// earlier revision back as a new revision. A record edited since is left as it is.
    @discardableResult public func restoreTripJournals(_ removals: [JournalPhotoRemoval]) throws -> [JournalPhotoRemoval] {
        guard !removals.isEmpty else { return [] }
        return try journalTransaction {
            let state = try readJournals()
            var restored: [JournalPhotoRemoval] = []
            for removal in removals {
                guard let current = state.revision(for: removal.journalID), current.id == removal.revisionID,
                      let target = state.revisions.first(where: { $0.id == removal.replacedRevisionID && $0.journalID == removal.journalID }) else { continue }
                let written = try persistJournal(journalID: target.journalID, previous: current.id, title: target.title, narrative: target.narrative,
                    photoIDs: target.photoIDs, knowledgeIDs: target.knowledgeIDs, visitIDs: target.visitIDs, routeIDs: target.routeIDs,
                    sources: target.sources, sourceSignature: target.sourceSignature, aiReferences: target.aiReferences, cells: target.cells,
                    origin: .restore, restoredFrom: target.id, chapterReferences: target.chapterReferences)
                restored.append(.init(journalID: removal.journalID, replacedRevisionID: current.id, revisionID: written.id))
            }
            return restored
        }
    }
}
