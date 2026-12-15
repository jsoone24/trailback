import Foundation

public struct PlannedRouteReview: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let proposalID: UUID
    public let pathID: UUID?
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}

public struct PlannedRoutingSnapshot: Sendable {
    public let proposals: [PlannedRouteProposal]
    public let reviews: [PlannedRouteReview]
    public func review(for proposalID: UUID) -> PlannedRouteReview? { reviews.last { $0.proposalID == proposalID } }
    public func selection(itineraryRevisionID: UUID, fromItemID: UUID, toItemID: UUID) -> PlannedLegSelection? {
        let candidates = proposals.filter { $0.itineraryRevisionID == itineraryRevisionID && $0.fromItemID == fromItemID && $0.toItemID == toItemID }
        let ids = Set(candidates.map(\.id))
        guard let review = reviews.last(where: { ids.contains($0.proposalID) }),
              let proposal = candidates.first(where: { $0.id == review.proposalID }) else { return nil }
        return PlannedLegSelection(proposal: proposal, review: review)
    }
}
