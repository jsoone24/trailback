import SwiftUI
import AppKit
import JourneyCore

@main
struct JourneyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Before the store reads its first preference, the first launch after the rename brings over what the
    /// app kept under its earlier identifier (the last library, Settings, caches).
    @State private var store: ArchiveStore = {
        EarlierInstallCarryOver.runAtLaunch(earlierAppIsRunning: {
            !NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.earlierBundleID).isEmpty
        })
        return ArchiveStore()
    }()
    /// The trip screen's map arrangement, as the screen's own choice reads it.
    @AppStorage(ArchiveStore.recallMapModeKey) private var mapModeRaw = ""
    @AppStorage(ArchiveStore.recallOverviewVisibleKey) private var showsOverview = true

    init() {
        ArchiveFont.registerBundledFonts()
        // Local AI starts off on a new Mac; one that has opened a library before keeps what it had.
        LocalAIFeature.settleSwitches(earlierUseKeys: [ArchiveStore.bookmarkKey, LocalPhotoPlaceJudge.chosenModelKey])
    }

    var body: some Scene {
        Window("Trailback", id: "archive") {
            ContentView(store: store)
                .environment(store)
                .font(ArchiveFont.body)
                .environment(\.locale, AppLanguage.locale)
                .frame(minWidth: 900, minHeight: 620)
                .onAppear { delegate.store = store }
                .onOpenURL { store.open($0) }
        }
        .defaultSize(width: 1260, height: 820)
        .commands {
            SidebarCommands()
            PhotoSearchCommands()
            CommandGroup(replacing: .appTermination) {
                Button("Trailback 종료", action: store.requestQuit).keyboardShortcut("q")
            }
            CommandGroup(replacing: .newItem) {
                Button("새 여행…") { store.navigation = "trips"; store.editTrip() }
                    .keyboardShortcut("n").disabled(!canNavigate)
                Button("새 보관함…", action: store.createLibrary)
                Button("보관함 열기…", action: store.openLibrary).keyboardShortcut("o")
                Divider()
                Button("사진 폴더 추가…", action: store.referencePhotos).disabled(!canNavigate)
                // The folder open in the window; its originals stay where they are.
                Button("선택한 폴더 빼기…") { if let id = selectedFolderID { store.requestRemoval(.folder(id)) } }
                    .disabled(!canNavigate || selectedFolderID == nil)
                Divider()
                Button("폴더 상태 새로고침", action: store.refresh).keyboardShortcut("r").disabled(!canNavigate)
                Button("보관함 백업…", action: store.backup).disabled(!canNavigate)
                Button("여행 받기…", action: store.importTripFile).disabled(!canNavigate)
                Divider()
                Button("보관함 닫기", action: store.closeLibrary).disabled(!canNavigate)
            }
            // After the window's own 닫기 (⌘W), which this group also holds.
            CommandGroup(after: .saveItem) {
                Button("저장") { store.saveJournalEditor() }
                    .keyboardShortcut("s").disabled(!canSaveJournal)
            }
            CommandGroup(after: .sidebar) {
                Toggle("사진 정보", isOn: $store.showsInspector)
                    .keyboardShortcut("i").disabled(store.snapshot == nil)
                Divider()
                Button("지도 전체 보기") { store.fitVisibleRecallMaps() }
                    .keyboardShortcut("0").disabled(!showsTripMaps)
                // The trip screen's own map choice, changed the same way.
                Picker("지도", selection: mapModeSelection) {
                    ForEach(ArchiveStore.recallMapModes, id: \.tag) { Text($0.title).tag($0.tag) }
                }
                .pickerStyle(.inline).disabled(!showsTripMaps)
                Divider()
                Toggle("RAW+JPEG를 한 장으로 보기", isOn: $store.groupsRAWCompanions)
                Divider()
                Button("모든 사진으로 이동") { navigate(to: "all") }
                    .keyboardShortcut("1").disabled(!canBrowse)
                Button("여행으로 이동") { navigate(to: "trips") }
                    .keyboardShortcut("2").disabled(!canBrowse)
            }
            // Everything the trip screen's header offers, and every correction of the open trip, reachable
            // from the keyboard and from Help's search by the words the screen uses.
            CommandMenu("여행") {
                // While the roads are still being matched this item stops the run, as the toolbar's button does.
                Button(store.isRefiningRoute ? String(localized: "경로 찾기 멈추기") : String(localized: "경로 다시 찾기")) {
                    if store.isRefiningRoute { store.cancelRouteRefinement() } else { store.analyzeSelectedTrip() }
                }
                .keyboardShortcut(store.isRefiningRoute ? KeyboardShortcut(".", modifiers: .command)
                    : KeyboardShortcut("r", modifiers: [.command, .shift]))
                .disabled(store.isRefiningRoute ? false : !hasOpenTrip)
                // The trip's missing map areas, after saying how many, how much and how long.
                Button("지도 받기…") { store.estimateMapData() }
                    .disabled(!canFetchMapData)
                Section("선택한 이동") {
                    // The hop last chosen on a map, as its "?" menu there changes it: saved at once, ⌘Z takes it back.
                    Menu("이동 수단") {
                        // ⌃⌘1–9 reach the first nine; the mode in force is checked.
                        ForEach(Array(RecallUnknownHopText.choices.prefix(9).enumerated()), id: \.element) { index, mode in
                            Toggle(RecallUnknownHopText.choiceTitle(mode), isOn: Binding(get: { store.selectedHopMode == mode },
                                set: { if $0 { store.chooseSelectedHopMode(mode) } }))
                                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .control])
                        }
                        // 기타: the names used before in this library, and a new one written in the hop's row.
                        if store.selectedHopTakesOther {
                            Divider()
                            ForEach(store.recentOtherNames, id: \.self) { name in
                                Toggle(name, isOn: Binding(get: { store.selectedHopMode == .unknown && store.selectedHopName == name },
                                    set: { if $0 { store.chooseSelectedHopOther(name) } }))
                            }
                            Button("기타…", action: store.nameSelectedHopOther)
                        }
                        Divider()
                        // Only a mode saved on the move itself can be taken back to unknown here.
                        Button("모름으로 두기") { store.chooseSelectedHopMode(nil) }
                            .keyboardShortcut("0", modifiers: [.command, .control])
                            .disabled(!store.selectedHopLeavesUnknown || store.itinerary.selectedHop?.keepsModeInReview != true)
                    }
                    // While a route is drawn, ⌥⌘1–4 choose its modes and the hop's own stay out of reach.
                    .disabled(hopTarget == nil || store.mapEditMode.isActive)
                    // Drawn in place on the hop's day map, or the route drawn over it opened again: one item, as
                    // in the hop row's menu. ⇧⌘D always draws the selected hop.
                    Button("경로 그리기", action: store.drawSelectedHop)
                        .keyboardShortcut("d", modifiers: [.command, .shift])
                        .disabled(hopTarget == nil || store.mapEditMode.isActive)
                    // What the owner drew, pinned or staged on the move, with its saved mode, handed back to the automatic lines.
                    Button("자동 경로로 되돌리기") { store.revertSelectedHop(undoManager: NSApp.keyWindow?.undoManager) }
                        .disabled(!store.selectedHopReverts || store.mapEditMode.isActive)
                }
                Section("선택한 사진") {
                    let count = store.menuPhotoIDs.count
                    // Opens the selected photo's time for typing over, in the itinerary.
                    Button("시간 바꾸기") {
                        guard let id = store.selectedPhotoID else { return }
                        store.showPhotoInItinerary(id); store.inPlaceEdits.timeEditRequest = id
                    }
                        .keyboardShortcut("k", modifiers: [.command, .shift]).disabled(!canChangeSelectedTime)
                    // 옮기기 상태 on the day map for the selected photos; with none selected, for every photo.
                    Button(!hasSelectedPhoto ? String(localized: "사진 위치 옮기기")
                        : count > 1 ? String(localized: "사진 \(String(describing: count))장 지도에서 위치 옮기기") : String(localized: "지도에서 위치 옮기기"), action: store.placeMenuPhotosOnMap)
                        .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(!canPlaceOnMap)
                    Button(count > 1 ? String(localized: "사진 \(String(describing: count))장 여행에서 빼기") : String(localized: "여행에서 빼기"), action: store.removeMenuPhotosFromTrip)
                        .disabled(!hasSelectedPhoto || !store.canRemoveMenuPhotos)
                }
                Section("경로 그리기") {
                    RouteDrawingModeMenu(store: store, enabled: hasOpenTrip)
                }
                Divider()
                Button("이름·기간 편집…") { if let trip = openTrip { store.editTrip(trip) } }.disabled(!hasOpenTrip)
                Button("위치 기록 가져오기 (GPX·Google 타임라인)…", action: store.importTimeEvidenceIntoOpenTrip).disabled(!hasOpenTrip)
                Divider()
                Button("이전 날") { store.tripMenuRequest = .previousDay }
                    .keyboardShortcut("[", modifiers: .command).disabled(!canBrowse || openTrip == nil)
                Button("다음 날") { store.tripMenuRequest = .nextDay }
                    .keyboardShortcut("]", modifiers: .command).disabled(!canBrowse || openTrip == nil)
                Divider()
                Button("책 만들기 (PDF)…") { store.tripMenuRequest = .book }
                    .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!hasOpenTrip)
                Button("여행 보내기…", action: store.exportOpenTrip).disabled(!hasOpenTrip)
                Divider()
                Button("여행 삭제…") { if let trip = openTrip { store.requestRemoval(.trip(trip.trip.id)) } }
                    .disabled(!hasOpenTrip)
            }
            JournalInsertCommands(store: store)
            CommandGroup(replacing: .help) {}
        }
        // ⌘, : route provider and the OpenStreetMap data and caches kept on this Mac.
        Settings {
            JourneySettingsView(store: store)
                .environment(\.locale, AppLanguage.locale)
        }
    }

    private var canNavigate: Bool { store.snapshot != nil && !store.isBusy }
    /// Moving between screens and days writes nothing, so it works whenever the window does.
    private var canBrowse: Bool { store.snapshot != nil && store.busyDisplay != .window }
    private var openTrip: TripRevision? {
        guard store.navigation == "trips", let workspace = store.tripWorkspace, !workspace.isHistorical,
              workspace.revision.trip.id == store.selectedTripID else { return nil }
        return workspace.revision
    }
    private var hasOpenTrip: Bool { canNavigate && openTrip != nil }
    /// The open trip takes the owner's corrections of its hops and photos while work runs on the status line
    /// (photos taken out, the route worked out again), as its itinerary and photo options do: each is taken at
    /// once and waits for that work where it must. Work that locks the window locks these too.
    private var canCorrectTrip: Bool { canBrowse && openTrip != nil }
    /// The photo folder the sidebar has chosen, when the library still has it.
    private var selectedFolderID: UUID? {
        guard let navigation = store.navigation, navigation.hasPrefix("source:"),
              let id = UUID(uuidString: String(navigation.dropFirst("source:".count))),
              store.snapshot?.sources.contains(where: { $0.id == id }) == true else { return nil }
        return id
    }
    /// The areas a trip needs are known once its route has been worked out for it as it is now.
    private var canFetchMapData: Bool {
        guard hasOpenTrip, !store.isRefiningRoute, store.mapDataEstimate == nil, let workspace = store.tripWorkspace else { return false }
        return workspace.analysis != nil && !workspace.isAnalysisStale
    }
    /// The trip screen shows its maps, an earlier version of the trip and a busy library included,
    /// and its own map choice works there.
    private var showsTripMaps: Bool { store.navigation == "trips" && store.tripWorkspace != nil && store.snapshot != nil }
    private var mapModeSelection: Binding<String> {
        Binding(get: { ArchiveStore.recallMapMode(raw: mapModeRaw, showsOverview: showsOverview) },
                set: { store.setRecallMapMode($0) })
    }
    private var hasSelectedPhoto: Bool { canBrowse && store.selectedPhoto != nil }
    /// Photos are moved on the open trip's day map, the selected ones or, with none, all of them.
    private var canPlaceOnMap: Bool {
        guard canCorrectTrip, store.canPlacePhotosOnMap else { return false }
        return store.selectedPhotoID.map { store.tripPhotoIDs.contains($0) } ?? true
    }
    /// The selected photo is in the open trip's itinerary, where its time is typed over.
    private var canChangeSelectedTime: Bool {
        guard canBrowse, openTrip != nil, let id = store.selectedPhotoID, !store.isPlacedInOtherDay(id) else { return false }
        return store.tripPhotoIDs.contains(id)
    }
    /// The hop 여행 > 선택한 이동 changes, on the open trip only.
    private var hopTarget: (movementID: UUID, request: RecallOnlineRoadPlan.Request?)? {
        canCorrectTrip ? store.selectedHopTarget : nil
    }
    /// ⇧⌘D starts drawing at the selected hop while one is selected and no route is being drawn;
    /// otherwise it starts, or ends, a drawing at the selected photo.
    /// ⌘S saves the day's record being written in the itinerary; sheets keep their own ⌘S.
    private var canSaveJournal: Bool {
        store.navigation == "trips" && store.journalRecoveryDraft?.isDirty == true && !store.journalSaving
            && !store.bookEditorOpen
    }

    private func navigate(to target: String) {
        guard canBrowse, store.photoPreviewPhoto == nil, NSApp.modalWindow == nil,
              let window = NSApp.keyWindow, !(window is NSPanel),
              window.sheetParent == nil, window.attachedSheet == nil else { return }
        store.navigation = target
    }
}
