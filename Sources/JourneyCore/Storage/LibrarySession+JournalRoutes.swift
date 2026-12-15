import Foundation

extension LibrarySession {
    // A caller supplying partition states must compute them in the same read transaction.
    func journalRoutes(workspace: TripWorkspace, interval: DateInterval, routingInput: RoutingSnapshot? = nil,
                       partitionInput: [RecallRoutePartitionState]? = nil,
                       includeFerryAnchors: Bool = true, applyingOwnerRoutes: Bool = false,
                       onInvalidSource: ((String) -> Void)? = nil) throws -> [JournalRouteSource] {
        guard !workspace.isAnalysisStale, let analysis = workspace.analysis else { return [] }
        let tripID = workspace.revision.trip.id
        var result: [JournalRouteSource] = []
        let pinned = try activeRecallPinnedRoutes(workspace: workspace)
        let pinnedIDs = Set(pinned.map(\.movementID))
        // Only this trip's proposals of this analysis are drawn below.
        let road = try routingInput ?? routingSnapshot(tripID: tripID, analysisID: analysis.id)
        let transportStates = try partitionInput ?? currentRecallRoutePartitionStates(workspace: workspace, routingInput: road)
        let partitions = transportStates.map(\.revision)
        let acceptedModes = try acceptedRecallMovementModes(workspace: workspace)
        let stageRoadIDs = Set(partitions.flatMap(\.proposalIDs))
        for proposal in road.proposals where proposal.tripID == tripID && proposal.analysisID == analysis.id && proposal.analysisSignature == analysis.inputSignature {
            guard proposal.hasCurrentTiming, !pinnedIDs.contains(proposal.movementID) else { continue }
            guard stageRoadIDs.contains(proposal.id) || proposal.matchesMovementMode(acceptedModes[proposal.movementID]) else { continue }
            guard partitions.allSatisfy({ !$0.scope.contains(proposal) || $0.proposalIDs.contains(proposal.id) }) else { continue }
            guard let review = road.review(for: proposal.id), let pathID = review.pathID,
                  let path = proposal.options.first(where: { $0.id == pathID })?.path,
                  path.feasibleUnderProfile != false, let first = proposal.points.first, let last = proposal.points.last,
                  first.timestamp < interval.end, last.timestamp > interval.start else { continue }
            guard try validateMapRouteSource(String(localized: "도로"), report: onInvalidSource, {
                guard let source = road.datasets.first(where: { $0.id == proposal.datasetID }), source.contentDigest == proposal.datasetDigest else {
                    throw JournalError.invalid(String(localized: "도로 경로 출처를 확인할 수 없습니다. 보관함 백업과 경로 검토를 확인하세요."))
                }
                _ = try rawNetwork(datasetID: source.id)
            }), let source = road.datasets.first(where: { $0.id == proposal.datasetID }) else { continue }
            let part = JournalRoutePart(mode: proposal.mode.rawValue, geometry: path.geometry.count >= 2 ? path.geometry : nil,
                state: path.geometry.count >= 2 ? .inferred : .unknown, notes: path.assumptions)
            let provenance = try journalObservationProvenance(proposal.points + (proposal.supportingTrackPoints ?? []))
            var digests = provenance.digests; digests[source.id.uuidString] = source.contentDigest
            result.append(JournalRouteSource(kind: .road, proposalID: proposal.id, reviewID: review.id, analysisID: analysis.id,
                title: "\(proposal.mode.rawValue) · \(source.title)", start: first.timestamp, end: last.timestamp, parts: [part],
                sourceDigests: digests, observationIDs: proposal.points.map(\.id), attribution: journalAttribution(source.attribution,licenseURL:source.licenseURL,places:provenance.mapPlaces), licenseURL: source.licenseURL,
                reason: review.reason, notes: [path.method, "Reviewed inferred network path, not confirmed travel.", proposal.isPartial ? "Partial observation selection." : "All movement observations selected."],mapPlaces:provenance.mapPlaces.isEmpty ? nil : provenance.mapPlaces))
        }
        result += try journalTransitRoutes(tripID: tripID, analysis: analysis, interval: interval, onInvalidSource: onInvalidSource)
        result += try journalFlightRoutes(tripID: tripID, analysis: analysis, interval: interval, onInvalidSource: onInvalidSource)
        let points = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        for state in transportStates {
            guard !pinnedIDs.contains(state.revision.movementID) else { continue }
            for selected in state.revision.stages {
                // The line the stage stands for today: the saved one, or the one matched again when the
                // saved one moved a photo the owner trusts as recorded since. None when that left it unknown.
                guard let saved = selected.transportPath,
                      let choice = state.choices.first(where: { $0.stageID == selected.stage.id })?.pathID,
                      let path = choice == saved.id ? saved
                          : state.stages.first(where: { $0.stage.id == selected.stage.id })?.transportPaths.first(where: { $0.id == choice }),
                      path.feasibleUnderProfile,
                      let firstID = selected.stage.observationIDs.first, let lastID = selected.stage.observationIDs.last,
                      let start = points[firstID]?.timestamp, let end = points[lastID]?.timestamp,
                      start < interval.end, end > interval.start,
                      let datasetID = selected.stageDatasetID ?? state.revision.datasetID,
                      let source = road.datasets.first(where: { $0.id == datasetID }) else { continue }
                let observed = selected.stage.observationIDs.compactMap { points[$0] }
                let provenance = try journalObservationProvenance(observed)
                result.append(.init(kind: .transportNetwork, proposalID: path.id, reviewID: selected.stage.id,
                    analysisID: analysis.id, title: "\(path.mode.rawValue) · \(source.title)", start: start, end: end,
                    parts: [.init(mode: path.mode.rawValue, geometry: path.geometry, state: .inferred, notes: path.assumptions)],
                    sourceDigests: state.revision.sourceDigests, observationIDs: selected.stage.observationIDs,
                    attribution: journalAttribution(source.attribution, licenseURL: source.licenseURL, places: provenance.mapPlaces),
                    licenseURL: source.licenseURL, reason: state.revision.reason,
                    notes: [path.id == saved.id ? "Human-reviewed physical transport network hypothesis; service/boarding not established."
                            : "Physical transport network hypothesis matched again from the recorded positions; the reviewed line moved a position the owner trusts as recorded.",
                        "Retained partition revision: \(state.revision.id)"], mapPlaces: provenance.mapPlaces.isEmpty ? nil : provenance.mapPlaces))
            }
        }
        let scopes = pinned.compactMap { record in analysis.movements.first { $0.id == record.movementID } }
        result.removeAll { source in
            [.transit, .flight].contains(source.kind) && scopes.contains {
                source.start >= $0.start && source.end <= $0.end
            }
        }
        for record in pinned {
            guard let movement = analysis.movements.first(where: { $0.id == record.movementID }),
                  movement.start < interval.end, movement.end > interval.start else { continue }
            let isDrawing = record.spec.provider == .manualDrawing
            let source = isDrawing ? nil : road.datasets.first { $0.id == record.spec.datasetID } ?? road.datasets.first {
                record.sourceDigests[$0.id.uuidString] == $0.contentDigest
            }
            let drawingNotes = ["사용자가 직접 그린 경로입니다. 구간별 시각과 실제 이동은 확인되지 않았습니다."]
            let containsTaxiReference = record.spec.drawingParts?.contains { $0.taxiReference != nil } == true
            let notes = record.spec.drawingParts != nil ? drawingNotes : record.path?.assumptions ?? ["보관·내보내기에는 사용자 핀·수단·제외 제약만 남습니다."]
            result.append(.init(kind: .pinnedConstraint, proposalID: record.id, reviewID: record.id,
                analysisID: analysis.id, title: record.spec.provider == .manualDrawing ? "직접 그린 경로" : "사용자 핀 · \(record.spec.mode.rawValue)", start: movement.start, end: movement.end,
                parts: record.spec.drawingParts?.map { part in
                    let taxiNotes = part.taxiReference.map {
                        ["\($0.airport) 항공기 지상 이동 · 사용자가 선택한 유도로 참고선 · OSM way \($0.wayID). 실제 푸시백이나 지상 이동을 확인하지 않았습니다."]
                    } ?? []
                    return .init(mode: part.mode.rawValue, geometry: part.geometry, state: .inferred,
                        notes: drawingNotes + taxiNotes, taxiReference: part.taxiReference)
                } ?? [.init(mode: record.spec.mode.rawValue, geometry: record.path?.geometry,
                    state: record.path == nil ? .unknown : .inferred, notes: notes)], sourceDigests: record.sourceDigests,
                observationIDs: movement.pointIDs, attribution: containsTaxiReference ? "사용자 직접 입력 · \(RecallManualRoutePart.TaxiReference.attribution)" :
                    source?.attribution ?? (isDrawing ? "사용자 직접 입력" : "사용자가 지정한 경유 제약"),
                licenseURL: containsTaxiReference ? RecallManualRoutePart.TaxiReference.licenseURL : source?.licenseURL, reason: record.reason,
                notes: notes + [isDrawing ? "사용자 직접 그리기 이력: \(record.id)" : "사용자 핀·제외 구역 이력: \(record.id)",
                    "원래 위치 기록과 기존 경로 검토는 보존됩니다."]))
        }
        result += try excursionJournalRoutes(workspace: workspace, interval: interval,
            excluded: pinnedIDs.union(partitions.map(\.movementID)), onInvalidSource: onInvalidSource)
        if includeFerryAnchors {
            do { result += try ferryAnchorJournalRoutes(workspace: workspace, interval: interval, onInvalidSource: onInvalidSource) }
            catch is CancellationError { throw CancellationError() }
            catch {
                guard let onInvalidSource else { throw error }
                onInvalidSource(String(localized: "저장한 페리 후보의 근거를 확인하지 못해 표시하지 않습니다."))
            }
        }
        // A route the owner drew takes its time over from every automatic or earlier line that lies
        // (mostly) within it. Nothing computed for that time is changed; it is only not drawn, so only
        // what draws routes asks for this, never what decides what to store or work out again.
        // An unreadable drawn route never hides the reviewed routes.
        let owners: [(route: RecallOwnerRoute, interval: DateInterval)]
        if applyingOwnerRoutes {
            do { owners = try activeRecallOwnerRoutes(workspace: workspace) }
            catch {
                owners = []
                onInvalidSource?(String(localized: "직접 그린 경로 기록을 읽지 못해 자동 경로를 표시합니다."))
            }
        } else { owners = [] }
        if !owners.isEmpty {
            let spans = owners.map(\.interval)
            result.removeAll { RecallOwnerRouteCoverage.covers(start: $0.start, end: $0.end, spans: spans) }
            for owner in owners where owner.interval.start < interval.end && owner.interval.end > interval.start {
                result.append(ownerJournalRoute(owner.route, interval: owner.interval, analysisID: analysis.id))
            }
        }
        return result.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
    }
    func journalTransitRoutes(tripID: UUID, analysis: TripAnalysis, interval: DateInterval,
                                      movementID: UUID? = nil, currentWorkspace: TripWorkspace? = nil,
                                      onInvalidSource: ((String) -> Void)?) throws -> [JournalRouteSource] {
        let state = try transitRouteSnapshot()
        var result: [JournalRouteSource] = []
        for proposal in state.proposals where proposal.tripID == tripID && proposal.analysisID == analysis.id && proposal.analysisSignature == analysis.inputSignature {
            if let movementID, proposal.photoWindowMovementID != movementID { continue }
            guard let review = state.review(for: proposal.id), let optionID = review.optionID,
                  let option = proposal.options.first(where: { $0.id == optionID && $0.fitsEndpointConstraints }),
                  let first = option.legs.first, let last = option.legs.last else { continue }
            let bracketed = proposal.photoWindowMovementID != nil
            let start = bracketed ? (proposal.observations.first?.timestamp ?? first.departure) : first.departure
            let end = bracketed ? (proposal.observations.last?.timestamp ?? last.arrival) : last.arrival
            guard start < interval.end, end > interval.start else { continue }
            guard try validateMapRouteSource(String(localized: "대중교통"), report: onInvalidSource, {
                guard let source = state.datasets.first(where: { $0.id == proposal.datasetID }), source.contentDigest == proposal.datasetDigest else {
                    throw JournalError.invalid(String(localized: "대중교통 경로 출처를 확인할 수 없습니다. 보관함 백업과 경로 검토를 확인하세요."))
                }
                try validateTransitProposal(proposal, currentWorkspace: currentWorkspace)
            }), let source = state.datasets.first(where: { $0.id == proposal.datasetID }) else { continue }
            var parts = option.legs.map { leg in
                let geometry = leg.geometry.flatMap { $0.count >= 2 ? $0 : nil }
                return JournalRoutePart(mode: leg.mode.rawValue, geometry: geometry, state: geometry == nil ? .unknown : .inferred, notes: leg.assumptions,
                    interval: bracketed ? DateInterval(start: leg.departure, end: leg.arrival) : nil)
            }
            parts += proposal.unknownConnections(for: option).flatMap { gap in
                let reason: String
                switch gap {
                case .approach: reason = "탑승 지점까지의 접근 경로는 미확인입니다."
                case .egress: reason = "하차 지점 이후의 경로는 미확인입니다."
                case .transfer: reason = "하차 지점과 다음 탑승 지점 사이 경로는 미확인입니다."
                }
                let timing: DateInterval? = switch (bracketed, gap) {
                case (true, .approach): DateInterval(start: start, end: first.departure)
                case (true, .transfer) where option.legs.count == 2: DateInterval(start: first.arrival, end: last.departure)
                case (true, .egress): DateInterval(start: last.arrival, end: end)
                default: nil
                }
                return proposal.connectionParts(gap: gap, interval: timing, reason: reason)
            }
            if bracketed {
                parts = parts.filter { $0.interval.map { $0.start < interval.end && $0.end > interval.start } ?? true }
                    .sorted { ($0.interval?.start ?? start) < ($1.interval?.start ?? start) }
            }
            let provenance = try journalObservationProvenance(proposal.observations)
            var digests = provenance.digests; digests[source.id.uuidString] = source.contentDigest
            let accessRoads = proposal.railAccessRoads ?? []
            for road in accessRoads { digests[road.source.id.uuidString] = road.source.contentDigest }
            let credits = [journalAttribution(source.attribution,licenseURL:source.licenseURL,places:provenance.mapPlaces)] +
                accessRoads.map { journalAttribution($0.source.attribution, licenseURL: $0.source.licenseURL, places: []) }
            var title = "\(proposal.fromStopID) → \(proposal.toStopID)"
            if proposal.photoWindowMovementID != nil, let cached = transitCache, cached.id == source.id,
               let from = cached.feed.stops[proposal.fromStopID], let to = cached.feed.stops[proposal.toStopID] {
                title = "\(from.name) → \(to.name)"
            }
            result.append(JournalRouteSource(kind: .transit, proposalID: proposal.id, reviewID: review.id, analysisID: analysis.id,
                title: title, start: start, end: end, parts: parts,
                sourceDigests: digests, observationIDs: proposal.observations.map(\.id), attribution: credits.joined(separator: " · "), licenseURL: source.licenseURL,
                reason: review.reason, notes: option.assumptions + ["Reviewed timetable hypothesis, not confirmed boarding. Unknown shapes remain absent."], photoRailMovementID: proposal.photoWindowMovementID, mapPlaces:provenance.mapPlaces.isEmpty ? nil : provenance.mapPlaces))
        }
        return result
    }
    private func journalFlightRoutes(tripID: UUID, analysis: TripAnalysis, interval: DateInterval,
                                      onInvalidSource: ((String) -> Void)?) throws -> [JournalRouteSource] {
        let state = try flightRouteSnapshot()
        var result: [JournalRouteSource] = []
        for proposal in state.proposals where proposal.tripID == tripID && proposal.analysisID == analysis.id && proposal.analysisSignature == analysis.inputSignature {
            guard let review = state.review(for: proposal.id), review.keep, proposal.fitsEvidenceBounds,
                  let evidence = state.evidence.first(where: { $0.id == proposal.evidenceID }),
                  evidence.annotation.departure < interval.end, evidence.annotation.arrival > interval.start else { continue }
            guard try validateMapRouteSource(String(localized: "항공"), report: onInvalidSource, {
                try validateFlightProposal(proposal)
            }) else { continue }
            var parts = proposal.geometry.segments.map { segment in
                JournalRoutePart(mode: "flight", geometry: segment.geometry.count >= 2 ? segment.geometry : nil,
                    state: segment.geometry.count >= 2 ? segment.state : .unknown, notes: [proposal.geometry.kind.rawValue])
            }
            parts += proposal.geometry.gaps.map { JournalRoutePart(mode: "flight", geometry: nil, state: .unknown, notes: [$0.reason]) }
            if parts.isEmpty { parts = [JournalRoutePart(mode: "flight", geometry: nil, state: .unknown, notes: proposal.geometry.notes)] }
            var digests = proposal.sourceDigests; digests[evidence.id.uuidString] = evidence.bundleDigest
            result.append(JournalRouteSource(kind: .flight, proposalID: proposal.id, reviewID: review.id, analysisID: analysis.id,
                title: evidence.annotation.label, start: evidence.annotation.departure, end: evidence.annotation.arrival, parts: parts,
                sourceDigests: digests, observationIDs: proposal.observations.map(\.id), attribution: evidence.annotation.attribution, licenseURL: nil, reason: review.reason,
                notes: proposal.assumptions + proposal.geometry.notes + [
                    evidence.sourceBasis == .humanStatement ? "사용자가 직접 확인해 작성한 항공 기록입니다. 항공권·공식 운항 자료·관측 항적이 아닙니다." : "직접 입력한 항공 문서 항목입니다. 실제 탑승·운항을 확정하지 않습니다.",
                    "Association with this journey remains inferred; samples do not confirm flight identity or between-sample positions."]))
        }
        return result
    }
    func validateMapRouteSource(_ category: String, report: ((String) -> Void)?,
                                        _ validate: () throws -> Void) throws -> Bool {
        do {
            try validate()
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let report else { throw error }
            report(String(localized: "\(String(describing: category)) 경로 출처를 확인하지 못해 해당 경로를 숨겼습니다."))
            return false
        }
    }
    func journalObservationProvenance(_ points: [TrackObservation],
        knownSources: [EvidenceSource]? = nil) throws -> (digests:[String:String],mapPlaces:[PhotoMapPlaceReference]) {
        let sources = try knownSources ?? temporalSnapshot(includePhotoGPS: true).sources
        var digests: [String: String] = [:]
        var places:[PhotoMapPlaceReference] = []
        for id in Set(points.map(\.sourceID)) {
            guard let source = sources.first(where: { $0.id == id }), let raw = try rawEvidence(sourceID: id),
                  FileDigest.sha256(raw) == source.contentDigest else {
                throw JournalError.invalid(String(localized: "경로의 위치 자료 원본을 확인할 수 없습니다. 보관함 백업을 확인하세요."))
            }
            digests[id.uuidString] = source.contentDigest
            if source.kind == .photoLocations {
                for proof in try PhotoLocationEvidence.geotagProofs(in:raw) { digests[proof.sourceID.uuidString] = proof.sourceDigest }
                let mapPlaces = try PhotoLocationEvidence.mapPlaceReferences(in:raw)
                for place in mapPlaces { digests[place.datasetID.uuidString] = place.datasetSHA256 }
                places += mapPlaces
            }
        }
        try verifyPhotoMapPlaceReferences(places, bytesMayBeMissing: true)
        let unique = Dictionary(grouping:places,by:\.id).compactMap { $0.value.first }.sorted { $0.id < $1.id }
        return (digests,unique)
    }
    func journalAttribution(_ base:String,licenseURL:String?,places:[PhotoMapPlaceReference]) -> String {
        let extra = places.filter { $0.attribution != base || $0.licenseURL != licenseURL }
            .map { $0.attribution + ($0.licenseURL.map { " (\($0))" } ?? "") }
        return ([base]+Set(extra).sorted()).joined(separator:" · ")
    }
}
