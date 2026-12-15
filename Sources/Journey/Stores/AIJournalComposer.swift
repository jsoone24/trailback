import Foundation
import Observation
import JourneyCore

struct AIChapterPhotoHandoff {
    let journalID: UUID
    let revisionID: UUID
    let composer: AIJournalComposer
    let priorPhotoID: UUID?
    let priorAITripID: UUID?
}

@MainActor @Observable final class AIJournalComposer {
    var question = "기억을 떠올릴 질문과 근거를 바탕으로 한 짧은 초안을 제안해 주세요."
    var photoIDs: Set<UUID>
    var knowledgeIDs: Set<UUID>
    var visitIDs: Set<UUID>
    var routeIDs: Set<UUID>
    var photoReviewIDs = Set<UUID>()
    var includeNarrative = true
    var allowSavedSources = false
    init(_ revision: JournalRevision) {
        photoIDs = Set(revision.photoIDs); knowledgeIDs = Set(revision.knowledgeIDs)
        visitIDs = Set(revision.visitIDs); routeIDs = Set(revision.routeIDs ?? [])
    }
    var scopeToken: String {
        [question, String(includeNarrative), String(allowSavedSources),
         photoIDs.map { "p\($0)" }.sorted().joined(), knowledgeIDs.map { "k\($0)" }.sorted().joined(),
         visitIDs.map { "v\($0)" }.sorted().joined(), routeIDs.map { "r\($0)" }.sorted().joined(), photoReviewIDs.map { "s\($0)" }.sorted().joined()].joined(separator: "|")
    }
    subscript(photoIncluded id: UUID) -> Bool {
        get { photoIDs.contains(id) }
        set { if newValue { photoIDs.insert(id) } else { photoIDs.remove(id) } }
    }
    subscript(researchIncluded id: UUID) -> Bool {
        get { knowledgeIDs.contains(id) }
        set { if newValue { knowledgeIDs.insert(id) } else { knowledgeIDs.remove(id) } }
    }
    subscript(visitIncluded id: UUID) -> Bool {
        get { visitIDs.contains(id) }
        set { if newValue { visitIDs.insert(id) } else { visitIDs.remove(id) } }
    }
    subscript(routeIncluded id: UUID) -> Bool {
        get { routeIDs.contains(id) }
        set { if newValue { routeIDs.insert(id) } else { routeIDs.remove(id) } }
    }
    subscript(sceneNoteIncluded id: UUID) -> Bool {
        get { photoReviewIDs.contains(id) }
        set { if newValue { photoReviewIDs.insert(id) } else { photoReviewIDs.remove(id) } }
    }
}
