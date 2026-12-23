import Foundation
#if canImport(os)
import os
#endif

extension LibrarySession {
    /// Read-only preparation over all retained regional extracts. No source lookup,
    /// route proposal, review or original-photo change happens here. `movementID` limits it to one move.
    public func prepareRegionalRecallRoadRouting(tripID: UUID, preferredDatasetID: UUID? = nil,
        restrictingTo day: TripRecallDay? = nil, usingPhoto photoID: UUID?, movementID: UUID? = nil) throws -> RecallRegionalRoadRoutingPlan {
        try prepareRegionalRecallRoadRouting(tripID: tripID, preferredDatasetID: preferredDatasetID, restrictingTo: day,
            usingPhotos: photoID.map { [$0] } ?? [], movementID: movementID)
    }

    /// `photoIDs` limits it to the moves into and out of those photos, together; `movements` to those moves.
    public func prepareRegionalRecallRoadRouting(tripID: UUID, preferredDatasetID: UUID? = nil,
        restrictingTo day: TripRecallDay? = nil, usingPhotos photoIDs: Set<UUID> = [], movementID: UUID? = nil,
        movements: Set<UUID>? = nil) throws -> RecallRegionalRoadRoutingPlan {
        try database.execute("BEGIN DEFERRED")
        do {
            var trace = SnapshotStepTrace("regionalplan")
            let workspace = try tripWorkspace(tripID: tripID)
            trace.step("workspace")
            let plan = try recallRoadRoutingPlan(workspace: workspace)
            trace.step("road routing plan (\(plan.tasks.count) tasks)")
            guard let analysis = workspace.analysis else { throw LibraryError.temporal(String(localized: "먼저 이동 구간을 분석하세요.")) }
            let datasets = try networkDatasets()
            // Road data fetched area by area runs to hundreds of sets for a library of several trips.
            guard datasets.count <= 4096, Set(datasets.map(\.id)).count == datasets.count else { throw LibraryError.temporal(String(localized: "받아 둔 도로 자료가 너무 많습니다. 설정에서 지도 자료를 정리한 뒤 다시 시도하세요.")) }
            let partitions = try activeRecallRoutePartitions(workspace: workspace)
            let pinned = try activeRecallPinnedRoutes(workspace: workspace)
            let preserved = Set(partitions.map(\.movementID)).union(pinned.map(\.movementID))
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            trace.step("datasets \(datasets.count), partitions, pinned")
            let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
            var extents: [UUID: NetworkCoverageExtent] = [:], warnings: [String] = []
            var verified = Set<UUID>(), missing = Set<UUID>(), blocked = Set<UUID>()
            var sourcesByMovement: [UUID: [UUID]] = [:]
            if !photoIDs.isEmpty {
                guard day == nil, photoIDs.isSubset(of: workspace.revision.trip.photoIDs) else { throw AIPhotoError.invalidContext }
            }
            let photoScope: Set<UUID>? = photoIDs.isEmpty ? nil : photoIDs.reduce(into: []) { scope, id in
                scope.formUnion(PhotoRouteUsage(photoID: id, in: workspace).intervals.map(\.id))
            }
            let scopedIDs = photoScope
                ?? movementID.map { Set([$0]) } ?? movements ?? day.map { day in
                Set(analysis.movements.filter { day.overlaps(start: $0.start, end: $0.end) }.map(\.id))
            }
            let eligible = Set(plan.tasks.map(\.movementID)).subtracting(preserved)
                .filter { scopedIDs?.contains($0) ?? true }
            var routable: [(movement: MovementCandidate, points: [TrackObservation])] = []
            for movement in analysis.movements where eligible.contains(movement.id) {
                try Task.checkCancellation()
                let base = movement.pointIDs.compactMap { byID[$0] }
                let selection = try constraints.select(photoPoints: base)
                if selection.unknownReason != nil { blocked.insert(movement.id); continue }
                let points = selection.points.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
                do { _ = try RecallRouteStageInput(points: points) }
                catch is CancellationError { throw CancellationError() }
                catch { blocked.insert(movement.id); continue }
                try verifyRoutingTrackSupport(points.filter { $0.origin.isTrackEvidence } + selection.supportingTrackPoints, verified: &verified)
                routable.append((movement, points))
            }
            trace.step("routable moves \(routable.count)")
            // An area whose saved bounds hold none of the moves answers none of them, and is not read: checking every
            // kept area's bytes would read the whole road cache, that of every other trip too.
            let skipped = Set(datasets.filter { dataset in
                guard let stored = dataset.coverageExtentV1, stored.isUsable else { return false }
                return !routable.contains(where: { $0.points.allSatisfy { stored.contains($0.coordinate) } })
            }.map(\.id))
            // The areas' bytes are checked side by side first; each one's own check below then finds it done.
            if !routable.isEmpty { try checkNetworkBytesAhead(datasets.filter { !skipped.contains($0.id) }) }
            trace.step("bytes checked ahead (\(datasets.count - skipped.count) of \(datasets.count) areas)")
            for dataset in datasets where !routable.isEmpty {
                try Task.checkCancellation()
                if skipped.contains(dataset.id) { continue }
                do { extents[dataset.id] = try roadNetworkExtent(dataset: dataset) }
                catch is CancellationError { throw CancellationError() }
                catch { unjoinableAreas.insert(dataset.id); warnings.append(Self.unreadableRoadWarning(dataset, error)) }
            }
            trace.step("extents")
            func ranked(_ a: NetworkDataset, _ b: NetworkDataset) -> Bool {
                let first = a.id == preferredDatasetID, second = b.id == preferredDatasetID
                if first != second { return first }
                return a.importedAt == b.importedAt ? a.id.uuidString < b.id.uuidString : a.importedAt > b.importedAt
            }
            // A long hop may be matched over every stored area across its rectangle joined, named by the
            // area it would be matched on alone (or, held by none alone, the first of them in order).
            // An area that could not be read is joined to none.
            // A whole trip's joined areas are checked too before one is named, those skipped above among them: an
            // area found unreadable is taken out and the hops are joined again without it.
            var stored = RecallRegionalRoadSources.storedAreas(datasets.filter { !unjoinableAreas.contains($0.id) })
            var toCheck = scopedIDs == nil && !routable.isEmpty ? skipped : []
            while !toCheck.isEmpty {
                var named = Set<UUID>()
                for (_, points) in routable {
                    try Task.checkCancellation()
                    let lead = try RecallRegionalRoadSources.candidates(points: points, datasets: datasets,
                        verifiedExtents: extents, preferredDatasetID: preferredDatasetID).first
                    named.formUnion(RecallRegionalRoadSources.joined(points: points.map(\.coordinate), areas: stored, lead: lead))
                }
                let wanted = datasets.filter { toCheck.contains($0.id) && named.contains($0.id) }
                toCheck.subtract(wanted.map(\.id))
                try checkNetworkBytesAhead(wanted)
                var unreadable = false
                for dataset in wanted {
                    try Task.checkCancellation()
                    do { extents[dataset.id] = try roadNetworkExtent(dataset: dataset) }
                    catch is CancellationError { throw CancellationError() }
                    catch { unreadable = true; unjoinableAreas.insert(dataset.id); warnings.append(Self.unreadableRoadWarning(dataset, error)) }
                }
                guard unreadable else { break }
                stored = RecallRegionalRoadSources.storedAreas(datasets.filter { !unjoinableAreas.contains($0.id) })
            }
            trace.step("joined areas checked")
            let byDataset = Dictionary(datasets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var joinedByMovement: [UUID: [UUID]] = [:], joinedFirst = Set<UUID>()
            for (movement, points) in routable {
                try Task.checkCancellation()
                var sources = try RecallRegionalRoadSources.candidates(points: points, datasets: datasets,
                    verifiedExtents: extents, preferredDatasetID: preferredDatasetID)
                let joined = RecallRegionalRoadSources.joined(points: points.map(\.coordinate), areas: stored, lead: sources.first)
                let alone = !sources.isEmpty
                if sources.isEmpty, let lead = joined.compactMap({ byDataset[$0] }).sorted(by: ranked).first { sources = [lead.id] }
                if !joined.isEmpty, let lead = sources.first {
                    joinedByMovement[movement.id] = [lead] + joined.filter { $0 != lead }
                    if !alone { joinedFirst.insert(movement.id) }
                }
                if sources.isEmpty { missing.insert(movement.id) }
                else { sourcesByMovement[movement.id] = sources }
            }
            trace.step("sources per move")
            // All tasks share the same source priority, so process each dataset once
            // and reuse its mode indexes. Other covering sources remain retry choices.
            let leads = Set(joinedByMovement.values.compactMap(\.first))
            let order = datasets.filter { extents[$0.id] != nil || leads.contains($0.id) }.sorted(by: ranked).map(\.id)
            let assignments = plan.tasks.compactMap { task -> RecallRegionalRoadRoutingPlan.Assignment? in
                sourcesByMovement[task.movementID].map {
                    var assignment = RecallRegionalRoadRoutingPlan.Assignment(task: task, datasetIDs: $0)
                    assignment.joinedDatasetIDs = joinedByMovement[task.movementID] ?? []
                    assignment.matchesJoinedFirst = joinedFirst.contains(task.movementID)
                    return assignment
                }
            }
            let result = RecallRegionalRoadRoutingPlan(tripID: tripID, tripRevisionID: workspace.revision.id,
                analysisID: analysis.id, analysisSignature: analysis.inputSignature, assignments: assignments, datasetOrder: order,
                missingNetworkMovementIDs: missing, evidenceBlockedMovementIDs: blocked, preservedMovementIDs: preserved,
                skipped: plan.skipped.filter { scopedIDs?.contains($0.movementID) ?? true }, warnings: warnings,
                datasetDigests: Dictionary(uniqueKeysWithValues: datasets.map { ($0.id, $0.contentDigest) }),
                partitionIDs: Set(partitions.map(\.id)), pinnedRevisionIDs: Set(pinned.map(\.id)))
            try Task.checkCancellation()
            try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private static func unreadableRoadWarning(_ dataset: NetworkDataset, _ error: any Error) -> String {
        String(localized: "도로 자료 ‘\(String(describing: dataset.title))’를 검증하지 못해 제외했습니다. \(String(describing: error.localizedDescription))")
    }

    /// Every bounded slice rechecks the prepared scope before writing candidates.
    /// A newly saved manual partition invalidates this batch rather than rerouting it.
    /// With `joining` false, every hop is matched on this area alone (a trial of one file).
    public func proposeRegionalRecallRoadRoutes(plan: RecallRegionalRoadRoutingPlan, datasetID: UUID,
        tasks: [RecallRoadRoutingTask], joining: Bool = true) throws -> [RoadRouteProposal] {
        try Task.checkCancellation()
        var timing = RoadMatchTiming.Lap()
        // Serialize snapshot validation and proposal writes with other library sessions.
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: plan.tripID)
            guard !workspace.isAnalysisStale, !workspace.isHistorical, workspace.revision.id == plan.tripRevisionID,
                  workspace.analysis?.id == plan.analysisID, workspace.analysis?.inputSignature == plan.analysisSignature,
                  Set(try activeRecallRoutePartitions(workspace: workspace).map(\.id)) == plan.partitionIDs,
                  Set(try activeRecallPinnedRoutes(workspace: workspace).map(\.id)) == plan.pinnedRevisionIDs,
                  let digest = plan.datasetDigests[datasetID],
                  try networkDatasets().contains(where: { $0.id == datasetID && $0.contentDigest == digest }) else {
                throw LibraryError.temporal(String(localized: "분석·도로 자료·검토한 이동 단계가 바뀌었습니다. 기존 결과는 유지됩니다. 최신 자료로 다시 계산하세요."))
            }
            let permitted = Set(plan.assignments.filter { $0.datasetIDs.contains(datasetID) }.map { $0.task.id })
            guard tasks.allSatisfy({ permitted.contains($0.id) }) else {
                throw LibraryError.temporal(String(localized: "이 구간에 맞는 것으로 확인한 지역 자료만 사용할 수 있습니다."))
            }
            // A long hop named by this area is matched over the areas across its rectangle joined: first
            // when no area alone holds it, else when its road on this area alone does not fit the photo
            // times or is a wrinkle (the road may leave the area and come back where it was cut off).
            var joined: [String: (areas: [UUID], first: Bool)] = [:]
            for assignment in plan.assignments where joining && assignment.datasetIDs.first == datasetID && assignment.joinedDatasetIDs.count > 1 {
                joined[assignment.task.id] = (assignment.joinedDatasetIDs, assignment.matchesJoinedFirst)
            }
            // A task the current plan no longer has is left out here, as the matching leaves it out.
            let current = try permittedRecallRoadTasks(workspace: workspace)
            let asked = tasks.filter { current.contains($0.id) }
            let kept = try networkDatasets()
            var found: [String: RoadRouteProposal] = [:]
            timing.lap("checks (workspace, datasets, plan)")
            let alone = asked.filter { joined[$0.id]?.first != true }
            for offset in stride(from: 0, to: alone.count, by: Self.roadBatchLimit) {
                let slice = Array(alone[offset..<min(offset + Self.roadBatchLimit, alone.count)])
                // Route from the same workspace already checked inside this transaction.
                for (task, proposal) in zip(slice, try proposeRecallRoadRoutes(workspace: workspace, datasetID: datasetID, tasks: slice)) {
                    found[task.id] = proposal
                }
            }
            timing.lap("alone (\(alone.count) tasks)")
            // A hop no road can join in its photo times (the straight line alone is too fast) is not matched
            // again: no area would give it a road that fits. A road of the owner's mode for it is looked for
            // over the joined areas by `proposeOwnerRoad`.
            // A hop matched over the joined areas first has no road yet: it is measured on the positions the
            // plan routes it through, the move's photos less those set aside as stale or weak.
            var positions: [UUID: [TrackObservation]] = [:]
            var selecting: (constraints: PhotoTrackRouteConstraints, byID: [UUID: TrackObservation])?
            func mayFit(_ task: RecallRoadRoutingTask) throws -> Bool {
                if let points = found[task.id]?.points { return !RoadRouter.exceedsStraightDistanceTimeBound(points, mode: task.mode, maximumSnapDistance: 100) }
                if positions[task.movementID] == nil {
                    if selecting == nil {
                        selecting = (try PhotoTrackRouteConstraints(observations: workspace.observations),
                            Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
                    }
                    guard let selecting, let movement = workspace.analysis?.movements.first(where: { $0.id == task.movementID }) else { return false }
                    let selection = try selecting.constraints.select(photoPoints: movement.pointIDs.compactMap { selecting.byID[$0] })
                    positions[task.movementID] = selection.points.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
                }
                return !RoadRouter.exceedsStraightDistanceTimeBound(positions[task.movementID] ?? [], mode: task.mode, maximumSnapDistance: 100)
            }
            var groups: [(areas: [UUID], tasks: [RecallRoadRoutingTask])] = []
            for task in asked {
                guard let areas = joined[task.id]?.areas, found[task.id].map(Self.wantsJoinedAreas) ?? true, try mayFit(task) else { continue }
                if let index = groups.firstIndex(where: { $0.areas == areas }) { groups[index].tasks.append(task) }
                else { groups.append((areas, [task])) }
            }
            for group in groups {
                let others = try group.areas.dropFirst().filter { !unjoinableAreas.contains($0) }.map { id -> NetworkDataset in
                    guard let digest = plan.datasetDigests[id], let area = kept.first(where: { $0.id == id && $0.contentDigest == digest }) else {
                        throw LibraryError.temporal(String(localized: "분석·도로 자료·검토한 이동 단계가 바뀌었습니다. 기존 결과는 유지됩니다. 최신 자료로 다시 계산하세요."))
                    }
                    return area
                }
                // When another area of the group cannot be read, a hop matched on this area alone keeps that
                // road, and one no area alone holds is matched on this one as before.
                let routed: [RoadRouteProposal]
                if others.isEmpty { routed = [] } else {
                    do { routed = try proposeRecallRoadRoutes(workspace: workspace, datasetID: datasetID, tasks: group.tasks, joining: others) }
                    catch is CancellationError { throw CancellationError() }
                    catch where others.contains(where: { unjoinableAreas.contains($0.id) }) { routed = [] }
                }
                let unmatched = routed.isEmpty ? group.tasks.filter { found[$0.id] == nil } : []
                if !unmatched.isEmpty {
                    for (task, proposal) in zip(unmatched, try proposeRecallRoadRoutes(workspace: workspace, datasetID: datasetID, tasks: unmatched)) {
                        found[task.id] = proposal
                    }
                }
                for (task, proposal) in zip(group.tasks, routed) {
                    found[task.id] = found[task.id].map { Self.better($0, proposal) } ?? proposal
                }
            }
            let proposals = tasks.compactMap { found[$0.id] }
            timing.lap("joined (\(groups.count) groups)")
            try Task.checkCancellation()
            try parseRoadsAhead(plan: plan, after: datasetID)
            timing.lap("parse ahead call")
            try database.execute("COMMIT")
            timing.lap("commit")
            return proposals
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Finds the road of one move with the walk, drive or ride the owner saved for it, on this Mac in the
    /// areas the library keeps, and saves it as a road guess, which every later open draws (dashed). A
    /// move the road plan routes is matched through its photos, area by area, until one area connects
    /// it in the photo times; a move the plan leaves out (a jump too fast for roads, a thin record) has
    /// its two ends joined instead, and a move it routes without drawing is matched again through all its
    /// photos, each within `ownerEndSnapRadii` of a road. Nothing is fetched or sent. Nil when no saved
    /// mode is a road, no area reaches every joined photo or none connects them: the move keeps its line.
    public func proposeOwnerRoad(tripID: UUID, movementID: UUID) async throws -> RoadRouteProposal? {
        // What the owner asked of the library meanwhile (opening a day's record) runs first. Only here,
        // before the plan is read: after it, a write in between would leave the plan stale.
        await Task.yield()
        let plan = try prepareRegionalRecallRoadRouting(tripID: tripID, movementID: movementID)
        // A drive whose photo stands off the roads a car may use, on a footway, ends (or starts) with a walk.
        if let walked = try proposeOwnerAccessRoad(tripID: tripID, movementID: movementID, plan: plan) { return walked }
        var fallback: RoadRouteProposal?
        func keep(_ proposal: RoadRouteProposal) -> Bool {
            if proposal.options.contains(where: { $0.path.feasibleUnderProfile == true }) { return true }
            // The owner's mode is drawn even when it does not fit the photo times (the map does the same):
            // the shortest road of the areas tried, as the map draws the shortest of them.
            if let length = Self.shortestDrawnMeters(proposal), fallback.flatMap(Self.shortestDrawnMeters).map({ length < $0 }) ?? true {
                fallback = proposal
            }
            return false
        }
        // Photos too far apart for the mode in their time make every area's road too slow, so once one
        // source drew it the others are not read (a forced hop the plan skipped for its time is one). A
        // long hop's first source is every area across it joined, which holds every road of each one.
        func settled(_ proposal: RoadRouteProposal) -> Bool {
            fallback != nil && RoadRouter.exceedsStraightDistanceTimeBound(proposal.points, mode: proposal.mode,
                maximumSnapDistance: proposal.maximumSnapDistance)
        }
        let assignments = plan.assignments.filter { $0.task.movementID == movementID }
        for assignment in assignments {
            for datasetID in assignment.datasetIDs {
                try Task.checkCancellation()
                guard let proposal = try proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: [assignment.task]).first else { continue }
                if keep(proposal) { return proposal }
                if settled(proposal) { return fallback }
            }
        }
        // A move the plan routes but could not draw (no area holds every photo within 100 m of its roads,
        // or none reached them) is tried again below, through all its photos at the wider radii.
        let skip = plan.skipped.first(where: { $0.movementID == movementID })?.reason
        // A move whose record the plan cannot route as it is (a photo with a stated error of more than
        // 200 m, which no photo-by-photo match takes as a position) is joined by its two ends below.
        let blocked = plan.evidenceBlockedMovementIDs.contains(movementID)
        guard fallback == nil, skip != nil || blocked || !assignments.isEmpty || plan.missingNetworkMovementIDs.contains(movementID) else { return fallback }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            guard !workspace.isAnalysisStale, !workspace.isHistorical, workspace.revision.id == plan.tripRevisionID,
                  let analysis = workspace.analysis, analysis.id == plan.analysisID,
                  let movement = analysis.movements.first(where: { $0.id == movementID }),
                  let mode = try acceptedRecallMovementModes(workspace: workspace)[movementID]?.recallRoadMode else {
                try database.execute("COMMIT"); return nil
            }
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            let points = movement.pointIDs.compactMap { byID[$0] }
            let joinable = skip.map { RecallOnlineRoadPlan.acceptsForcedMode(points: points, pointCount: movement.pointIDs.count, skip: $0) }
                ?? (points.count == movement.pointIDs.count && !points.contains(where: { $0.origin.isTrackEvidence || $0.origin == .timelineDerived || $0.coordinate.isNullIsland }))
            guard joinable, let ends = RecallOnlineRoadPlan.forcedEndpoints(points) else { try database.execute("COMMIT"); return nil }
            // A move the plan leaves out is joined by its two ends alone. A move it routes keeps every photo
            // on the way, so its road never runs past a photo it does not reach.
            let joined: [TrackObservation] = skip == nil && !blocked
                ? points.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
                : [ends.first, ends.last]
            let steps = Self.ownerEndSnapSteps(ends.first.coordinate, ends.last.coordinate,
                firstError: ends.first.accuracyMeters, lastError: ends.last.accuracyMeters)
            let widest = steps.map(\.widest).max() ?? 100
            /// Each joined photo's radius in a step: its own for either end, the step's for the rest.
            func limits(_ step: OwnerSnapStep) -> [UUID: Double] {
                var radii = Dictionary(joined.map { ($0.id, step.radius) }, uniquingKeysWith: { first, _ in first })
                radii[ends.first.id] = step.first; radii[ends.last.id] = step.last
                return radii
            }
            let trackConstraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
            var verifiedTrackSources = Set<UUID>()
            let existing = try roadProposals(for: [movementID])
            let datasets = try networkDatasets()
            let covering = datasets.filter { dataset in
                // Saved bounds first, so an area far from the move is not read.
                if let stored = dataset.coverageExtentV1, stored.isUsable,
                   !(stored.contains(ends.first.coordinate, marginMeters: widest) && stored.contains(ends.last.coordinate, marginMeters: widest)) { return false }
                guard let extent = try? roadNetworkExtent(dataset: dataset) else { return false }
                return extent.contains(ends.first.coordinate, marginMeters: widest) && extent.contains(ends.last.coordinate, marginMeters: widest)
            }.sorted { $0.importedAt == $1.importedAt ? $0.id.uuidString < $1.id.uuidString : $0.importedAt > $1.importedAt }
            // A long hop is tried first over every area across its rectangle joined, named by the first
            // area that holds both its ends (or, held by none alone, the newest of them).
            let areasByID = Dictionary(datasets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Over the move's widest ring: the areas pulled for it when the road could not be joined (`proposeOwnerRoad(…pullingFrom:)`).
            let ring = OpenStreetMapAreas.ownerRingMargin(GeoMath.distance(ends.first.coordinate, ends.last.coordinate),
                latitude: (ends.first.coordinate.latitude + ends.last.coordinate.latitude) / 2, widened: true)
            let acrossIDs = RecallRegionalRoadSources.joined(points: joined.map(\.coordinate), areas: RecallRegionalRoadSources.storedAreas(datasets.filter { !unjoinableAreas.contains($0.id) }),
                lead: covering.first?.id, marginMeters: widest, ownerRingMeters: ring)
            let across: [NetworkDataset] = acrossIDs.compactMap { areasByID[$0] }
            let newestAcross = across.sorted { (a: NetworkDataset, b: NetworkDataset) -> Bool in
                a.importedAt == b.importedAt ? a.id.uuidString < b.id.uuidString : a.importedAt > b.importedAt
            }.first
            var sources: [(source: NetworkDataset, others: [NetworkDataset])] = []
            if let lead = covering.first ?? newestAcross, !across.isEmpty { sources.append((lead, across.filter { $0.id != lead.id })) }
            sources += covering.map { ($0, []) }
            var found: RoadRouteProposal?
            /// The road of this area at the nearest radius at which every joined photo reaches one of its
            /// roads, or at the next radius when that one snaps a photo onto a piece of road cut off from the
            /// rest (a parking loop, a closed access road): saved, or nil when no radius reaches every photo.
            func attempt(_ source: NetworkDataset, _ others: [NetworkDataset], _ index: NetworkSnapper.Index,
                         mainRoadsOnly: Set<UUID>, openedEnds: Bool = false, openedWays: Set<Int64> = []) throws -> RoadRouteProposal? {
                let reaching = steps.filter { step in
                    let radii = limits(step)
                    return (try? index.attach(joined.map(\.coordinate), maximumDistance: step.widest,
                        limits: joined.map { radii[$0.id] ?? step.radius }))?.snaps.allSatisfy { !$0.isEmpty } == true
                }
                for (offset, step) in reaching.enumerated() {
                    var proposal = try proposeRoadRoute(workspace: workspace, movementID: movementID, source: source, mode: mode,
                        maximumSnapDistance: step.widest, includedPointIDs: joined.map(\.id),
                        index: index, existing: existing,
                        trackConstraints: trackConstraints, verifiedTrackSources: &verifiedTrackSources, persist: false,
                        acceptingUncertainEnds: true, otherAreas: others, ownerNote: Self.ownerRules(mainRoadsOnly: mainRoadsOnly, openedEnds: openedEnds),
                        snapLimits: limits(step))
                    if offset < reaching.count - 1, Self.shortestDrawnMeters(proposal) == nil, proposal.networkDiscontinuity == true { continue }
                    if !existing.contains(where: { $0.id == proposal.id }) {
                        let used = Set(proposal.options.flatMap(\.path.wayIDs)).intersection(openedWays)
                        if !used.isEmpty { proposal.openedEndWayIDs = used.sorted() }
                        try database.insert(proposal, id: proposal.id, kind: "roadProposal")
                    }
                    return proposal
                }
                return nil
            }
            for (source, others) in sources {
                try Task.checkCancellation()
                // An area that cannot be read or indexed is passed, as one that does not reach the photos.
                let index: NetworkSnapper.Index, graph: RoadNetwork, mainOnly: Set<UUID>
                if others.isEmpty {
                    guard let read = try? network(source: source),
                          let single = try? roadSnapIndex(source: source, graph: read, mode: mode) else { continue }
                    index = single; graph = read; mainOnly = []
                } else {
                    // Each area's access summary is kept as it is read (`joinedRoadSnapIndex`).
                    guard let held = try? joinedRoad([source] + others, mode: mode, positions: joined.map(\.coordinate)) else { continue }
                    index = held.index; graph = held.network; mainOnly = held.mainRoadsOnly
                }
                var proposal: RoadRouteProposal?
                do {
                    proposal = try attempt(source, others, index, mainRoadsOnly: mainOnly)
                    // A drive whose road is cut off at an end by ways closed to cars without a permit or to
                    // the public (the access road of a site, a private drive) is looked for once more with
                    // those ways open near its two ends only, never along the way between them. The index of
                    // that network is this hop's own and is not kept for any other.
                    if mode == .driving, proposal.map({ Self.shortestDrawnMeters($0) == nil && $0.networkDiscontinuity == true }) ?? true,
                       let opened = RoadNetwork.openingRestrictedAccess(graph, near: [ends.first.coordinate, ends.last.coordinate],
                           within: Self.ownerOpenEndMeters(ends.first.coordinate, ends.last.coordinate), mode: mode),
                       let openedIndex = try? NetworkSnapper.Index(network: opened.network, mode: mode, selection: .componentCoverage),
                       let again = try attempt(source, others, openedIndex, mainRoadsOnly: mainOnly, openedEnds: true, openedWays: opened.ways),
                       Self.shortestDrawnMeters(again) != nil {
                        proposal = again
                    }
                } catch is CancellationError { throw CancellationError() }
                // Ends the router refuses (a Timeline place, a wide position mid-move) fail the same way in every area.
                catch { break }
                guard let proposal else { continue }
                if others.isEmpty { rememberRoadAccess(source: source, graph: graph) }
                if keep(proposal) { found = proposal; break }
                if settled(proposal) { break }
            }
            try database.execute("COMMIT")
            return found ?? fallback
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// The drive the owner chose for a move, with a walk at an end whose photo stands far from every road a
    /// car may use but beside a way open on foot (`AccessLegs`): searched before the drive alone, whose
    /// road would stop at the kerb nearest the photo and leave the rest to a straight line. Saved as a road
    /// guess (dashed, like any other) when the walk and the drive fit the time between the photos, and
    /// every photo between lies beside the line. Whatever the outcome, the move gets a row under the
    /// current rules (an empty one when no walk was wanted or none fitted), so it is not looked for again
    /// on every open (`movesMissingOwnerRoad`). Nil when no walk is drawn: the move is looked for as before.
    func proposeOwnerAccessRoad(tripID: UUID, movementID: UUID, plan: RecallRegionalRoadRoutingPlan) throws -> RoadRouteProposal? {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            guard !workspace.isAnalysisStale, !workspace.isHistorical, workspace.revision.id == plan.tripRevisionID,
                  let analysis = workspace.analysis, analysis.id == plan.analysisID,
                  let movement = analysis.movements.first(where: { $0.id == movementID }),
                  try acceptedRecallMovementModes(workspace: workspace)[movementID]?.recallRoadMode == .driving,
                  !plan.preservedMovementIDs.contains(movementID) else {
                try database.execute("COMMIT"); return nil
            }
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            let points = movement.pointIDs.compactMap { byID[$0] }.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
            let datasets = try networkDatasets()
            var found: RoadRouteProposal?, outcome = "not-wanted"
            var sources: [(source: NetworkDataset, others: [NetworkDataset])] = []
            // A move no walk can be looked for in (`accessLegsApply`) is recorded as such below, so it is not
            // looked for again on every open.
            if let ends = Self.accessLegsApply(points: points, pointCount: movement.pointIDs.count) {
                let seconds = ends.last.timestamp.timeIntervalSince(ends.first.timestamp)
                let between = points.filter { $0.id != ends.first.id && $0.id != ends.last.id }
                let margin = AccessLegs.neighbourhoodMeters
                // Areas of every street first (only they hold the ways open on foot a walk takes), each kind newest first.
                func mainRoadsOnly(_ dataset: NetworkDataset) -> Bool {
                    dataset.title.hasPrefix(Self.autoMainTitle) || dataset.title.hasPrefix(Self.autoFerriesTitle)
                }
                let covering = datasets.filter { dataset in
                    if let stored = dataset.coverageExtentV1, stored.isUsable,
                       !(stored.contains(ends.first.coordinate, marginMeters: margin) && stored.contains(ends.last.coordinate, marginMeters: margin)) { return false }
                    guard let extent = try? roadNetworkExtent(dataset: dataset) else { return false }
                    return extent.contains(ends.first.coordinate) && extent.contains(ends.last.coordinate)
                }.sorted {
                    (mainRoadsOnly($0) ? 1 : 0, -$0.importedAt.timeIntervalSinceReferenceDate, $0.id.uuidString)
                        < (mainRoadsOnly($1) ? 1 : 0, -$1.importedAt.timeIntervalSinceReferenceDate, $1.id.uuidString)
                }
                let areasByID = Dictionary(datasets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let acrossIDs = RecallRegionalRoadSources.joined(points: points.map(\.coordinate),
                    areas: RecallRegionalRoadSources.storedAreas(datasets.filter { !unjoinableAreas.contains($0.id) }), lead: covering.first?.id, marginMeters: margin)
                let across = acrossIDs.compactMap { areasByID[$0] }
                if let lead = covering.first ?? across.first, across.count > 1 { sources.append((lead, across.filter { $0.id != lead.id })) }
                sources += covering.map { ($0, []) }
                // Two areas that reach both ends are read at most; one that reaches an end neither on foot
                // nor by road (`AccessLegs.Outcome.notReached`) is not counted.
                var reaching = 0
                for (source, others) in sources {
                    try Task.checkCancellation()
                    if others.isEmpty, reaching >= 2 { break }
                    let index: NetworkSnapper.Index
                    if others.isEmpty {
                        guard let read = try? network(source: source), let single = try? roadSnapIndex(source: source, graph: read, mode: .driving) else { continue }
                        index = single
                        rememberRoadAccess(source: source, graph: read)
                    } else {
                        guard let held = try? joinedRoad([source] + others, mode: .driving, positions: points.map(\.coordinate)) else { continue }
                        index = held.index
                    }
                    let result = try AccessLegs.plan(vehicleIndex: index, vehicleNavigator: index.sharedNavigator(), from: ends.first.coordinate,
                        to: ends.last.coordinate, availableSeconds: seconds,
                        vehicleSnapMeters: Self.ownerEndSnapRadii(ends.first.coordinate, ends.last.coordinate).max() ?? 100)
                    if others.isEmpty, result != .notReached { reaching += 1 }
                    guard case .planned(let walked) = result else {
                        if result == .unfit { outcome = "unfit" }
                        // Neither end wants a walk in the area that holds the move: the drive alone is looked for.
                        if result == .notWanted {
                            if outcome == "not-reached" { outcome = "not-wanted" }
                            break
                        }
                        // An area that reaches an end neither on foot nor by road says nothing of its walk: the next is read.
                        if result == .notReached, outcome == "not-wanted" { outcome = "not-reached" }
                        continue
                    }
                    // The photos between must lie beside the line, or it runs where they were not.
                    let line = walked.geometry
                    guard between.allSatisfy({ AccessLegs.distance(from: $0.coordinate, to: line) <= AccessLegs.walkingSnapMeters }) else {
                        outcome = "unfit"; continue
                    }
                    var path = NetworkPath(id: UUID(), mode: .driving, waypointNodeIDs: [], nodeIDs: [], wayIDs: walked.driveWayIDs,
                        geometry: line, distanceMeters: walked.distanceMeters, matchingCost: walked.seconds,
                        minimumDurationUnderProfile: walked.seconds, minimumLegDurations: [], feasibleUnderProfile: true,
                        method: AccessLegs.version + ": a walk to or from the road a car may stop on, and the drive between",
                        assumptions: ["Walked at \(AccessLegs.walkingMetersPerSecond) m/s on ways open on foot, at most \(Int(AccessLegs.farthestWalkMeters)) m at an end.",
                                      "Neither the place the traveller got in or out nor the time is recorded: both are inferred."])
                    path.accessWalk = .init(startMeters: walked.drawnStartWalkMeters, endMeters: walked.drawnEndWalkMeters)
                    var proposal = RoadRouteProposal(id: UUID(), tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
                        movementID: movementID, datasetID: source.id, datasetDigest: source.contentDigest, mode: .driving,
                        maximumSnapDistance: AccessLegs.farthestWalkMeters,
                        requestSignature: AccessLegs.version + "|" + ([source] + others).map(\.contentDigest).joined(separator: ","),
                        points: points, isPartial: false, options: [RoadRouteOption(path: path, snaps: [])], unknownReason: nil, createdAt: Date())
                    proposal.drivingTimingVersion = DrivingTimingProfile.version
                    proposal.nodeRulesVersion = NetworkAccess.nodeRulesVersion
                    proposal.joinedAreasVersion = RecallRegionalRoadSources.ownerJoinedVersion
                    proposal.accessLegsVersion = AccessLegs.version
                    if !others.isEmpty { proposal.otherAreas = others.map { .init(id: $0.id, digest: $0.contentDigest) } }
                    found = proposal
                    break
                }
            } else { outcome = "not-applicable" }
            // A search that finds what is saved already writes nothing over it.
            let saved = try roadProposals(for: [movementID]).filter {
                $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature && $0.accessLegsVersion == AccessLegs.version
            }
            if let walked = found {
                if let same = saved.last(where: { $0.requestSignature == walked.requestSignature && $0.points == walked.points
                        && $0.options.map(\.path.geometry) == walked.options.map(\.path.geometry) }) {
                    found = same
                } else {
                    try database.insert(walked, id: walked.id, kind: "roadProposal")
                }
            } else if !saved.contains(where: { $0.options.isEmpty && $0.requestSignature == AccessLegs.version + "|" + outcome }),
                      let source = sources.first?.source ?? datasets.first {
                // The record that walks were looked for under these rules, with no road.
                var marker = RoadRouteProposal(id: UUID(), tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
                    movementID: movementID, datasetID: source.id, datasetDigest: source.contentDigest, mode: .driving,
                    maximumSnapDistance: AccessLegs.farthestWalkMeters, requestSignature: AccessLegs.version + "|" + outcome,
                    points: points, isPartial: false, options: [], unknownReason: nil, createdAt: Date())
                marker.drivingTimingVersion = DrivingTimingProfile.version
                marker.nodeRulesVersion = NetworkAccess.nodeRulesVersion
                marker.accessLegsVersion = AccessLegs.version
                try database.insert(marker, id: marker.id, kind: "roadProposal")
            }
            try database.execute("COMMIT")
            return found
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// One run of looking for the owners' roads with ground pulled from the offline road store (one move
    /// saved, or every move of a trip on open): the cells whose read failed are not read again in it, and
    /// at most `mostCells` cells are pulled in it across all its moves.
    public final class OwnerPullRun: @unchecked Sendable {
        let mostCells: Int
        var pulled = 0, skipped = 0
        var failed = Set<OpenStreetMapAreas.Box>()
        public init(mostCells: Int = LibrarySession.mostOwnerPullCellsPerRun) { self.mostCells = mostCells }
    }
    /// The most ring cells one run takes from the store across all its moves.
    public static let mostOwnerPullCellsPerRun = 120
    static let ownerPullLog = Logger(subsystem: AppIdentity.logSubsystem, category: "routing")

    /// `proposeOwnerRoad`, and when it draws no road because the areas kept do not join its ends (the road
    /// network is cut between them, or no area reaches them) and the offline road store holds ground the
    /// library lacks around the move (its main roads within `OpenStreetMapAreas.ownerRingMargin` of the line
    /// between its ends), that ground is taken from the store at once, nearest the line first and no more
    /// than one join can use (`RecallRegionalRoadSources.maximumJoinedNodes`), kept as areas like any other,
    /// and the road is looked for once more. Nothing is sent anywhere: the public server is never asked
    /// here. A search that stopped at its work limit, or an end no road comes near, takes nothing. When the
    /// road still cannot be joined, the ring half the move wide is taken the same way and the road looked
    /// for once more. Without a store, or with nothing new to take, it is `proposeOwnerRoad` alone. Within
    /// `run`, a cell whose read failed is not read again and no more than its cap of cells is taken. When
    /// the road still draws nothing while ring cells of the store were left unread (past the run's cap,
    /// unreadable, or the search stopped), its row says so, and the move is looked for again on the next
    /// open (`movesMissingOwnerRoad`); a move whose ring was read whole and still cannot be joined is not.
    public func proposeOwnerRoad(tripID: UUID, movementID: UUID, pullingFrom store: OfflineRoadStore?,
                                 run: OwnerPullRun = OwnerPullRun()) async throws -> RoadRouteProposal? {
        var unread = 0, pulling = false
        do {
            var found = try await proposeOwnerRoad(tripID: tripID, movementID: movementID)
            // The ring a quarter of the move wide first, then once more half of it, when the road still could not be joined.
            for widened in [false, true] {
                guard found.flatMap(Self.shortestDrawnMeters) == nil, let store,
                      try ownerRoadWantsGround(tripID: tripID, movementID: movementID) else { break }
                pulling = true
                let pull = try await pullOwnerRing(tripID: tripID, movementID: movementID, store: store, widened: widened, run: run)
                unread += pull.unread
                guard pull.added > 0 else { continue }
                try Task.checkCancellation()
                found = try await proposeOwnerRoad(tripID: tripID, movementID: movementID) ?? found
            }
            if store != nil, found.flatMap(Self.shortestDrawnMeters) == nil {
                try markOwnerGround(tripID: tripID, movementID: movementID, unread: unread > 0)
            }
            return found
        } catch {
            // Stopped while its ring was being taken (the trip left, the drive gone): looked for again.
            if pulling { try? markOwnerGround(tripID: tripID, movementID: movementID, unread: true) }
            throw error
        }
    }

    /// Records on the newest owner's row of a move that draws no road whether ring cells of the store were
    /// left unread for it (`RoadRouteProposal.ownerGroundUnread`). Rows are only ever added: when the newest
    /// already says the same, nothing is written; otherwise it is saved again under a new id saying so.
    func markOwnerGround(tripID: UUID, movementID: UUID, unread: Bool) throws {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, let mode = try acceptedRecallMovementModes(workspace: workspace)[movementID]?.recallRoadMode,
              let newest = try roadProposals(for: [movementID]).last(where: {
                  $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature && $0.mode == mode && !$0.isRouteFirst
                      && $0.joinedAreasVersion == RecallRegionalRoadSources.ownerJoinedVersion
              }), Self.shortestDrawnMeters(newest) == nil, (newest.ownerGroundUnread == true) != unread else { return }
        var marked = newest
        marked.id = UUID(); marked.ownerGroundUnread = unread ? true : nil
        try database.insert(marked, id: marked.id, kind: "roadProposal")
    }

    /// Takes the ring cells of a move (`ownerRoadAreasToPull`) from the store, a few at a time, until one
    /// join's worth of nodes, the run's cap or the library's most areas. Returns the areas kept, and the
    /// cells of the ring left unread: past the run's cap, or unreadable in this run.
    /// `automatic`: for a move the owner gave no mode (`proposeWiderGroundRoads`). `source` is where the cells
    /// are read: the store alone, whatever it allows, as the public server is never asked here.
    func pullOwnerRing(tripID: UUID, movementID: UUID, store: OfflineRoadStore, widened: Bool, run: OwnerPullRun,
                       automatic: Bool = false, source: OpenStreetMapAreaSource? = nil) async throws -> (added: Int, unread: Int) {
        let ring = try ownerRoadAreasToPull(tripID: tripID, movementID: movementID, store: store, widened: widened, automatic: automatic)
        let areas = ring.filter { !run.failed.contains($0.box) }
        var source = source ?? OpenStreetMapAreaSource(store: store, allowsPublicServer: false)
        source.store = store; source.allowsPublicServer = false
        var added = 0, nodes = 0, offset = 0, unread = ring.count - areas.count
        while offset < areas.count {
            try Task.checkCancellation()
            let before = try networkDatasets()
            let room = run.mostCells - run.pulled
            guard room > 0 else {
                run.skipped += areas.count - offset; unread += areas.count - offset
                Self.ownerPullLog.info("owner road pull: run cap of \(run.mostCells, privacy: .public) cells reached, \(areas.count - offset, privacy: .public) cells of this move skipped")
                break
            }
            let batch = Array(areas[offset..<min(offset + min(Self.ownerPullBatch, room), areas.count)])
            offset += batch.count
            // The library's areas stay well within what a road search reads (`prepareRegionalRecallRoadRouting`).
            guard before.count + batch.count <= Self.mostKeptAreasForPulls else { break }
            run.pulled += batch.count
            added += try await fetchOpenStreetMapAreas(batch, source: source).added
            // A cell neither kept nor remembered as answered could not be read: not read again in this run.
            let failed = try uncoveredAreas(batch)
            if !failed.isEmpty {
                run.failed.formUnion(failed.map(\.box)); unread += failed.count
                Self.ownerPullLog.info("owner road pull: \(failed.count, privacy: .public) cells could not be read from the store")
            }
            let known = Set(before.map(\.id))
            nodes += try networkDatasets().filter { !known.contains($0.id) }.reduce(0) { $0 + $1.nodeCount }
            if nodes >= RecallRegionalRoadSources.maximumJoinedNodes { break }
        }
        return (added, unread)
    }
    /// Ring areas are taken from the store a few at a time, nearest the line first.
    static let ownerPullBatch = 4
    /// No ring area is taken once the library keeps this many areas (a road search reads at most 4,096).
    static let mostKeptAreasForPulls = 3_840

    /// The main-road areas among `areas` the library has neither kept nor been answered for. Reads only.
    func uncoveredAreas(_ areas: [OpenStreetMapAreas.Area]) throws -> [OpenStreetMapAreas.Area] {
        let datasets = try networkDatasets()
        let kept = Set(datasets.map(\.id))
        let covered = openStreetMapAreaCoverage(datasets: datasets,
            requests: try openStreetMapAreaRequests().filter { $0.datasetID.map(kept.contains) ?? true })
        return areas.filter { area in
            guard let (southWest, northEast) = area.box.corners else { return false }
            return !covered(southWest, northEast, area.allStreets)
        }
    }

    /// Whether the owner's road for a move failed for want of ground: its saved rows for the current
    /// analysis found the network cut between its positions, or there is none (no area reached both ends).
    func ownerRoadWantsGround(tripID: UUID, movementID: UUID) throws -> Bool {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale else { return false }
        let rows = try roadProposals(for: [movementID]).filter { $0.analysisID == analysis.id && !$0.isRouteFirst }
        return rows.isEmpty || rows.contains { $0.networkDiscontinuity == true }
    }

    /// The main-road areas of a move's wider ring (`OpenStreetMapAreas.ownerRoadRing`) that the store holds
    /// and the library has not kept or been answered for. Empty when the owner gave the move no walk,
    /// drive or ride, or its ends are not two positions apart. `automatic`: the other way round, for a
    /// move the owner gave no mode at all (`proposeWiderGroundRoads`). Reads only.
    func ownerRoadAreasToPull(tripID: UUID, movementID: UUID, store: OfflineRoadStore, widened: Bool = false,
                              automatic: Bool = false) throws -> [OpenStreetMapAreas.Area] {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical,
              let movement = analysis.movements.first(where: { $0.id == movementID }) else { return [] }
        let accepted = try acceptedRecallMovementModes(workspace: workspace)[movementID]
        guard automatic ? accepted == nil : accepted?.recallRoadMode != nil else { return [] }
        let byID = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let ends = RecallOnlineRoadPlan.forcedEndpoints(movement.pointIDs.compactMap { byID[$0] }) else { return [] }
        return try uncoveredAreas(OpenStreetMapAreas.ownerRoadRing(from: ends.first.coordinate, to: ends.last.coordinate, widened: widened).filter(store.covers))
    }

    /// How far from a road the two ends of a move the owner gave a mode may be, nearest first. An area
    /// kept for a long hop holds only its main roads, so a photo there is often a few hundred metres from
    /// the nearest one, and outside the roads' own bounds by as much. A wider radius is tried only on a
    /// move at least ten times as long, so the road never starts a noticeable part of the way off the photo.
    static func ownerEndSnapRadii(_ first: GeoCoordinate, _ last: GeoCoordinate) -> [Double] {
        let meters = GeoMath.distance(first, last)
        return [100.0, 250, 500].filter { $0 == 100 || $0 * 10 <= meters }
    }

    /// One try of an owner's move at a radius (`ownerEndSnapSteps`): every joined photo's, and each end's own.
    struct OwnerSnapStep: Equatable {
        let radius: Double, first: Double, last: Double
        var widest: Double { max(radius, first, last) }
    }

    /// The tries of `ownerEndSnapRadii`, every photo at the same radius, and then, when the photo of an
    /// end states a wider error than those radii (metres), one more with that end alone as far off as its
    /// error: the photo says the place lies anywhere in it, so a road that far off starts no farther from
    /// the place than the photo does. That radius is at most `widestOwnerEndSnapMeters` and, by the same
    /// rule, a tenth of the move; the other end and every photo between keep the widest of the radii.
    static func ownerEndSnapSteps(_ first: GeoCoordinate, _ last: GeoCoordinate,
                                  firstError: Double? = nil, lastError: Double? = nil) -> [OwnerSnapStep] {
        let radii = ownerEndSnapRadii(first, last), widest = radii.max() ?? 100
        let tenth = GeoMath.distance(first, last) / 10
        func own(_ error: Double?) -> Double {
            guard let error, error.isFinite, error > widest else { return widest }
            return max(widest, min(widestOwnerEndSnapMeters, error, tenth))
        }
        var steps = radii.map { OwnerSnapStep(radius: $0, first: $0, last: $0) }
        let wider = OwnerSnapStep(radius: widest, first: own(firstError), last: own(lastError))
        if wider.widest > widest { steps.append(wider) }
        return steps
    }
    static let widestOwnerEndSnapMeters = 1_000.0

    /// How far from either end of a drive the owner chose ways closed to cars without a permit or as
    /// private may be opened when its road is cut off there: a quarter of the move, at most 5 km, so the
    /// middle half of the move never runs on them.
    static func ownerOpenEndMeters(_ first: GeoCoordinate, _ last: GeoCoordinate) -> Double {
        min(5_000, GeoMath.distance(first, last) / 4)
    }
    /// What a road found with ways opened near its ends is asked under, beside its areas.
    static let openEndsAccessNote = "restricted-ends-open-v1"
    /// What the road of a move the owner gave a mode, joined by itself, is asked under beside its areas
    /// (`RoadMatchRequest.ownerNote`): the owner's rules for the areas joined, which of them were joined
    /// with their main roads only (that depends on the positions it was joined for, so a road found over
    /// one network is never taken for another), and the ways opened at its ends.
    static func ownerRules(mainRoadsOnly: Set<UUID>, openedEnds: Bool) -> String {
        RecallRegionalRoadSources.ownerJoinedVersion + RecallRegionalRoadSources.mainRoadsNote(mainRoadsOnly)
            + (openedEnds ? "|" + openEndsAccessNote : "")
    }

    /// After a new analysis, every move whose walk, drive or ride the owner saved and that has no road
    /// for this analysis gets one found again, as saving the mode did (`proposeOwnerRoad`). The road
    /// saved for the old move is not carried over (the owner's move is left out of that carry), and the
    /// 동선 계산 routes neither a move the plan leaves out nor one on another day, so without this the
    /// map went back to the 미확인 line while the itinerary still showed the owner's mode. Moves kept by a
    /// saved stage or a pinned route are left alone. Only areas the library keeps are read; nothing is
    /// fetched or sent; with `store`, ground the library lacks around a move that draws no road is taken
    /// from the offline road store and the road looked for once more (`proposeOwnerRoad(…pullingFrom:)`).
    /// With `store`, an automatic long drive the areas kept cannot join in its time then gets the same
    /// wider ground, once per store (`movesWantingWiderGround`, `proposeWiderGroundRoad`), within the
    /// same run's cap of cells. Returns the roads saved. `progress` hears how many of the moves are done.
    public func proposeMissingOwnerRoads(tripID: UUID, pullingFrom store: OfflineRoadStore? = nil,
        progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> [RoadRouteProposal] {
        let moves = try movesMissingOwnerRoad(tripID: tripID)
        let wider = try store.map { try movesWantingWiderGround(tripID: tripID, build: Self.widenedGroundBuild($0)) } ?? []
        let total = moves.count + wider.count
        var saved: [RoadRouteProposal] = []
        let run = OwnerPullRun()
        for (index, movementID) in moves.enumerated() {
            try Task.checkCancellation()
            // One move at a time: what the owner asked of the library meanwhile runs between them.
            await Task.yield()
            progress?(index, total)
            if let road = try await proposeOwnerRoad(tripID: tripID, movementID: movementID, pullingFrom: store, run: run) { saved.append(road) }
        }
        if let store {
            for (index, movementID) in wider.enumerated() {
                try Task.checkCancellation()
                await Task.yield()
                progress?(moves.count + index, total)
                if let road = try await proposeWiderGroundRoad(tripID: tripID, movementID: movementID, store: store, run: run) { saved.append(road) }
            }
        }
        if total > 0 { progress?(total, total) }
        if run.skipped > 0 || !run.failed.isEmpty {
            Self.ownerPullLog.info("owner road pulls: \(run.pulled, privacy: .public) cells taken, \(run.skipped, privacy: .public) skipped at the cap, \(run.failed.count, privacy: .public) unreadable")
        }
        return saved
    }

    /// The moves, in trip order, whose walk, drive or ride the owner saved and that have no road looked
    /// for with that mode in the current analysis (`proposeMissingOwnerRoads` finds theirs). It reads the
    /// library only, so opening a trip can ask it: a road the owner's choice queued behind other work and
    /// never got is then looked for on the next open.
    /// `readingWholeLibrary` finds the move's rows among every proposal of the library, as before the
    /// trip's own were read by the trip index; the answer is the same.
    public func movesMissingOwnerRoad(tripID: UUID, readingWholeLibrary: Bool = false) throws -> [UUID] {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical else { return [] }
        let modes = try acceptedRecallMovementModes(workspace: workspace).compactMapValues(\.recallRoadMode)
        guard !modes.isEmpty else { return [] }
        let preserved = Set(try activeRecallRoutePartitions(workspace: workspace).map(\.movementID))
            .union(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
        let wanted = Set(modes.keys).subtracting(preserved)
        // A route-first row is the journey's answer, not the road found for the owner's mode of this move.
        // An empty road left by earlier node rules, which closed passable barriers, is looked for again;
        // the search saves a row under the current rules, so it is listed once.
        let rows = try tripRoadProposals(tripID: tripID, analysisID: analysis.id, movements: wanted, readingWholeLibrary: readingWholeLibrary)
        let current = rows.filter { proposal in
            !proposal.isRouteFirst && proposal.tripID == tripID && proposal.analysisID == analysis.id &&
                proposal.analysisSignature == analysis.inputSignature && proposal.mode == modes[proposal.movementID]
        }
        // The record that walks at an owner's drive's ends were looked for is no road looked for.
        let qualifying = current.filter { proposal in
            !(proposal.accessLegsVersion != nil && proposal.options.isEmpty) && !proposal.mayJoinUnderCurrentNodeRules &&
                // A long hop's road from before it was matched over the areas across it joined is looked for again,
                // and one that drew nothing until the owner's own rules for joining it were tried once.
                (!RecallRegionalRoadSources.isLong(proposal.points.map(\.coordinate))
                    || proposal.joinedAreasVersion == RecallRegionalRoadSources.ownerJoinedVersion
                    || (proposal.joinedAreasVersion == RecallRegionalRoadSources.joinedVersion && Self.shortestDrawnMeters(proposal) != nil))
        }
        // An owner's drive is looked for once more under the rules for walks at its ends (`AccessLegs`).
        let walksLookedFor = Set(current.filter { $0.mode == .driving && $0.accessLegsVersion == AccessLegs.version }.map(\.movementID))
        let routed = Set(qualifying.map(\.movementID)).filter { modes[$0] != .driving || walksLookedFor.contains($0) }
        // A move whose newest owner's row drew nothing while ring cells of the store were left unread is
        // looked for again, unless a road of its was drawn some other way since.
        var newestOwner: [UUID: RoadRouteProposal] = [:]
        for proposal in current where proposal.joinedAreasVersion == RecallRegionalRoadSources.ownerJoinedVersion { newestOwner[proposal.movementID] = proposal }
        let drawn = Set(qualifying.filter { Self.shortestDrawnMeters($0) != nil }.map(\.movementID))
        let unread = Set(newestOwner.values.filter { $0.ownerGroundUnread == true && Self.shortestDrawnMeters($0) == nil }.map(\.movementID))
            .subtracting(drawn)
        return analysis.movements.filter { wanted.contains($0.id) && (!routed.contains($0.id) || unread.contains($0.id)) }.map(\.id)
    }
}

extension LibrarySession {
    /// The two ends of an owner's drive whose walks to and from its road can be looked for
    /// (`proposeOwnerAccessRoad`): every one of its `pointCount` positions present and from a photo, and
    /// two ends apart in time and place (`RecallOnlineRoadPlan.forcedEndpoints`). Nil for any other move.
    static func accessLegsApply(points: [TrackObservation], pointCount: Int) -> (first: TrackObservation, last: TrackObservation)? {
        guard points.count == pointCount, points.allSatisfy({ $0.origin.isPhotoEvidence }) else { return nil }
        return RecallOnlineRoadPlan.forcedEndpoints(points)
    }

    /// Whether a long hop's road on one area alone asks for the areas across it joined: it has no road
    /// that fits the photo times, or the one that fits is a wrinkle, far longer than the line through its positions.
    static func wantsJoinedAreas(_ proposal: RoadRouteProposal) -> Bool {
        guard let fitting = proposal.options.filter({ $0.path.feasibleUnderProfile == true && $0.path.geometry.count >= 2 })
            .min(by: { $0.path.distanceMeters < $1.path.distanceMeters }) else { return true }
        return RouteFirstRoads.isWrinkle(roadMeters: fitting.path.distanceMeters, straightMeters: RouteFirstRoads.straightMeters(proposal.points))
    }

    /// Of a hop's road on one area alone and over the areas across it joined, the one it keeps: the one
    /// that fits the photo times, the joined one when both or neither do, and of two that do not fit the shorter.
    static func better(_ alone: RoadRouteProposal, _ joined: RoadRouteProposal) -> RoadRouteProposal {
        func fits(_ proposal: RoadRouteProposal) -> Bool { proposal.options.contains { $0.path.feasibleUnderProfile == true } }
        if fits(alone) != fits(joined) { return fits(joined) ? joined : alone }
        if fits(joined) { return joined }
        guard let a = shortestDrawnMeters(alone) else { return joined }
        guard let b = shortestDrawnMeters(joined) else { return alone }
        return b <= a ? joined : alone
    }

    /// The length of the shortest road a saved row can draw; nil when it has none.
    static func shortestDrawnMeters(_ proposal: RoadRouteProposal) -> Double? {
        proposal.options.filter { $0.path.geometry.count >= 2 }.map(\.path.distanceMeters).min()
    }

    /// The snap index of several stored areas joined into one network, for a mode (`RecallRegionalRoadSources.joined`).
    /// Each area's checked bytes are read only when its graph is not held; the areas not held are parsed
    /// at once on the threads of `RoadGraphStore`, and an area this session already parsed is taken as it
    /// is. Which graphs were held changes how much is read, never the network. The last few joined
    /// networks and their indexes are kept for the next hops over the same areas, and each area's access
    /// summary is kept for the map. For a drive, an automatic area of every street that lies away from
    /// every one of `positions` (`RecallRegionalRoadSources.keepsOnlyMainRoads`) is joined with its main
    /// roads only: the streets between a long drive's photos only make its search larger.
    func joinedRoadSnapIndex(_ areas: [NetworkDataset], mode: RoadMode, positions: [GeoCoordinate] = []) throws -> NetworkSnapper.Index {
        try joinedRoad(areas, mode: mode, positions: positions).index
    }

    /// `joinedRoadSnapIndex`, with the joined network it indexes and the areas joined with their main
    /// roads only, which a road found over it is asked under (`ownerRules`).
    func joinedRoad(_ areas: [NetworkDataset], mode: RoadMode, positions: [GeoCoordinate] = []) throws
        -> (network: RoadNetwork, index: NetworkSnapper.Index, mainRoadsOnly: Set<UUID>) {
        let sorted = areas.sorted { $0.id.uuidString < $1.id.uuidString }
        let mainOnly = mode == .driving ? Set(sorted.filter { RecallRegionalRoadSources.keepsOnlyMainRoads($0, positions: positions) }.map(\.id)) : []
        let key = RecallRegionalRoadSources.joinedDigest(sorted) + RecallRegionalRoadSources.mainRoadsNote(mainOnly)
        if let at = joinedRoadCache.firstIndex(where: { $0.key == key }) {
            let entry = joinedRoadCache.remove(at: at)
            joinedRoadCache.append(entry)
            if let index = entry.indices[mode] { return (entry.network, index, mainOnly) }
        }
        parsesRoadsAhead = true
        let network: RoadNetwork
        if let held = joinedRoadCache.last, held.key == key { network = held.network } else {
            // Every part graph is gathered here before the join: one held as this session's own graph or
            // for earlier long hops is taken as it is, and only the others are read, parsed at once on the
            // threads of `RoadGraphStore`. Keeping a part for later hops may let go of another, so nothing
            // is looked for in the kept graphs once the parts are gathered.
            var parts: [UUID: RoadNetwork] = [:], unread: [(area: NetworkDataset, key: RetainedRoadNetworkKey, bytes: Data)] = []
            var started = Set<RetainedRoadNetworkKey>(), fresh = Set<UUID>()
            defer { for key in started { roadGraphs.release(key) } }
            for area in sorted {
                try Task.checkCancellation()
                let key = RetainedRoadNetworkKey(area)
                if let held = joinedRoadAreas.held(area) { parts[area.id] = held; continue }
                fresh.insert(area.id)
                if let single = networkCache, single.key == key { parts[area.id] = single.graph; continue }
                let data: Data
                do { data = try rawNetwork(source: area) }
                catch is CancellationError { throw CancellationError() }
                catch { unjoinableAreas.insert(area.id); throw error }
                if !roadGraphs.holds(key) { roadGraphs.parseAhead(key, bytes: data, nodeCount: area.nodeCount, modes: []); started.insert(key) }
                unread.append((area, key, data))
            }
            for (area, key, data) in unread {
                try Task.checkCancellation()
                // Only an area whose own checked bytes do not parse is left out of later joins.
                do { parts[area.id] = try roadGraphs.graph(key) ?? OSMNetworkParser.parse(data, includeTransportWays: key.includesTransportWays) }
                catch is CancellationError { throw CancellationError() }
                catch { unjoinableAreas.insert(area.id); throw error }
            }
            network = RouteFirstNetworks.join(sorted.compactMap { area in parts[area.id].map { mainOnly.contains(area.id) ? RecallRegionalRoadSources.mainRoadsOnly($0) : $0 } })
            for area in sorted {
                guard let graph = parts[area.id] else { continue }
                if fresh.contains(area.id) { rememberRoadAccess(source: area, graph: graph) }
                joinedRoadAreas.adopt(area, graph)
            }
            joinedRoadCache.append((key, network, [:]))
            // A few joined networks, within about as many road nodes as one large area.
            while joinedRoadCache.count > 4 || (joinedRoadCache.count > 1 && joinedRoadCache.reduce(0, { $0 + $1.network.nodes.count }) > RecallRegionalRoadSources.maximumJoinedNodes) {
                joinedRoadCache.removeFirst()
            }
        }
        let index = try NetworkSnapper.Index(network: network, mode: mode, selection: .componentCoverage)
        if let at = joinedRoadCache.lastIndex(where: { $0.key == key }) { joinedRoadCache[at].indices[mode] = index }
        return (network, index, mainOnly)
    }
}

/// The time the road matching of one analysis spends in each part of a proposal call, added up over its calls, for the trace.
public final class RoadMatchTiming: @unchecked Sendable {
    nonisolated(unsafe) private static var parts: [String: Double] = [:], calls = 0
    private static let lock = NSLock()
    struct Lap {
        private var at = DispatchTime.now().uptimeNanoseconds
        mutating func lap(_ name: String) {
            let now = DispatchTime.now().uptimeNanoseconds
            let key = name.split(separator: "(").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? name
            RoadMatchTiming.lock.lock(); RoadMatchTiming.parts[key, default: 0] += Double(now - at) / 1e6
            if key == "commit" { RoadMatchTiming.calls += 1 }
            RoadMatchTiming.lock.unlock(); at = now
        }
    }
    /// What was added up since the last report, as "calls N: part X ms, ...", and starts over.
    public static func report() -> String {
        lock.lock(); defer { lock.unlock(); parts = [:]; calls = 0 }
        return "calls \(calls): " + parts.sorted { $0.key < $1.key }.map { "\($0.key) \(Int($0.value)) ms" }.joined(separator: ", ")
    }
}
