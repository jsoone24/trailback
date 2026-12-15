import Foundation

enum RecallRouteCoverageBuilder {
    /// Sources and candidate layers must have passed LibrarySession's existing
    /// raw/source validation before they are supplied here.
    static func build(workspace: TripWorkspace, routing: RoutingSnapshot,
        plan: RecallRoadRoutingPlan, routes: [JournalRouteSource], candidates: [RecallMapLayer],
        partitions: [RecallRoutePartitionState], extents: [UUID: NetworkCoverageExtent],
        invalidDatasets: Set<UUID>, accessRestrictedMovements: Set<UUID> = [],
        acceptedModes: [UUID: TravelMode], restrictingTo day: TripRecallDay? = nil) throws -> [RecallRouteCoverage] {
        guard let analysis = workspace.analysis else { return [] }
        let points = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let skipped = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.id, $0.reason) })
        // A journey's record that it has no road for a movement is not an attempt at the movement's own
        // road: it must not stand as the latest of its mode over an earlier road that fits.
        let proposals = Dictionary(grouping: routing.proposals.filter {
            $0.tripID == workspace.revision.trip.id && $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
                && !($0.isRouteFirst && $0.options.isEmpty)
        }, by: \.movementID)
        let byProposal = Dictionary(uniqueKeysWithValues: routing.proposals.map { ($0.id, $0) })
        let sources = Dictionary(uniqueKeysWithValues: routing.datasets.map { ($0.id, $0) })
        let catalog = sources.mapValues(\.contentDigest)
        let ownerSpans = routes.filter { $0.ownerRouteID != nil }.map { DateInterval(start: $0.start, end: $0.end) }
        let movements = analysis.movements.filter { day?.overlaps(start: $0.start, end: $0.end) ?? true }
        // A movement's row reads only the values above, never another movement's row: runs of movements
        // are judged side by side, each into its own rows, and the runs are joined in order.
        let run = max(16, movements.count / (RoutingTuning.workers * 4) + 1)
        let runs = try ParallelWork.orderedMap(Array(stride(from: 0, to: movements.count, by: run))) { first -> [RecallRouteCoverage] in
            var records: [RecallRouteCoverage] = []
            for movement in movements[first..<min(first + run, movements.count)] {
                try Task.checkCancellation()
                guard movement.start.timeIntervalSince1970.isFinite, movement.end.timeIntervalSince1970.isFinite,
                      movement.end >= movement.start else { throw LibraryError.temporal(String(localized: "구간의 시간 범위를 확인할 수 없습니다.")) }
                let ids = Set(movement.pointIDs)
                let coordinates = movement.pointIDs.compactMap { points[$0]?.coordinate }
                let datasets = coordinates.isEmpty ? [] : routing.datasets.filter { dataset in
                    extents[dataset.id].map { extent in coordinates.allSatisfy { extent.contains($0) } } ?? false
                }.map(\.id)
                func row(_ state: RecallRouteCoverage.State, _ detail: String, _ proposal: UUID? = nil) -> RecallRouteCoverage {
                    var record = RecallRouteCoverage(id: movement.id, start: movement.start, end: movement.end, kind: movement.kind,
                        state: state, detail: detail, availableDatasetIDs: datasets, proposalID: proposal)
                    if let first = movement.pointIDs.first.flatMap({ points[$0] }),
                       let last = movement.pointIDs.last.flatMap({ points[$0] }),
                       first.id != last.id, first.timestamp == movement.start, last.timestamp == movement.end {
                        record.endpointPair = .init(earlier: .init(first), later: .init(last))
                    }
                    return record
                }
                let associated = routes.filter {
                    $0.start < movement.end && $0.end > movement.start && ids.intersection($0.observationIDs).count >= 2
                }
                if RecallOwnerRouteCoverage.inside(start: movement.start, end: movement.end, spans: ownerSpans) {
                    records.append(row(.reviewed, String(localized: "사용자가 직접 그린 경로를 표시합니다. 실제 이동을 관측한 기록은 아닙니다."))); continue
                }
                if let pinned = associated.first(where: {
                    $0.kind == .pinnedConstraint && $0.observationIDs == movement.pointIDs &&
                    $0.start == movement.start && $0.end == movement.end
                }) {
                    if !hasCompleteGeometry(pinned) {
                        records.append(row(.partial, String(localized: "사용자가 지정한 경유 제약이 있지만 보관된 경로 형상은 없습니다.")))
                    } else if pinned.unconnectedPinnedBoundaryCount > 0 {
                        records.append(row(.partial, String(localized: "사용자가 수정한 경로를 표시합니다. 선과 선 사이의 이동은 미확인이며 연결선을 그리지 않습니다.")))
                    } else {
                        records.append(row(.reviewed, String(localized: "사용자가 수정한 경로를 표시합니다. 실제 이동을 관측한 기록은 아닙니다.")))
                    }
                    continue
                }
                if let partition = partitions.first(where: { $0.revision.movementID == movement.id }) {
                    let known = partition.choices.filter { $0.pathID != nil }
                    if known.isEmpty {
                        records.append(row(.userUnknown, String(localized: "검토한 이동 단계의 경로가 모두 미확인입니다. 이전 전체 경로로 대신 채우지 않습니다."))); continue
                    }
                    let allVerified = partition.revision.stages.allSatisfy { selection in
                        completeStage(selection, current: partition, routes: routes, observations: points)
                    }
                    if partition.unknownStageCount == 0, allVerified,
                       partition.transfers.allSatisfy({ $0.state == .sharedNetworkPosition }) {
                        records.append(row(.reviewed, String(localized: "검토한 단계별 경로가 있습니다. 실제 탑승·이동의 확정은 아닙니다.")))
                    } else {
                        records.append(row(.partial, String(localized: "단계별 경로 일부 또는 단계 사이 전환이 미확인입니다. 공백을 연결선으로 채우지 않습니다.")))
                    }
                    continue
                }
                if let source = associated.first(where: { source in
                    Set(source.observationIDs).isSuperset(of: ids) && source.start <= movement.start && source.end >= movement.end &&
                    hasCompleteGeometry(source) &&
                    (source.kind != .road || byProposal[source.proposalID]?.isPartial == false)
                }) {
                    records.append(row(.reviewed, String(localized: "검토한 네트워크·운항 경로가 있습니다. 실제 이동과의 연결은 가설입니다."), source.kind == .road ? source.proposalID : nil)); continue
                }
                if !associated.isEmpty {
                    if associated.contains(where: { source in
                        source.kind == .transit && source.parts.contains { $0.mode == "ferry" && $0.state == .unknown }
                    }), !associated.contains(where: { source in
                        source.parts.contains { $0.state != .unknown && ($0.geometry?.count ?? 0) >= 2 }
                    }) {
                        records.append(row(.partial, String(localized: "검토한 페리 운항표는 있지만 그릴 수 있는 항로 자료가 없습니다. 실제 탑승은 확인되지 않았으며 공백에 연결선을 그리지 않습니다.")))
                        continue
                    }
                    records.append(row(.partial, String(localized: "검토한 경로가 구간 일부에만 있거나 철도·항공 등의 형상에 미확인 부분이 있습니다."))); continue
                }
                // Only a move nothing reviewed stands for gives way to a drawn route over part of it, and only
                // when the route covers more than a minute of it.
                if RecallOwnerRouteCoverage.touches(start: movement.start, end: movement.end, spans: ownerSpans, moreThan: 60) {
                    records.append(row(.partial, String(localized: "일부 구간을 직접 그린 경로가 덮습니다."))); continue
                }
                let acceptedMode = acceptedModes[movement.id]
                if let acceptedMode, acceptedMode.recallRoadMode == nil {
                    records.append(row(.needsEvidence, String(localized: "선택한 교통수단의 경로 자료가 없습니다. 다른 수단의 길찾기 후보로 대신 표시하지 않습니다.")))
                    continue
                }
                if let candidate = candidates.first(where: { layer in
                    layer.kind == .unreviewedHypothesis && layer.roadProposalID.flatMap { byProposal[$0]?.movementID } == movement.id
                }), let id = candidate.roadProposalID, let proposal = byProposal[id] {
                    let complete = !proposal.isPartial && Set(candidate.observationIDs).isSuperset(of: ids) &&
                        candidate.start <= movement.start && candidate.end >= movement.end
                    let full = acceptedMode == nil ? String(localized: "검토 전 길찾기 후보입니다. 경로 계산 성공은 실제 수단·이동의 증명이 아닙니다.")
                        : String(localized: "선택한 수단의 검토 전 길찾기 후보입니다. 실제 경로는 미확인입니다.")
                    var record = row(complete ? .candidate : .partial,
                        complete ? full : String(localized: "일부 기록만 포함한 길찾기 후보입니다. 나머지 이동은 미확인입니다."), id)
                    let history = proposals[movement.id] ?? []
                    if complete, acceptedMode == nil, !history.contains(where: { routing.review(for: $0.id) != nil }) {
                        record.hasUntriedRoadModeSource = RetainedRoadTrial.missingModeAttempts(history, catalog: catalog).contains { attempt in
                            !invalidDatasets.contains(attempt.datasetID) && datasets.contains { dataset in
                                !history.contains { $0.mode == attempt.mode && $0.datasetID == dataset && $0.hasCurrentTiming &&
                                    !$0.isPartial && $0.maximumSnapDistance == attempt.maximumSnapDistance && $0.points == attempt.points &&
                                    catalog[dataset] == $0.datasetDigest }
                            }
                        }
                    }
                    records.append(record); continue
                }
                if accessRestrictedMovements.contains(movement.id) {
                    records.append(row(.restrictedAccess, String(localized: "이전 길찾기 후보에 통행 허가가 필요한 길이나 항공기 이동 구역이 포함돼 지도에 표시하지 않습니다. 실제 이동을 뒷받침할 위치 기록이나 직접 수정한 경로가 필요합니다.")))
                    continue
                }
                if let reason = skipped[movement.id] {
                    switch reason {
                    case .nearby: records.append(row(.nearby, String(localized: "첫 기록에서100m 이내의 가까운 촬영 지점으로 자동 계산을 생략했습니다. 그 사이 실제 동선은 확인되지 않았습니다.")))
                    case .longGap: records.append(row(.needsEvidence, String(localized: "6시간 넘는 기록 공백입니다. 중간 활동·이동을 알 수 없어 도로로 자동 연결하지 않습니다.")))
                    case .uncertainLocation: records.append(row(.needsEvidence, String(localized: "위치 오차 범위가 넓어 정확한 경유점으로 사용할 수 없습니다. 사진 장소·위치를 먼저 검토하세요.")))
                    case .insufficientEvidence: records.append(row(.needsEvidence, String(localized: "위치·시각 기록이 부족하거나 중복·역전되어 자동 경로 계산 대상에서 제외했습니다.")))
                    case .tooManyPoints: records.append(row(.needsEvidence, String(localized: "위치 기록이 2,000곳을 넘는 구간이라 자동 경로 계산 대상에서 제외했습니다.")))
                    case .nonRoadOnly: records.append(row(.needsEvidence, String(localized: "도로·도보만으로 설명할 수 없는 구간입니다. 철도·항공·선박의 실제 노선·운항 자료를 연결하세요.")))
                    case .roadTimeConflict: records.append(row(.needsEvidence, String(localized: "두 위치 사이의 직선거리만으로도 기록 시간 안에 도로 계산 기준을 충족할 수 없습니다. 촬영 시각·위치 또는 다른 이동 수단의 근거를 먼저 확인하세요.")))
                    }
                    continue
                }
                let values = (proposals[movement.id] ?? []).filter { acceptedMode == nil || acceptedMode?.recallRoadMode == $0.mode }
                if !values.isEmpty, values.allSatisfy({ routing.review(for: $0.id)?.pathID == nil && routing.review(for: $0.id) != nil }) {
                    records.append(row(.userUnknown, String(localized: "보관한 경로 후보를 사용자가 미확인으로 검토했습니다. 새 경로를 자동으로 채우지 않습니다."))); continue
                }
                if datasets.isEmpty {
                    if !invalidDatasets.isEmpty { records.append(row(.sourceInvalid, String(localized: "일부 도로 자료의 원문을 검증하지 못했습니다. 보관함·자료 출처를 확인하세요."))) }
                    else {
                        // An extract containing only a consecutive run may support that run,
                        // never the whole movement. Only offer a retry with a valid prior attempt.
                        let partial = !values.contains { routing.review(for: $0.id) != nil } &&
                            RetainedRoadTrial.missingModeAttempts(values, catalog: catalog).contains { attempt in
                                attempt.points.count >= 3 && extents.values.contains { RetainedRoadTrial.coversConsecutivePoints($0, attempt) }
                            }
                        var item = row(.missingNetwork, partial ? String(localized: "구간 전체를 덮는 자료가 없습니다. 이어지는 일부 위치 기록은 보관 도로로 시험할 수 있습니다.") :
                            String(localized: "이 구간 전체를 포함하는 도로 자료가 없습니다. 해당 지역 자료가 필요하며 선을 임의로 연결하지 않습니다."))
                        item.canPreviewPartialExtract = partial
                        records.append(item)
                    }
                } else if values.isEmpty {
                    let detail = acceptedMode == nil ? String(localized: "자료 범위에는 포함되지만 아직 계산한 경로가 없습니다. 범위 포함만으로 연결 가능한 도로가 있다는 뜻은 아닙니다.")
                        : String(localized: "선택한 이동 수단의 경로는 아직 계산하지 않았습니다. 다른 수단의 후보는 지도에 대신 표시하지 않습니다.")
                    records.append(row(.notCalculated, detail))
                } else {
                    let available = Set(datasets)
                    let inScope = values.filter {
                        available.contains($0.datasetID) && sources[$0.datasetID]?.contentDigest == $0.datasetDigest
                    }
                    let current = inScope.filter { $0.hasCurrentTiming && !$0.isPartial }
                    if current.isEmpty {
                        if inScope.contains(where: { !$0.hasCurrentTiming && !$0.isPartial }) {
                            records.append(row(.calculationFailed,
                                String(localized: "이전 차량 속도 기준으로 계산한 경로입니다. 이력은 유지하고 새 기준으로 다시 계산하기 전에는 지도에 표시하지 않습니다.")))
                            continue
                        }
                        var untested = row(.notCalculated,
                            String(localized: "이전 계산은 이 구간에 적용할 수 없습니다. 현재 범위에 맞는 자료로는 아직 계산하지 않았습니다."))
                        untested.hasPreviousOutOfScopeAttempt = true
                        records.append(untested)
                        continue
                    }
                    let latestByMode = Dictionary(grouping: current, by: \.mode).compactMapValues { $0.max(by: isEarlier) }
                    let timeReason = String(localized: "계산한 후보가 모두 기록된 구간 시간 안에 들어오지 않아 선을 표시하지 않습니다. 촬영 시각·위치 또는 다른 이동 수단의 근거를 확인하세요.")
                    let notes = RoadMode.allCases.compactMap { mode -> RecallRouteCoverage.CalculationNote? in
                        guard let proposal = latestByMode[mode], let source = sources[proposal.datasetID] else { return nil }
                        let timeConflict = proposal.unknownReason == nil && !proposal.options.isEmpty &&
                            proposal.options.allSatisfy { $0.path.feasibleUnderProfile == false }
                        guard timeConflict || !(proposal.unknownReason ?? "").isEmpty else { return nil }
                        return .init(id: proposal.id, mode: mode, sourceTitle: source.title,
                            maximumSnapDistance: proposal.maximumSnapDistance,
                            reason: timeConflict ? timeReason : String((proposal.unknownReason ?? "").prefix(600)),
                            isTimeConflict: timeConflict, timingConflict: timeConflict ? sharedTimingConflict(proposal) : nil)
                    }
                    let latest = latestByMode.values.max(by: isEarlier)
                    let timeOnly = !notes.isEmpty && notes.count == latestByMode.count && notes.allSatisfy(\.isTimeConflict)
                    let detail = timeOnly ? timeReason : notes.contains(where: \.isTimeConflict)
                        ? String(localized: "수단마다 실패 이유가 다릅니다. 일부 후보는 기록 시간과 맞지 않습니다. 수단별 계산 사유를 확인하세요.")
                        : String(localized: "보관한 계산에서 연결 가능하고 시간 조건을 만족하는 경로를 찾지 못했습니다. 수단·경유점·도로 연결을 검토하세요.")
                    var record = row(timeOnly ? .calculatedTimeConflict : .calculationFailed, detail, latest?.id)
                    record.calculationNotes = notes
                    records.append(record)
                }
            }
            return records
        }
        return runs.flatMap { $0 }.sorted { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }
    }

    private static func isEarlier(_ a: RoadRouteProposal, _ b: RoadRouteProposal) -> Bool {
        (a.createdAt, a.id.uuidString) < (b.createdAt, b.id.uuidString)
    }

    static func sharedTimingConflict(_ proposal: RoadRouteProposal) -> RecallRouteCoverage.TimingConflict? {
        let points = proposal.points
        let timings = proposal.options.map(\.path.minimumLegDurations)
        guard points.count >= 2, !timings.isEmpty,
              timings.allSatisfy({ $0.count == points.count - 1 }) else { return nil }
        var strongest: (index: Int, minimum: TimeInterval, excess: TimeInterval)?
        var count = 0
        for i in 0..<(points.count - 1) {
            let recorded = points[i + 1].timestamp.timeIntervalSince(points[i].timestamp)
            let candidates = timings.map { $0[i] }
            guard recorded.isFinite, recorded >= 0,
                  candidates.allSatisfy({ $0.isFinite && $0 > recorded }),
                  let minimum = candidates.min() else { continue }
            count += 1
            let excess = minimum - recorded
            if strongest.map({ $0.excess < excess }) ?? true { strongest = (i, minimum, excess) }
        }
        guard let strongest else { return nil }
        let earlier = points[strongest.index], later = points[strongest.index + 1]
        return .init(earlier: .init(earlier), later: .init(later),
            minimumSeconds: strongest.minimum, conflictingPairCount: count,
            observedSeparationMeters: GeoMath.distance(earlier.coordinate, later.coordinate))
    }
    private static func hasCompleteGeometry(_ source: JournalRouteSource) -> Bool {
        !source.parts.isEmpty && source.parts.allSatisfy { $0.state != .unknown && ($0.geometry?.count ?? 0) >= 2 }
    }

    private static func completeStage(_ saved: RecallRouteStageSelection, current: RecallRoutePartitionState,
        routes: [JournalRouteSource], observations: [UUID: TrackObservation]) -> Bool {
        guard let stage = current.stages.first(where: { $0.stage.id == saved.stage.id }),
              let choice = current.choices.first(where: { $0.stageID == stage.id })?.pathID else { return false }
        if let road = stage.proposal {
            return road.points.map(\.id) == stage.stage.observationIDs &&
                routes.contains { $0.kind == .road && $0.proposalID == road.id && hasCompleteGeometry($0) }
        }
        let source: JournalRouteSource?
        // The saved line, or the one the stage was matched to again (`TransportNetworkPath.rematch`).
        if saved.transportPath != nil, let path = stage.transportPaths.first(where: { $0.id == choice }) {
            source = routes.first { $0.kind == .transportNetwork && $0.proposalID == path.id && $0.reviewID == saved.stage.id }
        } else if let option = stage.transitOptions.first(where: { $0.id == choice }) {
            source = routes.first { $0.kind == .transit && $0.proposalID == option.proposal.id && $0.reviewID == option.latestReviewID }
        } else if let option = stage.flightOptions.first(where: { $0.id == choice }),
                  option.proposal.geometry.kind == .recordedTrackSamples {
            source = routes.first { $0.kind == .flight && $0.proposalID == option.proposal.id && $0.reviewID == option.latestReviewID }
        } else { return false }
        guard let source, hasCompleteGeometry(source),
              let first = stage.stage.observationIDs.first.flatMap({ observations[$0] }),
              let last = stage.stage.observationIDs.last.flatMap({ observations[$0] }),
              let routeStart = source.parts.first?.geometry?.first,
              let routeEnd = source.parts.last?.geometry?.last else { return false }
        // Require coincident ends to within numerical/map precision. A good
        // timetable match alone does not account for getting to/from a stop.
        guard GeoMath.distance(first.coordinate, routeStart) <= 1,
              GeoMath.distance(last.coordinate, routeEnd) <= 1 else { return false }
        return partsConnect(source.parts)
    }

    private static func partsConnect(_ parts: [JournalRoutePart]) -> Bool {
        zip(parts, parts.dropFirst()).allSatisfy { previous, next in
            guard let a = previous.geometry?.last, let b = next.geometry?.first else { return false }
            return GeoMath.distance(a, b) <= 1
        }
    }
}
