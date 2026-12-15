import Foundation

extension LibrarySession {
    /// Called in the analysis write transaction. Only complete road results
    /// outside the requested day or independent of the edited photo can survive a new analysis.
    /// A move the owner gave a mode goes along too, with the road found for that mode: the mode follows
    /// it (`carryOwnerRouteChoices`), and its road is not taken off the map until it is found again.
    /// Moves of `skipping` (of the new analysis) are left alone. Returns the moves of the new analysis
    /// that `previous` has as they are, whether or not they had a road to carry.
    @discardableResult
    func carryUnchangedRecallRoads(workspace: TripWorkspace, previous: TripAnalysis,
                                   analysis: TripAnalysis, outside day: TripRecallDay?, excludingPhotos photoIDs: Set<UUID>,
                                   skipping: Set<UUID> = [], width: Int = RoutingTuning.workers) throws -> Set<UUID> {
        let trip = workspace.revision.trip
        let historical: TripWorkspace
        do { historical = try tripWorkspace(tripID: trip.id, analysisID: previous.id) }
        catch is CancellationError { throw CancellationError() }
        catch { return [] } // Unavailable historical evidence cannot be reused.
        let oldTrip = historical.revision.trip
        // The trip's photos may differ (one was taken out): each movement below is kept only when
        // every one of its own points and photos is unchanged.
        guard oldTrip.start == trip.start, oldTrip.end == trip.end,
              oldTrip.timeZoneID == trip.timeZoneID,
              historical.intervals == workspace.intervals else { return [] }
        let oldPoints = Dictionary(uniqueKeysWithValues: historical.observations.map { ($0.id, $0) })
        let newPoints = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let oldPhotos = Dictionary(uniqueKeysWithValues: previous.photos.map { ($0.id, $0) })
        let newPhotos = Dictionary(uniqueKeysWithValues: analysis.photos.map { ($0.id, $0) })
        let photoPoints = Dictionary(grouping: workspace.observations.filter { $0.origin.isPhotoEvidence }, by: \.sourcePath)
        func remap(_ point: TrackObservation) -> TrackObservation? {
            guard oldPoints[point.id] == point else { return nil }
            if !point.origin.isPhotoEvidence { return newPoints[point.id] == point ? point : nil }
            let fields = point.sourcePath.split(separator: "/")
            guard fields.count == 3, fields[0] == "photos", let photoID = UUID(uuidString: String(fields[1])),
                  let oldPhoto = oldPhotos[photoID], newPhotos[photoID] == oldPhoto,
                  let matches = photoPoints[point.sourcePath], matches.count == 1, let fresh = matches.first,
                  fresh.segmentID == point.segmentID, fresh.timestamp == point.timestamp,
                  fresh.coordinate == point.coordinate, fresh.accuracyMeters == point.accuracyMeters,
                  fresh.origin == point.origin else { return nil }
            return fresh
        }
        // Stages and pinned routes are carried with their own rows. A move the owner gave a mode (or took
        // the mode back from) is not set aside: its road was found for the same positions, and the map
        // kept losing it, with the roads of every such move of the trip, until each was looked for again.
        let protected = Set(try recallRoutePartitions(tripID: trip.id).filter { $0.analysisID == previous.id }.map(\.movementID))
            .union(try recallPinnedRouteHistory(tripID: trip.id).filter { $0.analysisID == previous.id }.map(\.movementID))
        let byPoints = Dictionary(grouping: analysis.movements, by: \.pointIDs)
        var matches: [UUID: MovementCandidate] = [:], same = Set<UUID>()
        let excluded: Set<UUID> = photoIDs.reduce(into: []) { excluded, id in
            let (direct, shared) = PhotoRouteUsage.linkedPointIDs(id, analysis: previous, observations: historical.observations)
            excluded.formUnion(direct); excluded.formUnion(shared)
        }
        for old in previous.movements {
            try Task.checkCancellation()
            let currentIDs = old.pointIDs.compactMap { oldPoints[$0].flatMap(remap)?.id }
            guard currentIDs.count == old.pointIDs.count, let found = byPoints[currentIDs],
                  found.count == 1, let current = found.first,
                  current.start == old.start, current.end == old.end, current.kind == old.kind,
                  current.method == old.method, current.modeAlternatives == old.modeAlternatives else { continue }
            same.insert(current.id)
            guard !protected.contains(old.id), day?.overlaps(start: old.start, end: old.end) != true,
                  excluded.isDisjoint(with: old.pointIDs), !skipping.contains(current.id) else { continue }
            matches[old.id] = current
        }
        guard !matches.isEmpty else { return same }
        let proposals = try roadProposals(for: Set(matches.keys))
        var latestReviews: [UUID: RoadRouteReview] = [:]
        for review in try database.entities("roadReview", as: RoadRouteReview.self) { latestReviews[review.proposalID] = review }
        let sources = Dictionary(uniqueKeysWithValues: try networkDatasets().map { ($0.id, $0) })
        let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
        var sourceValidity: [UUID: Bool] = [:], verifiedTracks = Set<UUID>()
        var selections: [UUID: PhotoTrackRouteConstraints.Selection] = [:]
        let trusted = try trustedRecordedPhotoIDs(tripID: trip.id)
        // A journey's slice goes along with its unchanged movement too, as the slice it is, so a change
        // to one day or one photo does not take the other days' roads off the map. Only the newest of a
        // movement: an older one was replaced or taken back. The next whole computation plans the
        // journeys again and replaces what no longer holds.
        let slices = Self.currentRouteFirstRows(proposals.filter {
            $0.tripID == trip.id && $0.analysisID == previous.id && $0.analysisSignature == previous.inputSignature
        })
        let carried = proposals.filter { old in
            old.tripID == trip.id && old.analysisID == previous.id && (!old.isRouteFirst || slices[old.movementID]?.id == old.id) &&
            old.analysisSignature == previous.inputSignature && !old.isPartial && old.hasCurrentTiming && old.unknownReason == nil &&
            // A road that does not fit the photo times is still drawn (the owner's mode, or the guessed one).
            old.options.contains(where: { $0.path.feasibleUnderProfile == true || $0.path.geometry.count >= 2 })
        }
        // An old proposal whose own points, support and photo selection still hold: what remains is
        // whether its road file is still as kept, its track sources, and the checks of `carry`.
        typealias Candidate = (old: RoadRouteProposal, movement: MovementCandidate, source: NetworkDataset,
                               points: [TrackObservation], support: [TrackObservation])
        func candidate(_ old: RoadRouteProposal) throws -> Candidate? {
            guard let movement = matches[old.movementID], let source = sources[old.datasetID],
                  source.contentDigest == old.datasetDigest else { return nil }
            let points = old.points.compactMap(remap)
            guard points.count == old.points.count, !points.contains(where: TripAnalyzer.isUncertainPhotoCorrection) else { return nil }
            let support = old.supportingTrackPoints ?? []
            guard support.compactMap(remap) == support else { return nil }
            let selection: PhotoTrackRouteConstraints.Selection
            if let cached = selections[movement.id] { selection = cached }
            else {
                selection = try constraints.select(photoPoints: movement.pointIDs.compactMap { newPoints[$0] })
                selections[movement.id] = selection
            }
            guard selection.unknownReason == nil, selection.points == points,
                  selection.supportingTrackPoints == support else { return nil }
            return (old, movement, source, points, support)
        }
        func carry(_ candidate: Candidate) throws {
            let (old, movement, source, points, support) = candidate
            do { try verifyRoutingTrackSupport(points.filter { $0.origin.isTrackEvidence } + support, verified: &verifiedTracks) }
            catch is CancellationError { throw CancellationError() }
            catch { return }
            // A road that moved a position off the wrong way goes along with its moves, each named by
            // the position as the new analysis has it. Not when the owner trusts such a photo as
            // recorded since: that road is matched again from the recorded position.
            // A slice keeps every place with its basis: the map leaves out a photo the owner trusts
            // when it draws the slice (`RouteFirstRoads.places`), and the slice itself is still the road.
            var moves: [RoadPositionAdjustment]?
            if let adjustments = old.positionAdjustments {
                let current = adjustments.compactMap { move -> RoadPositionAdjustment? in
                    guard let position = old.points.firstIndex(where: { $0.id == move.observationID }),
                          old.isRouteFirst || RoadSideCorrection.isMovable(points[position], trustedPhotoIDs: trusted) else { return nil }
                    return RoadPositionAdjustment(observationID: points[position].id, recorded: move.recorded, placed: move.placed, basis: move.basis,
                        reason: move.reason)
                }
                guard current.count == adjustments.count else { return }
                moves = current
            }
            // A slice that begins where the movement before it ended holds the stretch between as well. It
            // goes along with its time only while that stretch is as it was: outside what was recalculated,
            // the movement before still ending there, no movement holding it, and its positions unchanged.
            if let routeStart = old.routeStart {
                func inside(_ point: TrackObservation) -> Bool {
                    point.origin != .timelineDerived && point.timestamp > routeStart && point.timestamp < movement.start
                }
                let before = historical.observations.filter(inside)
                guard day?.overlaps(start: routeStart, end: movement.start) != true,
                      analysis.movements.contains(where: { $0.end == routeStart }),
                      !analysis.movements.contains(where: { $0.id != movement.id && $0.start < movement.start && $0.end > routeStart }),
                      excluded.isDisjoint(with: before.map(\.id)), before.allSatisfy({ remap($0) != nil }),
                      workspace.observations.filter(inside).count == before.count else { return }
            }
            let oldReview = latestReviews[old.id]
            if let reviewed = oldReview?.pathID,
               !old.options.contains(where: { $0.id == reviewed && $0.path.feasibleUnderProfile == true }) { return }
            var retained = RoadRouteProposal(id: UUID(), tripID: trip.id, analysisID: analysis.id,
                analysisSignature: analysis.inputSignature, movementID: movement.id, datasetID: source.id,
                datasetDigest: source.contentDigest, mode: old.mode, maximumSnapDistance: old.maximumSnapDistance,
                requestSignature: old.isRouteFirst ? old.requestSignature : "unchanged-road:\(old.id.uuidString)", points: points, isPartial: false,
                options: old.options, unknownReason: nil, createdAt: old.createdAt)
            retained.supportingTrackPoints = old.supportingTrackPoints
            retained.carriedFromProposalID = old.id
            retained.drivingTimingVersion = old.drivingTimingVersion
            retained.positionAdjustments = moves
            retained.routeStart = old.routeStart
            retained.otherAreas = old.otherAreas
            retained.joinedAreasVersion = old.joinedAreasVersion
            // What the map and the owner's search read off the road: the rules it was found under, the
            // ways opened at its ends, and what an owner's road was asked under.
            retained.nodeRulesVersion = old.nodeRulesVersion
            retained.openedEndWayIDs = old.openedEndWayIDs
            retained.ownerRequestDigest = old.ownerRequestDigest
            retained.widenedGroundBuild = old.widenedGroundBuild
            try database.insert(retained, id: retained.id, kind: "roadProposal")
            if let oldReview {
                var review = RoadRouteReview(id: UUID(), proposalID: retained.id, pathID: oldReview.pathID,
                    reason: oldReview.reason, createdAt: oldReview.createdAt, supersedesID: nil)
                review.carriedFromReviewID = oldReview.id
                try database.insert(review, id: review.id, kind: "roadReview")
            }
        }
        if width <= 1 {
            for old in carried {
                try Task.checkCancellation()
                guard let candidate = try candidate(old) else { continue }
                let source = candidate.source
                if sourceValidity[source.id] == nil {
                    do { _ = try rawNetwork(source: source); sourceValidity[source.id] = true }
                    catch is CancellationError { throw CancellationError() }
                    catch { sourceValidity[source.id] = false }
                }
                guard sourceValidity[source.id] == true else { continue }
                try carry(candidate)
            }
            return same
        }
        // Side by side: the proposals are taken through the checks that read nothing in turn, as above,
        // up to the first that throws; the road files they reach are then read in turn and their digests
        // worked out side by side; then each is carried in turn, its road file noted as verified where one
        // at a time first read it, so the same rows are written in the same order and the same error comes
        // out first.
        var candidates: [Candidate] = [], stopped: Error? = nil
        for old in carried {
            do {
                try Task.checkCancellation()
                if let candidate = try candidate(old) { candidates.append(candidate) }
            } catch { stopped = error; break }
        }
        var reached = Set<UUID>(), firstReached: [NetworkDataset] = []
        for candidate in candidates where reached.insert(candidate.source.id).inserted { firstReached.append(candidate.source) }
        let bytesMatch = try networkBytesMatch(firstReached, width: width)
        var noted = Set<UUID>()
        for candidate in candidates {
            try Task.checkCancellation()
            let valid = bytesMatch[candidate.source.id] == true
            if noted.insert(candidate.source.id).inserted, valid { noteBytesVerified(RetainedRoadNetworkKey(candidate.source)) }
            guard valid else { continue }
            try carry(candidate)
        }
        if let stopped { throw stopped }
        return same
    }
}
