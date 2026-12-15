import SwiftUI
import AppKit
import ImageIO
import JourneyCore

struct PhotoLargePreview: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    /// The shown image was read from the original, so a deeper zoom may read more of it.
    @State private var fromOriginal = false
    /// The long side last read for a deeper zoom, kept so one that came back no sharper is not asked again.
    @State private var askedLongSide = 0
    @State private var caption = String(localized: "사진을 불러오는 중…")
    @State private var loaded = false
    @State private var zoom = PhotoZoomState()

    private var originalLongSide: Int { max(photo.metadata.width, photo.metadata.height) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ZStack {
                if let image {
                    PhotoZoomSurface(image: image, originalLongSide: originalLongSide, state: zoom)
                        .accessibilityLabel(photo.filename)
                } else if loaded { ContentUnavailableView("미리보기를 읽을 수 없습니다", systemImage: "photo.badge.exclamationmark") }
                else { ProgressView("사진을 불러오는 중…") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(20).frame(minWidth:440,idealWidth:920,minHeight:320,idealHeight:680)
        .background { PhotoZoomKeys(state: zoom).frame(width: 0, height: 0) }
        .onAppear { zoom.onClose = close }
        .task(id: photo.id) { await load() }
        // Waits for a pinch to end, then a moment more, so a zoom that settles reads the original once.
        .task(id: zoom.isMagnifying ? nil : sharperLongSide) { await sharpen() }
    }

    /// `파일명 · 상태 … [−] [맞춤] [+] | [⟲] [⟳] | [원래대로] [닫기]`
    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text(photo.filename).font(ArchiveFont.headline).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Text("· " + caption).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Group {
                ControlGroup {
                    Button { zoom.zoomOut() } label: { Label("축소", systemImage: "minus.magnifyingglass") }
                        .help("축소 (⌘−)").disabled(!zoom.canZoomOut)
                    Button { zoom.toggleActualSize() } label: { Text(zoom.readout).monospacedDigit().frame(minWidth: 44) }
                        .help(zoom.isFit ? String(localized: "원본 화소 100%로 보기 · 사진을 두 번 클릭해도 됩니다") : String(localized: "창에 맞추기 · 사진을 두 번 클릭해도 됩니다"))
                        .accessibilityLabel(zoom.isFit ? String(localized: "창에 맞춤") : String(localized: "배율 \(String(describing: zoom.readout))"))
                    Button { zoom.zoomIn() } label: { Label("확대", systemImage: "plus.magnifyingglass") }
                        .help("확대 (⌘+)").disabled(!zoom.canZoomIn)
                }
                ControlGroup {
                    Button { zoom.rotate(by: -1) } label: { Label("왼쪽으로 돌리기", systemImage: "rotate.left") }
                        .help("왼쪽으로 돌리기 (⌘L) · 보기에만 적용되고 원본은 그대로입니다")
                    Button { zoom.rotate(by: 1) } label: { Label("오른쪽으로 돌리기", systemImage: "rotate.right") }
                        .help("오른쪽으로 돌리기 (⌘R) · 보기에만 적용되고 원본은 그대로입니다")
                }
                Button { zoom.reset() } label: { Label("원래대로", systemImage: "arrow.uturn.backward") }
                    .help("원래대로 (⌘0)").disabled(!zoom.canReset)
            }
            .labelStyle(.iconOnly).fixedSize().disabled(image == nil)
            Button("닫기", action: close).keyboardShortcut(.cancelAction).help("닫기 (Space · Esc)")
        }
    }

    /// The long side to read from the original for the current zoom, or nil while the shown pixels suffice.
    private var sharperLongSide: Int? {
        guard fromOriginal, let image else { return nil }
        let loadedLong = max(image.width, image.height)
        guard let target = PhotoZoomGeometry.sharperLongSide(percent: zoom.percent,
                documentLongSide: CGFloat(max(originalLongSide, loadedLong)), loadedLongSide: loadedLong,
                limit: LibrarySession.displayPreviewLimit), target > askedLongSide else { return nil }
        return target
    }

    private func load() async {
        image = nil; fromOriginal = false; askedLongSide = 0; loaded = false; caption = String(localized: "사진을 불러오는 중…")
        guard let session = store.session else { loaded = true; caption = String(localized: "연결된 보관함이 없습니다."); return }
        let cannotUseOriginal = store.snapshot.map {
            $0.unavailablePhotoIDs.contains(photo.id) || $0.changedPhotoIDs.contains(photo.id)
        } ?? false
        // A photo of a received trip shows the viewing copy that came with it.
        if cannotUseOriginal, let data = session.receivedPhotoData(for: photo.id), let received = Self.decode(data) {
            image = received; loaded = true; caption = String(localized: "받은 여행의 보기용 사진 · 원본은 보낸 사람에게 있습니다.")
            return
        }
        do {
            if let data = await session.thumbnailData(for: photo.id), let cached = Self.decode(data) {
                try Task.checkCancellation()
                image = cached; loaded = true
                caption = cannotUseOriginal ? String(localized: "저장된 미리보기 · 원본을 사용할 수 없습니다.") : String(localized: "저장된 미리보기 · 원본을 확인하는 중…")
                if cannotUseOriginal { return }
            }
            let preview = try await session.photoDisplayPreview(photoID: photo.id)
            try Task.checkCancellation()
            if let preview {
                image = preview.image; fromOriginal = !preview.isStoredPreview
                caption = preview.isStoredPreview ? String(localized: "저장된 미리보기 · 원본을 사용할 수 없습니다.") : String(localized: "원본 비율 · 원본은 그대로 유지됩니다.")
            } else {
                caption = image == nil ? String(localized: "사용할 수 있는 미리보기가 없습니다.") : String(localized: "저장된 미리보기")
            }
            loaded = true
        } catch is CancellationError {} catch {
            if !Task.isCancelled { loaded = true; caption = image == nil ? error.localizedDescription : String(localized: "저장된 미리보기") }
        }
    }

    /// Reads more of the original once a zoom goes past the loaded pixels. The caption says so while it
    /// reads, and claims the original's pixels only once they are on screen.
    private func sharpen() async {
        guard let target = sharperLongSide, let session = store.session else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        let shown = caption
        caption = String(localized: "확대용 원본을 읽는 중…")
        do {
            let preview = try await session.photoDisplayPreview(photoID: photo.id, maxPixelSize: target)
            try Task.checkCancellation()
            askedLongSide = target
            if let preview, !preview.isStoredPreview, preview.longSide > image.map({ max($0.width, $0.height) }) ?? 0 {
                image = preview.image
                caption = preview.longSide >= originalLongSide ? String(localized: "원본 화소 · 원본은 그대로 유지됩니다.") : String(localized: "확대용 고해상도 · 원본은 그대로 유지됩니다.")
            } else {
                caption = String(localized: "확대용 원본을 읽지 못해 지금 해상도로 보여 줍니다.")
            }
        } catch is CancellationError {
            caption = shown
        } catch {
            askedLongSide = target
            caption = String(localized: "확대용 원본을 읽지 못해 지금 해상도로 보여 줍니다.")
        }
    }

    /// The stored preview is small; decoding it here keeps the first frame immediate.
    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func close() {if let onClose {onClose()} else {dismiss()}}
}
