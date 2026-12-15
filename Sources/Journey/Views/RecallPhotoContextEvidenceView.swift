import SwiftUI
import JourneyCore

struct RecallPhotoContextEvidenceView: View {
    let context: RecallPhotoEpisodeContext
    let hasMissingGPS: Bool
    let zoneID: (Date) -> String
    let store: ArchiveStore
    private var source: String {
        if context.basis == .stationVicinity { return String(localized: "시간표의 역 위치") }
        if context.basis == .landmarkVisit { return String(localized: "사진 위치와 머문 시간") }
        if context.basis.isWaterRoute { return String(localized: "공개 항로 후보") }
        return context.basis.isReviewed ? String(localized: "사용자 검토") : String(localized: "Google Timeline 해석")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(source) 단서 · 장소·동선 확정 아님")
                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            DisclosureGroup("묶은 근거") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(source) · \(ArchiveTime.local(context.start, zoneID: zoneID(context.start))) ~ \(ArchiveTime.local(context.end, zoneID: zoneID(context.end)))")
                    if context.basis.isMovement, context.mode != .unknown { Text("사용자 검토 교통수단: \(ArchiveText.label(context.mode.rawValue))") }
                    if context.basis.isWaterRoute {
                        if let note = context.reviewReason { Text(note) }
                        Text(context.sourcePath)
                    } else if let note = context.reviewReason { Text("검토 메모: \(note)") }
                    if context.basis == .stationVicinity {
                        Text("사진 GPS를 역 위치와 대조했습니다. 탑승이나 역 안에서의 이동을 확인한 기록은 아닙니다.")
                        Text(context.sourcePath)
                    }
                    if hasMissingGPS {
                        Text("GPS가 없는 사진은 시각으로만 연결했습니다. 사진에 위치를 새로 저장하지 않았습니다.")
                    }
                    if let material = store.evidenceSources.first(where: { $0.id == context.sourceID }) {
                        Text("가져온 자료: \(ArchiveText.evidenceTitle(material.title))")
                        Button("이 위치 자료 보기") {
                            store.selectedEvidenceID = material.id
                            store.navigation = "evidence"
                        }
                    }
                    Text("겹치는 단서는 임의로 고르지 않습니다. 제목과 시각 연결은 탐색용이며 사진의 원래 시각·위치 근거는 사진 정보에 유지됩니다.")
                }.textSelection(.enabled).padding(.top, 6)
            }.font(ArchiveFont.caption)
        }
    }
}
