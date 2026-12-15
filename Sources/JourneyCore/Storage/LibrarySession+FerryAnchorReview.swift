import Foundation

/// Reviewed public geometry between two selected observations. It never
/// substitutes for the original GPS or establishes boarding.
public struct FerryAnchorReview: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let departureID: UUID
    public let arrivalID: UUID
    public let datasetID: UUID
    public let sourceDigest: String
    public let path: TransportNetworkPath
    public let supersedesID: UUID?
    public let isRetracted: Bool

    fileprivate var anchorKey: [UUID] { [departureID, arrivalID] }
}

extension LibrarySession {
    public func ferryAnchorReviewHistory(tripID: UUID) throws -> [FerryAnchorReview] {
        try database.entities("ferryAnchorReview", as: FerryAnchorReview.self).filter { $0.tripID == tripID }
    }

    /// Reopen only the current revision of this crossing. Re-evaluate the
    /// exact saved path against the source bytes, not today's first suggestion.
    public func savedFerryEvidence(tripID: UUID, reviewID: UUID) throws -> (source: String, comparison: FerryAnchorPreview.ObservationComparison) {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            guard let review = try currentFerryAnchorReviews(workspace: workspace).first(where: { $0.id == reviewID }) else {
                throw LibraryError.temporal(String(localized: "현재 지도에 표시되는 페리 후보가 아닙니다."))
            }
            let fresh = try previewFerryBetweenAnchors(tripID: tripID, departureID: review.departureID,
                arrivalID: review.arrivalID, datasetID: review.datasetID)
            guard fresh.source.contentDigest == review.sourceDigest,
                  let path = fresh.paths.first(where: { $0.matchesComputation(review.path) }) else {
                throw LibraryError.temporal(String(localized: "저장한 항로를 원자료에서 다시 확인하지 못했습니다."))
            }
            var verified = Set<UUID>()
            let middle = workspace.observations.filter {
                $0.timestamp > fresh.departure.timestamp && $0.timestamp < fresh.arrival.timestamp
            }
            try verifyRoutingTrackSupport(middle.filter { $0.origin.isTrackEvidence && ($0.accuracyMeters ?? 0) <= 200 }, verified: &verified)
            let result = try fresh.compareIntermediate(middle, path: path)
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return (fresh.source.title, result)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    public func saveFerryAnchorReview(tripID: UUID, preview: FerryAnchorPreview, pathID: UUID,
                                      allowWeakTransportGeometry: Bool = false) throws -> FerryAnchorReview {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let fresh = try previewFerryBetweenAnchors(tripID: tripID, departureID: preview.departure.id,
                arrivalID: preview.arrival.id, datasetID: preview.source.id)
            guard fresh.tripRevisionID == preview.tripRevisionID, fresh.analysisID == preview.analysisID,
                  fresh.departure == preview.departure, fresh.arrival == preview.arrival,
                  fresh.source.contentDigest == preview.source.contentDigest,
                  let old = preview.paths.first(where: { $0.id == pathID && $0.feasibleUnderProfile }),
                  let path = fresh.paths.first(where: { $0.feasibleUnderProfile && $0.matchesComputation(old) }) else {
                throw LibraryError.temporal(String(localized: "위치 기록이나 항로 자료가 바뀌었습니다. 다시 계산한 뒤 저장하세요."))
            }
            guard !fresh.conflictsWithPublishedDuration(path) else {
                throw LibraryError.temporal(String(localized: "촬영 간격이 지도 자료의 편도 소요 시간보다 크게 짧습니다. 출발·도착 기록을 다시 확인하세요."))
            }
            guard !path.weakObservationFit || allowWeakTransportGeometry else {
                throw LibraryError.temporal(String(localized: "위치 기록이 항로에서 벗어난 정도를 확인하세요. 이 후보는 탑승을 확인하지 못합니다."))
            }
            let previous = try ferryAnchorReviewHistory(tripID: tripID).last {
                $0.analysisID == fresh.analysisID && $0.anchorKey == [fresh.departure.id, fresh.arrival.id]
            }
            let review = FerryAnchorReview(id: UUID(), tripID: tripID, tripRevisionID: fresh.tripRevisionID,
                analysisID: fresh.analysisID, departureID: fresh.departure.id, arrivalID: fresh.arrival.id,
                datasetID: fresh.source.id, sourceDigest: fresh.source.contentDigest, path: path,
                supersedesID: previous?.id, isRetracted: false)
            try database.insert(review, id: review.id, kind: "ferryAnchorReview")
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return review
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    public func retractFerryAnchorReview(tripID: UUID, id: UUID) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let history = try ferryAnchorReviewHistory(tripID: tripID)
            guard let old = history.first(where: { $0.id == id && !$0.isRetracted }),
                  history.last(where: { $0.analysisID == old.analysisID && $0.anchorKey == old.anchorKey })?.id == id else {
                throw LibraryError.temporal(String(localized: "현재 표시 중인 항로 후보를 다시 확인하세요."))
            }
            let revision = FerryAnchorReview(id: UUID(), tripID: old.tripID, tripRevisionID: old.tripRevisionID,
                analysisID: old.analysisID, departureID: old.departureID, arrivalID: old.arrivalID, datasetID: old.datasetID,
                sourceDigest: old.sourceDigest, path: old.path, supersedesID: old.id, isRetracted: true)
            try database.insert(revision, id: revision.id, kind: "ferryAnchorReview")
            try Task.checkCancellation()
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    public func currentFerryAnchorReviews(workspace: TripWorkspace) throws -> [FerryAnchorReview] {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else { return [] }
        var latest: [[UUID]: FerryAnchorReview] = [:]
        for review in try ferryAnchorReviewHistory(tripID: workspace.revision.trip.id)
            where review.analysisID == analysis.id && review.tripRevisionID == workspace.revision.id {
            latest[review.anchorKey] = review
        }
        return latest.values.filter { !$0.isRetracted }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func ferryAnchorJournalRoutes(workspace: TripWorkspace, interval: DateInterval,
        onInvalidSource: ((String) -> Void)? = nil) throws -> [JournalRouteSource] {
        let reviews = try currentFerryAnchorReviews(workspace: workspace)
        guard !reviews.isEmpty else { return [] }
        let points = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let photoIndex = FerryPhotoWindow.Index(workspace: workspace)
        let datasets = try networkDatasets()
        var verified = Set<UUID>(), invalid = Set<UUID>()
        var routes: [JournalRouteSource] = []
        for review in reviews {
            try Task.checkCancellation()
            do {
                guard let departure = points[review.departureID], let arrival = points[review.arrivalID],
                      let source = datasets.first(where: { $0.id == review.datasetID && $0.contentDigest == review.sourceDigest }),
                      review.path.mode == .ferry, review.path.feasibleUnderProfile, review.path.geometry.count >= 2,
                      departure.timestamp < arrival.timestamp else {
                    throw LibraryError.temporal(String(localized: "저장한 페리 후보의 근거를 확인할 수 없습니다."))
                }
                guard departure.timestamp < interval.end && arrival.timestamp > interval.start else { continue }
                if invalid.contains(source.id) { continue }
                if !verified.contains(source.id) {
                    do { _ = try rawNetwork(source: source); verified.insert(source.id) }
                    catch is CancellationError { throw CancellationError() }
                    catch { invalid.insert(source.id); throw error }
                }
                let provenance = try journalObservationProvenance([departure, arrival])
                var digests = provenance.digests
                digests[source.id.uuidString] = source.contentDigest
                let notes = ["출발·도착 기록으로 공개 항로를 검토했습니다.",
                    "사이의 위치 기록은 항로에 맞추지 않았습니다. 실제 탑승과 항적은 미확인입니다."]
                routes.append(.init(kind: .transportNetwork, proposalID: review.path.id, reviewID: review.id,
                    analysisID: review.analysisID, title: "페리 · 위치 기록 사이의 항로 후보",
                    start: departure.timestamp, end: arrival.timestamp,
                    parts: [.init(mode: TravelMode.ferry.rawValue, geometry: review.path.geometry, state: .inferred,
                        notes: review.path.assumptions)], sourceDigests: digests, observationIDs: review.anchorKey,
                    attribution: journalAttribution(source.attribution, licenseURL: source.licenseURL, places: provenance.mapPlaces),
                    licenseURL: source.licenseURL, reason: "사용자가 항로 후보를 검토하고 지도에 저장했습니다.",
                    notes: notes, ferryPhotoWindow: photoIndex.window(after: departure.timestamp, before: arrival.timestamp, datasetID: source.id),
                    ferryAnchorReviewID: review.id, mapPlaces: provenance.mapPlaces.isEmpty ? nil : provenance.mapPlaces))
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard let onInvalidSource else { throw error }
                onInvalidSource(String(localized: "저장한 페리 후보의 근거를 확인하지 못해 해당 후보를 숨겼습니다. 확인된 다른 항로는 유지합니다."))
            }
        }
        return routes
    }
}
