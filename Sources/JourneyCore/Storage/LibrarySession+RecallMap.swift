import Foundation

public typealias RecallPresentation = (workspace: TripWorkspace, map: RecallMapWorkspace, partitions: [RecallRoutePartitionState])

extension LibrarySession {
    public func recallMapSnapshot(tripID: UUID, analysisID: UUID? = nil, includeRoadCandidates: Bool = false) throws -> RecallMapWorkspace {
        try recallPresentation(tripID: tripID, analysisID: analysisID, includeRoadCandidates: includeRoadCandidates).map
    }

    /// Read the workspace, map and stages against one SQLite snapshot.
    public func recallPresentation(tripID: UUID, analysisID: UUID? = nil,
        includeRoadCandidates: Bool = true, automaticRoadChoice: Bool = true,
        onPreview: (@Sendable (RecallPresentation) -> Void)? = nil,
        phase: ((String) -> Void)? = nil) throws -> RecallPresentation {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try tripWorkspace(tripID: tripID, analysisID: analysisID)
            let trip = workspace.revision.trip
            phase?("workspace")
            let routing = !workspace.isAnalysisStale && workspace.analysis != nil
                ? try routingSnapshot(tripID: tripID, analysisID: workspace.analysis?.id) : nil
            phase?("routing snapshot")
            let partitions = try currentRecallRoutePartitionStates(workspace: workspace, routingInput: routing)
            phase?("partitions")
            var routes: [JournalRouteSource] = [], warnings: [String] = []
            do {
                routes = try journalRoutes(workspace: workspace, interval: DateInterval(start: trip.start, end: trip.end),
                                           routingInput: routing, partitionInput: partitions, applyingOwnerRoutes: true) { warning in
                    if !warnings.contains(warning) { warnings.append(warning) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append(String(localized: "검토한 경로의 출처를 확인하지 못해 경로를 표시하지 않습니다. \(String(describing: error.localizedDescription))")) }
            phase?("journal routes")
            if workspace.isAnalysisStale { warnings.append(String(localized: "자료가 바뀌어 이전 경로 가설을 숨겼습니다. 현재 자료로 다시 분석하고 검토하세요.")) }
            if partitions.contains(where: \.modeSuggestionReviewChanged) {
                warnings.append(String(localized: "참고한 수단 제안의 사용자 검토가 바뀌었습니다. 저장한 경로 이력은 유지하며 이동 단계에서 근거를 다시 확인하세요."))
            }
            let unknownStages = partitions.reduce(0) { $0 + $1.unknownStageCount }
            let unknownTransfers = partitions.flatMap(\.transfers).filter { $0.state != .sharedNetworkPosition }
            if unknownStages > 0 { warnings.append(String(localized: "이동 단계 \(String(describing: unknownStages))개의 경로는 미확인으로 남겼습니다. 다른 수단의 후보로 채우지 않습니다.")) }
            if !unknownTransfers.isEmpty { warnings.append(String(localized: "단계 사이 전환 \(String(describing: unknownTransfers.count))곳은 미확인입니다. 실제 연결 경로 없이 선을 만들지 않습니다.")) }
            var forecasts: (records: [FlightPhotoForecastRevision], hiddenCount: Int) = ([], 0)
            do { forecasts = try currentFlightPhotoForecasts(workspace: workspace) }
            catch is CancellationError { throw CancellationError() }
            catch { warnings.append(String(localized: "비행 사진 예상 기록을 확인하지 못해 예상 표시를 숨겼습니다. 기존 사진·경로 기록은 유지됩니다.")) }
            if forecasts.hiddenCount > 0 { warnings.append(String(localized: "사진 시각·항공 근거가 바뀌어 비행 사진 예상 \(String(describing: forecasts.hiddenCount))장을 숨겼습니다. 기존 예상 이력은 유지됩니다.")) }
            if !forecasts.records.isEmpty { warnings.append(String(localized: "비행 사진 예상 \(String(describing: forecasts.records.count))장은 공항·입력한 시각 기반의 표시용 가설입니다. GPS·실제 비행 경로 근거가 아닙니다.")) }
            phase?("forecasts")
            let reviewed = try RecallMapBuilder.build(trip: trip, observations: workspace.observations, routes: routes, sourceWarnings: warnings)
            let times = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0.timestamp) })
            var unknownSpans = reviewed.unknownSpans
            for partition in partitions {
                let unknownIDs = Set(partition.choices.filter { $0.pathID == nil }.map(\.stageID))
                for item in partition.stages where unknownIDs.contains(item.stage.id) {
                    guard let first = item.stage.observationIDs.first, let last = item.stage.observationIDs.last,
                          let start = times[first], let end = times[last], start <= end else { continue }
                    unknownSpans.append(.init(start: start, end: end, count: 1))
                }
            }
            for transfer in unknownTransfers {
                if let time = times[transfer.boundaryObservationID] {
                    unknownSpans.append(.init(start: time, end: time, count: 1))
                }
            }
            phase?("map build")
            let reviewedRoadIDs = Set(reviewed.layers.compactMap(\.roadProposalID))
            var reviewedRoadModes: [UUID: Set<RoadMode>] = [:]
            var reviewedRoadMovements: [UUID: UUID] = [:]
            for proposal in routing?.proposals ?? [] where reviewedRoadIDs.contains(proposal.id) {
                reviewedRoadModes[proposal.movementID, default: []].insert(proposal.mode)
                reviewedRoadMovements[proposal.id] = proposal.movementID
            }
            // Where the saved road matches moved a photo onto the way travelled: read once here, with the
            // map, so drawing a photo never reads the library. Reading them must not keep a trip from opening.
            // The photos trusted as recorded are read first: the reader of the moves is the one call here
            // that another change may hand them to.
            let movedAnalysis = workspace.isAnalysisStale ? nil : workspace.analysis
            let trustedPhotos = movedAnalysis == nil ? [] : (try? trustedRecordedPhotoIDs(tripID: tripID)) ?? []
            let observationsByID = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let moves = movedAnalysis.flatMap { analysis in
                try? roadPositionAdjustments(analysis: analysis, observations: observationsByID, trustedPhotoIDs: trustedPhotos, saved: routing?.proposals)
            } ?? [:]
            // The journeys' slices, by id: one that is drawn stands its own photos on its line, in place of
            // whatever a road matched for that movement alone moved.
            phase?("road adjustments")
            let slices = movedAnalysis == nil || !automaticRoadChoice ? [:] : Dictionary((routing?.proposals ?? []).filter(\.isRouteFirst).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first })
            // Train rides: the map draws the railway and leaves out the road guesses under it
            // (`RecallTripMapView.dayLayers`), so those stand no photo either.
            let rides = moves.isEmpty && !slices.values.contains(where: { $0.positionAdjustments != nil }) ? []
                : ((try? recallRailLines(tripID: tripID)) ?? []).filter { $0.end > $0.start }
            phase?("rail rides")
            let proposalRoads = moves.isEmpty && slices.isEmpty ? [:] : Dictionary((routing?.proposals ?? []).map {
                ($0.id, RecallPhotoDisplayPosition.DrawnRoad(movementID: $0.movementID, mode: $0.mode))
            }, uniquingKeysWith: { first, _ in first })
            phase?("proposal roads")
            // Photos taken at one place (`RecallPhotoStays`): they stand at one centre and no road guess
            // runs between them, as no route is asked for between them.
            let stays = workspace.isHistorical ? [] : try recallPhotoStays(workspace: workspace)
            // The automatic road guesses under a route the owner drew are not drawn: the owner's line is the one for that time.
            phase?("stays")
            let ownerSpans = routes.filter { $0.ownerRouteID != nil }.map { DateInterval(start: $0.start, end: $0.end) }
            func presentation(candidates all: [RecallMapLayer]) throws -> RecallPresentation {
                let candidates = ownerSpans.isEmpty ? all : all.filter { !RecallOwnerRouteCoverage.covers(start: $0.start, end: $0.end, spans: ownerSpans) }
                let layers = reviewed.layers.map { layer in
                    guard let proposal = layer.roadProposalID else { return layer }
                    var linked = layer
                    linked.movementID = reviewedRoadMovements[proposal]
                    return linked
                } + candidates
                guard layers.reduce(0, { $0 + $1.geometry.count }) <= 200_000 else {
                    throw LibraryError.temporal(String(localized: "지도에 표시할 경로가 너무 많습니다. 여행 기간을 나누어 확인하세요."))
                }
                let map = RecallMapSnapshot(layers: layers.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start },
                    gapCount: reviewed.gapCount, unknownPartCount: reviewed.unknownPartCount + unknownStages + unknownTransfers.count,
                    multiDayRouteCount: reviewed.multiDayRouteCount,
                    warnings: reviewed.warnings + warnings.filter { !reviewed.warnings.contains($0) } + (candidates.isEmpty ? [] : [String(localized: "검토 전 도로망 경로 후보가 포함되어 있습니다. 촬영 시각 안의 조건부 길찾기이며 실제 이동·교통수단의 확정이 아닙니다.")]),
                    unknownSpans: unknownSpans)
                // A photo is stood on a road only while that road is the line drawn for its move. Slices
                // come first: inside a confident journey the journey's place wins over another road's move.
                var drawn: [RecallPhotoDisplayPosition.DrawnRoad] = [], others: [RecallPhotoDisplayPosition.DrawnRoad] = [], moves = moves
                var unreachable = Set<UUID>(), byTime = Set<UUID>()
                // A photo of a stay stands where it was recorded, so the map and the itinerary agree and the
                // map's grouping (by distance on screen) spreads it out again close up. Only a photo recorded
                // off the stay's core (`snapped`: the noise of a phone indoors) stands at its centre, and
                // every photo of a block the owner placed stands where the owner put it.
                var stayAdjustments: [UUID: RoadPositionAdjustment] = [:]
                if !workspace.isHistorical {
                    for stay in stays {
                        let ownerPlaced = stay.placedByOwner
                        for id in stay.photoIDs where ownerPlaced || stay.snapped[id] != nil {
                            guard let observation = observationsByID[id], observation.origin == .photoGPS, let photo = observation.recallPhotoID,
                                  !trustedPhotos.contains(photo), observation.coordinate != stay.centre, stayAdjustments[photo] == nil else { continue }
                            stayAdjustments[photo] = RoadPositionAdjustment(observationID: id, recorded: observation.coordinate, placed: stay.centre)
                        }
                    }
                }
                for layer in layers where !proposalRoads.isEmpty && layer.mapLineParts.contains(where: { $0.count >= 2 }) {
                    guard let id = layer.roadProposalID, let road = proposalRoads[id] else { continue }
                    if layer.kind == .unreviewedHypothesis, rides.contains(where: {
                        $0.start <= layer.start.addingTimeInterval(60) && $0.end >= layer.end.addingTimeInterval(-60)
                    }) { continue }
                    guard let slice = slices[id] else { others.append(road); continue }
                    moves[road.movementID, default: [:]][road.mode] = RouteFirstRoads.places(of: slice, observations: observationsByID, trustedPhotoIDs: trustedPhotos)
                    unreachable.formUnion(RouteFirstRoads.unreachable(in: slice))
                    byTime.formUnion(RouteFirstRoads.placedByTime(in: slice))
                    drawn.append(road)
                }
                drawn += others
                let mapWorkspace = RecallMapWorkspace(tripRevisionID: workspace.revision.id, analysisID: workspace.analysis?.id,
                    map: map, reviewedRoadModes: reviewedRoadModes, flightPhotoForecasts: forecasts.records,
                    photoPositionAdjustments: RecallPhotoDisplayPosition.merged(road: drawn.isEmpty ? [:] : RecallPhotoDisplayPosition.adjustments(drawn: drawn,
                        moves: moves, observations: observationsByID, trusted: trustedPhotos, unreachable: unreachable, byTime: byTime),
                        stay: stayAdjustments, observations: observationsByID))
                return (workspace, mapWorkspace, workspace.isHistorical ? [] : partitions)
            }
            try Task.checkCancellation()
            let result: RecallPresentation
            if includeRoadCandidates, let routing, !routing.proposals.isEmpty {
                if let onPreview { onPreview(try presentation(candidates: [])) }
                phase?("preview presentation")
                try Task.checkCancellation()
                let modes = try acceptedRecallMovementModes(workspace: workspace)
                let candidates = try recallRoadCandidateLayers(workspace: workspace, coverageInput: (routing, []), acceptedModes: modes, automaticChoice: automaticRoadChoice,
                    onUnavailableSource: { source in
                        let warning = String(localized: "도로 자료 ‘\(String(describing: source.title))’를 확인할 수 없어 이 자료의 후보선을 제외했습니다.")
                        if !warnings.contains(warning) { warnings.append(warning) }
                    })
                phase?("road candidates")
                // Where a journey placed a photo by its time, by slice: its road may start or end there.
                let timePlaced = Dictionary(routing.proposals.filter(\.isRouteFirst).map { proposal in
                    (proposal.id, Dictionary((proposal.positionAdjustments ?? []).filter { $0.basis == .timeInterpolated }
                        .map { ($0.observationID, $0.placed) }, uniquingKeysWith: { first, _ in first }))
                }.filter { !$0.1.isEmpty }, uniquingKeysWith: { first, _ in first })
                result = try presentation(candidates: Self.drawnRoadCandidates(candidates, movements: workspace.analysis?.movements ?? [],
                    stays: stays, acceptedModes: modes, observations: observationsByID, timePlaced: timePlaced))
            } else {
                result = try presentation(candidates: [])
            }
            phase?("final presentation")
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// The road guesses a map draws. Left out:
    /// - a guess for a move between photos of one stay, unless the owner chose the move's mode: the
    ///   photos stand at the stay's centre, so the guess would only be joined to it from wherever the
    ///   road lies, out and back for every photo;
    /// - a guess that does not join its move's photos: shorter than half the straight line between
    ///   them when they are more than `RecallConnectorBuilder.longJoinMeters` apart. The map then
    ///   joins the photos in order, as for any move without a road. An end photo a journey placed by
    ///   its time (`timePlaced`, by road proposal) is measured where the road meets it: at its place
    ///   when the road starts or ends nearer that than its record.
    static func drawnRoadCandidates(_ candidates: [RecallMapLayer], movements: [MovementCandidate], stays: [RecallPhotoStays.Stay],
                                    acceptedModes: [UUID: TravelMode], observations: [UUID: TrackObservation],
                                    timePlaced: [UUID: [UUID: GeoCoordinate]] = [:], width: Int = RoutingTuning.workers) -> [RecallMapLayer] {
        var stayOf: [UUID: Int] = [:]
        for (index, stay) in stays.enumerated() { for id in stay.photoIDs { stayOf[id] = index } }
        let inStay = Set(movements.compactMap { movement -> UUID? in
            guard acceptedModes[movement.id] == nil, let first = movement.pointIDs.first, let stay = stayOf[first],
                  movement.pointIDs.allSatisfy({ stayOf[$0] == stay }) else { return nil }
            return movement.id
        })
        func keeps(_ layer: RecallMapLayer) -> Bool {
            guard layer.kind == .unreviewedHypothesis else { return true }
            if let movement = layer.movementID, inStay.contains(movement) { return false }
            let placed = layer.roadProposalID.flatMap { timePlaced[$0] } ?? [:]
            func end(_ id: UUID?, nearest: GeoCoordinate?) -> GeoCoordinate? {
                guard let id, let recorded = observations[id]?.coordinate else { return nil }
                guard let place = placed[id], let nearest else { return recorded }
                return GeoMath.distance(place, nearest) < GeoMath.distance(recorded, nearest) ? place : recorded
            }
            guard let from = end(layer.observationIDs.first, nearest: layer.geometry.first),
                  let to = end(layer.observationIDs.last, nearest: layer.geometry.last) else { return true }
            let straight = GeoMath.distance(from, to)
            guard straight > RecallConnectorBuilder.longJoinMeters else { return true }
            let length = zip(layer.geometry, layer.geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
            return length >= straight / 2
        }
        // Each layer is judged on its own, so the layers are judged side by side in runs (one run when
        // they are few) and kept in their order.
        let run = max(32, candidates.count / (max(1, width) * 4) + 1)
        let kept = ParallelWork.mapInOrder(Array(stride(from: 0, to: candidates.count, by: run)),
                                           width: candidates.count < 64 ? 1 : width) { start in
            candidates[start..<min(start + run, candidates.count)].map(keeps)
        }.flatMap { $0 }
        return zip(candidates, kept).compactMap { $1 ? $0 : nil }
    }
}
