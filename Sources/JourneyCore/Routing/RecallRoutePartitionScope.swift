import Foundation

struct RecallRoutePartitionScope {
    let tripID: UUID
    let analysisID: UUID
    let analysisSignature: String
    let movementID: UUID
    let start: Date
    let end: Date
    let observationIDs: Set<UUID>

    func contains(_ proposal: RoadRouteProposal) -> Bool {
        guard proposal.tripID == tripID, proposal.analysisID == analysisID, proposal.analysisSignature == analysisSignature,
              let first = proposal.points.first, let last = proposal.points.last else { return false }
        if proposal.movementID == movementID { return true }
        // A photo interval may include a verified raw-track interval. Suppress only
        // wholly covered aliases, never unrelated sources or out-of-scope travel.
        return first.timestamp >= start && last.timestamp <= end &&
            Set(proposal.points.map(\.id)).isSubset(of: observationIDs)
    }
}
