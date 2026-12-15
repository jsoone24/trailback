import Foundation

/// A transient comparison against public geometry. Nothing is recorded in the journey.
public struct FerryMapCrossing: Identifiable, Sendable {
    public let dayID: String
    public let preview: FerryAnchorPreview
    public let path: TransportNetworkPath
    public let interiorCount: Int
    public let isPartialReturn: Bool
    public var start: Date { preview.departure.timestamp }
    public var end: Date { preview.arrival.timestamp }
    public var id: String { "\(preview.source.contentDigest):\(preview.departure.id):\(preview.arrival.id)" }

    // Cameras can describe the same crossing with slightly different anchor times.
    // If overlapping hypotheses disagree about the route or direction, leave them to review.
    static func consolidated(_ rows: [Self]) -> [Self] {
        let sorted = rows.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
        var result: [Self] = [], cluster: [Self] = [], furthest = Date.distantPast
        func finish() {
            guard let first = cluster.first, cluster.allSatisfy({
                $0.preview.source.contentDigest == first.preview.source.contentDigest &&
                Set($0.path.wayIDs) == Set(first.path.wayIDs) &&
                GeoMath.distance($0.preview.departure.coordinate, first.preview.departure.coordinate) <= 200 &&
                GeoMath.distance($0.preview.arrival.coordinate, first.preview.arrival.coordinate) <= 200
            }) else { return }
            let best = cluster.sorted { a, b in
                if a.interiorCount != b.interiorCount { return a.interiorCount > b.interiorCount }
                return (a.start, a.end, a.id) < (b.start, b.end, b.id)
            }[0]
            result.append(best)
        }
        for row in sorted {
            if row.start >= furthest { finish(); cluster.removeAll(keepingCapacity: true) }
            cluster.append(row); furthest = max(furthest, row.end)
        }
        finish()
        return result
    }
}

extension LibrarySession {
    public func ferryMapCrossings(tripID: UUID, revisionID: UUID, analysisID: UUID, days: [TripRecallDay],
                                 referenceFiles: [URL], excluding changed: Set<UUID>) throws -> (lines: [FerryMapCrossing], unavailable: Int) {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try readFerryMapCrossings(tripID: tripID, revisionID: revisionID, analysisID: analysisID,
                days: days, referenceFiles: referenceFiles, excluding: changed)
            try database.execute("COMMIT")
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func readFerryMapCrossings(tripID: UUID, revisionID: UUID, analysisID: UUID, days: [TripRecallDay],
                                       referenceFiles: [URL], excluding changed: Set<UUID>) throws -> (lines: [FerryMapCrossing], unavailable: Int) {
        let w = try readOnlyPreviewWorkspace(tripID: tripID)
        guard !w.isHistorical, !w.isAnalysisStale, w.revision.id == revisionID, w.analysis?.id == analysisID else { throw KnowledgeError.changed }
        let observations = w.observations.filter { ($0.origin == .photoGPS || $0.origin.isTrackEvidence) && ($0.accuracyMeters ?? 0) <= 200 &&
            ($0.recallPhotoID.map { !changed.contains($0) } ?? true) }.sorted { $0.timestamp < $1.timestamp }
        guard observations.count >= 3, !days.isEmpty else { return ([], 0) }
        let modes = try acceptedRecallMovementModes(workspace: w)
        let pinned = Set(try activeRecallPinnedRoutes(workspace: w).map(\.movementID))
        let partitioned = Set(try activeRecallRoutePartitions(workspace: w).map(\.movementID))
        var reviewed = w.analysis!.movements.filter { pinned.contains($0.id) || partitioned.contains($0.id) ||
            (modes[$0.id].map { $0 != .ferry } ?? false) }.map { ($0.start, $0.end) }
        let times = Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0.timestamp) })
        for review in try ferryAnchorReviewHistory(tripID: tripID) where review.analysisID == analysisID && review.tripRevisionID == revisionID {
            if let a = times[review.departureID], let b = times[review.arrivalID] { reviewed.append((a,b)) }
        }
        func lower(_ t: Date) -> Int {
            var a = 0, b = observations.count
            while a < b { let i = (a+b)/2; if observations[i].timestamp < t { a=i+1 } else { b=i } }
            return a
        }
        var verifiedTracks = Set<UUID>()
        var seen = Set<String>(), lines: [FerryMapCrossing] = [], unavailable = 0
        func inspect(_ source: NetworkDataset, _ graph: RoadNetwork) throws {
            guard seen.insert(source.contentDigest).inserted else { return }
            let extent = try NetworkCoverageExtent(network: graph)
            for day in days {
                try Task.checkCancellation()
                let span = observations[lower(day.interval.start)..<lower(day.interval.end.addingTimeInterval(FerryAnchorDiscovery.maximumElapsedSeconds))]
                guard span.contains(where: { day.contains($0.timestamp) && extent.contains($0.coordinate) }),
                      span.lazy.filter({ extent.contains($0.coordinate) }).prefix(3).count >= 3 else { continue }
                guard span.count <= 8_000 else { unavailable += 1; continue }
                let points = Array(span)
                do {
                    let found = try ferryAnchorPreviews(workspace: w, analysisID: analysisID, day: day, points: points, source: source, prepared: graph)
                    var outbound: [FerryMapCrossing] = []
                    func add(_ option: FerryAnchorPreview, path: TransportNetworkPath, partial: Bool) throws {
                        guard path.geometry.count >= 3, !path.weakObservationFit, !reviewed.contains(where: {
                            $0.0 < option.arrival.timestamp && option.departure.timestamp < $0.1
                        }) else { return }
                        let comparison = try option.compareIntermediate(points, path: path)
                        guard comparison.interiorClose > 0 else { return }
                        let ids = Set(comparison.records.filter { !$0.nearEndpoint && $0.meters <= 100 && $0.origin.isTrackEvidence }.map(\.id))
                        if !ids.isEmpty { try verifyRoutingTrackSupport(points.filter { ids.contains($0.id) }, verified: &verifiedTracks) }
                        let line = FerryMapCrossing(dayID: day.id, preview: option, path: path,
                            interiorCount: comparison.interiorClose, isPartialReturn: partial)
                        lines.append(line)
                        if !partial { outbound.append(line) }
                    }
                    for option in found {
                        for path in option.paths { try add(option, path: path, partial: false) }
                    }
                    for line in FerryMapCrossing.consolidated(outbound) {
                        let portions = try line.preview.findReturnPortions(path: line.path, observations: points, day: day)
                        for portion in portions {
                            let reverse = try compareFerryAnchors(in: w, departureID: portion.first.id, arrivalID: portion.last.id,
                                graph: graph, source: source)
                            if let confirmed = try reverse.matchingReturn(portion), let path = confirmed.paths.first {
                                try add(confirmed, path: path, partial: true)
                            }
                        }
                    }
                } catch is CancellationError { throw CancellationError() } catch { unavailable += 1 }
            }
        }
        for url in referenceFiles {
            try Task.checkCancellation()
            do { let (source, graph) = try readFerryFile(url); try inspect(source, graph) }
            catch is CancellationError { throw CancellationError() } catch { unavailable += 1 }
        }
        for source in try networkDatasets() where source.includesTransportWays == true && !seen.contains(source.contentDigest) {
            try Task.checkCancellation()
            do { if let graph = try ferryComparisonGraph(source: source, points: observations, covering: nil) { try inspect(source, graph) } }
            catch is CancellationError { throw CancellationError() } catch { unavailable += 1 }
        }
        try Task.checkCancellation()
        let complete = lines.filter { !$0.isPartialReturn }
        let usable = lines.filter { row in !row.isPartialReturn || !complete.contains(where: {
            $0.start < row.end && row.start < $0.end
        }) }
        return (FerryMapCrossing.consolidated(usable), unavailable)
    }
}
