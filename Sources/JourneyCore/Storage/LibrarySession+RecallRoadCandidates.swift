import Foundation

extension LibrarySession {
    /// One valid saved candidate per mode. It does not change the map preview.
    public func recallRoadModeAlternatives(tripID: UUID, displayedProposalID: UUID) throws -> [RecallMapLayer] {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            let changed = LibraryError.temporal(String(localized: "여행 자료가 바뀌었습니다. 지도에서 구간을 다시 선택하세요."))
            guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis,
                  let payload = try database.rows("SELECT payload FROM entities WHERE id=? AND kind='roadProposal'",
                    [.text(displayedProposalID.uuidString)]).first else { throw changed }
            let proposal = try JSONDecoder().decode(RoadRouteProposal.self, from: payload)
            guard proposal.tripID == tripID, proposal.analysisID == analysis.id, proposal.analysisSignature == analysis.inputSignature,
                  analysis.movements.contains(where: { $0.id == proposal.movementID }) else { throw changed }
            let routing = try RoutingSnapshot(datasets: networkDatasets(), proposals: roadProposals(for: [proposal.movementID]),
                reviews: database.entities("roadReview", as: RoadRouteReview.self))
            let result = try recallRoadCandidateLayers(workspace: workspace, coverageInput: (routing, []),
                acceptedModes: try acceptedRecallMovementModes(workspace: workspace), comparisonMovementID: proposal.movementID, includingOtherModes: true)
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func acceptedRecallMovementModes(workspace: TripWorkspace) throws -> [UUID: TravelMode] {
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical else { return [:] }
        let ids = Set(analysis.movements.map(\.id))
        let current = try database.entities("tripReview", as: TripReviewRevision.self).filter {
            $0.analysisID == analysis.id && ids.contains($0.candidateID)
        }
        let latest = Dictionary(current.map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
        // A 기타 move reads `.unknown`: the owner chose, and no road of any mode is drawn or looked for it.
        return latest.compactMapValues(RecallOtherMode.acceptedMode)
    }

    /// Visible preview over real retained network geometry; journals/exports still require a review.
    func recallRoadCandidateLayers(workspace: TripWorkspace, restrictingTo day: TripRecallDay? = nil,
        coverageInput: (routing: RoutingSnapshot, verifiedNetworkIDs: Set<UUID>)? = nil,
        acceptedModes: [UUID: TravelMode], comparisonMovementID: UUID? = nil, includingOtherModes: Bool = false,
        parsedAccess: [RetainedRoadNetworkKey: RoadAccessSummary] = [:],
        automaticChoice: Bool = true, routeFirstFallback: RouteFirstRoads.Fallback = RouteFirstRoads.fallback,
        onUnavailableSource: ((NetworkDataset) -> Void)? = nil, onAccessRestricted: ((UUID) -> Void)? = nil) throws -> [RecallMapLayer] {
        guard !workspace.isAnalysisStale, let analysis = workspace.analysis else { return [] }
        let routing = try coverageInput?.routing ?? routingSnapshot()
        let partitions = try activeRecallRoutePartitions(workspace: workspace)
        let pinnedIDs = Set(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
        let proposals = routing.proposals.filter { proposal in
            !pinnedIDs.contains(proposal.movementID) && proposal.tripID == workspace.revision.trip.id && proposal.analysisID == analysis.id && proposal.analysisSignature == analysis.inputSignature &&
                !partitions.contains(where: { $0.scope.contains(proposal) })
        }
        var trace = SnapshotStepTrace("road candidates")
        let groups = Dictionary(grouping: proposals, by: \.movementID)
        let observations = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let trackConstraints = try PhotoTrackRouteConstraints(observations:workspace.observations)
        // The route-first slice of each movement (or the record that its journey has no confident road):
        // the automatic first choice. It is the newest one saved for this analysis, also after the owner
        // has since chosen a mode or trusted a photo somewhere in the trip: the hop the owner chose for
        // follows the owner's mode below, and the other roads stay until the next computation plans the
        // journeys again. `automaticChoice` off reads the saved roads as they were chosen before there
        // were any slices, for measuring the difference.
        trace.step("proposals \(proposals.count), partitions, pinned, constraints")
        let slices = automaticChoice ? Self.currentRouteFirstRows(proposals) : [:]
        trace.step("route-first rows")
        let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: workspace.revision.trip.timeZoneID); formatter.dateFormat = "yyyy-MM-dd"
        // Texts a candidate carries that only a few values decide, made once each (a localized string costs a lookup, and a day
        // name a date formatter call, on every candidate of a trip).
        var dayNames: [Int: String] = [:]
        func dayText(_ time: Date) -> String {
            let second = Int(time.timeIntervalSinceReferenceDate.rounded(.down))
            if let known = dayNames[second], time.timeIntervalSinceReferenceDate == Double(second) { return known }
            let text = formatter.string(from: time)
            if time.timeIntervalSinceReferenceDate == Double(second) { dayNames[second] = text }
            return text
        }
        var titles: [String: String] = [:]
        func candidateTitle(mode: RoadMode, partial: Bool) -> String {
            let key = "\(mode.rawValue)/\(partial)"
            if let known = titles[key] { return known }
            let modeText: String
            switch mode { case .walking: modeText = String(localized: "도보"); case .cycling: modeText = String(localized: "자전거"); case .driving: modeText = String(localized: "차량") }
            let text = String(localized: "\(String(describing: modeText)) 길찾기 후보 · \(String(describing: partial ? String(localized: "일부 구간 · ") : ""))검토 전")
            titles[key] = text
            return text
        }
        var attributions: [String: String] = [:]
        func attributionText(_ areas: [NetworkDataset]) -> String {
            let key = areas.map(\.attribution).joined(separator: "\u{1}")
            if let known = attributions[key] { return known }
            let text = String(localized: "\(String(describing: areas.map(\.attribution).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " · "))) · 현재 도로망 기반, 실제 경로·이동 수단 미확인")
            attributions[key] = text
            return text
        }
        var result: [RecallMapLayer] = []
        var restrictedWays: [UUID: [RoadMode: Set<Int64>]] = [:]
        var verifiedTrackSources = Set<UUID>()
        var walkingRings: [UUID: Set<Int64>] = [:]
        var unavailableSources = Set<UUID>()
        let movements = analysis.movements.filter { day?.overlaps(start: $0.start, end: $0.end) ?? true }
        // The moves the map draws as a train ride: the itinerary opens them as rides, not on a road.
        let trains = automaticChoice && comparisonMovementID == nil
            ? Set(try recallRailLines(tripID: workspace.revision.trip.id).filter { $0.analysisID == analysis.id && $0.end > $0.start }.map(\.movementID))
            : []
        func roadAttempts(for movement: MovementCandidate) -> RecallRoadAttempts? {
            // Any mode the owner chose (a train, a flight or a ferry too) leaves nothing to guess.
            let guessed = automaticChoice && comparisonMovementID == nil && acceptedModes[movement.id] == nil
                ? Self.guessedRoadMode(for: movement, observations: observations, railLine: trains.contains(movement.id),
                    unused: workspace.unusedModes(from: movement.start, to: movement.end))
                : nil
            return Self.recallRoadAttempts(for: movement, groups: groups, acceptedModes: acceptedModes, routing: routing, slices: slices,
                observations: observations, trackConstraints: trackConstraints, comparisonMovementID: comparisonMovementID,
                includingOtherModes: includingOtherModes, routeFirstFallback: routeFirstFallback, guessedRoadMode: guessed)
        }
        // The roads each movement may try and the photo-track check they are held to are worked out for all
        // movements side by side and taken in order by the loop below; a check's error is kept and thrown
        // when the loop reaches its movement. Reading the areas stays in the loop, in turn.
        var ahead: [RecallRoadAttempts?]? = nil
        trace.step("rail lines, formatter")
        if RoutingTuning.workers > 1 { ahead = try ParallelWork.orderedMap(movements) { roadAttempts(for: $0) } }
        trace.step("road attempts (\(movements.count) movements, \(LazyRoadOptions.decodedFromRows) roads decoded so far)")
        for (index, movement) in movements.enumerated() {
            try Task.checkCancellation()
            let prepared: RecallRoadAttempts?
            if let ahead { prepared = ahead[index] } else { prepared = roadAttempts(for: movement) }
            guard let prepared else { continue }
            let ownerRoadMode = prepared.ownerRoadMode
            let attempts = try prepared.attempts.get()
            var sawRestricted = false, includedModes = Set<RoadMode>()
            // A move the owner has not said how it was travelled is labelled in the itinerary with the mode
            // the app guessed from its speed. When no saved road passes the stricter tests below, a road
            // matched for the movement alone is drawn in a second pass if it is at most twice the line
            // through its photos (`RouteFirstParameters.confidentWrinkleRatio`, the bound a journey's
            // slice is held to), still fits the time between them and does not pivot where no photo is:
            // the road the owner's click on its mode would draw, short of one the photo times rule out.
            // The guessed mode's roads are tried first (`guessedRoadMode`), so the line is of the mode the
            // row names; another walk, drive or ride is drawn only when the guessed mode has none to draw.
            // Between the two, a road of the guessed mode that does not fit the photo times is drawn on the
            // bounds of `RouteFirstRoads.unfittingGuessMinimumMeters`: the shortest, as the owner's click draws it.
            let loosens = automaticChoice && comparisonMovementID == nil && ownerRoadMode == nil
            let guessed = prepared.guessedRoadMode
            // A walk, drive or ride the owner says the day had none of is never guessed for it.
            let ruledOut = loosens ? Set(workspace.unusedModes(from: movement.start, to: movement.end).compactMap(\.recallRoadMode)) : []
            pass: for stage in loosens ? [RecallRoadPass.strict, .guessedMode, .guessedUnfitting, .otherModes] : [.strict] {
                let loose = stage != .strict
                attempt: for tried in attempts {
                    let proposal = tried.proposal, ownerFallback = tried.ownerFallback
                    if tried.unfittingGuess != (stage == .guessedUnfitting) { continue attempt }
                    if loose, proposal.isRouteFirst || ownerFallback { continue attempt }
                    if stage == .guessedMode, proposal.mode != guessed { continue attempt }
                    if stage == .otherModes, proposal.mode == guessed { continue attempt }
                    if loose, ruledOut.contains(proposal.mode) { continue attempt }
                    guard !includedModes.contains(proposal.mode), !unavailableSources.contains(proposal.datasetID),
                          let areas = tried.areas, let source = areas.first,
                          let first = proposal.points.first, let last = proposal.points.last else { continue }
                    // Every area the line comes from must still be there as it was, and each one's access rules hold for it.
                    guard !areas.dropFirst().contains(where: { unavailableSources.contains($0.id) }) else { continue attempt }
                    for area in areas {
                        if restrictedWays[area.id] == nil {
                            do {
                                let key = RetainedRoadNetworkKey(area)
                                if let summary = parsedAccess[key], coverageInput?.verifiedNetworkIDs.contains(area.id) == true {
                                    restrictedWays[area.id] = summary.access
                                    walkingRings[area.id] = summary.walkingRings
                                } else if let cached = restrictedRoadWayCache[key] {
                                    // A known summary needs no read of the area: the geometry comes from the saved
                                    // proposal, and the key carries the area's id, content digest and transport flag.
                                    restrictedWays[area.id] = cached.access
                                    walkingRings[area.id] = cached.walkingRings
                                } else if let saved = RoadAccessDiskCache.read(key, in: roadAccessDirectory) {
                                    if restrictedRoadWayCache.count >= 8 { restrictedRoadWayCache.removeAll() }
                                    restrictedRoadWayCache[key] = saved
                                    restrictedWays[area.id] = saved.access
                                    walkingRings[area.id] = saved.walkingRings
                                } else {
                                    let graph = try network(source: area)
                                    if area.needsCoveragePreparation, coverageInput?.verifiedNetworkIDs.contains(area.id) != true {
                                        // Keep only the small derivative, so opening coverage after the map
                                        // does not parse the same legacy XML a second time.
                                        do { try rememberNetworkExtent(for: key, graph: graph) }
                                        catch is CancellationError { throw CancellationError() }
                                        catch { /* Coverage can report an unavailable extent independently. */ }
                                    }
                                    let summary = RoadAccessSummary(graph)
                                    RoadAccessDiskCache.write(summary, for: key, in: roadAccessDirectory)
                                    if restrictedRoadWayCache.count >= 8 { restrictedRoadWayCache.removeAll() }
                                    restrictedRoadWayCache[key] = (summary.access, summary.walkingRings)
                                    walkingRings[area.id] = summary.walkingRings
                                    restrictedWays[area.id] = summary.access
                                }
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                guard comparisonMovementID != nil || onUnavailableSource != nil else { throw error }
                                onUnavailableSource?(area)
                                unavailableSources.insert(area.id)
                                continue attempt
                            }
                        }
                    }
                    // Ways opened at the ends of an owner's move for this road alone stay closed for every other.
                    let restricted = areas.reduce(into: Set<Int64>()) { $0.formUnion(restrictedWays[$1.id]?[proposal.mode] ?? []) }
                        .subtracting(proposal.openedEndWayIDs ?? [])
                    let rings = areas.reduce(into: Set<Int64>()) { $0.formUnion(walkingRings[$1.id] ?? []) }
                    try verifyRoutingTrackSupport(proposal.supportingTrackPoints ?? [],verified:&verifiedTrackSources)
                    // A wrinkle is never drawn automatically: a road far longer than the line through the
                    // positions it joins. That holds for a journey's slice (a photo that could not be placed
                    // can cut the route by its time far from where it was taken) as for a road matched for
                    // the movement alone. A slice is held to the matcher's own ratio, which its journey and
                    // each leg already passed; a road matched for the movement alone first to the stricter
                    // fallback ratio and, when nothing passes that, to the matcher's ratio (the second pass).
                    // Only a road of the owner's own mode that was matched for the movement, and the roads
                    // the owner compares by hand, are shown as they are.
                    // A stale fix the journey placed by its time recorded an earlier spot of the same drive, so
                    // the line through the records is shorter than the travel; measure through its place.
                    let byTime = Dictionary((proposal.isRouteFirst ? proposal.positionAdjustments ?? [] : []).filter { $0.basis == .timeInterpolated }
                        .map { ($0.observationID, $0.placed) }, uniquingKeysWith: { first, _ in first })
                    let line = proposal.points.map { byTime[$0.id] ?? $0.coordinate }
                    // Its slice may run from the record (the stretch driven since) or from the place: either fits,
                    // but the place only for a road the mode can cover in the time the slice spans. The place
                    // was put on the route by its time, so it says nothing about a road too long for that time.
                    let recordedLine = RouteFirstRoads.straightMeters(proposal.points)
                    let placedLine = zip(line, line.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
                    let began = proposal.routeStart.map { min($0, first.timestamp) } ?? first.timestamp
                    let ceiling: Double = switch proposal.mode {
                    case .walking: RoadRouter.maximumWalkingMetersPerSecond
                    case .cycling: RoadRouter.maximumCyclingMetersPerSecond
                    case .driving: RoadRouter.maximumDrivingMetersPerSecond
                    }
                    func straight(_ option: RoadRouteOption) -> Double {
                        option.path.distanceMeters <= ceiling * last.timestamp.timeIntervalSince(began) ? max(recordedLine, placedLine) : recordedLine
                    }
                    // A vehicle's road of the owner's own mode, a journey's slice too, is judged by its time and not
                    // by the straight line: a drive from a motorway to a kerb round the block is often more than twice
                    // the line. So is a line that walks to or from its road (`AccessLegs`).
                    let keepsWrinkles = (!proposal.isRouteFirst && (!automaticChoice || comparisonMovementID != nil || proposal.mode == ownerRoadMode))
                        || (proposal.mode != .walking && proposal.mode == ownerRoadMode)
                    // A slice is one stretch between two placed photos: held to the bound the matcher holds such a
                    // stretch to, the whole excess however short its line (`RouteFirstParameters.confidentWrinkleRatio`).
                    // Nor, of the automatic choice, a short road that only the move's own ends stand behind and that
                    // pivots where no photo is (`RouteFirstRoads.isUnconfirmedPivot`): its stretch is the photo order.
                    // That holds for a slice too: photos elsewhere on its journey say nothing of this hop's corner.
                    let keepsPivots = !automaticChoice || comparisonMovementID != nil || proposal.mode == ownerRoadMode
                    let photos = proposal.points.map(\.coordinate)
                    let feasible = ownerFallback ? [] : proposal.options.filter {
                        $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2
                            && (keepsWrinkles || $0.path.accessWalk != nil || !RouteFirstRoads.isWrinkle(roadMeters: $0.path.distanceMeters, straightMeters: straight($0),
                                ratio: proposal.isRouteFirst || loose ? RouteFirstParameters.confidentWrinkleRatio : RouteFirstRoads.fallbackWrinkleRatio,
                                floor: proposal.isRouteFirst ? RouteFirstParameters.wrinkleExcess : RouteFirstParameters.wrinkleExcessFloor))
                            && (keepsPivots || !RouteFirstRoads.isUnconfirmedPivot($0.path.geometry, photos: photos))
                    }
                    let chosen = ownerFallback
                        ? proposal.options.filter { $0.path.geometry.count >= 2 && restricted.isDisjoint(with: $0.path.wayIDs) }
                            .min { $0.path.distanceMeters < $1.path.distanceMeters }
                        : tried.unfittingGuess
                        // Only a pace the mode can keep: a jump faster than any drive is a position, not a journey.
                        ? (recordedLine < RouteFirstRoads.unfittingGuessMinimumMeters
                            || recordedLine > ceiling * max(1, last.timestamp.timeIntervalSince(began)) ? nil : proposal.options.filter {
                            $0.path.geometry.count >= 2 && restricted.isDisjoint(with: $0.path.wayIDs)
                                && $0.path.distanceMeters <= RouteFirstRoads.fallbackWrinkleRatio * recordedLine
                                && !RouteFirstRoads.isUnconfirmedPivot($0.path.geometry, photos: photos)
                        }.min { $0.path.distanceMeters < $1.path.distanceMeters })
                        : feasible.first(where: { restricted.isDisjoint(with: $0.path.wayIDs) })
                    guard let option = chosen else {
                        sawRestricted = sawRestricted || !feasible.isEmpty
                        continue
                    }
                    for coordinate in option.path.geometry { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
                    let startDay = dayText(began), endDay = dayText(last.timestamp.addingTimeInterval(-0.001))
                    result.append(RecallMapLayer(id: "candidate:\(proposal.id):\(option.id)", dayKey: startDay == endDay ? startDay : nil,
                        start: began, end: last.timestamp, geometry: option.path.geometry, observationIDs: proposal.points.map(\.id),
                        kind: .unreviewedHypothesis, title: candidateTitle(mode: proposal.mode, partial: proposal.isPartial),
                        attribution: attributionText(areas),
                        licenseURL: source.licenseURL,
                        roadProposalID: proposal.id, roadMode: proposal.mode, movementID: proposal.movementID,
                        roadTiming: .init(distanceMeters: option.path.distanceMeters, minimumSeconds: option.path.minimumDurationUnderProfile,
                            repeatedDirectedEdges: option.path.repeatedDirectedEdgeCount, pace: RoadPaceEvidence(path: option.path, points: proposal.points), pedestrianMatch: option.pedestrianMatch,
                            needsWalkwayCheck: proposal.mode == .walking && !proposal.isPartial &&
                                (option.pedestrianMatch == nil || (option.pedestrianMatch == .unresolvedRing && !proposal.requestSignature.hasSuffix(":" + PedestrianRoadProfile.version))) &&
                                !rings.isDisjoint(with: option.path.wayIDs),
                            walkingMapParts: proposal.mode == .walking ? PedestrianRoadProfile.mapParts(geometry: option.path.geometry,
                                wayIDs: option.path.wayIDs, rings: rings) : nil,
                            snapDistances: option.snaps.count == proposal.points.count ? option.snaps.map(\.distanceMeters) : [],
                            walkwayComparison: option.walkwayComparison, walkwayAnchorConflict: option.walkwayAnchorConflict,
                            accessWalk: option.path.accessWalk), roadSourceTitle: source.title,
                        ownerChoseMode: ownerRoadMode != nil && proposal.mode == ownerRoadMode))
                    sawRestricted = false
                    // The first road drawn ends every pass; a later pass runs only when the ones before drew nothing.
                    if comparisonMovementID == nil { break pass }
                    includedModes.insert(proposal.mode)
                }
            }
            if sawRestricted { onAccessRestricted?(movement.id) }
        }
        trace.step("candidates drawn (\(result.count))")
        return result
    }

    /// A saved road `recallRoadCandidateLayers` may try for a movement, in the order it tries them.
    /// `areas` (its own area first) is nil when the road fails a check that needs no area read: its
    /// photos, timing, the track support, or an area no longer there as it was.
    struct RecallRoadAttempt {
        let proposal: RoadRouteProposal
        let ownerFallback: Bool
        /// A road of the guessed mode tried, in its own pass, whether or not it fits the photo times.
        var unfittingGuess = false
        let areas: [NetworkDataset]?
    }

    /// What the loop of `recallRoadCandidateLayers` works out for a movement before any area is read;
    /// the error of the photo-track check is kept for the loop to throw at that movement.
    struct RecallRoadAttempts {
        let ownerRoadMode: RoadMode?
        /// The walk, drive or ride the app guessed for a move the owner has not chosen a mode for.
        var guessedRoadMode: RoadMode? = nil
        let attempts: Result<[RecallRoadAttempt], Error>
    }

    /// The passes `recallRoadCandidateLayers` makes over a movement's roads: the strict tests first; then,
    /// for a move the owner has not chosen a mode for, the looser ones, the guessed mode's roads before the others.
    enum RecallRoadPass { case strict, guessedMode, guessedUnfitting, otherModes }

    /// The walk, drive or ride the itinerary opens a move with when the owner has not said how it was
    /// travelled (`RecallOnlineRoadPlan.openingMode` from its speed), when that mode is among the move's
    /// own alternatives and not ruled out for the day. Nil for an unknown interval (a flight or a long gap
    /// as often as a road) and for a train ride. The plan's opening also reads photo scenes, the water and
    /// the walks it joins, which the map's roads do not wait for, so on those rare moves the two can
    /// differ; the row then names the mode of the line drawn.
    static func guessedRoadMode(for movement: MovementCandidate, observations: [UUID: TrackObservation], railLine: Bool,
                                unused: Set<TravelMode>) -> RoadMode? {
        guard movement.kind == .movement else { return nil }
        let points = movement.pointIDs.compactMap { observations[$0] }.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
        guard points.count >= 2 else { return nil }
        let meters = zip(points, points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate) }
        let mode = RecallOnlineRoadPlan.openingMode(railLine: railLine, scenes: [], meters: meters,
            seconds: max(1, movement.end.timeIntervalSince(movement.start)), walkable: movement.modeAlternatives.contains(.walking),
            gap: false, unused: unused)
        guard movement.modeAlternatives.contains(mode), !unused.contains(mode) else { return nil }
        return mode.recallRoadMode
    }

    /// The roads a movement may try, or nil when the loop passes the movement by. It reads only the
    /// values it is given, so movements can be worked out side by side.
    static func recallRoadAttempts(for movement: MovementCandidate, groups: [UUID: [RoadRouteProposal]], acceptedModes: [UUID: TravelMode],
        routing: RoutingSnapshot, slices: [UUID: RoadRouteProposal], observations: [UUID: TrackObservation],
        trackConstraints: PhotoTrackRouteConstraints, comparisonMovementID: UUID?, includingOtherModes: Bool,
        routeFirstFallback: RouteFirstRoads.Fallback, guessedRoadMode: RoadMode? = nil) -> RecallRoadAttempts? {
        guard comparisonMovementID == nil || comparisonMovementID == movement.id else { return nil }
        guard let values = groups[movement.id] else { return nil }
        let acceptedMode = acceptedModes[movement.id]
        // A reviewed choice takes priority over all unreviewed mode alternatives for that interval.
        if values.contains(where: { $0.hasCurrentTiming && $0.matchesMovementMode(acceptedMode) && routing.review(for: $0.id)?.pathID != nil }) { return nil }
        // The owner's mode overrides the photo times: its saved road is drawn even when it does not fit them.
        let ownerRoadMode = acceptedMode?.recallRoadMode
        let slice = slices[movement.id]
        let possible = values.filter {
            // Of the route-first rows only the movement's current slice is a choice; the others have
            // been replaced or taken back.
            if $0.isRouteFirst, $0.id != slice?.id { return false }
            // Where the journey has no confident road and nothing is to stand in for it, only the
            // owner's own mode still draws an earlier road.
            if !$0.isRouteFirst, routeFirstFallback == .nothing, slice?.options.isEmpty == true, $0.mode != ownerRoadMode { return false }
            return $0.hasCurrentTiming && (includingOtherModes || $0.matchesMovementMode(acceptedMode)) &&
                routing.review(for: $0.id) == nil && ($0.hasFeasibleOption ||
                    ($0.mode == ownerRoadMode && $0.options.contains(where: { $0.path.geometry.count >= 2 })))
        }
            .sorted { a, b in
                func rank(_ mode: RoadMode) -> Int { switch mode { case .walking: 0; case .cycling: 1; case .driving: 2 } }
                // A drive the owner chose that walks to or from its road comes before the journey's slice,
                // which cannot reach the photo off the road.
                func walksToRoad(_ proposal: RoadRouteProposal) -> Bool {
                    !proposal.isRouteFirst && proposal.mode == ownerRoadMode && proposal.options.contains { $0.path.accessWalk != nil }
                }
                if walksToRoad(a) != walksToRoad(b) { return walksToRoad(a) }
                // The journey's slice before any road matched for the movement alone.
                if a.isRouteFirst != b.isRouteFirst { return a.isRouteFirst }
                // Coverage comes before the mode tie-breaker: a short walk preview
                // should not hide a usable candidate for the entire interval.
                if a.isPartial != b.isPartial { return !a.isPartial }
                if rank(a.mode) != rank(b.mode) { return rank(a.mode) < rank(b.mode) }
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.id.uuidString < b.id.uuidString
            }
        // The roads of the guessed mode matched for the movement alone, shortest first, for the pass that
        // draws one that does not fit the photo times (`RouteFirstRoads.unfittingGuessMinimumMeters`).
        let guessed = ownerRoadMode == nil ? guessedRoadMode : nil
        let late = values.filter { proposal in
            let line = RouteFirstRoads.straightMeters(proposal.points)
            guard let guessed, proposal.mode == guessed, !proposal.isRouteFirst, proposal.hasCurrentTiming,
                  routing.review(for: proposal.id) == nil, line >= RouteFirstRoads.unfittingGuessMinimumMeters,
                  proposal.options.contains(where: { $0.path.geometry.count >= 2 && $0.path.distanceMeters <= RouteFirstRoads.fallbackWrinkleRatio * line })
            else { return false }
            return !(routeFirstFallback == .nothing && slice?.options.isEmpty == true)
        }.sorted { a, b in
            if a.isPartial != b.isPartial { return !a.isPartial }
            let x = Self.shortestDrawnMeters(a) ?? .infinity, y = Self.shortestDrawnMeters(b) ?? .infinity
            return x == y ? a.id.uuidString < b.id.uuidString : x < y
        }
        guard !possible.isEmpty || !late.isEmpty else { return nil }
        let attempts: Result<[RecallRoadAttempt], Error> = Result { () throws -> [RecallRoadAttempt] in
            let baseIDs = Set(movement.pointIDs)
            let selection = try trackConstraints.select(photoPoints:movement.pointIDs.compactMap { observations[$0] })
            let permittedIDs = baseIDs.union(selection.points.map(\.id))
            // Every road that fits the photo times is tried before any saved road of the owner's mode that
            // does not, so the fallback is drawn only when no fitting line of that mode could be.
            // Of those, the shortest road first: when no road of the owner's mode fits, the least wrong one is drawn.
            let unfitting = possible.filter { $0.mode == ownerRoadMode && !$0.isRouteFirst }.enumerated().sorted { a, b in
                if a.element.isPartial != b.element.isPartial { return !a.element.isPartial }
                let x = Self.shortestDrawnMeters(a.element) ?? .infinity, y = Self.shortestDrawnMeters(b.element) ?? .infinity
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element)
            return (possible.map { ($0, false, false) } + unfitting.map { ($0, true, false) } + late.map { ($0, false, true) }).map { pair -> RecallRoadAttempt in
                let (proposal, ownerFallback, unfittingGuess) = pair
                func foundAreas() -> [NetworkDataset]? {
                    guard let first = proposal.points.first, let last = proposal.points.last,
                          first.timestamp < last.timestamp,
                          proposal.points.allSatisfy({ observations[$0.id] == $0 }),
                          Set(proposal.points.map(\.id)).isSubset(of: permittedIDs),
                          (proposal.supportingTrackPoints ?? []) == selection.supportingTrackPoints,
                          proposal.isPartial || selection.unknownReason == nil,
                          let source = routing.datasets.first(where: { $0.id == proposal.datasetID && $0.contentDigest == proposal.datasetDigest }) else { return nil }
                    var areas = [source]
                    for other in proposal.otherAreas ?? [] {
                        guard let found = routing.datasets.first(where: { $0.id == other.id && $0.contentDigest == other.digest }) else { return nil }
                        areas.append(found)
                    }
                    return areas
                }
                return RecallRoadAttempt(proposal: proposal, ownerFallback: ownerFallback, unfittingGuess: unfittingGuess, areas: foundAreas())
            }
        }
        return RecallRoadAttempts(ownerRoadMode: ownerRoadMode, guessedRoadMode: ownerRoadMode == nil ? guessedRoadMode : nil, attempts: attempts)
    }
}

extension RoadRouteProposal {
    /// A whole-movement correction governs standalone road paths. Explicit stages use their own modes.
    func matchesMovementMode(_ selected: TravelMode?) -> Bool {
        selected.map { $0.recallRoadMode == mode } ?? true
    }
}

extension TravelMode {
    var recallRoadMode: RoadMode? {
        switch self {
        case .walking: .walking
        case .cycling: .cycling
        case .road: .driving
        case .unknown, .rail, .flight, .ferry: nil
        }
    }
}
