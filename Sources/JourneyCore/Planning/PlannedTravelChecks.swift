import Foundation

enum PlannedTravelChecks {
    static func pairs(in plan: ItineraryRevision) -> [(ItineraryItem, ItineraryItem)] {
        let days = Dictionary(grouping: plan.items.filter { $0.draft.kind == .place || $0.draft.kind == .reservation }, by: \.draft.day)
        return days.keys.sorted().flatMap { day in
            let items = days[day] ?? []
            return Array(zip(items, items.dropFirst()))
        }
    }
    static func status(availableSeconds: Double, duration: PlannedRouteDuration) -> PlannedTravelStatus {
        guard availableSeconds.isFinite, duration.minimumSeconds.isFinite, duration.maximumSeconds.isFinite,
              duration.minimumSeconds >= 0, duration.maximumSeconds >= duration.minimumSeconds else { return .unknown }
        if availableSeconds < duration.minimumSeconds { return .insufficientTime }
        if availableSeconds < duration.maximumSeconds { return .rangeDependent }
        return .fitsAssumptions
    }
    static func assess(workspace: ItineraryWorkspace, routing: PlannedRoutingSnapshot,
                       verifiedSources: [UUID: String]) throws -> PlannedTravelAssessment {
        let legs: [PlannedTravelLeg] = try workspace.revision.map { plan in
            try pairs(in: plan).map { from, to in
                try Task.checkCancellation()
                let selected = routing.selection(itineraryRevisionID: plan.id, fromItemID: from.id, toItemID: to.id)
                let gap = availableTime(from: from.draft, to: to.draft)
                let reason = unknownReason(workspace: workspace, from: from, to: to, selection: selected,
                    gap: gap, verifiedSources: verifiedSources)
                let duration = reason == nil ? selected?.option?.duration : nil
                return PlannedTravelLeg(day: from.draft.day, fromItemID: from.id, toItemID: to.id,
                    fromTitle: from.draft.title, toTitle: to.draft.title,
                    involvesOptionalItem: from.draft.isOptional || to.draft.isOptional,
                    proposalID: selected?.proposal.id, reviewID: selected?.review.id, pathID: selected?.review.pathID,
                    availableSeconds: gap, duration: duration,
                    status: duration.flatMap { value in gap.map { status(availableSeconds: $0, duration: value) } } ?? .unknown,
                    unknownReason: reason)
            }
        } ?? []
        return PlannedTravelAssessment(method: PlannedTravelAssessment.methodVersion,
            tripID: workspace.tripRevision.trip.id, tripRevisionID: workspace.tripRevision.id,
            itineraryRevisionID: workspace.revision?.id, computedAt: Date(), legs: legs)
    }
    private static func availableTime(from: ItineraryItemDraft, to: ItineraryItemDraft) -> Double? {
        guard let start = from.start, let departure = from.end, let arrival = to.start, let end = to.end,
              [start, departure, arrival, end].allSatisfy({ $0.timeIntervalSince1970.isFinite }),
              start < departure, arrival < end else { return nil }
        let value = arrival.timeIntervalSince(departure)
        return value.isFinite ? value : nil
    }
    private static func unknownReason(workspace: ItineraryWorkspace, from: ItineraryItem, to: ItineraryItem,
        selection: PlannedLegSelection?, gap: Double?, verifiedSources: [UUID: String]) -> PlannedTravelUnknownReason? {
        if workspace.isTripStale { return .staleTrip }
        guard from.draft.coordinate != nil, to.draft.coordinate != nil else { return .missingCoordinate }
        guard let selection else { return .noSelectedRoute }
        guard selection.review.pathID != nil else { return .markedUnknown }
        guard gap != nil else { return .missingTimeWindow }
        let proposal = selection.proposal
        guard verifiedSources[proposal.datasetID] == proposal.datasetDigest else { return .unverifiedSource }
        guard proposal.method == PlannedRouteProposal.methodVersion, let option = selection.option,
              option.path.mode == proposal.mode,
              let duration = try? proposal.timeAssumptions.duration(for: option.timingSegments, mode: proposal.mode),
              duration == option.duration else { return .unsupportedRoute }
        return nil
    }
}
