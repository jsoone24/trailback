import SwiftUI
import JourneyCore

struct RecallMapPhotoSelectionView: View {
    let selection: RecallMapPhotoSelection
    var notebookGroups: [RecallNotebookPlaces.Entry] = []
    var openNotebook: (RecallNotebookPlaces.Entry) -> Void = { _ in }
    let nearbyTitle: String
    let days: [TripRecallDay]
    let zoneID: (Date?) -> String
    let isHistorical: Bool
    let store: ArchiveStore
    let openPhoto: (TripPhotoMoment) -> Void
    let editPlace: (PhotoRecord, GeoCoordinate) -> Void

    var body: some View {
        // The library's own index, not a new one of every photo each time the panel draws.
        let records = store.photosByID
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(notebookGroups) { entry in
                    Button { openNotebook(entry) } label: {
                        Label([entry.chapter,entry.title].filter { !$0.isEmpty }.joined(separator: " › ") + " · " + AppLanguage.photos(entry.photos.count, prefixed: true), systemImage:"book")
                    }.buttonStyle(.link).help("여행기에 저장한 묶음 전체 보기")
                }
                switch selection {
                case .nearby(let group):
                    Text("\(nearbyTitle) \(group.photos.count)장").font(ArchiveFont.headline)
                    // The same spot on another day is another visit: one heading per day.
                    let visits = Dictionary(grouping: group.photos) { photo in days.first { day in photo.time.map(day.contains) == true }?.number ?? 0 }
                    ForEach(visits.keys.sorted(), id: \.self) { number in
                        if visits.count > 1 { Text(visitTitle(at: visits[number]?.first?.time)).font(ArchiveFont.headline).padding(.top, 6) }
                        photoRows(visits[number] ?? [], records: records)
                    }
                case .place(let pin):
                    Text(pin.title).font(ArchiveFont.headline)
                    Text("촬영 묶음 \(pin.visits.count)개 · 사진 \(pin.photoCount)장")
                        .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                    ForEach(pin.visits) { visit in
                        let time = visit.photoGroup.photos.first?.time
                        VStack(alignment: .leading, spacing: 4) {
                            Text(visitTitle(at: time)).font(ArchiveFont.headline)
                            if let context = visit.context {
                                RecallPhotoContextEvidenceView(context: context,
                                    hasMissingGPS: visit.photoGroup.photos.contains { $0.coordinate == nil },
                                    zoneID: { zoneID($0) }, store: store)
                            } else {
                                Text(visit.basis).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                            }
                        }.padding(.top, 6)
                        photoRows(visit.photoGroup.photos, records: records)
                    }
                }
            }.padding(20)
        }.frame(width: 330, height: 420).font(ArchiveFont.body)
    }

    private func visitTitle(at time: Date?) -> String {
        guard let time else { return String(localized: "촬영 시각 미확인") }
        let localTime = RecallText.time(time, zoneID: zoneID(time))
        guard let day = days.first(where: { $0.contains(time) }) else { return localTime }
        return String(localized: "\(String(describing: day.number))일차 · \(String(describing: localTime))")
    }

    private func photoRows(_ photos: [TripPhotoMoment], records: [UUID: PhotoRecord]) -> some View {
        ForEach(photos) { moment in
            if let photo = records[moment.id] {
                VStack(alignment: .leading, spacing: 6) {
                    PhotoTileView(photo: photo, store: store, previewHeight: 140) { openPhoto(moment) }
                    Text(ArchiveTime.local(moment.time, zoneID: zoneID(moment.time))).font(ArchiveFont.caption)
                    if moment.manualAnchor == nil, let coordinate = moment.coordinate, !isHistorical {
                        Button("지도에서 위치 옮기기", systemImage: "mappin.and.ellipse") { editPlace(photo, coordinate) }
                            .font(ArchiveFont.caption)
                    }
                }
            }
        }
    }
}
