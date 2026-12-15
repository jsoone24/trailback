import Foundation
import JourneyCore

struct AIPhotoConsentDraft: Identifiable {
    let id = UUID()
    let input: AIPhotoInput
    let prepared: AIPreparedPhotoRequest
    let report: OllamaCapabilityReport
    let sourceResultID: UUID?
    var forceNew = false
}
struct AIPhotoReviewDraft: Identifiable {
    let id = UUID()
    let result: AIPhotoResult
    let previous: AIPhotoReviewRevision?
    let suggestedText: String
}
struct AIPhotoRawDraft: Identifiable {
    let id = UUID()
    let text: String
}
