import Foundation

/// Current review projection over an immutable partition revision. Later candidate
/// reviews may change a stage's path; the historical revision stays untouched.
public struct RecallRoutePartitionState: Sendable, Identifiable {
    public var id: UUID { revision.id }
    public let revision: RecallRoutePartitionRevision
    public let stages: [RecallRouteStagePreviewItem]
    public let choices: [RecallRouteStageChoice]
    public let transfers: [RecallRouteStageTransfer]
    public let modeSuggestionReviewChanged: Bool
    public var unknownStageCount: Int { choices.filter { $0.pathID == nil }.count }
}
