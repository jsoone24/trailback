import Foundation

extension LibrarySession {
    public func planningDiscovery(tripID: UUID, day: String, query: String, limit: Int = 8) throws -> PlanningDiscoveryResult {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try readPlanningDiscovery(tripID: tripID, day: day, query: query, limit: limit)
            try Task.checkCancellation(); try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    public func validatePlanningDiscovery(_ result: PlanningDiscoveryResult) throws {
        let current = try planningDiscovery(tripID: result.tripID, day: result.day, query: result.query, limit: result.limit)
        guard current == result else { throw AIPlanReviewError.staleInput }
    }
    func readPlanningDiscovery(tripID: UUID, day: String, query: String, limit: Int) throws -> PlanningDiscoveryResult {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf8.count <= 256, (1...8).contains(limit) else {
            throw AIPlanReviewError.invalidScope(String(localized: "이 여행의 자료에서 찾을 말을 256바이트 이내로 입력하세요. 후보는 1~8개까지 비교합니다."))
        }
        let workspace = try readItineraryWorkspace(tripID), calendar = try ItineraryCalendar(workspace: workspace)
        guard !workspace.requiresCalendarReview, calendar.days.contains(where: { $0.id == day }) else {
            throw AIPlanReviewError.invalidScope(String(localized: "현재 계획과 여행 기간을 확인하고 포함된 날짜를 선택하세요."))
        }
        let items = calendar.primaryItems(on: day) + calendar.continuingItems(on: day)
        let entries = try readKnowledge().items(tripID: tripID)
        let candidates = try PlanningDiscoverySearch.candidates(entries, excluding: Set(items.flatMap { $0.draft.knowledgeIDs }), query: query)
        let travel = try readPlannedTravelWorkspace(tripID: tripID)
        let dayLegs = travel.assessment.legs.filter { $0.day == day }, legs = Array(dayLegs.prefix(16))
        let alternatives: [PlanningDiscoveryAlternative] = try legs.flatMap { leg -> [PlanningDiscoveryAlternative] in
            guard leg.unknownReason == nil, let proposal = travel.routing.proposals.first(where: { $0.id == leg.proposalID }),
                  let gap = leg.availableSeconds else { return [] }
            return try proposal.options.filter { $0.id != leg.pathID }.compactMap { option -> PlanningDiscoveryAlternative? in
                try Task.checkCancellation()
                guard option.path.mode == proposal.mode, let duration = try? proposal.timeAssumptions.duration(for: option.timingSegments, mode: proposal.mode), duration == option.duration else { return nil }
                return PlanningDiscoveryAlternative(pathID: option.id, proposalID: proposal.id, fromItemID: leg.fromItemID,
                    toItemID: leg.toItemID, datasetID: proposal.datasetID, datasetDigest: proposal.datasetDigest,
                    attribution: proposal.dataset.attribution, duration: duration, status: PlannedTravelChecks.status(availableSeconds: gap, duration: duration))
            }
        }
        let proposalIDs = Set(legs.compactMap(\.proposalID))
        let evidence = travel.routing.proposals.filter { proposalIDs.contains($0.id) }.map { proposal in
            PlanningDiscoveryRouteEvidence(id: proposal.id, datasetID: proposal.datasetID, datasetDigest: proposal.datasetDigest,
                attribution: proposal.dataset.attribution, proposalMethod: proposal.method, mode: proposal.mode,
                timeAssumptions: proposal.timeAssumptions,
                hasUsableTimeComparison: legs.contains { $0.proposalID == proposal.id && $0.unknownReason == nil })
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        let checks = ItineraryChecks.assess(items.map(\.draft))
        let tools = PlanningDiscoveryTools(method: "local-schedule-and-saved-network-v1", legs: legs, routeEvidence: evidence,
            alternatives: Array(alternatives.prefix(32)), overlaps: checks.overlaps.map(\.itemIDs), unscheduledItemIDs: checks.unscheduledItemIDs,
            omittedLegCount: dayLegs.count - legs.count, omittedAlternativeCount: max(0, alternatives.count - 32), hasMoreOverlaps: checks.hasMoreOverlaps)
        return try PlanningDiscoveryResult(tripID: tripID, tripRevisionID: workspace.tripRevision.id,
            itineraryRevisionID: workspace.revision?.id, day: day, query: query, limit: limit,
            candidates: Array(candidates.prefix(limit)), omittedCandidateCount: max(0, candidates.count - limit),
            omittedResearchCount: max(0, entries.count - PlanningDiscoverySearch.maximumResearch), tools: tools)
    }
}
