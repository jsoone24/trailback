import SwiftUI
import JourneyCore

struct BookPhotoCaptionField: View {
    let photoID: UUID
    let photo: PhotoRecord?
    let store: ArchiveStore
    @Binding var text: String
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let image { Image(nsImage: image).resizable().scaledToFit().frame(width: 64, height: 48).accessibilityHidden(true) }
                Text(photo?.filename ?? String(localized: "이름 없는 사진")).font(ArchiveFont.caption).lineLimit(2).textSelection(.enabled)
            }
            Text("이 사진에 남길 설명").font(ArchiveFont.caption)
            TextEditor(text: $text).font(ArchiveFont.body).frame(height: 88).border(.separator)
                .accessibilityLabel("\(photo?.filename ?? String(localized: "이름 없는 사진")) 책 사진 설명")
            if !BookPhotoCaption.accepts(text) {
                Text("설명이 너무 길거나 사용할 수 없는 문자가 있습니다. 문장을 줄이거나 해당 문자를 지워주세요.")
                    .font(ArchiveFont.caption).foregroundStyle(.red)
            } else {
                Text("책에만 들어가는 설명 · \(text.count)자").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
        }.task(id: photoID) { if let photo { image = await store.thumbnail(photo) } }
    }
}
