import JourneyCore
import SwiftUI

struct ImportReportView: View {
    @Bindable var store: ArchiveStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("사진 가져오기 결과").font(ArchiveFont.title2)
            if let report = store.importReport {
                Text(ArchiveText.importSummary(report)).textSelection(.enabled)
                let examples = examples(in: report)
                if !examples.isEmpty {
                    Text(examples.count == report.imported ? String(localized: "이번에 추가한 사진") : String(localized: "이번에 추가한 사진 중 \(String(describing: examples.count))장"))
                        .font(ArchiveFont.headline)
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(examples) { photo in
                            Button {
                                store.selectRelated(photo.id)
                                store.showsReport = false
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    RecallRouteEndpointThumbnail(photo: photo, store: store, height: 78)
                                    Text(photo.filename).font(ArchiveFont.caption).lineLimit(1).truncationMode(.middle)
                                }.frame(width: 94)
                            }.buttonStyle(.plain).help(String(localized: "모든 사진에서 \(String(describing: photo.filename)) 보기"))
                        }
                    }
                }
                if report.imported > 0 {
                    Text("촬영 시각 \(report.withCaptureTime)장 · GPS \(report.withCoordinates)장 · 미리보기 \(report.withPreview)장")
                        .font(ArchiveFont.callout)
                    Button("추가한 사진 \(report.imported)장 모아 보기") { store.browseImported(report) }
                    Text("원본은 폴더에 그대로 있습니다.")
                }
                if report.deferred > 0 {
                    Text("내보내는 중이거나 아직 안정되지 않은 파일은 보류했습니다. 내보내기가 끝나면 ‘새 사진 가져오기’를 누르세요.")
                }
                if report.changed > 0 { Text("원본이 바뀐 파일은 검토 전까지 이전 정보를 유지합니다.") }
                if report.unsupported > 0 { Text("영상 등 지원하지 않는 파일은 건너뛰었습니다.") }
                if !report.issues.isEmpty {
                    DisclosureGroup("파일별 결과 · 최대 100건") {
                        ScrollView { Text(report.issues.joined(separator: "\n\n")).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                            .frame(height: 120)
                    }
                }
            }
            HStack {
                // Only photos no trip holds yet can start one.
                if let report = store.importReport, store.unassignedImportedPhoto(report) != nil {
                    Button("이 사진으로 여행 만들기…", action: makeTrip)
                }
                Spacer()
                Button("닫기") { store.showsReport = false }.keyboardShortcut(.defaultAction)
            }
        }.font(ArchiveFont.body).padding(24).frame(width: 580)
    }

    /// The report closes first; the new trip's editor follows it.
    private func makeTrip() {
        store.opensTripAfterReport = true
        store.showsReport = false
    }

    private func examples(in report: ImportReport) -> [PhotoRecord] {
        let ids = Set(report.addedPhotoExamples)
        guard !ids.isEmpty else { return [] }
        let found = Dictionary(uniqueKeysWithValues: store.photos.lazy.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        return report.addedPhotoExamples.compactMap { found[$0] }
    }
}
