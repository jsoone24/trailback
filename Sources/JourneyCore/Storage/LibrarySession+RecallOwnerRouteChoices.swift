import Foundation

/// Pairs the movements of a new analysis with those of the analysis before it: the same move is the
/// one that starts and ends at the same moments and places. What the owner saved for a move (its
/// mode, a pinned route) then stays with it when the trip is analysed again.
public enum RecallMovementMatch {
    struct Span: Equatable, Sendable {
        let id: UUID
        let start: Date, end: Date
        let from: GeoCoordinate, to: GeoCoordinate
    }
    static let endpointMeters = 50.0
    static let seconds = 1.0

    /// Old movement → new movement. A move with no single counterpart is left out.
    static func pairs(old: [Span], new: [Span]) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:], taken = Set<UUID>()
        for span in old {
            let same = new.filter {
                abs($0.start.timeIntervalSince(span.start)) <= seconds && abs($0.end.timeIntervalSince(span.end)) <= seconds
                    && GeoMath.distance($0.from, span.from) <= endpointMeters && GeoMath.distance($0.to, span.to) <= endpointMeters
            }
            guard same.count == 1, taken.insert(same[0].id).inserted else { continue }
            result[span.id] = same[0].id
        }
        return result
    }

    /// Old movements → the one new movement that joins them. Newer chain rules no longer cut a move
    /// at a burst of photos or at a position set aside as a jump, so two or more old moves can be
    /// one move now: it starts where and when the first of them started, ends where and when the
    /// last ended, and they all lie within its time. `paired` are the moves `pairs` already matched.
    static func joined(old: [Span], new: [Span], paired: [UUID: UUID]) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        let taken = Set(paired.values)
        let free = old.filter { paired[$0.id] == nil }.sorted { $0.start < $1.start }
        for span in new where !taken.contains(span.id) {
            let pieces = free.filter {
                result[$0.id] == nil && $0.start >= span.start.addingTimeInterval(-seconds) && $0.end <= span.end.addingTimeInterval(seconds)
            }
            guard pieces.count >= 2, let first = pieces.first, let last = pieces.max(by: { $0.end < $1.end }),
                  abs(first.start.timeIntervalSince(span.start)) <= seconds, GeoMath.distance(first.from, span.from) <= endpointMeters,
                  abs(last.end.timeIntervalSince(span.end)) <= seconds, GeoMath.distance(last.to, span.to) <= endpointMeters else { continue }
            for piece in pieces { result[piece.id] = span.id }
        }
        return result
    }

    /// The same observation in the new analysis: its own record, or for a photo the one position
    /// linked from the same file at the same moment and place.
    static func remapper(old: [TrackObservation], new: [TrackObservation]) -> (UUID) -> UUID? {
        let oldPoints = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newPoints = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byPath = Dictionary(grouping: new, by: \.sourcePath)
        return { id in
            guard let point = oldPoints[id] else { return nil }
            if let same = newPoints[id] { return same.timestamp == point.timestamp && same.coordinate == point.coordinate ? id : nil }
            let matches = (byPath[point.sourcePath] ?? []).filter { $0.timestamp == point.timestamp && $0.coordinate == point.coordinate }
            return matches.count == 1 ? matches[0].id : nil
        }
    }

    /// The move `movementID` of `earlier`'s analysis in `current`'s: itself on the same analysis, otherwise the same
    /// move worked out again or the move it became part of. Nil when `current`'s analysis is stale or the move did
    /// not survive the change. Worked out from the two workspaces alone, so the screen can follow a move at once.
    public static func movement(_ movementID: UUID, of earlier: TripWorkspace, in current: TripWorkspace) -> UUID? {
        guard let before = earlier.analysis, let analysis = current.analysis, !current.isAnalysisStale else { return nil }
        if analysis.id == before.id { return analysis.movements.contains { $0.id == movementID } ? movementID : nil }
        let old = spans(before, observations: earlier.observations), new = spans(analysis, observations: current.observations)
        let paired = pairs(old: old, new: new)
        return paired[movementID] ?? joined(old: old, new: new, paired: paired)[movementID]
    }

    /// The observation `observationID` of `earlier` in `current` (`remapper`): where a stage that ended at it ends now.
    public static func observation(_ observationID: UUID, of earlier: TripWorkspace, in current: TripWorkspace) -> UUID? {
        remapper(old: earlier.observations, new: current.observations)(observationID)
    }

    static func spans(_ analysis: TripAnalysis, observations: [TrackObservation]) -> [Span] {
        let byID = Dictionary(observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return analysis.movements.compactMap { movement in
            let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
            guard let first = points.first, let last = points.last, points.count >= 2 else { return nil }
            return Span(id: movement.id, start: movement.start, end: movement.end, from: first.coordinate, to: last.coordinate)
        }
    }
}

extension LibrarySession {
    /// Called in the analysis write transaction, after the new analysis is stored. The owner's saved
    /// mode and pinned route for each move are written again for the same move of the new analysis,
    /// so analysing again never quietly returns a corrected move to the automatic guess. Moves the
    /// new analysis joins into one give it their mode when they agree. A choice whose move no
    /// longer exists, or whose evidence changed, is left with the old analysis.
    func carryOwnerRouteChoices(tripID: UUID, previous: TripAnalysis, analysis: TripAnalysis, skipping: Set<UUID> = []) throws {
        var reviews: [UUID: TripReviewRevision] = [:]
        let oldMovements = Set(previous.movements.map(\.id))
        for review in try database.entities("tripReview", as: TripReviewRevision.self)
            where review.analysisID == previous.id && oldMovements.contains(review.candidateID) {
            if let known = reviews[review.candidateID], known.createdAt > review.createdAt { continue }
            reviews[review.candidateID] = review
        }
        reviews = reviews.filter { $0.value.decision != .unreviewed }
        var pins: [UUID: RecallPinnedRouteRevision] = [:]
        for pin in try recallPinnedRouteHistory(tripID: tripID) where pin.analysisID == previous.id { pins[pin.movementID] = pin }
        pins = pins.filter { !$0.value.isRetracted && $0.value.partitionID == nil && $0.value.method == RecallPinnedRouteRevision.methodVersion }
        guard !reviews.isEmpty || !pins.isEmpty else { return }
        let current = try tripWorkspace(tripID: tripID)
        guard current.analysis?.id == analysis.id, !current.isAnalysisStale else { return }
        let historical: TripWorkspace
        do { historical = try tripWorkspace(tripID: tripID, analysisID: previous.id) }
        catch is CancellationError { throw CancellationError() }
        catch { return }
        let oldSpans = RecallMovementMatch.spans(previous, observations: historical.observations)
        let newSpans = RecallMovementMatch.spans(analysis, observations: current.observations)
        let pairs = RecallMovementMatch.pairs(old: oldSpans, new: newSpans)
        // Moves that are one move now keep the owner's mode when every choice saved among them is
        // the same; when they differ, none is carried. A pinned route describes its own move only
        // and is not stretched over the joined one.
        let joined = RecallMovementMatch.joined(old: oldSpans, new: newSpans, paired: pairs)
        // Taken in the moves' order, so the carried rows are written the same way every time.
        let oldOrder = Dictionary(previous.movements.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newOrder = Dictionary(analysis.movements.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func byOld(_ a: UUID, _ b: UUID) -> Bool { (oldOrder[a] ?? .max, a.uuidString) < (oldOrder[b] ?? .max, b.uuidString) }
        let joinedMoves = Dictionary(grouping: joined.keys, by: { joined[$0]! })
            .sorted { (newOrder[$0.key] ?? .max, $0.key.uuidString) < (newOrder[$1.key] ?? .max, $1.key.uuidString) }
        for (movementID, pieces) in joinedMoves where !skipping.contains(movementID) {
            let saved = pieces.sorted(by: byOld).compactMap { reviews[$0] }.sorted { $0.createdAt < $1.createdAt }
            guard let review = saved.last, saved.allSatisfy({ $0.decision == review.decision && $0.mode == review.mode }) else { continue }
            let carried = TripReviewRevision(id: UUID(), analysisID: analysis.id, candidateID: movementID, decision: review.decision,
                title: review.title, mode: review.mode, reason: review.reason, createdAt: review.createdAt, supersedesID: nil)
            try database.insert(carried, id: carried.id, kind: "tripReview")
        }
        guard !pairs.isEmpty else { return }
        for (old, review) in reviews.sorted(by: { byOld($0.key, $1.key) }) {
            guard let movementID = pairs[old], !skipping.contains(movementID) else { continue }
            let carried = TripReviewRevision(id: UUID(), analysisID: analysis.id, candidateID: movementID, decision: review.decision,
                title: review.title, mode: review.mode, reason: review.reason, createdAt: review.createdAt, supersedesID: nil)
            try database.insert(carried, id: carried.id, kind: "tripReview")
        }
        guard !pins.isEmpty else { return }
        let remap = RecallMovementMatch.remapper(old: historical.observations, new: current.observations)
        for (old, pin) in pins.sorted(by: { byOld($0.key, $1.key) }) {
            try Task.checkCancellation()
            guard let movementID = pairs[old], !skipping.contains(movementID) else { continue }
            do {
                guard let carried = try carriedPinnedRoute(pin, to: movementID, of: analysis.id, remap: remap, reason: pin.reason,
                    createdAt: pin.createdAt) else { continue }
                try database.insert(carried, id: carried.id, kind: "recallPinnedRoute")
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
    }

    /// `pin` written again for move `movementID` of analysis `analysisID`, recomputed there, or nil when it no
    /// longer holds: its observations not found again (`remap`), another route pinned on that move, or its road
    /// path gone. A pin laid over stages (`partitionID`) goes over the stages standing on that move now, and is
    /// nil without them; any other is nil when stages stand there. Not written: the caller inserts it.
    func carriedPinnedRoute(_ pin: RecallPinnedRouteRevision, to movementID: UUID, of analysisID: UUID,
                            remap: (UUID) -> UUID?, reason: String, createdAt: Date) throws -> RecallPinnedRouteRevision? {
        let ignored = pin.spec.ignoredObservationIDs.compactMap(remap)
        let placed = pin.spec.pins.compactMap { value -> RecallRoutePin? in
            guard let after = value.afterObservationID else { return value }
            return remap(after).map { .init(id: value.id, title: value.title, coordinate: value.coordinate, afterObservationID: $0) }
        }
        guard ignored.count == pin.spec.ignoredObservationIDs.count, placed.count == pin.spec.pins.count else { return nil }
        let spec = RecallPinnedRouteSpec(pins: placed, ignoredObservationIDs: ignored, exclusions: pin.spec.exclusions,
            mode: pin.spec.mode, provider: pin.spec.provider, datasetID: pin.spec.datasetID,
            maximumSnapDistance: pin.spec.maximumSnapDistance, drawing: pin.spec.drawing, drawingParts: pin.spec.drawingParts)
        // Recomputed against the new analysis: only a route that still holds is saved again.
        let fresh = try readRecallPinnedRoute(tripID: pin.tripID, movementID: movementID, spec: spec)
        guard fresh.analysisID == analysisID, fresh.previousID == nil, (fresh.partitionID != nil) == (pin.partitionID != nil) else { return nil }
        let path: RecallPinnedNetworkPath?
        if spec.provider != .appleDisplayOnly && spec.drawingParts == nil {
            guard let saved = pin.path, let computed = fresh.paths.first(where: { $0.feasible && $0.matches(saved) }) else { return nil }
            path = computed
        } else { path = nil }
        return RecallPinnedRouteRevision(id: UUID(), tripID: pin.tripID, tripRevisionID: fresh.tripRevisionID,
            analysisID: fresh.analysisID, analysisSignature: fresh.analysisSignature, movementID: movementID,
            sourceFingerprint: fresh.sourceFingerprint, sourceDigests: fresh.sourceDigests, spec: spec, path: path,
            reason: reason, createdAt: createdAt, supersedesID: nil, partitionID: fresh.partitionID,
            method: RecallPinnedRouteRevision.methodVersion, isRetracted: false)
    }
}

extension LibrarySession {
    /// Called after the new analysis is committed. The stages the owner saved for a move (where
    /// each mode starts and ends) are saved again for the same move of the new analysis, the same
    /// way its mode and pinned route are. A stage keeps its chosen route only when the new data
    /// gives exactly the same one; otherwise it is kept as unknown, never swapped for another
    /// route. A move that no longer exists, or whose stage ends cannot be found, keeps its stages
    /// with the old analysis. Returns how many were carried.
    @discardableResult func carryRecallRoutePartitions(tripID: UUID, previous: TripAnalysis, analysis: TripAnalysis) throws -> Int {
        guard try recallRoutePartitions(tripID: tripID).contains(where: { $0.analysisID == previous.id }) else { return 0 }
        let historical: TripWorkspace
        do { historical = try tripWorkspace(tripID: tripID, analysisID: previous.id) }
        catch is CancellationError { throw CancellationError() }
        catch { return 0 }
        guard let partitions = try? activeRecallRoutePartitions(workspace: historical), !partitions.isEmpty else { return 0 }
        let current = try tripWorkspace(tripID: tripID)
        guard current.analysis?.id == analysis.id, !current.isAnalysisStale else { return 0 }
        let pairs = RecallMovementMatch.pairs(old: RecallMovementMatch.spans(previous, observations: historical.observations),
            new: RecallMovementMatch.spans(analysis, observations: current.observations))
        guard !pairs.isEmpty else { return 0 }
        let remap = RecallMovementMatch.remapper(old: historical.observations, new: current.observations)
        let routing = try routingSnapshot(), flights = try flightRouteSnapshot(), transit = try transitRouteSnapshot()
        let roads = Dictionary(routing.proposals.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        var carried = 0
        for partition in partitions {
            try Task.checkCancellation()
            guard let movementID = pairs[partition.movementID] else { continue }
            do {
                guard try carryRecallRoutePartition(partition, to: movementID, of: analysis.id, remap: remap, reason: partition.reason,
                    roads: roads, flights: flights, transit: transit) != nil else { continue }
                carried += 1
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        return carried
    }

    /// Saves `partition`'s stages again for move `movementID` of analysis `analysisID`, as the owner accepted
    /// them, each stage keeping its route only when the same one is found there. Nil when a stage end is not
    /// found again (`remap`) or the stages come out otherwise.
    func carryRecallRoutePartition(_ partition: RecallRoutePartitionRevision, to movementID: UUID, of analysisID: UUID,
                                   remap: (UUID) -> UUID?, reason: String, roads: [UUID: RoadRouteProposal],
                                   flights: FlightRouteSnapshot, transit: TransitRouteSnapshot) throws -> RecallRoutePartitionRevision? {
        let boundaries = partition.stages.compactMap { value in
            value.stage.observationIDs.last.flatMap(remap).map { RecallRouteStageBoundary(endObservationID: $0, mode: value.stage.mode) }
        }
        guard boundaries.count == partition.stages.count else { return nil }
        let snap = partition.stages.lazy.compactMap { $0.transportPath?.maximumSnapDistance }.first
            ?? partition.stages.lazy.compactMap { $0.proposalID.flatMap { roads[$0]?.maximumSnapDistance } }.first ?? 100
        let preview = try prepareRecallRouteStages(tripID: partition.tripID, movementID: movementID, datasetID: partition.datasetID,
            boundaries: boundaries, maximumSnapDistance: snap, automaticallySelectSources: partition.datasetID == nil)
        guard preview.analysisID == analysisID, preview.stages.count == partition.stages.count else { return nil }
        let choices = try zip(partition.stages, preview.stages).map { old, item in
            RecallRouteStageChoice(stageID: item.id, pathID: try Self.sameRoute(old, in: item, roads: roads, flights: flights, transit: transit))
        }
        // The owner already accepted these stages, their transfers and their route shapes.
        return try acceptRecallRouteStages(preview, choices: choices, reason: reason, allowUnknownTransfers: true,
            allowUncertainFlightGeometry: true, allowWeakTransportGeometry: true)
    }

    /// The new stage's route that is the one the owner chose before, or nil when there is none.
    static func sameRoute(_ old: RecallRouteStageSelection, in item: RecallRouteStagePreviewItem, roads: [UUID: RoadRouteProposal],
        flights: FlightRouteSnapshot, transit: TransitRouteSnapshot) throws -> UUID? {
        guard old.pathID != nil else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        if let proposalID = old.proposalID {
            guard let chosen = roads[proposalID]?.options.first(where: { $0.id == old.pathID })?.path else { return nil }
            return item.proposal?.options.first { option in
                option.path.feasibleUnderProfile == true && option.path.geometry == chosen.geometry && option.path.wayIDs == chosen.wayIDs
            }?.id
        }
        if let chosen = old.transportPath {
            return item.transportPaths.first { path in
                path.feasibleUnderProfile && path.mode == chosen.mode && path.geometry == chosen.geometry && path.wayIDs == chosen.wayIDs
            }?.id
        }
        if let flightID = old.flightProposalID {
            guard let chosen = flights.proposals.first(where: { $0.id == flightID }) else { return nil }
            let geometry = try encoder.encode(chosen.geometry)
            return try item.flightOptions.first { option in
                try option.proposal.evidenceID == chosen.evidenceID && encoder.encode(option.proposal.geometry) == geometry
            }?.id
        }
        if let transitID = old.transitProposalID {
            guard let chosen = transit.proposals.first(where: { $0.id == transitID })?.options.first(where: { $0.id == old.transitOptionID }) else { return nil }
            let legs = try encoder.encode(chosen.legs)
            return try item.transitOptions.first { option in try encoder.encode(option.option.legs) == legs }?.id
        }
        return nil
    }
}
