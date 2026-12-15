import Foundation

extension LibrarySession {
    /// Consistent, read-only evidence. A source failure affects its own legs, not other datasets.
    public func plannedTravelAssessment(tripID: UUID) throws -> PlannedTravelAssessment {
        try plannedTravelWorkspace(tripID: tripID).assessment
    }
    public func plannedTravelWorkspace(tripID: UUID) throws -> PlannedTravelWorkspace {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try readPlannedTravelWorkspace(tripID: tripID)
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return result
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }
    /// Caller owns the read transaction so discovery and AI tools share this exact policy.
    func readPlannedTravelWorkspace(tripID: UUID) throws -> PlannedTravelWorkspace {
        try Task.checkCancellation()
        let workspace = try readItineraryWorkspace(tripID), routing = try plannedRoutingSnapshot()
        let datasets = try routingSnapshot().datasets
        var verified: [UUID: String] = [:]
        if !workspace.isTripStale, let plan = workspace.revision {
            let selected = PlannedTravelChecks.pairs(in: plan).compactMap { from, to in
                routing.selection(itineraryRevisionID: plan.id, fromItemID: from.id, toItemID: to.id)
            }.filter { $0.review.pathID != nil }
            for id in Set(selected.map(\.proposal.datasetID)) {
                try Task.checkCancellation()
                do {
                    _ = try rawNetwork(datasetID: id)
                    verified[id] = datasets.first { $0.id == id }?.contentDigest
                } catch is CancellationError { throw CancellationError() }
                catch { /* Retained source cannot support a time claim. */ }
            }
        }
        let report = try PlannedTravelChecks.assess(workspace: workspace, routing: routing, verifiedSources: verified)
        return PlannedTravelWorkspace(routing: routing, datasets: datasets, assessment: report)
    }
}
