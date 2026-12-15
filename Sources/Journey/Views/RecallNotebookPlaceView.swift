import MapKit
import SwiftUI
import JourneyCore

struct RecallNotebookPlaceView: View {
    let entryID: RecallNotebookPlaces.Entry.ID
    let store: ArchiveStore
    var reveal: ((RecallNotebookPlaces.Entry, UUID?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var selection: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let entry = store.notebookPlaces[entryID], let workspace = store.tripWorkspace,
               workspace.revision.trip.id == entryID.trip, !workspace.isHistorical, !workspace.isAnalysisStale {
                let moments = Dictionary(workspace.photos.map { ($0.id,$0) }, uniquingKeysWith: { first,_ in first })
                let records = store.photosByID
                let points = RecallNotebookMapPoint.points(entry.photos, current: moments, changed: store.snapshot?.changedPhotoIDs ?? [])
                let mapped = Set(points.flatMap(\.photos))
                let selected = selection ?? entry.cover ?? entry.photos.first
                if !entry.chapter.isEmpty { Text(entry.chapter).font(ArchiveFont.caption).foregroundStyle(.secondary) }
                Text(entry.title).font(ArchiveFont.title2)
                if !points.isEmpty {
                    Map(position: $camera) {
                        ForEach(points) { point in
                            Annotation(String(localized: "사진 \(String(describing: point.number))"), coordinate: CLLocationCoordinate2D(latitude:point.coordinate.latitude, longitude:point.coordinate.longitude)) {
                                Button {
                                    if let selected, let i = point.photos.firstIndex(of: selected) { selection = point.photos[(i+1) % point.photos.count] }
                                    else { selection = point.id }
                                } label: {
                                    Text(point.photos.count == 1 ? "\(point.number)" : String(localized: "\(String(describing: point.number)) · \(String(describing: point.photos.count))장"))
                                        .font(ArchiveFont.caption).padding(5).foregroundStyle(.white)
                                        .background(selected.map(point.photos.contains) == true ? Color.accentColor : Color.indigo, in: .capsule)
                                }.buttonStyle(.plain)
                            }.annotationTitles(.hidden)
                        }
                    }.frame(minHeight:155, maxHeight:260)
                } else { Label("표시할 촬영 위치가 없습니다.", systemImage:"mappin.slash").foregroundStyle(.secondary) }
                if let selected {
                    HStack {
                        if let moment = moments[selected], mapped.contains(selected), let coordinate = moment.coordinate {
                            Label(locationTitle(moment.locationBasis),systemImage:"mappin")
                            Spacer()
                            Button("이 사진 위치 확대") {
                                camera = .region(.init(center:.init(latitude:coordinate.latitude,longitude:coordinate.longitude),latitudinalMeters:160,longitudinalMeters:160))
                            }
                            Button("전체 보기") { camera = .automatic }
                        } else { Text("선택한 사진은 지도에 표시할 위치 근거가 없습니다.").foregroundStyle(.secondary) }
                    }.font(ArchiveFont.caption)
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) { LazyHStack(alignment:.top, spacing:8) {
                        ForEach(Array(entry.photos.enumerated()), id:\.element) { i, id in
                            VStack(alignment:.leading, spacing:4) {
                                if let record = records[id] {
                                    PhotoTileView(photo:record,store:store,selectionOverride:id == selected,previewHeight:86) { selection = id }
                                } else { Label("사진 정보 없음", systemImage:"photo").frame(height:86) }
                                Text("\(i+1)" + (mapped.contains(id) ? "" : String(localized: " · 위치 미표시"))).font(ArchiveFont.caption)
                            }.frame(width:110).id(id)
                        }
                    }.padding(2) }.onChange(of:selected,initial:true) { if let selected { proxy.scrollTo(selected,anchor:.center) } }
                }.fixedSize(horizontal:false,vertical:true)
                HStack {
                    if let reveal { Button("일정에서 이 묶음 보기") { dismiss(); reveal(entry, selected) } }
                    Spacer(); close
                }
            } else { Text("여행 기록이 바뀌었습니다. 현재 묶음을 다시 선택하세요."); close }
        }.padding(16).font(ArchiveFont.body).frame(width:510).fixedSize(horizontal:false,vertical:true)
    }
    private func locationTitle(_ basis: TripPhotoMoment.LocationBasis) -> String {
        switch basis {
        case .embedded: String(localized: "사진에 기록된 GPS")
        case .humanAnchor: String(localized: "직접 연결한 위치")
        case .reviewedEstimate: String(localized: "검토한 추정 위치")
        case .unknown: String(localized: "위치 미확인")
        }
    }
    private var close: some View { Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
}

struct RecallNotebookGroupPicker: View {
    let groups: [RecallNotebookPlaces.Entry]
    let days: [TripRecallDay]
    let pick: (RecallNotebookPlaces.Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            Text("여행기 사진 묶음").font(ArchiveFont.title2)
            TextField("장소·활동 이름 검색",text:$search)
            let matches = groups.filter { search.isEmpty || ($0.chapter + " " + $0.title).localizedCaseInsensitiveContains(search) }
            if matches.isEmpty { Text("일치하는 묶음이 없습니다.").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10) {
                    ForEach(matches) { entry in
                        Button { pick(entry) } label: {
                            VStack(alignment:.leading) {
                                let date = days.first(where: { $0.id == entry.day }).map { String(localized: "\(String(describing: $0.number))일차") } ?? entry.day
                                Text([date,entry.chapter].filter { !$0.isEmpty }.joined(separator:" · ")).font(ArchiveFont.caption).foregroundStyle(.secondary)
                                Text(entry.title + " · " + AppLanguage.photos(entry.photos.count))
                            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(16).font(ArchiveFont.body).frame(width:400,height:360)
    }
}
