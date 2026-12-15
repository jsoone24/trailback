import AppKit
import SwiftUI
import JourneyCore

/// Attached sheets keep their own key-window scope. A centered preview in the
/// sheet avoids opening a competing child window and preserves the edit draft.
private struct PhotoPreviewOverlay: ViewModifier {
    @Binding var photo: PhotoRecord?
    let store: ArchiveStore

    func body(content: Content) -> some View {
        content
            .disabled(photo != nil)
            .accessibilityHidden(photo != nil)
            .overlay {
                if let photo {
                    GeometryReader { proxy in
                        let width = min(960, max(440, proxy.size.width - 72))
                        let height = min(680, max(320, proxy.size.height - 72))
                        ZStack {
                            Rectangle().fill(.black.opacity(0.40))
                                .contentShape(.rect)
                                .onTapGesture { self.photo = nil }
                                .accessibilityHidden(true)
                            PhotoLargePreview(photo: photo, store: store, onClose: { self.photo = nil })
                                .id(photo.id)
                                .frame(width: width, height: height)
                                .background {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(nsColor: .windowBackgroundColor))
                                        .onTapGesture { }
                                }
                                .shadow(radius: 18)
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel("사진 크게 보기")
                        }
                        .onExitCommand { self.photo = nil }
                        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                            self.photo = nil
                        }
                    }
                }
            }
    }
}

extension View {
    func photoPreviewInSheet(_ photo: Binding<PhotoRecord?>, store: ArchiveStore) -> some View {
        modifier(PhotoPreviewOverlay(photo: photo, store: store))
    }
}
