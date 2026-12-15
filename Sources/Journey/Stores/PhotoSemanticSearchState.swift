import Foundation
import JourneyCore

struct PhotoSemanticSearchKey: Equatable, Sendable {
    let libraryURL: URL
    let query: String
    let scope: String
    let documents: [PhotoContentDocument]
}

struct PhotoSemanticSearchDraft {
    let key: PhotoSemanticSearchKey
    let plan: AISemanticMatchingPlan
    let report: OllamaCapabilityReport
    let session: LibrarySession
    let policyID: UUID
    var jobIDs: [String: UUID]
    let cachedJobIDs: Set<UUID>
    var progress: AISemanticMatchingProgress
    var grants: [String: UUID] = [:]
    var grantExpirations: [String: Date] = [:]

    var pendingBatches: [AISemanticMatchingPlan.Batch] { plan.batches.filter { !progress.completedBatchIDs.contains($0.id) } }
    var newRequestCount: Int { pendingBatches.count }
    var requestBytes: Int { pendingBatches.reduce(0) { $0 + $1.prepared.body.count } }
    var pendingPhotoIDs: Set<UUID> { Set(pendingBatches.flatMap { $0.input.context.descriptions ?? [] }.compactMap(\.photoID)) }
    var pendingDescriptionCount: Int { pendingPhotoIDs.count }
}

struct PhotoSemanticSearchResult {
    let key: PhotoSemanticSearchKey
    let progress: AISemanticMatchingProgress
    var matches: [UUID: AISemanticMatch] { progress.matches }
    var jobIDs: [UUID: UUID] { progress.matchedJobIDs }
    var excludedCount: Int { progress.excludedDescriptionCount }
    var isComplete: Bool { progress.isComplete }
}
