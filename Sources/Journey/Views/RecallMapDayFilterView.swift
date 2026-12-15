import JourneyCore
import SwiftUI

struct RecallMapDayFilterView: View {
    let days: [TripRecallDay]
    let zoneID: String
    let included: Set<String>?
    let apply: (Set<String>?) -> Void
    @State private var chosen: Set<String>
    @Environment(\.dismiss) private var dismiss
    init(days: [TripRecallDay], zoneID: String, included: Set<String>?, apply: @escaping (Set<String>?) -> Void) {
        self.days = days; self.zoneID = zoneID; self.included = included; self.apply = apply
        _chosen = State(initialValue: Set(days.filter { included?.contains($0.id) ?? true }.map(\.id)))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("전체 지도에 모아 볼 일차").font(ArchiveFont.headline)
            // Any days, not only one run of them: the first and last day of a trip can be shown together.
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(days) { day in
                        Toggle(isOn: Binding(get: { chosen.contains(day.id) },
                            set: { if $0 { chosen.insert(day.id) } else { chosen.remove(day.id) } })) {
                            Label("\(day.number)일차 · \(day.displayDate)", systemImage: "circle.fill")
                                .labelStyle(DayColorLabelStyle(color: RecallMapStyle.color(day: day.number)))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 260)
            Text("각 일차는 여행지의 현지 시간을 따릅니다. 하루 지도와 선택한 사진은 그대로 두고 전체 지도의 범위만 바꿉니다.")
                .font(ArchiveFont.caption)
            HStack {
                Button("모든 일차") { apply(nil); dismiss() }
                Spacer()
                Button("적용") {
                    apply(chosen.count == days.count ? nil : chosen); dismiss()
                }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }.padding(18).frame(width: 350).font(ArchiveFont.body)
    }
}

private struct DayColorLabelStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 8)).foregroundStyle(color)
            configuration.title
        }
    }
}
