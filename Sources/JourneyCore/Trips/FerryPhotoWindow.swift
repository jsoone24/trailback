import Foundation

/// Evidence for grouping photographs between two terminal records, never evidence of boarding.
public struct FerryPhotoWindow: Codable, Equatable, Sendable {
    let datasetID: UUID
    let photoIDs: [UUID]

    static let title = String(localized: "페리 후보 구간의 사진")
    static let explanation = String(localized: "선택한 두 위치 기록 사이에 촬영 시각과 GPS가 기록된 사진입니다. 실제 탑승과 배의 이동 경로는 확인되지 않았습니다.")

    struct Index {
        private let samples: [(time: Date, id: UUID)]
        init(workspace: TripWorkspace) {
            let photos = Dictionary(workspace.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            samples = workspace.observations.compactMap { point in
                guard point.origin == .photoGPS, (point.accuracyMeters ?? 0) <= 200,
                      let id = point.recallPhotoID, let photo = photos[id], photo.manualAnchor == nil,
                      photo.locationBasis == .embedded, photo.time == point.timestamp,
                      photo.coordinate == point.coordinate else { return nil }
                return (point.timestamp, id)
            }.sorted { ($0.time, $0.id.uuidString) < ($1.time, $1.id.uuidString) }
        }
        func window(after start: Date, before end: Date, datasetID: UUID) -> FerryPhotoWindow? {
            var low = 0, high = samples.count
            while low < high {
                let mid = (low + high) / 2
                if samples[mid].time <= start { low = mid + 1 } else { high = mid }
            }
            var ids = [UUID](), seen = Set<UUID>()
            while low < samples.count, samples[low].time < end {
                let id = samples[low].id
                if seen.insert(id).inserted { ids.append(id) }
                low += 1
            }
            return ids.isEmpty ? nil : .init(datasetID: datasetID, photoIDs: ids)
        }
    }

    func context(reviewID: UUID, start: Date, end: Date, attribution: String) -> RecallPhotoEpisodeContext {
        .init(id: reviewID, sourceID: datasetID, reviewID: reviewID, basis: .reviewedFerryWindow,
              title: Self.title, start: start, end: end, coordinate: nil, radiusMeters: 0, mode: .unknown,
              sourcePath: attribution, reviewReason: Self.explanation, memberPhotoIDs: Set(photoIDs))
    }
}
