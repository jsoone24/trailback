import Foundation

extension LibrarySession {
    func journalSources(tripID: UUID, day: String, zoneID: String, travelScope: JournalTravelDayScope? = nil) throws -> JournalSources {
        try journalSources(workspace: tripWorkspace(tripID: tripID), day: day, zoneID: zoneID, travelScope: travelScope)
    }

    func journalSources(workspace: TripWorkspace, day: String, zoneID: String, travelScope: JournalTravelDayScope?) throws -> JournalSources {
        let trip = workspace.revision.trip, tripID = trip.id
        let interval = try travelScope?.interval ?? journalDayInterval(day, zoneID: zoneID)
        guard interval.start <= trip.end, interval.end > trip.start else { throw JournalError.invalid(String(localized: "이 여행 기간에 포함되는 날짜를 선택하세요.")) }
        let photos = workspace.photos.filter { moment in moment.time.map { $0 >= interval.start && $0 < interval.end } ?? false }.sorted {
            if $0.time == $1.time { return $0.photoID.uuidString < $1.photoID.uuidString }
            return ($0.time ?? .distantPast) < ($1.time ?? .distantPast)
        }
        let knowledge = try readKnowledge().items(tripID: tripID, day: travelScope?.localDate ?? day).map { entry in
            JournalKnowledgeSource(itemID: entry.id, revisionID: entry.revision.id, title: entry.revision.title,
                classification: entry.revision.classification, place: entry.revision.place, sourceURL: entry.capture.sourceURL)
        }.sorted { $0.itemID.uuidString < $1.itemID.uuidString }
        var visits: [JournalVisitSource] = []
        if !workspace.isAnalysisStale, let analysis = workspace.analysis {
            let snapshot = try tripReviewSnapshot()
            for visit in analysis.visits where visit.start < interval.end && visit.end > interval.start {
                if let review = snapshot.review(for: visit.id, analysisID: analysis.id), review.decision == .accepted {
                    visits.append(JournalVisitSource(reference: KnowledgeVisitReference(analysisID: analysis.id, visitID: visit.id, reviewID: review.id),
                        title: review.title, start: visit.start, end: visit.end, coordinate: visit.coordinate, pointIDs: visit.pointIDs, method: visit.method))
                }
            }
        }
        visits.sort { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
        let routes = try journalRoutes(workspace: workspace, interval: interval, applyingOwnerRoutes: true)
        return JournalSources(version: travelScope == nil ? "journal-sources-v2" : "journal-sources-travel-day-v3", tripRevisionID: workspace.revision.id, tripTitle: trip.title, photos: photos, knowledge: knowledge, visits: visits, routes: routes, travelScope: travelScope)
    }
    func journalDayInterval(_ value: String, zoneID: String) throws -> DateInterval {
        try CivilDay.interval(value, zoneID: zoneID)
    }
}
