import SwiftUI
import JourneyCore

struct PhotoTileView: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    var selectionOverride: Bool? = nil
    var showsSelectionMark = false
    var previewHeight: CGFloat = 156
    /// On 모든 사진 and the folder screens the menu leads to the photo's trip instead of taking it out of one.
    var browsesLibrary = false
    let select: () -> Void
    @State private var image: NSImage?
    @FocusState private var photoFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @State private var previewPhoto: PhotoRecord?
    @State private var loaded = false
    private var selected: Bool { selectionOverride ?? (store.selectedPhotoID == photo.id) }
    private var changed: Bool { store.snapshot?.changedPhotoIDs.contains(photo.id) == true }
    private var missing: Bool { store.snapshot?.unavailablePhotoIDs.contains(photo.id) == true }

    var body: some View {
        let contentMatch = store.contentOnlySearchMatch(for: photo)
        let semanticOnly = contentMatch.map { !$0.matches(store.search) } ?? false
        return Button { photoFocused = true; select() } label: {
        VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    Rectangle().fill(.quaternary.opacity(0.35))
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit().padding(4)
                    } else if loaded {
                        Image(systemName: "photo.badge.exclamationmark").font(ArchiveFont.title2).foregroundStyle(ArchiveTheme.supportingText)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(height: previewHeight)
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.teal : .clear, lineWidth: 3) }
                .overlay(alignment: .topTrailing) {
                    if showsSelectionMark {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(ArchiveFont.title3).symbolRenderingMode(.palette)
                            .foregroundStyle(selected ? Color.teal : Color.primary, Color(nsColor: .windowBackgroundColor))
                            .padding(8).accessibilityHidden(true)
                    }
                }
                // A missing or changed original is said once, above the photos, and in the accessibility label.
                Text(photo.filename).lineLimit(1).truncationMode(.middle)
                .font(ArchiveFont.caption).foregroundStyle(selected ? Color.primary : ArchiveTheme.supportingText)
                if store.photoCaptureDisplayIndex.value(for:photo.id)?.basis == .humanReported {
                    Text("시각 직접 지정").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                } else if store.photoCaptureDisplayIndex.value(for:photo.id)?.basis == .inferred {
                    Text("추정 시각").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                }
                if !store.relationships.companionIDs(for: photo.id).isEmpty {
                    Label("RAW + JPEG", systemImage: "square.stack").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                }
                if store.relationships.duplicateCount(for: photo.id) > 0 {
                    Text("내용이 같은 사진 \(store.relationships.duplicateCount(for: photo.id))개").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                }
                if let contentMatch {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(semanticOnly ? String(localized: "뜻이 비슷한 설명") : String(localized: "검토한 설명에서 찾음")).font(ArchiveFont.caption)
                        Text(contentMatch.excerpt(matching: store.search)).font(ArchiveFont.callout).lineLimit(2)
                    }.foregroundStyle(ArchiveTheme.supportingText)
                }
            }
        .contentShape(.rect)
        }.buttonStyle(.plain)
        .help(missing ? String(localized: "원본에 연결할 수 없습니다. 저장된 미리보기를 표시합니다.\n\(String(describing: photo.relativePath))") : photo.relativePath)
        .accessibilityLabel("\(photo.filename), \(store.photoCaptureDisplayIndex.value(for:photo.id)?.localTimestamp ?? String(localized: "촬영 날짜 없음"))\(store.photoCaptureDisplayIndex.value(for:photo.id)?.basis == .humanReported ? String(localized: ", 사용자가 직접 지정한 시각") : store.photoCaptureDisplayIndex.value(for:photo.id)?.basis == .inferred ? String(localized: ", 앱이 추정한 시각") : "")\(missing ? String(localized: ", 원본 연결 끊김") : "")\(changed ? String(localized: ", 원본 변경됨") : "")\(contentMatch.map { semanticOnly ? String(localized: ", 뜻이 비슷한 검토 설명: \(String(describing: $0.excerpt(matching: store.search)))") : String(localized: ", 검토한 설명: \(String(describing: $0.excerpt(matching: store.search)))") } ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .focusable(interactions: .edit).focused($photoFocused)
        .onKeyPress(.space) { previewPhoto = photo; return .handled }
        .contextMenu {
            Button("크게 보기 · Space") { previewPhoto = photo }
            Button("Finder에서 원본 보기", action: { store.reveal(photo) }).disabled(missing)
            if browsesLibrary {
                if let tripID = store.tripID(containing: photo.id) {
                    Button("이 여행에서 보기") { store.showPhotoInTrip(photo.id, tripID: tripID) }
                } else {
                    Button("이 사진의 여행 만들기…", action: makeTrip).disabled(store.isBusy)
                }
            } else if let workspace = store.tripWorkspace, !workspace.isHistorical, workspace.revision.trip.photoIDs.contains(photo.id) {
                Button("여행에서 빼기") { store.removeFromTrip([photo.id], day: nil, undoManager: undoManager) }
            }
        }
        .photoPreview($previewPhoto,store:store)
        .task(id: "\(photo.id)-\(store.previewRevision)") { image = await store.thumbnail(photo); loaded = true }
    }

    /// A new trip proposed around this photo's journey, as 새 여행… proposes one around the selected
    /// photo. Saving it opens the trip; cancelling leaves the photos as they were.
    private func makeTrip() {
        store.selectedPhotoID = photo.id
        store.editTrip(around: photo.id)
    }
}
