import Foundation

extension JournalNotebook {
    /// Only called for a brand-new journal. Saved cells are never regrouped by a map update.
    static func episodeStarter(sources: JournalSources, zoneID: String, otherContexts: [RecallPhotoEpisodeContext]) throws -> Self? {
        let routes = sources.routes ?? []
        let ferryContexts = routes.compactMap { route -> RecallPhotoEpisodeContext? in
            guard route.kind == .transportNetwork, route.parts.count == 1, route.parts[0].mode == TravelMode.ferry.rawValue,
                  route.ferryAnchorReviewID == route.id, let window = route.ferryPhotoWindow else { return nil }
            return window.context(reviewID: route.id, start: route.start, end: route.end, attribution: route.attribution)
        }
        guard otherContexts.contains(where: { $0.basis == .reviewedExcursion }) || !ferryContexts.isEmpty || sources.photos.contains(where: { $0.manualAnchor != nil }),
              otherContexts.count + ferryContexts.count <= 10_000 else { return nil }
        let days = sources.travelScope.map { scope in
            [TripRecallDay(id: scope.localDate, number: 1, interval: scope.interval, localTimeZoneID: scope.initialTimeZoneID,
                          civilDay: scope.localDate, transitions: scope.transitions)]
        }
        let episodes = try RecallPhotoEpisodes.groups(sources.photos, timeZoneID: zoneID,
            contexts: otherContexts + ferryContexts, days: days)
        guard episodes.count < 500, episodes.contains(where: { $0.kind == .humanPlace || $0.context?.basis.isWaterRoute == true }),
              episodes.flatMap({ $0.photos.map(\.id) }) == sources.photos.map(\.id) else { return nil }
        var cells = [JournalCell](), used = Set<UUID>()
        for episode in episodes {
            let context = episode.context
            let review = context?.basis.isWaterRoute == true ? context?.reviewID : nil
            let title: String
            if review != nil, let context { title = context.title }
            else {
                // A photo block is named by the itinerary's local clock, like every other photo block of the
                // day; the itinerary itself shows the place or the clue the photos were grouped by.
                let times = episode.photos.compactMap(\.time)
                if let first = times.min(), let last = times.max() {
                    let clock = { (date: Date) in localClock(date, scope: sources.travelScope, fallback: zoneID) }
                    title = clock(first) == clock(last) ? clock(first) : "\(clock(first))–\(clock(last))"
                } else { title = "시각 미확인" }
            }
            // Long imported labels never prevent creating a journal or silently truncate a place name.
            guard title.utf8.count <= 1600 else { return nil }
            let ids = episode.photos.map(\.id)
            cells.append(.init(kind: review == nil ? .photoGroup : .event, title: title, photoIDs: ids,
                coverPhotoID: ids.first, routeIDs: review.map { [$0] } ?? [], origin: .sourceDraft))
            if let review { used.insert(review) }
        }
        let remaining = routes.map(\.id).filter { !used.contains($0) }
        if !sources.visits.isEmpty || !sources.knowledge.isEmpty || !remaining.isEmpty {
            cells.append(.init(kind: .event, title: "연결한 여행 자료", knowledgeIDs: sources.knowledge.map(\.id),
                visitIDs: sources.visits.map(\.id), routeIDs: remaining, origin: .sourceDraft))
        }
        return try Self(cells: cells)
    }
    /// "HH:mm" on the clock the traveller's day shows at that moment (a day can change zone).
    private static func localClock(_ date: Date, scope: JournalTravelDayScope?, fallback: String) -> String {
        let zoneID = scope.map { $0.transitions.last { $0.time <= date }?.toTimeZoneID ?? $0.initialTimeZoneID } ?? fallback
        let formatter = ZoneFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: zoneID) ?? .gmt; formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

extension LibrarySession {
    func episodeStarterNotebook(tripID: UUID, sources: JournalSources) throws -> JournalNotebook? {
        guard sources.routes?.contains(where: { $0.ferryPhotoWindow != nil || $0.isExcursionRoute }) == true || sources.photos.contains(where: { $0.manualAnchor != nil }) else { return nil }
        let workspace = try tripWorkspace(tripID: tripID)
        var contexts = try RecallPhotoEpisodeContext.sources(in: workspace, reviews: tripReviews())
        let excursions = (sources.routes ?? []).filter { $0.isExcursionRoute && $0.analysisID == workspace.analysis?.id }
        if !workspace.isHistorical, !workspace.isAnalysisStale, !excursions.isEmpty {
            let index = ExcursionPhotoIndex(workspace: workspace)
            contexts += excursions.compactMap {
                index.context(review: $0.id, title: $0.title, start: $0.start, end: $0.end,
                              observations: $0.observationIDs, attribution: $0.attribution)
            }
        }
        return try JournalNotebook.episodeStarter(sources: sources, zoneID: workspace.revision.trip.timeZoneID, otherContexts: contexts)
    }
}
