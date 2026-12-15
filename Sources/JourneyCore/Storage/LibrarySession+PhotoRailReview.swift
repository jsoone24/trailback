import Foundation

extension LibrarySession {
    /// Recompute against retained bytes before keeping a reviewed hypothesis.
    /// Replace only choices for this movement, retaining all former reviews.
    @discardableResult public func keepPhotoRailCandidate(tripID: UUID, revisionID: UUID,
        analysisID: UUID, movementID: UUID, datasetID: UUID, expectedDigest: String,
        candidateID: String, reason: String, accessRoads: [RailAccessRoad] = []) throws -> TransitRouteProposal {
        let note = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty, note.count <= 4000 else { throw LibraryError.temporal(String(localized: "선택한 근거를 4,000자 이내로 적어 주세요.")) }
        let workspace = try tripWorkspace(tripID: tripID)
        let points = try photoRailPoints(workspace: workspace, revisionID: revisionID, analysisID: analysisID, movementID: movementID)
        let state = try transitRouteSnapshot()
        guard let analysis = workspace.analysis, let source = state.datasets.first(where: { $0.id == datasetID && $0.contentDigest == expectedDigest }) else {
            throw LibraryError.temporal(String(localized: "비교에 쓴 보관 시간표를 다시 선택하세요."))
        }
        let match = try PhotoRailWindow.search(feed: transitFeed(datasetID: datasetID), points: points, source: source.title, matchingID: candidateID)
        guard let c = match.candidates.first(where: { $0.id == candidateID }),
              c.leg.departure >= workspace.revision.trip.start, c.lastLeg.arrival <= workspace.revision.trip.end else {
            throw LibraryError.temporal(String(localized: "현재 위치 기록·여행 기간·시간표에서 이 운행편을 다시 찾지 못했습니다."))
        }
        _ = try journalObservationProvenance(points)
        guard try activeRecallRoutePartitions(workspace: workspace).allSatisfy({ $0.movementID != movementID }),
              try activeRecallPinnedRoutes(workspace: workspace).allSatisfy({ $0.movementID != movementID }) else {
            throw LibraryError.temporal(String(localized: "직접 검토한 이동 단계나 지도 핀이 있습니다. 해당 구간을 먼저 확인하세요."))
        }
        try validateRailAccessRoads(accessRoads, workspace: workspace, movementID: movementID, window: match, candidateID: candidateID)
        let option = TransitRouteOption(id: UUID(), legs: c.legs, transferMinimumSeconds: c.minimumTransferSeconds,
            startDistanceMeters: c.startMeters, endDistanceMeters: c.endMeters, startTimeErrorSeconds: c.before,
            endTimeErrorSeconds: c.after, fitsEndpointConstraints: true,
            assumptions: ["사진의 시각은 탑승 시각이 아닙니다. 열차 전후의 이동·대기 경로와 실제 탑승은 확인되지 않았습니다."])
        let proposal = TransitRouteProposal(id: UUID(), tripID: tripID, analysisID: analysisID, analysisSignature: analysis.inputSignature,
            datasetID: datasetID, datasetDigest: expectedDigest, serviceDay: c.serviceDay, fromStopID: c.leg.fromStopID,
            viaStopID: c.onward?.fromStopID, toStopID: c.lastLeg.toStopID, maximumStopDistance: 750, timeTolerance: 0, observations: points,
            isPartial: true, options: [option], photoWindowMovementID: movementID, stationAnchors: match.stationAnchors, railAccessRoads: accessRoads.isEmpty ? nil : accessRoads, unknownReason: nil,
            requestSignature: "photo-window-v2:\(movementID):\(expectedDigest):\(candidateID)", createdAt: Date())
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            for old in state.proposals where old.tripID == tripID && old.analysisID == analysisID && old.photoWindowMovementID == movementID {
                guard let prior = state.review(for: old.id), prior.optionID != nil else { continue }
                let replaced = TransitRouteReview(id: UUID(), proposalID: old.id, optionID: nil, reason: "이 구간에서 다른 운행편을 검토했습니다.", createdAt: Date(), supersedesID: prior.id)
                try database.insert(replaced, id: replaced.id, kind: "transitReview")
            }
            try database.insert(proposal, id: proposal.id, kind: "transitProposal")
            let review = TransitRouteReview(id: UUID(), proposalID: proposal.id, optionID: option.id, reason: note, createdAt: Date(), supersedesID: nil)
            try database.insert(review, id: review.id, kind: "transitReview")
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return proposal
    }
}

extension LibrarySession {
    /// Use only immediately after a photo-window review edit in an otherwise
    /// unchanged displayed analysis. nil asks the caller to rebuild the full map.
    public func refreshingPhotoRailMovement(_ base: RecallMapWorkspace, tripID: UUID,
        movementID: UUID) throws -> RecallMapWorkspace? {
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isAnalysisStale, !workspace.isHistorical, workspace.revision.id == base.tripRevisionID,
              let analysis = workspace.analysis, base.analysisID == analysis.id,
              let movement = analysis.movements.first(where: { $0.id == movementID }) else { return nil }
        let trip = workspace.revision.trip
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: trip.timeZoneID) else { return nil }
        calendar.timeZone = zone
        // Cross-day edits can change the whole-map multi-day summary.
        guard calendar.isDate(movement.start, inSameDayAs: movement.end) else { return nil }
        let old = base.map
        guard old.layers.count(where: { $0.kind == .reviewedHypothesis }) + old.unknownPartCount < 999 else { return nil }
        let routes = try journalTransitRoutes(tripID: tripID, analysis: analysis, interval: DateInterval(start: trip.start, end: trip.end),
            movementID: movementID, currentWorkspace: workspace, onInvalidSource: nil)
        let updated = try RecallMapBuilder.build(trip: trip, observations: [], routes: routes)
        let layers = old.layers.filter { $0.photoRailMovementID != movementID } + updated.layers
        guard layers.reduce(0, { $0 + $1.geometry.count }) <= 200_000 else { return nil }
        let removed = old.unknownSpans.filter { $0.photoRailMovementID == movementID }.reduce(0) { $0 + $1.count }
        let spans = old.unknownSpans.filter { $0.photoRailMovementID != movementID } + updated.unknownSpans
        let map = RecallMapSnapshot(layers: layers.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start },
            gapCount: old.gapCount, unknownPartCount: old.unknownPartCount - removed + updated.unknownPartCount,
            multiDayRouteCount: old.multiDayRouteCount, warnings: old.warnings, unknownSpans: spans)
        return RecallMapWorkspace(tripRevisionID: base.tripRevisionID, analysisID: analysis.id, map: map,
            reviewedRoadModes: base.reviewedRoadModes, flightPhotoForecasts: base.flightPhotoForecasts,
            photoPositionAdjustments: base.photoPositionAdjustments)
    }
}
