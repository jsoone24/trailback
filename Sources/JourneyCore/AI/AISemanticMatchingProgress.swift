import Foundation

/// Value snapshots of validated batch coverage. The caller must still validate retained
/// responses/current source identities and policy before accepting or publishing a batch.
public struct AISemanticMatchingProgress: Equatable, Sendable {
    public let eligibleDescriptionCount: Int
    public let excludedDescriptionCount: Int
    public private(set) var processedDescriptionCount = 0
    public private(set) var completedBatchIDs = Set<String>()
    public private(set) var completedJobIDs = Set<UUID>()
    public private(set) var matches: [UUID: AISemanticMatch] = [:]
    public private(set) var matchedJobIDs: [UUID: UUID] = [:]
    private let reviewsByBatch: [String: [UUID: UUID]]

    public var isComplete: Bool { completedBatchIDs.count == reviewsByBatch.count }

    public init(plan: AISemanticMatchingPlan) throws {
        var batches: [String: [UUID: UUID]] = [:], allPhotos = Set<UUID>()
        for batch in plan.batches {
            guard batches[batch.id] == nil, batch.input.context.kind == .matching,
                  let descriptions = batch.input.context.descriptions, !descriptions.isEmpty else { throw LocalSemanticError.invalidScope }
            var reviews: [UUID: UUID] = [:]
            for description in descriptions {
                guard let photo = description.photoID, let review = description.reviewID,
                      !allPhotos.contains(photo), !plan.excludedPhotoIDs.contains(photo) else { throw LocalSemanticError.invalidScope }
                allPhotos.insert(photo); reviews[photo] = review
            }
            batches[batch.id] = reviews
        }
        reviewsByBatch = batches; eligibleDescriptionCount = allPhotos.count
        excludedDescriptionCount = plan.excludedPhotoIDs.count
    }

    public mutating func accept(batchID: String, jobID: UUID, matches candidates: [AISemanticMatch]) throws {
        guard let reviews = reviewsByBatch[batchID], !completedBatchIDs.contains(batchID), !completedJobIDs.contains(jobID),
              Set(candidates.map(\.photoID)).count == candidates.count,
              candidates.allSatisfy({ reviews[$0.photoID] == $0.reviewID && matches[$0.photoID] == nil &&
                  !$0.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.reason.count <= 160 }) else { throw LocalSemanticError.invalidScope }
        // Commit only after every candidate is checked; failed acceptance advances nothing.
        for candidate in candidates { matches[candidate.photoID] = candidate; matchedJobIDs[candidate.photoID] = jobID }
        completedBatchIDs.insert(batchID); completedJobIDs.insert(jobID); processedDescriptionCount += reviews.count
    }
}
