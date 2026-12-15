import SwiftUI
import JourneyCore

struct RoadFileEvidenceView: View {
    let leg: RoadFileMapSelection.Leg
    let source: String
    let store: ArchiveStore
    let zone: (Date) -> String
    @State private var preview: PhotoRecord?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let photos = store.photosByID
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "\(String(describing: JournalRouteText.mode(leg.mode.rawValue))) 후보 · \(String(describing: PlannedRouteText.distance(leg.meters)))")).font(ArchiveFont.title2)
            Text(time(leg.start) + " – " + time(leg.end) + (leg.partial ? String(localized: " · 일부 구간") : ""))
            RecallRoadSourcePreviewMap(segments: [leg.mode: [leg.geometry]], anchors: markers)
            Text("계산에 사용한 위치 기록 \(leg.anchors.count)개").font(ArchiveFont.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(leg.anchors) { anchor in
                        HStack {
                            Text(time(anchor.point.timestamp)).monospacedDigit()
                            Text(String(localized: "길까지 \(String(describing: PlannedRouteText.distance(anchor.meters)))")).foregroundStyle(.secondary)
                            Spacer()
                            if let id = anchor.point.recallPhotoID, let photo = photos[id] {
                                Button(photo.filename) { preview = photo }.buttonStyle(.link)
                            }
                        }
                    }
                }
            }
            Text(String(localized: "도로 자료: \(String(describing: source))")).font(ArchiveFont.caption)
            Text("점은 위치 기록, 선은 도로망으로 계산한 후보입니다. 실제 이동 수단은 확인되지 않았습니다.").font(ArchiveFont.caption)
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.font(ArchiveFont.body).padding(18).frame(width: 540, height: 480)
            .photoPreviewInSheet($preview, store: store)
    }
    private var markers: [RoadPortionAttachment] {
        guard leg.anchors.count > 40 else { return leg.anchors }
        return (0..<40).map { leg.anchors[$0 * (leg.anchors.count - 1) / 39] }
    }
    private func time(_ date: Date) -> String { RecallText.time(date, zoneID: zone(date), showsSeconds: true) }
}
