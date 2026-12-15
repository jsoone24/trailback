import SwiftUI
import MapKit
import JourneyCore

struct AirportUnlocatedPhotoView: View {
    let items: [AirportUnlocatedPhoto]
    let records: [UUID: PhotoRecord]
    let store: ArchiveStore
    let show, review: (PhotoRecord) -> Void
    let onMap: (AirportUnlocatedPhoto) -> Void
    @State private var selected: UUID?
    @State private var expanded = false

    static func duration(_ seconds: Double) -> String {
        let t = Int(seconds)
        return t >= 60 ? String(localized: "\(String(describing: t / 60))분 \(String(describing: t % 60))초") : String(localized: "\(String(describing: t))초")
    }
    static func radius(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int(meters.rounded(.up)))m" }
        return String(format: "%.1fkm", ceil(meters / 100) / 10)
    }

    var body: some View {
        DisclosureGroup("위치 없는 사진 \(items.count)장 · 앞뒤 촬영 지점 비교", isExpanded: $expanded) {
            if expanded, let item = items.first(where: { $0.id == selected }) ?? items.first {
                VStack(alignment: .leading, spacing: 8) {
                    if items.count > 1 {
                        ScrollView(.horizontal) {
                            LazyHStack {
                                ForEach(items) { candidate in
                                    if let record = records[candidate.id] {
                                        PhotoTileView(photo: record, store: store, selectionOverride: item.id == candidate.id,
                                                      previewHeight: 64) { selected = candidate.id }.frame(width: 90)
                                    }
                                }
                            }
                        }
                    }
                    Text(String(localized: "\(String(describing: item.target.clock)) · 사진에 GPS 없음")).font(ArchiveFont.headline)
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 10) {
                            tile(item.before.id, String(localized: "이전 GPS · \(String(describing: Self.duration(item.earlierSeconds))) 전"))
                            tile(item.id, String(localized: "선택한 사진 · 위치 없음"))
                            tile(item.after.id, String(localized: "다음 GPS · \(String(describing: Self.duration(item.laterSeconds))) 후"))
                        }.padding(.vertical, 3)
                    }
                    if let radius = item.radiusMeters {
                        Text(item.earlierSeconds <= item.laterSeconds
                             ? String(localized: "이전 GPS 주변 약 \(String(describing: Self.radius(radius))) 이내 · 가정에 따른 범위")
                             : String(localized: "다음 GPS 주변 약 \(String(describing: Self.radius(radius))) 이내 · 가정에 따른 범위"))
                        Text("같은 카메라가 함께 이동했고 촬영 시계가 정확하며 최대 속도 420m/s, 기준 GPS 오차 200m 이내라고 가정합니다. 원의 중심은 기준 사진의 위치입니다.")
                            .foregroundStyle(ArchiveTheme.supportingText)
                        Button("여행 지도에서 가능 범위 보기", systemImage: "circle.dashed") { onMap(item) }
                    } else {
                        Text("기준 사진까지 15분을 넘거나 거리와 시각이 맞지 않아 위치 범위를 표시하지 않습니다.")
                    }
                    if let record = records[item.id] {
                        Button("위치 없는 사진의 장소·시각 검토…") { review(record) }
                    }
                }.padding(.vertical, 5)
            }
        }
    }

    @ViewBuilder private func tile(_ id: UUID, _ label: String) -> some View {
        if let photo = records[id] {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(ArchiveFont.caption)
                PhotoTileView(photo: photo, store: store, selectionOverride: false, previewHeight: 90) { show(photo) }
                Text(photo.filename).lineLimit(1).font(ArchiveFont.caption)
            }.frame(width: 138, alignment: .leading)
        }
    }
}

struct AirportRangeOverlay: MapContent {
    let item: AirportUnlocatedPhoto
    var body: some MapContent {
        if let radius = item.radiusMeters {
            let c = item.limitingPhoto.coordinate
            MapCircle(center: .init(latitude: c.latitude, longitude: c.longitude), radius: radius)
                .foregroundStyle(.orange.opacity(0.13)).stroke(.orange, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
        }
    }
}
