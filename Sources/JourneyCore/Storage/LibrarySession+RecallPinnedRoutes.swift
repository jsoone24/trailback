import Foundation

extension LibrarySession {
    public func recallPinnedRouteHistory(tripID: UUID) throws -> [RecallPinnedRouteRevision] {
        try database.entities("recallPinnedRoute", as: RecallPinnedRouteRevision.self).filter { $0.tripID == tripID }
    }

    public func prepareRecallPinnedRoute(tripID: UUID, movementID: UUID,
        spec: RecallPinnedRouteSpec) throws -> RecallPinnedRoutePreview {
        try database.execute("BEGIN DEFERRED")
        do { let result = try readRecallPinnedRoute(tripID: tripID, movementID: movementID, spec: spec)
            try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func readRecallPinnedRoute(tripID: UUID, movementID: UUID, spec: RecallPinnedRouteSpec) throws -> RecallPinnedRoutePreview {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let last = workspace.analysis?.movements.first(where: { $0.id == movementID })?.pointIDs.last else {
            throw LibraryError.temporal(String(localized: "현재 분석의 이동 구간을 먼저 선택하세요."))
        }
        // Keep the evidence checks in the same transaction; reconstruct the trip only once.
        let scope = try prepareRecallRouteStages(tripID: tripID, movementID: movementID, datasetID: nil,
            boundaries: [.init(endObservationID: last, mode: .unknown)], maximumSnapDistance: 100,
            modeSuggestion: nil, automaticallySelectSources: false, railTrialContext: nil, transactionWorkspace: workspace)
        let waypoints = spec.provider == .manualDrawing ? [] : try spec.waypoints(input: scope.input)
        var digests = scope.sourceDigests
        let dataset: NetworkDataset?
        let paths: [RecallPinnedNetworkPath]
        guard spec.drawingParts == nil || spec.provider == .manualDrawing else { throw pinnedRouteChanged() }
        if let parts = spec.drawingParts {
            guard spec.drawing == nil, spec.datasetID == nil, spec.mode == .unknown,
                  (1...RecallManualRoutePart.maximumCount).contains(parts.count),
                  parts.count > 1 || parts[0].taxiReference != nil else { throw pinnedRouteChanged() }
            for part in parts {
                if let reference = part.taxiReference, part.mode != .flight || !reference.isValid {
                    throw pinnedRouteChanged()
                }
                _ = try manualDrawingDistance(part.geometry)
            }
            dataset = nil; paths = []
        } else if spec.provider == .manualDrawing {
            guard spec.datasetID == nil, let points = spec.drawing, (2...512).contains(points.count) else {
                throw LibraryError.temporal(String(localized: "지도에 서로 다른 두 지점 이상을 그려주세요."))
            }
            let geometry = points
            let distance = try manualDrawingDistance(geometry)
            dataset = nil
            paths = [.init(id: UUID(), geometry: geometry, wayIDs: [], snaps: [], distanceMeters: distance,
                minimumLegDurations: [], feasible: true,
                assumptions: ["사용자가 직접 그린 경로입니다. GPS 관측이나 도로망 계산이 아니며 이동 시간과 실제 경로는 검증하지 않았습니다."])]
        } else if spec.provider == .localNetwork {
            // The road datasets alone, as `routingSnapshot()` has them, without decoding every road proposal.
            let sources = try database.entities("networkDataset", as: NetworkDataset.self).filter { spec.datasetID == nil || $0.id == spec.datasetID }
                .sorted { $0.importedAt == $1.importedAt ? $0.id.uuidString < $1.id.uuidString : $0.importedAt > $1.importedAt }
            guard sources.count <= 64 else { throw LibraryError.temporal(String(localized: "교통망 자료64개 이하에서 자동 선택하세요.")) }
            var selected: NetworkDataset?, candidates: [RecallPinnedNetworkPath] = []
            var failures: [String] = []
            for source in sources {
                try Task.checkCancellation()
                do {
                    let extent = try networkExtent(datasetID: source.id)
                    guard waypoints.allSatisfy({ extent.contains($0.coordinate, marginMeters: spec.maximumSnapDistance) }) else { continue }
                    let computed = try RecallPinnedRouter.candidates(in: network(datasetID: source.id), spec: spec, input: scope.input)
                    if computed.contains(where: \.feasible) { selected = source; candidates = computed; break }
                    if selected == nil { selected = source; candidates = computed }
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append(source.title + ": " + error.localizedDescription) }
            }
            guard let source = selected else {
                throw LibraryError.temporal(String(localized: "핀·수단·제외 구역에 맞는 교통망 경로를 찾지 못했습니다. ") + failures.prefix(3).joined(separator: " · "))
            }
            dataset = source; paths = candidates; digests[source.id.uuidString] = source.contentDigest
        } else {
            guard spec.datasetID == nil, waypoints.count <= 129 else {
                throw LibraryError.temporal(String(localized: "핀 경로는 교통망 자료 선택 없이129개 이하의 경유점으로 정하세요."))
            }
            dataset = nil; paths = []
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let proof = try encoder.encode(PinnedRouteSourceProof(points: scope.input.points,
            support: scope.supportingTrackPoints, digests: digests, method: RecallPinnedRouteRevision.methodVersion))
        let previous = try recallPinnedRouteHistory(tripID: tripID).last { $0.movementID == movementID && $0.analysisID == scope.analysisID }
        return .init(tripID: tripID, tripRevisionID: scope.tripRevisionID, analysisID: scope.analysisID,
            analysisSignature: scope.analysisSignature, movementID: movementID, input: scope.input, spec: spec,
            sourceFingerprint: FileDigest.sha256(proof), sourceDigests: digests, dataset: dataset, paths: paths,
            previousID: previous?.id, partitionID: scope.previousPartitionID)
    }

    @discardableResult public func acceptRecallPinnedRoute(_ preview: RecallPinnedRoutePreview,
        pathID: UUID?, reason: String) throws -> RecallPinnedRouteRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000 else { throw LibraryError.temporal(String(localized: "핀·수단·제외한 위치 기록을 검토한 이유를4,000자 이내로 적어주세요.")) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let fresh = try readRecallPinnedRoute(tripID: preview.tripID, movementID: preview.movementID, spec: preview.spec)
            guard fresh.tripRevisionID == preview.tripRevisionID, fresh.analysisID == preview.analysisID,
                  fresh.analysisSignature == preview.analysisSignature, fresh.sourceFingerprint == preview.sourceFingerprint,
                  fresh.previousID == preview.previousID, fresh.partitionID == preview.partitionID,
                  fresh.sourceDigests == preview.sourceDigests, fresh.dataset == preview.dataset else { throw pinnedRouteChanged() }
            let path: RecallPinnedNetworkPath?
            if preview.spec.provider != .appleDisplayOnly && preview.spec.drawingParts == nil {
                guard let old = preview.paths.first(where: { $0.id == pathID && $0.feasible }),
                      let computed = fresh.paths.first(where: { $0.feasible && $0.matches(old) }) else { throw pinnedRouteChanged() }
                path = computed
            } else {
                guard pathID == nil else { throw pinnedRouteChanged() }; path = nil
            }
            let value = RecallPinnedRouteRevision(id: UUID(), tripID: fresh.tripID, tripRevisionID: fresh.tripRevisionID,
                analysisID: fresh.analysisID, analysisSignature: fresh.analysisSignature, movementID: fresh.movementID,
                sourceFingerprint: fresh.sourceFingerprint, sourceDigests: fresh.sourceDigests, spec: fresh.spec, path: path,
                reason: reason, createdAt: Date(), supersedesID: fresh.previousID, partitionID: fresh.partitionID,
                method: RecallPinnedRouteRevision.methodVersion, isRetracted: false)
            try database.insert(value, id: value.id, kind: "recallPinnedRoute")
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Retraction is append-only. Older geometry and constraints remain inspectable.
    @discardableResult public func retractRecallPinnedRoute(id: UUID, reason: String) throws -> RecallPinnedRouteRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000 else { throw pinnedRouteChanged() }
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let old = try database.entities("recallPinnedRoute", as: RecallPinnedRouteRevision.self).first(where: { $0.id == id }),
                  try recallPinnedRouteHistory(tripID: old.tripID).last(where: { $0.movementID == old.movementID && $0.analysisID == old.analysisID })?.id == id else {
                throw pinnedRouteChanged()
            }
            let value = RecallPinnedRouteRevision(id: UUID(), tripID: old.tripID, tripRevisionID: old.tripRevisionID,
                analysisID: old.analysisID, analysisSignature: old.analysisSignature, movementID: old.movementID,
                sourceFingerprint: old.sourceFingerprint, sourceDigests: old.sourceDigests, spec: old.spec, path: old.path,
                reason: reason, createdAt: Date(), supersedesID: old.id, partitionID: old.partitionID,
                method: old.method, isRetracted: true)
            try database.insert(value, id: value.id, kind: "recallPinnedRoute")
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// ⌘Z of `retractRecallPinnedRoute`: the route taken back (`id`, the retracting row) stands again.
    /// Append-only: a copy that is not retracted goes on top. A route pinned over stages follows them: when
    /// those stages were taken back and put back as well, the copy names the composition standing now, which
    /// is the same stages under a newer row. Turned away when the move's pin changed since. When the trip has
    /// been worked out again since, the route is pinned on the same move of the analysis standing now.
    @discardableResult public func restoreRecallPinnedRoute(id: UUID, reason: String) throws -> RecallPinnedRouteRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000 else { throw pinnedRouteChanged() }
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let old = try database.entities("recallPinnedRoute", as: RecallPinnedRouteRevision.self).first(where: { $0.id == id }),
                  old.isRetracted,
                  try recallPinnedRouteHistory(tripID: old.tripID).last(where: { $0.movementID == old.movementID && $0.analysisID == old.analysisID })?.id == id else {
                throw pinnedRouteChanged()
            }
            let current = try tripWorkspace(tripID: old.tripID)
            if let analysis = current.analysis, analysis.id != old.analysisID {
                // The trip was worked out again since, which never takes a retracted route along: the route is
                // pinned on the same move of the analysis standing now, over the stages standing there if it was
                // laid over stages.
                guard !current.isAnalysisStale else { throw pinnedRouteChanged() }
                let historical = try tripWorkspace(tripID: old.tripID, analysisID: old.analysisID)
                guard let earlier = historical.analysis,
                      let movementID = RecallMovementMatch.pairs(old: RecallMovementMatch.spans(earlier, observations: historical.observations),
                        new: RecallMovementMatch.spans(analysis, observations: current.observations))[old.movementID],
                      let value = try carriedPinnedRoute(old, to: movementID, of: analysis.id,
                        remap: RecallMovementMatch.remapper(old: historical.observations, new: current.observations),
                        reason: reason, createdAt: Date()) else { throw pinnedRouteChanged() }
                try database.insert(value, id: value.id, kind: "recallPinnedRoute")
                try Task.checkCancellation(); try database.execute("COMMIT"); return value
            }
            var partitionID = old.partitionID
            if let earlier = old.partitionID {
                // Only rows that take back or put back the same stages lead from the newest one to the pin's own.
                let rows = try recallRoutePartitions(tripID: old.tripID)
                let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                if let pinned = byID[earlier], var row = rows.last(where: { $0.movementID == pinned.movementID && $0.analysisID == pinned.analysisID }),
                   row.isRetracted != true {
                    let newest = row.id
                    while row.id != earlier, row.stages == pinned.stages, let next = row.supersedesID.flatMap({ byID[$0] }) { row = next }
                    if row.id == earlier { partitionID = newest }
                }
            }
            let value = RecallPinnedRouteRevision(id: UUID(), tripID: old.tripID, tripRevisionID: old.tripRevisionID,
                analysisID: old.analysisID, analysisSignature: old.analysisSignature, movementID: old.movementID,
                sourceFingerprint: old.sourceFingerprint, sourceDigests: old.sourceDigests, spec: old.spec, path: old.path,
                reason: reason, createdAt: Date(), supersedesID: old.id, partitionID: partitionID,
                method: old.method, isRetracted: false)
            try database.insert(value, id: value.id, kind: "recallPinnedRoute")
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func activeRecallPinnedRoutes(workspace: TripWorkspace) throws -> [RecallPinnedRouteRevision] {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else { return [] }
        let records = try recallPinnedRouteHistory(tripID: workspace.revision.trip.id).filter { $0.analysisID == analysis.id }
        var latest: [UUID: RecallPinnedRouteRevision] = [:]
        records.forEach { latest[$0.movementID] = $0 }
        let partitions = try activeRecallRoutePartitions(workspace: workspace)
        return try latest.values.filter { value in
            guard !value.isRetracted, value.method == RecallPinnedRouteRevision.methodVersion,
                  value.tripRevisionID == workspace.revision.id, value.analysisSignature == analysis.inputSignature,
                  !partitions.contains(where: { $0.movementID == value.movementID && $0.id != value.partitionID }),
                  // A route pinned over stages goes with them when they are taken back.
                  value.partitionID.map({ id in partitions.contains { $0.id == id } }) ?? true else { return false }
            // A route pinned for Apple to draw is kept as it was saved but no longer stands: nothing asks
            // Apple for routes, so its move goes back to the roads saved on this Mac, the arc or 미확인.
            if value.spec.provider == .appleDisplayOnly { return false }
            if value.spec.provider == .localNetwork && value.spec.mode == .road &&
                value.path?.drivingTimingVersion != DrivingTimingProfile.version { return false }
            let fresh = try readRecallPinnedRoute(tripID: value.tripID, movementID: value.movementID, spec: value.spec)
            guard fresh.sourceFingerprint == value.sourceFingerprint, fresh.sourceDigests == value.sourceDigests,
                  !value.reason.isEmpty, value.reason.count <= 4000, value.createdAt.timeIntervalSince1970.isFinite else { throw pinnedRouteChanged() }
            if let path = value.path {
                guard path.feasible, fresh.paths.contains(where: { $0.matches(path) }) else { throw pinnedRouteChanged() }
            } else if value.spec.drawingParts == nil { throw pinnedRouteChanged() }
            return true
        }.sorted { $0.createdAt < $1.createdAt }
    }

    private func manualDrawingDistance(_ points: [GeoCoordinate]) throws -> Double {
        guard (2...512).contains(points.count) else {
            throw LibraryError.temporal(String(localized: "각 구간에 서로 다른 두 지점 이상을 그려주세요."))
        }
        for point in points { _ = try GeoCoordinate(latitude: point.latitude, longitude: point.longitude) }
        let distance = zip(points, points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
        guard distance.isFinite, distance > 0 else { throw LibraryError.temporal(String(localized: "그린 경로의 길이가 0입니다.")) }
        return distance
    }

    private func pinnedRouteChanged() -> LibraryError {
        .temporal(String(localized: "위치 근거·핀·교통망·이동 단계가 바뀌었습니다. 다시 미리 보고 저장하세요. 이전 기록은 보존합니다."))
    }
}

private struct PinnedRouteSourceProof: Encodable {
    let points: [TrackObservation]
    let support: [TrackObservation]
    let digests: [String: String]
    let method: String
}
