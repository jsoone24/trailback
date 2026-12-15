import Foundation

/// A proposed new block. It cannot move a photo that was already in the journal's sources.
public struct JournalArrivalGroup: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let photoIDs: [UUID]
    public let start, end: Date?
    let contextID: UUID?
    let reviewID: UUID?

    static func proposals(previous: JournalRevision, fresh: JournalSources, day: JournalDay,
                          contexts: [RecallPhotoEpisodeContext], areaName: (GeoCoordinate) -> String? = { _ in nil },
                          landmarks: RecallLandmarkVisitSet? = nil) throws -> [Self] {
        let known = Set(previous.sources.photos.map(\.id)).union(previous.photoIDs)
        guard fresh.photos.contains(where: { !known.contains($0.id) }) else { return [] }
        let days = day.travelScope.map { scope in
            [TripRecallDay(id: scope.localDate, number: 1, interval: scope.interval,
                localTimeZoneID: scope.initialTimeZoneID, civilDay: scope.localDate, transitions: scope.transitions)]
        }
        // Keep revisits separate even when the intervening photos belong to the old notebook.
        return try RecallPhotoEpisodes.groups(fresh.photos, timeZoneID: day.timeZoneID, contexts: contexts, days: days).compactMap { episode in
            let new = episode.photos.filter { !known.contains($0.id) }
            guard let first = new.first else { return nil }
            let title: String = switch episode.kind {
            case .humanPlace: episode.placeName ?? "직접 연결한 장소"
            case .nearbyPhotos: episode.photos.lazy.compactMap(\.coordinate).first.flatMap(areaName) ?? "가까운 촬영 지점"
            case .unlocated: "장소 미확인"
            case .context where episode.context?.basis == .landmarkVisit:
                (episode.context?.title ?? "명소") + RecallLandmarkVisit.inferredSuffix(episode.context, in: landmarks)
            case .context: (episode.context?.title ?? "여행 자료") + (episode.context?.basis.isReviewed == true ? " · 검토 단서" : " · Timeline 단서")
            }
            return Self(id: first.id, title: title.utf8.count <= 1600 ? title : "새로 추가된 사진",
                        photoIDs: new.map(\.id), start: first.time, end: new.last?.time,
                        contextID: episode.context?.id, reviewID: episode.context?.reviewID)
        }
    }
}
