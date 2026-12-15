import SwiftUI
import JourneyCore

struct RecallAirMapStopView: View {
    let stop: RecallAirMapStop
    let zone: (Date) -> String
    let review: (RecallAirLegCandidate) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(stop.airport.name, systemImage: "airplane").font(ArchiveFont.title2)
            Text("핀은 공항의 대표 위치입니다. 공항 근처의 위치·시각에서 추정한 이동이며 실제 탑승이나 항적을 뜻하지 않습니다.").font(ArchiveFont.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(stop.visits) { visit in
                        VStack(alignment: .leading, spacing: 4) {
                            let leg = visit.leg
                            Text((leg.from.iata ?? leg.from.name) + " → " + (leg.to.iata ?? leg.to.name)).font(ArchiveFont.headline)
                            Text(visit.departing ? String(localized: "출발 쪽 기록 · \(String(describing: ArchiveTime.local(visit.time, zoneID: zone(visit.time))))") : String(localized: "도착 쪽 기록 · \(String(describing: ArchiveTime.local(visit.time, zoneID: zone(visit.time))))"))
                            Text(String(localized: "위치 기록 \(String(describing: leg.observationIDs.count))개") + (leg.conflictingSamples.isEmpty ? "" : String(localized: " · 촬영 시각 충돌")))
                                .foregroundStyle(.secondary)
                            Button("항공 기록·비행 사진 확인") { review(leg) }.buttonStyle(.link)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.font(ArchiveFont.body).padding(18).frame(width: 400, height: 275)
    }
}
