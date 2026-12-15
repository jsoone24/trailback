import Foundation

extension LibrarySession {
    /// Persists editorial order only. Uses the existing frozen journal source scope and revision guard.
    @discardableResult public func saveJournalNotebook(journalID: UUID, expectedRevisionID: UUID, title: String,
        notebook: JournalNotebook) throws -> JournalRevision {
        try journalTransaction {
            let state=try readJournals()
            guard let previous=state.revision(for:journalID),state.days.contains(where:{$0.id==journalID}) else {
                throw JournalError.invalid(String(localized: "하루 기록을 찾을 수 없습니다."))
            }
            guard previous.id==expectedRevisionID else {throw JournalError.changed}
            try notebook.validate(in:previous.sources)
            return try persistJournal(journalID:journalID,previous:previous.id,title:title,narrative:previous.narrative,
                photoIDs:notebook.photoIDs,knowledgeIDs:notebook.knowledgeIDs,visitIDs:notebook.visitIDs,routeIDs:notebook.routeIDs,
                sources:previous.sources,sourceSignature:previous.sourceSignature,aiReferences:previous.aiReferences,cells:notebook.cells,
                origin:.humanEdit,restoredFrom:nil,chapterReferences:previous.chapterReferences)
        }
    }
}
