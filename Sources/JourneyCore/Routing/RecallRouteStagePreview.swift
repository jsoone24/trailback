import Foundation

/// Ephemeral read-only preparation. Acceptance must revalidate sources and apply an
/// explicit review; preparing this value does not change the active map or route history.
public struct RecallRouteStagePreview: Sendable {
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let dataset: NetworkDataset?
    public let maximumSnapDistance: Double
    public let input: RecallRouteStageInput
    public let stages: [RecallRouteStagePreviewItem]
    /// Includes every adjacent feasible path-option pair, not a selected or observed transfer.
    public let transfers: [RecallRouteStageTransfer]
    public let sourceDigests: [String: String]
    public let warnings: [String]
    public let previousPartitionID: UUID?
    public let modeSuggestion: RecallRouteModeSuggestionReference?
    let reviewSignature: String
    let supportingTrackPoints: [TrackObservation]
    public var automaticallySelectSources = false
    public var languageReference: AIRouteLanguageReference? = nil

    var scope: RecallRoutePartitionScope {
        let start = input.points[0].timestamp, end = input.points[input.points.count - 1].timestamp
        let support = supportingTrackPoints.filter { $0.timestamp >= start && $0.timestamp <= end }
        return RecallRoutePartitionScope(tripID: tripID, analysisID: analysisID, analysisSignature: analysisSignature,
            movementID: movementID, start: start, end: end, observationIDs: Set((input.points + support).map(\.id)))
    }
}
