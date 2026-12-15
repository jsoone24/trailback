import SwiftUI
import JourneyCore

struct PhotoContentSearchNotice: View {
    let index: PhotoContentIndex

    private var message: String {
        if index.historyUnavailable {
            return String(localized: "분석 기록을 읽지 못해 설명 검색을 제외했습니다. 파일명·카메라·사진 속 장소는 검색할 수 있습니다.")
        } else if index.excludedDescriptionCount > 0 {
            return String(localized: "원본이나 분석 기록을 확인할 설명 \(String(describing: index.excludedDescriptionCount))개는 검색에서 제외했습니다.")
        } else {
            return String(localized: "파일명, 카메라, 사진 속 장소와 검토한 설명을 검색합니다.")
        }
    }

    var body: some View {
        Text(message).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
    }
}
