import Foundation

/// Project the saved route's observation IDs onto today's matching photo records. A receipt's
/// attached photo and ticket are deliberately not inputs, including when a historic route is reopened.
struct ExcursionPhotoIndex {
    private let members: [UUID: UUID]

    init(workspace: TripWorkspace) {
        let photos = Dictionary(workspace.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var members = [UUID: UUID]()
        for point in workspace.observations where point.origin == .photoGPS && (point.accuracyMeters ?? 0) <= 200 {
            guard let id = point.recallPhotoID, let photo = photos[id], photo.manualAnchor == nil,
                  photo.locationBasis == .embedded, photo.time == point.timestamp,
                  photo.coordinate == point.coordinate else { continue }
            members[point.id] = id
        }
        self.members = members
    }

    func context(review: UUID, title: String, start: Date, end: Date, observations: [UUID], attribution: String) -> RecallPhotoEpisodeContext? {
        let ids = Set(observations.compactMap { members[$0] })
        guard !ids.isEmpty else { return nil }
        return .init(id: review, sourceID: review, reviewID: review, basis: .reviewedExcursion,
                     title: String(localized: "\(String(describing: title)) · 유람선 후보"), start: start, end: end, coordinate: nil, radiusMeters: 0, mode: .unknown,
                     sourcePath: attribution, reviewReason: String(localized: "이 사진의 촬영 시각과 GPS를 선택한 공개 항로와 대조했습니다. 실제 탑승 여부와 운항사는 확인되지 않았습니다."),
                     memberPhotoIDs: ids)
    }
}

extension JournalRouteSource {
    var isExcursionRoute: Bool {
        kind == .transportNetwork && parts.count == 1 && parts[0].mode == "Excursion boat"
            && parts[0].state == .inferred && (parts[0].geometry?.count ?? 0) >= 2
    }
}
