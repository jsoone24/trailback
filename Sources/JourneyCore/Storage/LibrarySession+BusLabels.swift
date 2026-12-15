import Foundation

/// The bus or trolleybus line the offline place store names for one road hop of a trip's analysis.
/// Only words: the hop keeps its road path and its dashed inferred line.
public struct RecallTransitLabel: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let analysisID: UUID
    public let movementID: UUID
    /// The road route record whose path was matched.
    public let proposalID: UUID
    /// The hop's time and its first and last positions, so that a later analysis can keep the name of
    /// the same hop while the store cannot be read.
    public let start: Date, end: Date
    public let from: GeoCoordinate, to: GeoCoordinate
    /// The line and stops; its store build and matcher version say where the name came from.
    public let label: TransitLineLabel
}

extension LibrarySession {
    public func recallTransitLabels(tripID: UUID) throws -> [RecallTransitLabel] {
        try database.entities("recallTransitLabel", as: RecallTransitLabel.self).filter { $0.tripID == tripID }
    }

    /// Names the bus line of each road hop that something says was a bus ride (a Timeline bus segment),
    /// over the road path matched on this Mac for it, from the place store's lines. Without the store,
    /// or when it stops answering, a hop keeps the name an earlier calculation gave the same hop.
    /// Hops the owner saved as another mode, train rides and hops with no OpenStreetMap road path get none.
    @discardableResult public func inferRecallBusLabels(tripID: UUID, places: OfflinePlaceStore?) throws -> [RecallTransitLabel] {
        // A store that holds no lines (a hosted pack) is not asked: the hops keep the names they have.
        let places = places?.forTransit
        // Nothing in the library says any hop was a bus, and nothing was named before: the trip is not read.
        let anyBus = try !database.rows("""
            SELECT 1 FROM entities WHERE kind='semanticInterval'
                AND (CAST(payload AS TEXT) LIKE '%IN_BUS%' OR CAST(payload AS TEXT) LIKE '%IN_TROLLEYBUS%') LIMIT 1
            """).isEmpty
        if !anyBus, try recallTransitLabels(tripID: tripID).isEmpty { return [] }
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let accepted = try acceptedRecallMovementModes(workspace: workspace)
        let intervals = workspace.intervals.filter { $0.kind == .activity }
        let intervalIDs = Set(intervals.map(\.id))
        let intervalReviews = Dictionary(try tripReviews().filter { $0.analysisID == analysis.id && intervalIDs.contains($0.candidateID) }
            .map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
        let rides = Set(try recallRailLines(tripID: tripID).filter { $0.analysisID == analysis.id && $0.end > $0.start }.map(\.movementID))
        let hops = analysis.movements.filter { movement in
            movement.kind == .movement && !rides.contains(movement.id) && BusLineMatcher.evidence(start: movement.start, end: movement.end,
                intervals: intervals, reviews: intervalReviews, ownerMode: accepted[movement.id]) != nil
        }
        var labels: [RecallTransitLabel] = []
        if !hops.isEmpty {
            let proposals = Dictionary(grouping: try roadProposals(for: Set(hops.map(\.id))), by: \.movementID)
            let reviews = try database.entities("roadReview", as: RoadRouteReview.self)
            let previous = try recallTransitLabels(tripID: tripID)
            // Each hop's road path and ride, on all cores; then the store is asked about each, on all
            // cores too, each hop on its own connection, and the answers taken in hop order as one store
            // in use answered them in turn (`askEach`).
            let prepared = try ParallelWork.orderedMap(hops) { movement -> BusHop? in
                let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
                guard let first = points.first, let last = points.last else { return nil }
                let carried = previous.last { old in
                    (old.analysisID == analysis.id && old.movementID == movement.id) ||
                        (abs(old.start.timeIntervalSince(first.timestamp)) <= 1 && abs(old.end.timeIntervalSince(last.timestamp)) <= 1
                            && GeoMath.distance(old.from, first.coordinate) <= 50 && GeoMath.distance(old.to, last.coordinate) <= 50)
                }
                guard let (proposal, path) = Self.drawnBusPath(proposals[movement.id] ?? [], reviews: reviews, analysis: analysis,
                                                               ownerMode: accepted[movement.id]) else { return nil }
                let ride = BusLineMatcher.Ride(geometry: path.geometry, wayIDs: path.wayIDs,
                    departure: proposal.routeStart.map { min($0, first.timestamp) } ?? first.timestamp, arrival: last.timestamp)
                let ends = [first.coordinate, last.coordinate].map { E7Point(latitude: $0.latitude, longitude: $0.longitude) }
                return BusHop(movementID: movement.id, first: first, last: last, carried: carried?.label, proposal: proposal, ride: ride, ends: ends)
            }.compactMap { $0 }
            let outcomes = try OfflinePlaceStoreInUse.askEach(prepared, of: places, covering: \.ends) { reader, hop in
                try BusLineMatcher.outcome(hop.ride, reader: reader, storeBuildID: places?.buildID ?? "", languages: AppLanguage.placeNameLanguages)
            }
            for (hop, outcome) in zip(prepared, outcomes) {
                let label: TransitLineLabel?
                switch outcome {
                case .matched(let found)?: label = found
                case .ambiguous?, .unmatched?: label = nil
                // Not asked (no store, one built for another area, or it stopped answering): the name the same hop had before.
                case nil: label = hop.carried
                }
                guard let label else { continue }
                labels.append(RecallTransitLabel(id: UUID(), tripID: tripID, analysisID: analysis.id, movementID: hop.movementID,
                    proposalID: hop.proposal.id, start: hop.first.timestamp, end: hop.last.timestamp, from: hop.first.coordinate,
                    to: hop.last.coordinate, label: label))
            }
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for old in try recallTransitLabels(tripID: tripID) {
                try database.execute("DELETE FROM entities WHERE id=? AND kind='recallTransitLabel'", [.text(old.id.uuidString)])
            }
            for label in labels { try database.insert(label, id: label.id, kind: "recallTransitLabel") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return labels
    }

    /// A bus hop ready to ask the store about: its ends, its drawn road path as a ride, and the name an
    /// earlier calculation gave the same hop.
    struct BusHop {
        let movementID: UUID
        let first: TrackObservation, last: TrackObservation
        let carried: TransitLineLabel?
        let proposal: RoadRouteProposal
        let ride: BusLineMatcher.Ride
        let ends: [E7Point]
    }

    /// The driving path the map draws for a hop, the way `recallRoadCandidateLayers` picks it: a road the
    /// owner reviewed, else the journey's slice, else the newest road matched for the hop alone (a walk
    /// or a ride before a drive). Nil when what is drawn is not a drive, or when no edge carries its way.
    static func drawnBusPath(_ proposals: [RoadRouteProposal], reviews: [RoadRouteReview], analysis: TripAnalysis,
                             ownerMode: TravelMode?) -> (RoadRouteProposal, NetworkPath)? {
        let current = proposals.filter { $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature && $0.hasCurrentTiming }
        func review(_ proposal: RoadRouteProposal) -> RoadRouteReview? { reviews.last { $0.proposalID == proposal.id } }
        func usable(_ path: NetworkPath) -> Bool { !path.wayIDs.isEmpty && path.geometry.count == path.wayIDs.count + 1 }
        // A road the owner reviewed is the hop's line.
        if let reviewed = current.last(where: { review($0)?.pathID != nil && $0.matchesMovementMode(ownerMode) }) {
            guard reviewed.mode == .driving, let path = reviewed.options.first(where: { $0.id == review(reviewed)?.pathID })?.path,
                  usable(path) else { return nil }
            return (reviewed, path)
        }
        let open = current.filter { review($0) == nil && $0.matchesMovementMode(ownerMode) }
        // All of `proposals` are the one hop's.
        if let slice = currentRouteFirstRows(open).values.first {
            if let option = slice.options.first(where: { $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2 }) {
                return slice.mode == .driving && usable(option.path) ? (slice, option.path) : nil
            }
            if RouteFirstRoads.fallback == .nothing { return nil }
        }
        func rank(_ mode: RoadMode) -> Int { switch mode { case .walking: 0; case .cycling: 1; case .driving: 2 } }
        let earlier = open.filter { !$0.isRouteFirst && $0.options.contains { $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2 } }
            .sorted { a, b in
                if a.isPartial != b.isPartial { return !a.isPartial }
                if rank(a.mode) != rank(b.mode) { return rank(a.mode) < rank(b.mode) }
                return a.createdAt > b.createdAt
            }
        guard let chosen = earlier.first, chosen.mode == .driving, !chosen.isPartial,
              let option = chosen.options.first(where: { $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2 }),
              usable(option.path) else { return nil }
        return (chosen, option.path)
    }
}
