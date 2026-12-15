import JourneyCore
import SwiftUI

struct RecallRouteEndpointThumbnail: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    var height: CGFloat = 140
    @State private var image: NSImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.35))
            if let image {
                Image(nsImage: image).resizable().scaledToFit().padding(3)
                    .accessibilityLabel("\(photo.filename) 미리보기")
            } else if loaded {
                Label("미리보기 없음", systemImage: "photo.badge.exclamationmark")
                    .foregroundStyle(ArchiveTheme.supportingText)
            } else {
                ProgressView().controlSize(.small)
            }
        }.frame(height: height)
            .task(id: "\(photo.id):\(store.previewRevision)") {
                loaded = false; image = nil
                let thumbnail = await store.thumbnail(photo)
                guard !Task.isCancelled else { return }
                image = thumbnail; loaded = true
            }
    }
}
