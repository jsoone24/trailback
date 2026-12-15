import AppKit
import SwiftUI
import JourneyCore

/// 임시 보관 (3): the top section of the right sidebar on the trip screen. Photos are dragged onto it (or
/// put in with 임시 보관함에 넣기) and dragged out of it into a gap of the itinerary or onto the map.
/// Empty, it shows only while photos are being moved, as the place they can be let go of; otherwise it
/// is not there at all.
struct HoldingTraySection: View {
    let store: ArchiveStore
    @Environment(\.undoManager) private var undoManager
    @AppStorage("recall.tray.expanded") private var expanded = true
    @State private var targeted = false

    /// Whether the section shows: photos are held, or photos are being moved.
    static func isShown(_ store: ArchiveStore) -> Bool {
        store.canUseTray && (!heldIDs(store).isEmpty || store.itinerary.moving.isMoving)
    }
    /// Only the open trip's photos: never another trip's tray while it is read again.
    private static func heldIDs(_ store: ArchiveStore) -> [UUID] {
        store.canUseTray ? store.trayPhotoIDs.filter(store.tripPhotoIDs.contains) : []
    }

    var body: some View {
        let ids = Self.heldIDs(store)
        let moving = store.canUseTray && store.itinerary.moving.isMoving
        if !ids.isEmpty || moving {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if ids.isEmpty { hint } else { tray(ids) }
                }
                .padding(12)
                .background(targeted ? Color.accentColor.opacity(0.1) : .clear, in: .rect(cornerRadius: 8))
                .overlay {
                    if moving || targeted {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor.opacity(targeted ? 1 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .allowsHitTesting(false)
                    }
                }
                .padding(8)
                .dropDestination(for: JournalDragPayload.self) { payloads, _ in
                    store.dropOnTray(payloads.map(\.text), undoManager: undoManager)
                } isTargeted: { targeted = $0 }
                Divider()
            }
        }
    }

    /// Empty, while photos are moved: a click puts the photos being moved in, as a drop does.
    private var hint: some View {
        Button {
            store.putInTray(store.itinerary.moving.photoIDs, undoManager: undoManager)
        } label: {
            Label("여기에 놓아 임시 보관", systemImage: "tray.and.arrow.down")
                .font(ArchiveFont.callout)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .help("옮기는 사진을 끌어 놓거나 누르면 임시 보관함에 넣습니다 · 경로에서 잠시 빠집니다")
    }

    private func tray(_ ids: [UUID]) -> some View {
        DisclosureGroup(isExpanded: $expanded) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56, maximum: 72), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(ids, id: \.self) { id in HoldingTrayTile(store: store, photoID: id) }
            }
            .padding(.top, 8)
        } label: {
            Text("임시 보관 (\(ids.count))").font(ArchiveFont.headline).monospacedDigit()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("임시 보관 사진 \(ids.count)장")
    }
}

/// One held photo: a click shows its information below, a drag takes it into the itinerary or onto the
/// map, and 그대로 되돌리기 in its menu puts it back unchanged.
private struct HoldingTrayTile: View {
    let store: ArchiveStore
    let photoID: UUID
    @Environment(\.undoManager) private var undoManager
    @State private var image: NSImage?

    var body: some View {
        let selected = store.selectedPhotoID == photoID
        Button(action: select) {
            Group {
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } else { Color.secondary.opacity(0.15) }
            }
            .frame(width: 60, height: 60)
            .clipShape(.rect(cornerRadius: 5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay { RoundedRectangle(cornerRadius: 5).stroke(selected ? Color.teal : .clear, lineWidth: 2).allowsHitTesting(false) }
        .onDrag {
            // Dragging is moving (일정에서 옮기기): the itinerary's gaps open their landing boxes.
            store.startItineraryMove([photoID], on: nil, byDrag: true)
            return JournalDragDiagnostics.provider("journey-photos:" + photoID.uuidString, kind: "photo")
        }
        .contextMenu {
            Button("그대로 되돌리기", action: putBack)
            Button("일정에서 옮기기") { store.selectedPhotoID = photoID; store.startItineraryMove([photoID], on: nil) }
            Button("지도에서 위치 옮기기") { store.selectedPhotoID = photoID; store.beginMapPlacing([photoID]) }
        }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "그대로 되돌리기", putBack)
        .task(id: photoID) {
            guard let photo = store.photo(photoID) else { return }
            let value = await store.itineraryImage(photo, pixels: 128)
            if !Task.isCancelled { image = value }
        }
    }

    private var help: String {
        let name = store.photo(photoID)?.filename ?? String(localized: "photo.single", defaultValue: "사진")
        return String(localized: "\(String(describing: name)) · 끌어서 일정의 + 자리나 지도에 놓기 · 그대로 되돌리기는 오른쪽 클릭")
    }

    /// The photo's information shows in the sidebar below the tray.
    private func select() { store.selectedPhotoID = photoID }
    private func putBack() { store.takeOutOfTray([photoID], undoManager: undoManager) }
}

/// A photo of the 임시 보관함 where it still shows in the itinerary: faint, with a tray mark. While it is
/// being moved, it is also the place to let it go to put it back (그대로 되돌리기).
struct TrayPlaceholder: ViewModifier {
    let id: UUID
    let store: ArchiveStore
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        let held = store.trayPhotoIDs.contains(id)
        let moving = held && store.itinerary.moving.photoIDs.contains(id)
        content
            .opacity(held ? 0.35 : 1)
            .overlay(alignment: .bottomLeading) {
                if held && !moving {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 11)).padding(4)
                        .background(.regularMaterial, in: .circle)
                        .padding(4)
                        .help("임시 보관함에 있는 사진 · 경로에서 빠져 있습니다")
                        .accessibilityLabel("임시 보관함에 있음")
                }
            }
            .overlay {
                if moving {
                    Button { store.takeOutOfTray([id], undoManager: undoManager); store.itinerary.moving.end() } label: {
                        Label("그대로 되돌리기", systemImage: "arrow.uturn.backward")
                            .font(ArchiveFont.caption)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])) }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .dropDestination(for: JournalDragPayload.self) { payloads, _ in
                        guard case .photos(let ids)? = try? JournalEditorDraft.dragItem(payloads.map(\.text)), ids.contains(id) else { return false }
                        store.takeOutOfTray(store.trayPhotos(among: ids), undoManager: undoManager)
                        store.itinerary.moving.end()
                        JournalDragDiagnostics.result(accepted: true)
                        return true
                    }
                    .help("여기에 놓으면 원래 시간과 위치로 되돌립니다")
                }
            }
    }
}

extension View {
    /// The faint placeholder of a photo held in the 임시 보관함 (`TrayPlaceholder`).
    func trayPlaceholder(_ id: UUID, store: ArchiveStore) -> some View { modifier(TrayPlaceholder(id: id, store: store)) }
}
