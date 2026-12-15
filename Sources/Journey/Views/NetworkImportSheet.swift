import SwiftUI
import JourneyCore

struct NetworkImportDraft: Identifiable {
    let id = UUID()
    let file: URL
    var expectedDigest: String? = nil
    var trial: RecallRoadSourcePreview? = nil
    var trialDay: TripRecallDay? = nil
    var portion: RoadPortionSelection? = nil
}

struct NetworkImportSheet: View {
    let draft: NetworkImportDraft
    let store: ArchiveStore
    var onImport: () -> Void = {}
    var onTrialCandidatesReady: (TripRecallDay) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var origin = NetworkDataset.Origin.openStreetMap
    @State private var attribution = ""
    @State private var license = ""
    @State private var includeTransportWays = true
    @State private var calculateTrialCandidates = true
    @State private var reviewReason = ""
    private var trialCandidateCount: Int {
        draft.trial?.outcomes.values.count { if case .candidates = $0 { return true }; return false } ?? 0
    }
    private func clock(_ date: Date, _ day: TripRecallDay) -> String {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: day.timeZoneID(at: date, fallback: store.tripWorkspace?.revision.trip.timeZoneID ?? "UTC")); f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.portion == nil ? String(localized: "도로·선로·항로 자료 보관") : String(localized: "이 부분 경로만 검토")).font(ArchiveFont.title2)
            Text(draft.file.lastPathComponent).font(ArchiveFont.headline)
            Text("경로 결과에 남길 출처를 입력하세요. 이 자료가 여행 당시 도로 상태를 증명하지는 않습니다.")
                .font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
            if let selection = draft.portion, let day = draft.trialDay {
                let part = selection.portion
                Text(JournalRouteText.mode(selection.mode.rawValue) + " · " + clock(part.start, day) + "–" + clock(part.end, day))
                RecallRoadSourcePreviewMap(geometry: [selection.mode: part.geometry])
                Text("표시한 부분만 검토한 추정 경로로 저장합니다. 빈 시간과 나머지 이동은 그대로 둡니다.")
                TextField("이 경로를 선택한 근거", text: $reviewReason).accessibilityLabel("검토 근거")
            }
            Form {
                Picker("자료 출처", selection: $origin) { ForEach(NetworkDataset.Origin.allCases, id: \.self) { Text(ArchiveText.label($0.rawValue)).tag($0) } }
                if draft.portion == nil { Toggle("자료에 포함된 철도 선로·페리 항로도 보관", isOn: $includeTransportWays) }
                if trialCandidateCount > 0 {
                    Toggle("시험에 성공한 \(trialCandidateCount)구간만 지도 후보로 계산", isOn: $calculateTrialCandidates)
                }
                if origin == .other {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("출처·제공자").font(ArchiveFont.callout)
                        TextField("도로망 자료의 출처", text: $attribution).accessibilityLabel("자료 출처")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("라이선스 주소 (선택)").font(ArchiveFont.callout)
                        TextField("https://…", text: $license).accessibilityLabel("라이선스 주소 (선택)")
                    }
                }
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.portion != nil ? String(localized: "이 부분만 저장") : calculateTrialCandidates && trialCandidateCount > 0 ? String(localized: "가져오고 후보 계산") : String(localized: "교통망 가져오기")) {
                    onImport()
                    dismiss()
                    store.importRouteNetwork(draft, origin: origin, attribution: attribution, license: license,
                        includeTransportWays: draft.portion == nil && includeTransportWays, portionReason: reviewReason, calculateTrialCandidates: calculateTrialCandidates && trialCandidateCount > 0,
                        onTrialCandidatesReady: onTrialCandidatesReady)
                }
                    .keyboardShortcut(.defaultAction).disabled((origin == .other && attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || (draft.portion != nil && (reviewReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || reviewReason.count > 4000)))
            }
        }.padding(24).frame(width: 520).disabled(store.isBusy)
            .task(id: draft.id) {
                if let declaration = try? NetworkSourceDeclaration.read(at: draft.file) {
                    origin = .other; attribution = declaration.attribution; license = declaration.licenseURL
                }
            }
    }
}
