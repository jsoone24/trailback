import SwiftUI
import AppKit

struct ContentView: View {
    @Bindable var store: ArchiveStore
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var photoSearchHasFocus: Bool
    @State private var photoSearchIsPresented = false
    @State private var photoSearchWindowIsAvailable = false
    /// What is in the search field. The library is searched once typing has paused.
    @State private var searchDraft = ""

    var body: some View {
        presentedContent
        .task { store.restoreLastLibrary() }
        .onChange(of: store.navigation) {
            if let target = store.navigation, target != "trips", Self.tripScreens.contains(target) {
                store.navigation = "trips"; return
            }
            resetPhotoSearchFocus()
            store.clearHiddenSelection()
        }
        .onChange(of: store.libraryURL) {
            store.photoPreviewPhoto = nil
            resetPhotoSearchFocus()
        }
        .onChange(of: photoSearchWindowIsAvailable) { if !photoSearchWindowIsAvailable { photoSearchHasFocus = false } }
        .task(id: searchDraft) {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled, store.search != searchDraft { store.search = searchDraft }
        }
        .onChange(of: store.search) {
            // A search set or cleared elsewhere shows in the field too.
            if searchDraft != store.search { searchDraft = store.search }
            store.clearHiddenSelection()
        }
        .onChange(of: store.groupsRAWCompanions) {
            if store.groupsRAWCompanions, let id = store.selectedPhotoID {
                store.selectedPhotoID = store.relationships.representativeID(for: id)
            }
            store.clearHiddenSelection()
        }
        .onChange(of: scenePhase) { if scenePhase == .active { store.checkFolderConnections() } }
    }

    private var presentedContent: some View {
        archiveContent
        .background { PhotoSearchWindowAvailability { photoSearchWindowIsAvailable = $0 }.frame(width: 0, height: 0) }
        .navigationTitle(store.snapshot?.manifest.title ?? "Trailback")
        .tint(.teal)
        .disabled(store.busyDisplay == .window)
        .overlay(alignment: .bottom) {
            if store.busyDisplay == .window { BusyWindowBar(store: store) }
        }
        .alert(store.errorTitle, isPresented: $store.showsError) {
            switch store.errorRecovery {
            case .none: Button("확인", role: .cancel) {}.keyboardShortcut(.defaultAction)
            case .openAnotherLibrary:
                Button("다른 보관함 열기…", action: store.recoverFromError).keyboardShortcut(.defaultAction)
                Button("확인", role: .cancel) {}
            case .refreshFolders:
                Button("폴더 상태 새로고침", action: store.recoverFromError).keyboardShortcut(.defaultAction)
                Button("확인", role: .cancel) {}
            }
            if !store.errorTechnical.isEmpty { Button("기술 정보 복사", action: store.copyErrorTechnical) }
        } message: { Text(store.errorMessage) }
        .sheet(isPresented: $store.showsReport, onDismiss: store.importReportDidDismiss) { ImportReportView(store: store) }
        .photoPreview($store.photoPreviewPhoto,store:store)
        .sheet(item: $store.tripDraft) { draft in TripEditorView(draft: draft, store: store) }
        .sheet(item: $store.networkImportDraft) { draft in NetworkImportSheet(draft: draft, store: store) }
    }

    private var archiveContent: some View {
        VStack(spacing: 0) {
            if store.snapshot != nil {
                NavigationSplitView {
                    SidebarView(store: store)
                        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 270)
                } detail: {
                    // The photo-reading workbench, the journal list, travel notes, route review and the
                    // evidence screen are out of 1.0. Anything that still asks for them lands on the trip.
                    if Self.tripScreens.contains(store.navigation ?? "") { TripWorkspaceView(store: store) }
                    else { searchablePhotos }
                }
                .focusedSceneValue(\.photoSearchAction, canActivatePhotoSearch ? activatePhotoSearch : nil)
                // Deleting a trip or taking a folder out, asked from the sidebar or the 여행 menu.
                .confirmationDialog(store.removalConfirmation?.title ?? "", isPresented: Binding(get: { store.pendingRemoval != nil },
                    set: { if !$0 { store.pendingRemoval = nil } }), titleVisibility: .visible, presenting: store.pendingRemoval) { removal in
                    if let confirmation = store.removalConfirmation {
                        Button(confirmation.action, role: .destructive) { store.confirmRemoval(removal) }
                    }
                    Button("취소", role: .cancel) {}
                } message: { _ in
                    if let confirmation = store.removalConfirmation { Text(confirmation.message) }
                }
                .inspector(isPresented: $store.showsInspector) {
                    PhotoInspectorView(store: store)
                        .inspectorColumnWidth(min: 260, ideal: 290, max: 360)
                }
                .toolbar {
                    // The right-hand photo information panel opens and closes from the toolbar on every
                    // screen, the way the sidebar button does on the left. The trip screen puts it after
                    // its own actions itself: across two toolbars SwiftUI picks the order.
                    if photoWorkspaceIsVisible {
                        ToolbarItemGroup { PhotoInspectorToggle(store: store) }
                    }
                }
            } else if store.awaitsLastLibrary || store.openingLibraryURL != nil {
                // Last time's library is on its way: its name, not the offer to make a new one.
                VStack(spacing: 12) {
                    ProgressView()
                    if let name = store.openingLibraryURL?.deletingPathExtension().lastPathComponent {
                        Text(name).font(ArchiveFont.title3).foregroundStyle(ArchiveTheme.supportingText)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WelcomeView(store: store)
            }
            ArchiveStatusView(store: store)
        }
    }

    private static let tripScreens: Set<String> = ["trips", "ai", "knowledge", "journal", "routes", "evidence"]

    private var photoWorkspaceIsVisible: Bool {
        store.snapshot != nil && !Self.tripScreens.contains(store.navigation ?? "")
    }

    private var canActivatePhotoSearch: Bool {
        photoWorkspaceIsVisible && !store.isBusy && photoSearchWindowIsAvailable
    }

    /// The words the search reads; the reviewed descriptions only when the library has some.
    private var searchPrompt: String { ArchiveText.photoSearchPrompt(hasReviewedDescriptions: store.photoContentIndex.count > 0) }

    @ViewBuilder private var searchablePhotos: some View {
        if #available(macOS 15, *) {
            PhotoBrowserView(store: store)
                .searchable(text: $searchDraft, prompt: searchPrompt)
                .searchFocused($photoSearchHasFocus)
        } else {
            PhotoBrowserView(store: store)
                .searchable(text: $searchDraft, isPresented: $photoSearchIsPresented, prompt: searchPrompt)
        }
    }

    private func activatePhotoSearch() {
        guard canActivatePhotoSearch, NSApp.modalWindow == nil, let window = NSApp.keyWindow, window.sheetParent == nil else { return }
        if #available(macOS 15, *) { photoSearchHasFocus = true }
        else {
            // Presentation and field focus differ. Re-present on the next update on macOS14.
            let library = store.libraryURL, query = searchDraft
            photoSearchIsPresented = false
            Task { @MainActor in
                await Task.yield()
                guard canActivatePhotoSearch, NSApp.modalWindow == nil, let window = NSApp.keyWindow,
                      window.sheetParent == nil, store.libraryURL == library else { return }
                photoSearchIsPresented = true
                searchDraft = query
            }
        }
    }

    private func resetPhotoSearchFocus() {
        photoSearchHasFocus = false
        photoSearchIsPresented = false
    }
}

/// The toolbar button that opens and closes the right-hand photo information panel.
struct PhotoInspectorToggle: View {
    @Bindable var store: ArchiveStore
    var body: some View {
        Toggle("사진 정보 보기", systemImage: "sidebar.trailing", isOn: $store.showsInspector)
            .help(store.showsInspector ? String(localized: "사진 정보 닫기 · 오른쪽 패널을 닫습니다") : String(localized: "사진 정보 보기 · 고른 사진의 정보를 오른쪽 패널에 엽니다"))
    }
}

/// The bar over a window locked by long work. Its own view, so the running task's words and bar
/// redraw only it, not the whole window.
private struct BusyWindowBar: View {
    let store: ArchiveStore
    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: store.progressIsDeterminate ? store.progress : nil).frame(width: 130)
            Text(store.activity).font(ArchiveFont.callout)
                .help(store.activityHelp?.help(for: store.activity) ?? "")
            if store.canCancel { Button("멈추기", action: store.cancel) }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}
