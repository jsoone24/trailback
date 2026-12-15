import Foundation

/// Named photo associations from human anchors/reviewed visits, not nearby POIs.
public struct RecallMapPlaceGroup: Identifiable, Sendable {
  public let id: UUID
  public let title: String
  public let basis: String
  public let photoGroup: RecallPhotoCluster
  public let context: RecallPhotoEpisodeContext?

  public static func groups(
    photos: [TripPhotoMoment], timeZoneID: String, contexts: [RecallPhotoEpisodeContext],
    days: [TripRecallDay]? = nil, airportChapters: [UUID: RecallAirportChapter] = [:]
  ) throws -> [Self] {
    var airportPhotos = [UUID: [TripPhotoMoment]]()
    var visits: [Self] = try RecallPhotoEpisodes.groups(photos, timeZoneID: timeZoneID, contexts: contexts, days: days).compactMap {
      episode in
      let title: String
      let basis: String
      let place = episode.photos.first?.manualAnchor?.mapPlace
      let areaBoundary = place.flatMap { $0.isArea ? $0.coordinate : nil }
      if episode.kind == .humanPlace, let name = episode.placeName {
        title = name
        basis = areaBoundary == nil ? String(localized: "직접 연결한 장소") : String(localized: "직접 연결한 장소 구역 · 경계 지점 표시")
      } else if let context = episode.context, context.basis == .stationVicinity {
        title = context.shownTitle
        basis = String(localized: "촬영 GPS와 시간표의 역 위치를 대조했습니다. 역 참고 위치이며 승차·체류 여부는 알 수 없습니다. · \(String(describing: context.sourcePath))")
      } else if let context = episode.context, context.basis == .landmarkVisit {
        title = context.shownTitle
        basis = String(localized: "사진 위치와 머문 시간으로 짐작한 곳입니다. 핀은 명소의 대표 지점이며 사진 위치는 바꾸지 않았습니다.")
      } else if let context = episode.context, context.basis == .reviewedVisit {
        title = context.shownTitle
        basis = String(localized: "검토한 장소와 연결한 사진")
      } else if episode.kind == .nearbyPhotos, let first = episode.photos.first, let chapter = airportChapters[first.id],
                episode.photos.allSatisfy({ airportChapters[$0.id]?.id == chapter.id }) {
        airportPhotos[chapter.id, default: []].append(contentsOf: episode.photos)
        return nil
      } else {
        return nil
      }
      guard
        let coordinate = episode.context?.coordinate
          ?? areaBoundary
          ?? episode.photos.first?.manualAnchor?.coordinate
          ?? episode.photos.lazy.compactMap(\.coordinate).first
      else { return nil }
      return Self(
        id: episode.id, title: title, basis: basis,
        photoGroup: RecallPhotoCluster(
          id: "place:\(episode.id)", coordinate: coordinate, photos: episode.photos),
        context: episode.context)
    }
    for (id, photos) in airportPhotos {
      guard let chapter = airportChapters[id], let first = photos.first else { continue }
      visits.append(Self(id:first.id, title:String(localized: "\(String(describing: chapter.airport.displayName)) 주변"), basis:String(localized: "촬영 위치가 공항 주변에 모인 기록입니다. 핀은 공항의 대표 지점이며 탑승·방문 목적은 확인되지 않았습니다."),
                         photoGroup:.init(id:"airport-chapter:" + id.uuidString, coordinate:chapter.airport.coordinate, photos:photos), context:nil))
    }
    return visits.sorted { ($0.photoGroup.photos.first?.time ?? .distantFuture,$0.id.uuidString) < ($1.photoGroup.photos.first?.time ?? .distantFuture,$1.id.uuidString) }
  }
}
