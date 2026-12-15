import Foundation

/// A person's selection of an inferred public route, never proof of boarding or of the operator.
public struct ExcursionReview: Identifiable, Codable, Sendable {
    public let id, tripID, tripRevisionID, movementID, datasetID: UUID
    public let wayID: Int64
    public let route: JournalRouteSource
    public let photoID, knowledgeRevisionID, supersedesID: UUID?
    public let withdrawn: Bool
}

/// Keeping a previously reviewed attachment must not silently adopt a newer edition of a ticket or image.
public enum ExcursionAttachment<T: Sendable>: Sendable {
    case keep, remove, select(T)
}

extension KnowledgeSnapshot {
    public func excursionMaterial(revisionID: UUID, tripID: UUID) -> KnowledgeEntry? {
        guard let r = revisions.first(where: { $0.id == revisionID && $0.tripID == tripID }),
              let c = captures.first(where: { $0.id == r.itemID }) else { return nil }
        return KnowledgeEntry(capture: c, revision: r)
    }
}

extension LibrarySession {
    public func excursionReviews(workspace: TripWorkspace) throws -> [UUID: ExcursionReview] {
        var heads: [UUID: ExcursionReview] = [:]
        for r in try database.entities("excursionReview", as: ExcursionReview.self)
        where r.tripID == workspace.revision.trip.id && r.tripRevisionID == workspace.revision.id && r.route.analysisID == workspace.analysis?.id {
            heads[r.movementID] = r
        }
        return heads
    }

    public func saveExcursion(workspace: TripWorkspace, row: ExcursionInterval, expected: UUID?,
                              photo: PhotoRecord? = nil, material: KnowledgeRevision? = nil) throws -> ExcursionReview {
        try persistExcursion(workspace: workspace, row: row, expected: expected, editing: false,
            photo: photo.map { .select($0) } ?? .remove, material: material.map { .select($0) } ?? .remove)
    }

    public func amendExcursionEvidence(workspace: TripWorkspace, row: ExcursionInterval, expected: UUID,
                                       photo: ExcursionAttachment<PhotoRecord>, material: ExcursionAttachment<KnowledgeRevision>) throws -> ExcursionReview {
        try persistExcursion(workspace: workspace, row: row, expected: expected, editing: true, photo: photo, material: material)
    }

    private func persistExcursion(workspace: TripWorkspace, row: ExcursionInterval, expected: UUID?, editing: Bool,
                                  photo: ExcursionAttachment<PhotoRecord>, material: ExcursionAttachment<KnowledgeRevision>) throws -> ExcursionReview {
        try journalTransaction {
            let w = try tripWorkspace(tripID: workspace.revision.trip.id)
            let previous = try excursionReviews(workspace: w)[row.movementID]
            guard !workspace.isHistorical, !w.isAnalysisStale, w.revision.id == workspace.revision.id,
                  let a = w.analysis, a.id == workspace.analysis?.id,
                  let m = a.movements.first(where: { $0.id == row.movementID }), m.start == row.start, m.end == row.end,
                  previous?.id == expected else { throw KnowledgeError.changed }
            let ids = Set(m.pointIDs)
            let points = w.observations.filter { ids.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
            guard points.count == m.pointIDs.count, points.allSatisfy({ $0.origin == .photoGPS || $0.origin.isTrackEvidence }),
                  points.first?.coordinate == row.firstPoint, points.last?.coordinate == row.lastPoint,
                  let source = try networkDatasets().first(where: { $0.id == row.passage.source.id && $0.includesTransportWays == true }),
                  source.contentDigest == row.passage.source.contentDigest else { throw KnowledgeError.changed }
            let graph = try excursionNetwork(source: source)
            guard let way = graph.ways.first(where: { $0.id == row.passage.wayID }),
                  let fresh = try ExcursionPassage.compare(way, graph: graph, source: source, points: points),
                  !fresh.timeConflict, !row.passage.timeConflict, fresh.geometry == row.passage.geometry else {
                throw LibraryError.temporal(String(localized: "위치 또는 시각이 이 유람선 항로와 맞지 않습니다. 다시 비교하세요."))
            }
            var checked = Set<UUID>()
            try verifyRoutingTrackSupport(points.filter { $0.origin.isTrackEvidence }, verified: &checked)
            let proof = try journalObservationProvenance(points)
            var digests = proof.digests, notes = ["공개 항로와 위치 기록을 대조한 추정입니다. 실제 탑승 및 운항사는 미확인입니다."]
            digests[source.id.uuidString] = source.contentDigest
            if editing {
                guard let previous, !previous.withdrawn, previous.datasetID == source.id, previous.wayID == way.id,
                      previous.route.parts.first?.geometry == fresh.geometry,
                      previous.route.sourceDigests[source.id.uuidString] == source.contentDigest else { throw KnowledgeError.changed }
            }
            let photoID: UUID?, materialID: UUID?
            switch photo {
            case .keep:
                guard editing, let previous else { throw KnowledgeError.changed }
                photoID = previous.photoID
                if let photoID {
                    guard let digest = previous.route.sourceDigests[photoID.uuidString] else { throw KnowledgeError.changed }
                    digests[photoID.uuidString] = digest
                    notes += previous.route.notes.filter { $0.hasPrefix("함께 검토한 사진: ") }
                }
            case .remove: photoID = nil
            case .select(let photo):
                guard w.revision.trip.photoIDs.contains(photo.id), let digest = photo.contentDigest,
                      let saved = try database.photo(id: photo.id), saved.contentDigest == digest else { throw KnowledgeError.changed }
                photoID = saved.id
                digests[saved.id.uuidString] = digest
                notes.append("함께 검토한 사진: " + saved.filename)
            }
            switch material {
            case .keep:
                guard editing, let previous else { throw KnowledgeError.changed }
                materialID = previous.knowledgeRevisionID
                notes += previous.route.notes.filter { $0.hasPrefix("함께 검토한 여행 자료: ") }
            case .remove: materialID = nil
            case .select(let material):
                guard let entry = try readKnowledge().items(tripID: w.revision.trip.id).first(where: { $0.revision.id == material.id }) else { throw KnowledgeError.changed }
                materialID = entry.revision.id
                notes.append("함께 검토한 여행 자료: " + entry.revision.title)
            }
            if editing, let previous, photoID == previous.photoID, materialID == previous.knowledgeRevisionID, digests == previous.route.sourceDigests {
                return previous
            }
            let id = UUID()
            // A new attachment revision preserves the chosen route identity used by authored journal cells.
            let routeID = editing ? previous!.route.reviewID : id
            let route = JournalRouteSource(kind: .transportNetwork, proposalID: routeID, reviewID: routeID, analysisID: a.id,
                title: fresh.name, start: m.start, end: m.end, parts: [.init(mode: "Excursion boat", geometry: fresh.geometry, state: .inferred, notes: notes)],
                sourceDigests: digests, observationIDs: points.map(\.id),
                attribution: journalAttribution(source.attribution, licenseURL: source.licenseURL, places: proof.mapPlaces),
                licenseURL: source.licenseURL, reason: "사용자가 이 구간의 유람선 후보를 선택했습니다.", notes: notes,
                mapPlaces: proof.mapPlaces.isEmpty ? nil : proof.mapPlaces, excursionEvidenceRevisionID: id)
            let record = ExcursionReview(id: id, tripID: w.revision.trip.id, tripRevisionID: w.revision.id, movementID: m.id, datasetID: source.id,
                wayID: way.id, route: route, photoID: photoID, knowledgeRevisionID: materialID, supersedesID: expected, withdrawn: false)
            try database.insert(record, id: id, kind: "excursionReview")
            try Task.checkCancellation()
            return record
        }
    }

    public func withdrawExcursion(workspace: TripWorkspace, review: ExcursionReview) throws {
        try journalTransaction {
            let w = try tripWorkspace(tripID: workspace.revision.trip.id)
            guard !workspace.isHistorical, !w.isAnalysisStale, let r = try excursionReviews(workspace: w)[review.movementID],
                  !r.withdrawn, r.id == review.id else { throw KnowledgeError.changed }
            let record = ExcursionReview(id: UUID(), tripID: r.tripID, tripRevisionID: r.tripRevisionID, movementID: r.movementID,
                datasetID: r.datasetID, wayID: r.wayID, route: r.route, photoID: r.photoID, knowledgeRevisionID: r.knowledgeRevisionID,
                supersedesID: r.id, withdrawn: true)
            try database.insert(record, id: record.id, kind: "excursionReview")
        }
    }

    func excursionJournalRoutes(workspace: TripWorkspace, interval: DateInterval, excluded: Set<UUID>,
                                onInvalidSource: ((String) -> Void)?) throws -> [JournalRouteSource] {
        let selected = try excursionReviews(workspace: workspace).values.filter {
            !$0.withdrawn && !excluded.contains($0.movementID) && $0.route.start < interval.end && $0.route.end > interval.start
        }
        guard !selected.isEmpty else { return [] }
        let sources = try networkDatasets()
        var verified = Set<UUID>(), result: [JournalRouteSource] = []
        for r in selected {
            try Task.checkCancellation()
            if try validateMapRouteSource(String(localized: "유람선"), report: onInvalidSource, {
                guard let src = sources.first(where: { $0.id == r.datasetID }), src.contentDigest == r.route.sourceDigests[src.id.uuidString] else {
                    throw LibraryError.temporal(String(localized: "저장한 유람선 항로 자료가 바뀌었습니다."))
                }
                if !verified.contains(src.id) { _ = try rawNetwork(source: src); verified.insert(src.id) }
            }) { result.append(r.route) }
        }
        return result
    }
}
