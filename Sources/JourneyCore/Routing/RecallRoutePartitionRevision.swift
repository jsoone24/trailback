import Foundation

/// A human-reviewed interpretation, never a replacement for the original GPS trace.
public struct RecallRoutePartitionRevision: Identifiable, Codable, Equatable, Sendable {
    public static let methodVersion = "explicit-recall-route-stages-v1"
    public let id: UUID
    public let method: String
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let start: Date
    public let end: Date
    public let observationIDs: [UUID]
    public let coveredObservationIDs: [UUID]
    public let datasetID: UUID?
    public let stages: [RecallRouteStageSelection]
    public let transfers: [RecallRouteStageTransfer]
    public let sourceDigests: [String: String]
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
    public var modeSuggestion: RecallRouteModeSuggestionReference? = nil
    public var languageReference: AIRouteLanguageReference? = nil
    /// Set on the row that takes a composition back (`retractRecallRoutePartition`): the move then has no
    /// saved stages, while every earlier composition stays in the history. Optional so older rows still read.
    public var isRetracted: Bool? = nil

    var scope: RecallRoutePartitionScope {
        RecallRoutePartitionScope(tripID: tripID, analysisID: analysisID, analysisSignature: analysisSignature,
            movementID: movementID, start: start, end: end, observationIDs: Set(coveredObservationIDs))
    }
    var proposalIDs: Set<UUID> { Set(stages.compactMap(\.proposalID)) }
}
