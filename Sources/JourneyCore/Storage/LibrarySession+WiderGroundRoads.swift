import Foundation

/// An automatic long drive whose road the areas kept along its line cannot join in its time: the ground
/// those areas hold is the photos' rectangle with a main-road margin, so a road that bends farther off the
/// line (around a lake, a bay, a range) is cut in two there, or reached only by a detour far too slow for
/// the photo times. The same wider ground a move the owner gave a drive gets (`proposeOwnerRoad(…pullingFrom:)`)
/// is taken for it from the offline road store, and its road matched once more over it.
extension LibrarySession {
    /// What a widened drive's road is asked under beside its areas (`RoadMatchRequest.ownerNote`): the
    /// widened rules and the areas joined with their main roads only.
    static func widenedRules(mainRoadsOnly: Set<UUID>) -> String {
        RecallRegionalRoadSources.widenedJoinedVersion + RecallRegionalRoadSources.mainRoadsNote(mainRoadsOnly)
    }

    /// The name a store's wider ground is looked for under once per move (`RoadRouteProposal.widenedGroundBuild`).
    public static func widenedGroundBuild(_ store: OfflineRoadStore) -> String {
        store.buildID.isEmpty ? store.osmBase + "|" + store.url.path : store.buildID
    }

    /// Whether a saved automatic drive asks for wider ground: its ends more than a street hop apart at a pace
    /// a road vehicle keeps (faster than a walk, within a drive's bound on the straight line), and the areas
    /// across it either cut the road between its positions, or join them only by a road that does not fit
    /// the photo times and is far longer than the line through them.
    static func wantsWiderGround(_ row: RoadRouteProposal) -> Bool {
        guard row.mode == .driving, !row.isRouteFirst, !row.isPartial, row.hasCurrentTiming,
              let first = row.points.first, let last = row.points.last else { return false }
        let straight = GeoMath.distance(first.coordinate, last.coordinate)
        let seconds = last.timestamp.timeIntervalSince(first.timestamp)
        guard straight > OpenStreetMapAreas.streetHopMeters, seconds > 0,
              straight / seconds > RecallOnlineRoadPlan.walkingMetersPerSecond,
              !RoadRouter.exceedsStraightDistanceTimeBound(row.points, mode: .driving, maximumSnapDistance: row.maximumSnapDistance) else { return false }
        if row.networkDiscontinuity == true { return true }
        guard !row.options.contains(where: { $0.path.feasibleUnderProfile == true }), let shortest = shortestDrawnMeters(row) else { return false }
        return RouteFirstRoads.isWrinkle(roadMeters: shortest, straightMeters: RouteFirstRoads.straightMeters(row.points))
    }

    /// Whether a saved row draws a road that fits its photo times and is no wrinkle of the line through them.
    static func drawsFittingRoad(_ row: RoadRouteProposal) -> Bool {
        guard !row.isPartial else { return false }
        let straight = RouteFirstRoads.straightMeters(row.points)
        return row.options.contains {
            $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2
                && !RouteFirstRoads.isWrinkle(roadMeters: $0.path.distanceMeters, straightMeters: straight)
        }
    }

    /// The moves, in trip order, whose newest automatic drive asks for wider ground (`wantsWiderGround`) and
    /// that were not looked for over the wider ground of the store `build` names yet: moves the owner gave
    /// no mode (기타 included is a mode), not kept by a saved stage or a pinned route, with no road drawn
    /// that fits their time (the journey's slice or any other). Reads only.
    /// `movements` limits it to those moves.
    public func movesWantingWiderGround(tripID: UUID, build: String, movements: Set<UUID>? = nil, readingWholeLibrary: Bool = false) throws -> [UUID] {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical else { return [] }
        let accepted = try acceptedRecallMovementModes(workspace: workspace)
        let preserved = Set(try activeRecallRoutePartitions(workspace: workspace).map(\.movementID))
            .union(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
        // Only a move whose two ends lie far enough apart at a road vehicle's pace has its rows read.
        let byID = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let open = Set(analysis.movements.filter { movement in
            guard accepted[movement.id] == nil, !preserved.contains(movement.id), movements?.contains(movement.id) ?? true,
                  let ends = RecallOnlineRoadPlan.forcedEndpoints(movement.pointIDs.compactMap { byID[$0] }) else { return false }
            let meters = GeoMath.distance(ends.first.coordinate, ends.last.coordinate)
            return meters > OpenStreetMapAreas.streetHopMeters
                && meters / ends.last.timestamp.timeIntervalSince(ends.first.timestamp) > RecallOnlineRoadPlan.walkingMetersPerSecond
        }.map(\.id))
        guard !open.isEmpty else { return [] }
        let rows = try tripRoadProposals(tripID: tripID, analysisID: analysis.id, movements: open, readingWholeLibrary: readingWholeLibrary).filter {
            $0.tripID == tripID && $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
        }
        let byMove = Dictionary(grouping: rows, by: \.movementID)
        let slices = Self.currentRouteFirstRows(rows)
        return analysis.movements.filter { movement in
            guard open.contains(movement.id), let own = byMove[movement.id],
                  !own.contains(where: { $0.widenedGroundBuild == build }),
                  !(slices[movement.id].map(Self.drawsFittingRoad) ?? false),
                  !own.contains(where: { !$0.isRouteFirst && $0.hasCurrentTiming && Self.drawsFittingRoad($0) }),
                  let newest = own.last(where: { $0.mode == .driving && !$0.isRouteFirst && !$0.isPartial && $0.hasCurrentTiming })
            else { return false }
            return Self.wantsWiderGround(newest)
        }.map(\.id)
    }

    /// Looks for the road of one automatic drive that asks for it (`movesWantingWiderGround`; nil for any
    /// other move, which takes nothing) over wider ground: the ring a
    /// quarter of the move wide around its line is taken from the offline road store (`pullOwnerRing`,
    /// within `run`'s cap, nearest the line first; the public server is never asked, whatever `source`
    /// allows), and the drive matched again over the areas across that ring joined, as the owner's drive is
    /// (`RecallRegionalRoadSources.joined(…ownerRingMeters:)`), every photo within the automatic 100 m;
    /// when that road still does not fit, once more with the ring half the move wide. The road is saved as
    /// a whole row of the move, which the map draws (dashed) when it fits the photo times. Returns it when
    /// it does. A move whose ring was read and still gives no fitting road is marked as looked for under
    /// this store, and is not looked for again over it; one whose ring cells were left unread (past the
    /// run's cap, or the store's drive gone) is looked for next time.
    public func proposeWiderGroundRoad(tripID: UUID, movementID: UUID, store: OfflineRoadStore,
                                       run: OwnerPullRun = OwnerPullRun()) async throws -> RoadRouteProposal? {
        try await proposeWiderGroundRoad(tripID: tripID, movementID: movementID, store: store, run: run, source: nil)
    }

    func proposeWiderGroundRoad(tripID: UUID, movementID: UUID, store: OfflineRoadStore, run: OwnerPullRun,
                                source: OpenStreetMapAreaSource?) async throws -> RoadRouteProposal? {
        let build = Self.widenedGroundBuild(store)
        guard try movesWantingWiderGround(tripID: tripID, build: build, movements: [movementID]) == [movementID] else { return nil }
        var found: RoadRouteProposal?, cut = false
        for widened in [false, true] {
            try Task.checkCancellation()
            let pull = try await pullOwnerRing(tripID: tripID, movementID: movementID, store: store, widened: widened, run: run,
                                               automatic: true, source: source)
            // Cells left unread (past the run's cap, or the store's drive gone): looked for again next time.
            if pull.unread > 0 { cut = true }
            // The quarter ring may be kept already (taken for another move): the drive is matched over it all the same.
            guard !widened || pull.added > 0 else { continue }
            try Task.checkCancellation()
            do { found = try matchOverWiderGround(tripID: tripID, movementID: movementID) ?? found }
            catch is CancellationError { throw CancellationError() }
            catch {
                Self.ownerPullLog.info("wider ground road: no match (\(error.localizedDescription, privacy: .public))")
                break
            }
            if found.map(Self.drawsFittingRoad) == true { return found }
        }
        if !cut { try markWiderGround(tripID: tripID, movementID: movementID, build: build) }
        return nil
    }

    /// The drive of an automatic move matched over the stored areas across its widest ring joined, saved
    /// (or the same road saved before for the same areas). Nil when the move is no longer an automatic
    /// drive of the current analysis, or fewer than two areas lie across its ring.
    func matchOverWiderGround(tripID: UUID, movementID: UUID) throws -> RoadRouteProposal? {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical,
                  try acceptedRecallMovementModes(workspace: workspace)[movementID] == nil else { try database.execute("COMMIT"); return nil }
            let existing = try roadProposals(for: [movementID])
            guard let row = existing.last(where: {
                $0.tripID == tripID && $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
                    && $0.mode == .driving && !$0.isRouteFirst && !$0.isPartial && $0.hasCurrentTiming
            }), let first = row.points.first, let last = row.points.last else { try database.execute("COMMIT"); return nil }
            let positions = row.points.map(\.coordinate)
            let datasets = try networkDatasets()
            let ring = OpenStreetMapAreas.ownerRingMargin(GeoMath.distance(first.coordinate, last.coordinate),
                latitude: (first.coordinate.latitude + last.coordinate.latitude) / 2, widened: true)
            let ids = RecallRegionalRoadSources.joined(points: positions,
                areas: RecallRegionalRoadSources.storedAreas(datasets.filter { !unjoinableAreas.contains($0.id) }),
                lead: nil, ownerRingMeters: ring)
            let byID = Dictionary(datasets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let areas = ids.compactMap { byID[$0] }.sorted {
                $0.importedAt == $1.importedAt ? $0.id.uuidString < $1.id.uuidString : $0.importedAt > $1.importedAt
            }
            guard areas.count >= 2, let lead = areas.first else { try database.execute("COMMIT"); return nil }
            let others = Array(areas.dropFirst())
            let mainOnly = Set(areas.filter { RecallRegionalRoadSources.keepsOnlyMainRoads($0, positions: positions) }.map(\.id))
            var verified = Set<UUID>()
            let proposal = try proposeRoadRoute(workspace: workspace, movementID: movementID, source: lead, mode: .driving,
                maximumSnapDistance: 100, includedPointIDs: nil,
                index: try joinedRoad(areas, mode: .driving, positions: positions).index, existing: existing,
                trackConstraints: try PhotoTrackRouteConstraints(observations: workspace.observations),
                verifiedTrackSources: &verified, otherAreas: others, ownerNote: Self.widenedRules(mainRoadsOnly: mainOnly))
            try database.execute("COMMIT")
            return proposal
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Records on the newest automatic drive of a move that its wider ground was looked for under the store
    /// `build` names: rows are only ever added, so it is saved again under a new id saying so.
    func markWiderGround(tripID: UUID, movementID: UUID, build: String) throws {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale,
              let newest = try roadProposals(for: [movementID]).last(where: {
                  $0.tripID == tripID && $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
                      && $0.mode == .driving && !$0.isRouteFirst && !$0.isPartial && $0.hasCurrentTiming
              }), newest.widenedGroundBuild != build else { return }
        var marked = newest
        marked.id = UUID(); marked.widenedGroundBuild = build
        try database.insert(marked, id: marked.id, kind: "roadProposal")
    }
}
