import Foundation
import JourneyCore

struct AIJournalConsentDraft: Identifiable {
    let id = UUID()
    let input: AIJournalInput
    let prepared: AIPreparedJournalRequest
    let report: OllamaCapabilityReport
    let forceNew: Bool
}
struct AIJournalHumanReviewDraft: Identifiable {
    let id = UUID()
    let result: AIJournalResult
    let previous: AIJournalReviewRevision?
}
struct AIJournalReferenceDraft: Identifiable {
    let id = UUID()
    let reference: JournalAIReference
    let review: AIJournalReviewRevision
}
