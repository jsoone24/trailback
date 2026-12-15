import Foundation

extension LibrarySession {
    /// Read-only editor preparation. Saving rechecks the complete basis in its write transaction.
    public func preparePlanningDiscoveryCandidate(_ result: PlanningDiscoveryResult, candidateID: UUID) throws -> ItineraryItemDraft {
        let current = try planningDiscovery(tripID: result.tripID, day: result.day, query: result.query, limit: result.limit)
        guard current == result, let candidate = current.candidates.first(where: { $0.id == candidateID }) else {
            throw AIPlanReviewError.staleInput
        }
        return ItineraryItemDraft(day: result.day, kind: .place, title: candidate.title, place: candidate.place,
            coordinate: candidate.coordinate, isOptional: true, knowledgeIDs: [candidate.id])
    }
    /// Explicit human intention only. No route, visit, research revision or photograph is changed.
    @discardableResult public func savePlanningDiscoveryCandidate(_ result: PlanningDiscoveryResult, candidateID: UUID,
        item: ItineraryItemDraft, preservingCalendarOf: UUID? = nil) throws -> ItineraryRevision {
        try itineraryTransaction {
            try Task.checkCancellation()
            let current = try readPlanningDiscovery(tripID: result.tripID, day: result.day, query: result.query, limit: result.limit)
            guard current == result, current.candidates.contains(where: { $0.id == candidateID }) else { throw AIPlanReviewError.staleInput }
            let workspace = try readItineraryWorkspace(result.tripID)
            guard !(workspace.revision?.items.contains(where: { $0.id == item.id }) ?? false), item.knowledgeIDs.contains(candidateID) else {
                throw ItineraryError.invalid(String(localized: "새 후보는 기존 일정을 덮어쓸 수 없습니다. 찾은 자료와의 연결을 유지하고 다시 저장하세요."))
            }
            let items = (workspace.revision?.items.map(\.draft) ?? []) + [item]
            let saved = try saveItineraryRecord(tripID: result.tripID, expectedRevisionID: result.itineraryRevisionID, items: items,
                preservingCalendarOf: preservingCalendarOf, expectedTripRevisionID: result.tripRevisionID, preservingUnchangedItems: true)
            try Task.checkCancellation()
            return saved
        }
    }
}
