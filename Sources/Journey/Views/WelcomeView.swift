import SwiftUI

struct WelcomeView: View {
    let store: ArchiveStore
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(ArchiveFont.title).foregroundStyle(ArchiveTheme.supportingText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text("여행의 순간을 간직하세요.").font(ArchiveFont.title)
                Text("사진과 장소, 그 사이의 이야기를 한곳에.")
                    .font(ArchiveFont.title3).foregroundStyle(ArchiveTheme.supportingText)
            }
            Text("Mac이나 외장 드라이브에 보관함을 만드세요. 원본을 옮기거나 복사하지 않고 사진 폴더를 연결할 수 있습니다.")
                .foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("보관함 만들기…", action: store.createLibrary).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                Button("보관함 열기…", action: store.openLibrary)
            }
            Text("사진과 기록은 내 기기에 보관됩니다.").font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
        }
        .frame(maxWidth: 500, alignment: .leading)
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
