import Foundation
import JourneyCore

extension TrailbackService {
    func notebookGroups(_ input: NotebookGroupsParams) async throws -> NotebookGroupsResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical, !trip.workspace.isAnalysisStale else { return NotebookGroupsResult(tripID: input.tripID, groups: []) }
        let places = RecallNotebookPlaces(try await openSession().journalSnapshot())
        let dayIDs = Set(input.day.map { [$0] } ?? trip.days.map(\.id))
        let entries = input.photoIDs.map { places.matching($0, trip: input.tripID, days: dayIDs) } ?? places.entries(trip: input.tripID, days: dayIDs)
        let moments = Dictionary(trip.workspace.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = (try? await currentSnapshot(refreshing: false).0.changedPhotoIDs) ?? []
        let groups = entries.map { entry -> NotebookGroup in
            let points = RecallNotebookMapPoint.points(entry.photos, current: moments, changed: changed)
            let mapped = Set(points.flatMap(\.photos))
            let photos = entry.photos.enumerated().map { index, id -> NotebookGroupPhoto in
                let basis = moments[id]?.locationBasis ?? .unknown
                let words: String
                switch basis {
                case .embedded: words = String(localized: "사진에 기록된 GPS")
                case .humanAnchor: words = String(localized: "직접 연결한 위치")
                case .reviewedEstimate: words = String(localized: "검토한 추정 위치")
                case .unknown: words = String(localized: "위치 미확인")
                }
                return NotebookGroupPhoto(id: id, number: index + 1, basis: basis.rawValue, basisWords: words, mapped: mapped.contains(id))
            }
            return NotebookGroup(journalID: entry.id.journal, revisionID: entry.id.revision, cellID: entry.id.cell, day: entry.day,
                chapter: entry.chapter, title: entry.title, cover: entry.cover, photos: photos,
                points: points.map { NotebookGroupPoint(number: $0.number, latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, photoIDs: $0.photos) })
        }
        return NotebookGroupsResult(tripID: input.tripID, groups: groups)
    }
}
