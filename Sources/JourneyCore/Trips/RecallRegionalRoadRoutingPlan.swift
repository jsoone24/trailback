import Foundation

/// Frozen local-source choices. Coverage is only a rejection filter; every source
/// must still pass the real router and retained-byte checks before yielding a path.
public struct RecallRegionalRoadRoutingPlan: Sendable {
    public struct Assignment: Sendable {
        public let task: RecallRoadRoutingTask
        public let datasetIDs: [UUID]
        /// For a long hop, the stored areas across its rectangle (`RecallRegionalRoadSources.joined`):
        /// when the first of `datasetIDs` is reached, which names its road, the hop is matched over them
        /// joined if its road on that area alone does not fit or is a wrinkle; the others of `datasetIDs`
        /// stay retry choices. Empty when it has none.
        public var joinedDatasetIDs: [UUID] = []
        /// No area alone holds the hop: it is matched over `joinedDatasetIDs` joined straight away.
        public var matchesJoinedFirst = false
    }
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let assignments: [Assignment]
    public let datasetOrder: [UUID]
    public let missingNetworkMovementIDs: Set<UUID>
    public let evidenceBlockedMovementIDs: Set<UUID>
    public let preservedMovementIDs: Set<UUID>
    public let skipped: [RecallRoadRoutingSkip]
    public let warnings: [String]
    let datasetDigests: [UUID: String]
    let partitionIDs: Set<UUID>
    let pinnedRevisionIDs: Set<UUID>
}
