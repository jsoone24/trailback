import SwiftUI
import JourneyCore

/// The trip screen: its map (the whole trip, the day, or both), the day column and the trip's days one
/// after another, in one fixed arrangement. The trip's name, dates, few actions and the map choice are
/// in the window's title bar.
struct TripWorkspaceView: View {
    @Bindable var store: ArchiveStore
    @State private var roadPreviews = RecallRoadPreviewStore()
    @State private var selectedDayKey: String?
    @AppStorage(ArchiveStore.recallOverviewVisibleKey) private var showsOverview = true
    @AppStorage("recall.maps.fraction") private var mapsFraction = 0.5
    @AppStorage(ArchiveStore.recallMapModeKey) private var mapModeRaw = ""
    @AppStorage("recall.workspace.vertical.fraction") private var verticalFraction = 0.5
    @AppStorage(LocalAIFeature.idleReading.defaultsKey) private var readsWhenIdle = false
    @AppStorage(LocalAIFeature.sceneReading.defaultsKey) private var readsScenes = false
    @State private var scrollDayTarget: String?
    @State private var scrollDayRequest = UUID()
    @State private var showsBook = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(openTrip?.title ?? String(localized: "sidebar.trips", defaultValue: "여행"))
            .navigationSubtitle(subtitle)
            .toolbar { tripToolbar }
            .task { store.loadTripWorkspace() }
            // Photo scenes are read while the app is idle from the moment a trip opens (if enabled in Settings).
            .task(id: store.tripWorkspace?.revision.trip.id) {
                if store.tripWorkspace != nil { store.startBackgroundSceneReading() }
            }
            .onDisappear { store.publicServerAsk = nil; store.leaveTripScreen() }
            // Once per new workspace (read with it): a refresh of the map's lines alone redraws nothing here.
            .task(id: "\(store.tripWorkspace?.revision.id.uuidString ?? "none"):\(store.tripWorkspaceGeneration)") {
                if let workspace = store.tripWorkspace { await store.prepareRecallChronology(workspace) }
            }
            .onChange(of: store.selectedTripID) {
                store.publicServerAsk = nil
                selectedDayKey = nil; store.showsInspector = false; store.itinerary.selectedHop = nil; store.itinerary.namingOther = nil; store.itinerary.editingHopEnd = nil
                store.itinerary.newRun.cancel(); store.inPlaceEdits.tripChanged()
                store.selectedTripAnalysisID = nil; store.loadTripWorkspace()
            }
            .onChange(of: store.selectedTripAnalysisID) {
                store.itinerary.newRun.cancel(); store.itinerary.namingOther = nil; store.itinerary.editingHopEnd = nil; store.loadTripWorkspace()
            }
            .onChange(of: store.tripMenuRequest) { _, request in
                guard let request else { return }
                store.tripMenuRequest = nil
                switch request {
                case .book: showsBook = true
                case .journalAtDayEnd:
                    // The same writing the line at the end of the shown day starts.
                    guard let workspace = store.tripWorkspace, !workspace.isHistorical, let days = try? store.recallDays(for: workspace),
                          let day = activeDay(in: workspace, days: days) else { return }
                    store.startInlineJournal(day, insert: .note, before: nil, undoManager: undoManager)
                case .previousDay, .nextDay:
                    guard let workspace = store.tripWorkspace, let days = try? store.recallDays(for: workspace),
                          let day = activeDay(in: workspace, days: days), let index = days.firstIndex(where: { $0.id == day.id }) else { return }
                    let target = index + (request == .nextDay ? 1 : -1)
                    if days.indices.contains(target) { selectDay(days[target]) }
                }
            }
            // 여행 > 지도 받기…, or the offer after a route run that left moves without a map.
            .confirmationDialog(mapDataTitle, isPresented: showsMapDataOffer) {
                Button("받기") { store.downloadMapData() }
                Button("취소", role: .cancel) { store.mapDataEstimate = nil }
            } message: { Text(mapDataMessage) }
            // 경로 다시 찾기 with no offline map connected: the trip's area boxes would go to OpenStreetMap.
            .confirmationDialog("오프라인 지도가 연결되어 있지 않습니다", isPresented: showsPublicServerAsk, titleVisibility: .visible,
                                presenting: store.publicServerAsk) { tripID in
                Button("보내고 경로 찾기") { store.answerPublicServerAsk(tripID, sends: true) }
                Button("보내지 않고 경로 찾기") { store.answerPublicServerAsk(tripID, sends: false) }
                Button("취소", role: .cancel) { store.publicServerAsk = nil }
            } message: { _ in
                Text("경로를 찾으려면 들른 곳과 이동 구간마다 그 둘레의 좌표 사각형(수백 m)을 OpenStreetMap 공개 서버(overpass-api.de)에 보냅니다. 서버는 이 Mac의 IP 주소도 받습니다. 사진, 장소 이름, 시간은 보내지 않습니다. 보내지 않으면 지도가 없는 구간은 사진 순서대로 곧게 이어 그립니다.")
            }
            .sheet(isPresented: $showsBook) {
                if let workspace = store.tripWorkspace, let session = store.session {
                    let days = (try? store.recallDays(for: workspace)) ?? []
                    BookExportSheet(session: session, tripID: workspace.revision.trip.id, tripTitle: workspace.revision.trip.title,
                        days: days, dayID: activeDay(in: workspace, days: days)?.id, store: store)
                }
            }
    }

    @ViewBuilder private var content: some View {
        if store.trips.isEmpty {
            ContentUnavailableView {
                Label("첫 여행", systemImage: "photo.on.rectangle")
            } description: {
                Text("여행 이름과 기간을 정하고 사진을 고릅니다")
            } actions: {
                Button("여행 만들기…") { store.editTrip() }.buttonStyle(.borderedProminent)
            }
        } else if let workspace = openWorkspace, store.hasResolvedRecallDates(for: workspace) {
            workspaceContent(workspace)
        } else if let reason = openingFailure {
            ContentUnavailableView {
                Label("여행을 열지 못했습니다", systemImage: "exclamationmark.triangle")
            } description: { Text(reason) } actions: {
                Button("다시 열기") { store.loadTripWorkspace() }
            }
        } else if let trip = openTrip {
            opening(trip)
        } else {
            ContentUnavailableView("여행 선택", systemImage: "map", description: Text("왼쪽 목록에서 여행을 고르세요"))
        }
    }

    /// While a trip opens, the screen is already in the arrangement it opens to: its days in their strip,
    /// one line of progress where the map will be, and the itinerary waiting empty.
    @ViewBuilder private func opening(_ trip: TravelTrip) -> some View {
        let days = (try? TripRecallDay.days(for: trip)) ?? []
        let selected = days.first { $0.id == selectedDayKey || $0.displayDate == selectedDayKey }
            ?? store.recallTripViews.day(of: trip.id, in: days) ?? days.first
        arrangement {
            ProgressView("여행을 여는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } days: {
            if let selected {
                RecallDayNavigator(days: days, journalDays: [], selected: selected, select: { selectDay($0) })
            }
        } story: {
            Color.clear
        }
    }

    /// The trip screen's one arrangement, opening or open, side by side: the map, then the day column
    /// between it and the trip's days, so another day is one click away.
    private func arrangement<Map: View, Days: View, Story: View>(@ViewBuilder map: () -> Map,
        @ViewBuilder days: () -> Days, @ViewBuilder story: () -> Story) -> some View {
        ArchiveResizableSplit(axis: .horizontal, fraction: $verticalFraction, minimumFirst: 220, minimumSecond: 260, label: String(localized: "지도와 일정 너비")) {
            map()
        } second: {
            HStack(spacing: 0) { days(); Divider(); story() }
        }
    }

    private var openTrip: TravelTrip? { store.trips.first { $0.trip.id == store.selectedTripID }?.trip }
    private var openWorkspace: TripWorkspace? {
        guard let workspace = store.tripWorkspace, workspace.revision.trip.id == store.selectedTripID else { return nil }
        return workspace
    }
    private var openingFailure: String? {
        if case .failed(let reason) = store.recallOpening { return reason }
        return nil
    }
    /// The toolbar's help while the trip has no workspace: still opening, or it could not be opened.
    private var unopenedHelp: String { openingFailure == nil ? String(localized: "여행을 여는 중입니다") : String(localized: "여행을 열지 못했습니다") }
    /// Whether the size of fetching the trip's missing map areas is on screen; dismissing it forgets the offer.
    private var showsPublicServerAsk: Binding<Bool> {
        Binding(get: { store.publicServerAsk != nil }, set: { if !$0 { store.publicServerAsk = nil } })
    }
    private var showsMapDataOffer: Binding<Bool> {
        Binding(get: { store.mapDataEstimate != nil }, set: { if !$0 { store.mapDataEstimate = nil } })
    }

    /// "2030년 1월 5일 ~ 1월 9일 · 5일 · 사진 300장 · 이동 400 km 이상". The distance shows only
    /// while the route is worked out for the trip as it is now.
    private var subtitle: String {
        guard let trip = openTrip else { return "" }
        let zones = store.periodZones(for: trip) ?? (trip.timeZoneID, trip.timeZoneID)
        var parts: [String] = []
        parts.append(RecallText.period(trip.start, startZone: zones.start, trip.end, endZone: zones.end))
        // The trip's photos, as the list of trips counts them; the last counts stay while new ones are made.
        if let workspace = openWorkspace, let statistics = store.latestTripStatistics(for: workspace) {
            parts.append(AppLanguage.days(statistics.dayCount))
            parts.append(AppLanguage.photos(TripStatistics.grouped(trip.photoIDs.count), prefixed: true))
            if workspace.analysis != nil, !workspace.isAnalysisStale, let distance = TripStatistics.distanceText(statistics.meters) {
                parts.append(String(localized: "이동 \(String(describing: distance))"))
            }
        } else if let days = TripStatistics.dayCount(start: trip.start, startZoneID: zones.start, end: trip.end, endZoneID: zones.end) {
            parts.append(AppLanguage.days(days))
            parts.append(AppLanguage.photos(TripStatistics.grouped(trip.photoIDs.count), prefixed: true))
        }
        return parts.joined(separator: " · ")
    }

    /// The trip's actions, then the photo information panel's button at the trailing end, the way the
    /// sidebar button stands on the left. They stand from the moment a trip opens, off until it is
    /// open, so nothing moves under the pointer. On macOS 26 each control is a glass item of its own with
    /// a little room between them; before that they stand in one group.
    @ToolbarContentBuilder private var tripToolbar: some ToolbarContent {
        if #available(macOS 26, *) {
            routeToolbar
            ToolbarItem { mapAction }
            ToolbarSpacer(.fixed)
            ToolbarItem { bookAction }
            ToolbarSpacer(.fixed)
            ToolbarItem { editAction }
            ToolbarSpacer(.fixed)
            ToolbarItem { PhotoInspectorToggle(store: store) }
        } else {
            ToolbarItemGroup {
                routeAction
                idleReadingAction
                mapAction
                bookAction
                editAction
                PhotoInspectorToggle(store: store)
            }
        }
    }

    /// 경로 다시 찾기 and 쉴 때 사진 읽기, each its own glass item with room between them and after them.
    @available(macOS 26, *)
    @ToolbarContentBuilder private var routeToolbar: some ToolbarContent {
        ToolbarItem { routeAction }
        ToolbarSpacer(.fixed)
        ToolbarItem { idleReadingAction }
        ToolbarSpacer(.fixed)
    }

    /// 경로 다시 찾기, the map choice, 책 만들기 and 여행 편집: with the panel button, five controls. 지도
    /// 받기 and the trip's other edits are in the 여행 menu.
    @ViewBuilder private var routeAction: some View {
        if openTrip != nil {
            routeButton(openWorkspace).labelStyle(.titleAndIcon).disabled(openWorkspace == nil)
        }
    }
    /// 쉴 때 사진 읽기, beside 경로 다시 찾기: whether the local model reads the trip's photos on its own
    /// while nothing else runs. Off until the owner turns it on; 경로 다시 찾기 reads its moving photos either way.
    @ViewBuilder private var idleReadingAction: some View {
        if openTrip != nil {
            Toggle(isOn: Binding(get: { readsWhenIdle && readsScenes }, set: { store.setReadsWhenIdle($0); readsWhenIdle = $0; if $0 { readsScenes = true } })) {
                Label("쉴 때 사진 읽기", systemImage: "eye")
            }
            .toggleStyle(.button)
            .labelStyle(.titleAndIcon)
            .help(readsWhenIdle && readsScenes ? String(localized: "앱이 쉬는 동안 이 Mac의 로컬 모델이 사진을 읽고 있습니다 · 누르면 멈춥니다")
                : String(localized: "누르면 앱이 쉬는 동안 이 Mac의 로컬 모델이 남은 사진을 읽습니다 · 사진은 이 Mac을 떠나지 않습니다"))
        }
    }
    @ViewBuilder private var mapAction: some View {
        if openTrip != nil { mapModeControl.disabled(openWorkspace == nil) }
    }
    @ViewBuilder private var bookAction: some View {
        if openTrip != nil {
            Button("책 만들기", systemImage: "book") { showsBook = true }
                .help(openWorkspace == nil ? unopenedHelp : String(localized: "책 만들기 (⇧⌘E)"))
                .labelStyle(.titleAndIcon)
                .disabled(openWorkspace == nil)
        }
    }
    @ViewBuilder private var editAction: some View {
        if openTrip != nil {
            let workspace = openWorkspace
            // A click opens the trip's editor; the arrow also offers 사진 위치 옮기기 on the day map.
            Menu {
                Button("여행 정보…") { if let workspace { store.editTrip(workspace.revision) } }
                // A switch with a check while the pins wobble: the same item ends it.
                Toggle("사진 위치 옮기기", isOn: Binding(get: { store.isPlacingAllPhotos }, set: { _ in store.toggleMapPlacingAll() }))
                    .disabled(!store.canPlacePhotosOnMap && !store.isPlacingAllPhotos)
            } label: {
                Label("여행 편집", systemImage: store.isPlacingAllPhotos ? "pencil.circle.fill" : "pencil")
            } primaryAction: {
                if let workspace { store.editTrip(workspace.revision) }
            }
            .help(workspace == nil ? unopenedHelp : store.isPlacingAllPhotos ? String(localized: "지도의 사진 핀을 끌어 옮기는 중 · 화살표: 사진 위치 옮기기 끝내기")
                : String(localized: "이름·기간과 사진을 고칩니다 · 화살표: 지도에서 사진 위치 옮기기"))
            .labelStyle(.titleAndIcon)
            .disabled(workspace == nil)
        }
    }

    private var mapDataTitle: String {
        guard let estimate = store.mapDataEstimate else { return "" }
        return String(localized: "지도 \(String(describing: estimate.networkAreas))곳을 공개 서버에서 받을까요?")
    }
    /// "거리 12곳 · 철도·주요 도로 5곳 · 페리 2곳 · 약 48 MB · 약 4분"
    private var mapDataMessage: String {
        guard let estimate = store.mapDataEstimate else { return "" }
        var kinds: [String] = []
        if estimate.streets > 0 { kinds.append(String(localized: "거리 \(String(describing: estimate.streets))곳")) }
        if estimate.main > 0 { kinds.append(String(localized: "철도·주요 도로 \(String(describing: estimate.main))곳")) }
        if estimate.ferries > 0 { kinds.append(String(localized: "페리 \(String(describing: estimate.ferries))곳")) }
        let megabytes = max(1, Int((Double(estimate.bytes) / 1_000_000).rounded()))
        let minutes = max(1, Int((estimate.seconds / 60).rounded(.up)))
        return kinds.joined(separator: " · ") + " · " + String(localized: "약 \(String(describing: megabytes)) MB · 약 \(String(describing: minutes))분\n걷기 경로를 정확히 맞추는 거리 지도부터 받습니다. 받은 지도는 보관함에 남아 다시 받지 않습니다. 경로 주변 지역의 범위만 OpenStreetMap 서버에 보냅니다.")
    }

    /// While the roads are still being matched this is 멈추기, as the 여행 menu's item is; pressing 경로
    /// 다시 찾기 afterwards keeps the roads already matched. Off only while other work holds the library.
    @ViewBuilder private func routeButton(_ workspace: TripWorkspace?) -> some View {
        let needsAnalysis = workspace.map { $0.analysis == nil || $0.isAnalysisStale } ?? false
        if store.isRefiningRoute {
            Button("멈추기", systemImage: "stop.circle", action: store.cancelRouteRefinement)
                .help("경로 찾기를 멈춥니다 · 이미 찾은 경로는 남습니다 (⌘.)")
        } else {
            let button = Button("경로 다시 찾기", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                action: store.analyzeSelectedTrip)
                .disabled(store.isBusy)
                .help(workspace == nil ? unopenedHelp : store.isBusy ? String(localized: "다른 작업이 끝나면 누를 수 있습니다 · 상태 줄에서 멈출 수 있습니다")
                    : needsAnalysis ? String(localized: "사진과 위치 기록으로 도로를 따라 경로를 다시 그립니다 (⇧⌘R)")
                    : String(localized: "남은 이동만 이어서 찾습니다 · 이미 찾은 경로와 저장한 지도는 그대로 씁니다 (⇧⌘R)"))
            if needsAnalysis { button.buttonStyle(.borderedProminent) } else { button }
        }
    }

    @ViewBuilder private func workspaceContent(_ workspace: TripWorkspace) -> some View {
        if let days = try? store.recallDays(for: workspace),
           let day = activeDay(in: workspace, days: days) {
            let roadScope = RecallRoadPreviewStore.Scope(store: store, workspace: workspace)
            arrangement {
                maps(workspace, day: day, days: days)
            } days: {
                dayNavigator(workspace, day: day, days: days)
            } story: {
                RecallVerticalTimelineView(workspace: workspace, days: days, selectedDayID: day.id, scrollTarget: scrollDayTarget,
                    scrollRequest: scrollDayRequest, store: store, showAirportComparison: { _, _ in }, inspectMovement: { _, _ in }) { visibleDay in
                        if selectedDayKey != visibleDay.id { selectDay(visibleDay, scroll: false) }
                    }
                    // Each trip's list opens on its own day.
                    .id(workspace.revision.trip.id)
            }
            .onChange(of: store.itineraryPhotoFocus?.token) { showPhotoInItinerary(workspace, days: days, current: day) }
            // The day shown, by how the itinerary asks its questions: a block's one waits for its own day.
            .onChange(of: "\(workspace.revision.trip.id):\(day.id)", initial: true) { store.inPlaceEdits.dayChanged(to: day.interval) }
            // A route drawn by hand is drawn on its day's map: that day, and its map, come into view.
            .onChange(of: store.routeDrawing.startToken) {
                guard let key = store.routeDrawing.session?.dayKey else { return }
                if mapMode == "overview" { mapModeSelection.wrappedValue = "both" }
                if key != day.id, let target = days.first(where: { $0.id == key }) { selectDay(target) }
            }
            // 옮기기 상태 is on the day map: that day, and its map, come into view.
            .onChange(of: store.mapPlacing.startToken) {
                guard store.mapPlacing.isActive else { return }
                if mapMode == "overview" { mapModeSelection.wrappedValue = "both" }
                if let key = store.mapPlacing.dayKey, key != day.id, let target = days.first(where: { $0.id == key }) { selectDay(target, keeping: store.mapPlacing.picked.first) }
            }
            .task(id: store.tripStatisticsKey(workspace)) { store.prepareTripStatistics(workspace) }
            // Any day's ruled-out modes kept on a span other than its own now move onto it, whichever day is in view.
            .task(id: !workspace.isHistorical && !store.isOpeningTrip && store.recallChronologyIsCurrent(for: workspace)
                  && workspace.dayUnusedModesDrift(from: days)) {
                if !workspace.isHistorical, !store.isOpeningTrip, store.recallChronologyIsCurrent(for: workspace),
                   workspace.dayUnusedModesDrift(from: days) { store.alignDayUnusedModes() }
            }
            .task(id: RememberedRoadRequest(scope: roadScope, change: store.rememberedRoadMaps.change)) {
                await store.rememberedRoadMaps.restore(roadScope, workspace: workspace, store: store)
            }
        } else {
            ContentUnavailableView {
                Label("일차를 표시할 수 없습니다", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text("기간은 3,660일 이내여야 합니다")
            } actions: {
                Button("이름·기간 편집…") { store.editTrip(workspace.revision) }
            }
        }
    }

    private var mapMode: String { ArchiveStore.recallMapMode(raw: mapModeRaw, showsOverview: showsOverview) }

    /// The map choice: the whole trip, the day, or both, one above the other.
    @ViewBuilder private func maps(_ workspace: TripWorkspace, day: TripRecallDay, days: [TripRecallDay]) -> some View {
        switch mapMode {
        case "overview": mapPanel(workspace, day: day, days: days, overview: true, hostsControls: true)
        case "day": mapPanel(workspace, day: day, days: days, overview: false, hostsControls: true)
        default:
            ArchiveResizableSplit(axis: .vertical, fraction: $mapsFraction, minimumFirst: 130,
                minimumSecond: 130, label: String(localized: "전체 지도와 하루 지도 높이")) {
                mapPanel(workspace, day: day, days: days, overview: true, hostsControls: true)
            } second: {
                mapPanel(workspace, day: day, days: days, overview: false, hostsControls: false)
            }
        }
    }
    private var mapModeSelection: Binding<String> {
        // The same change as 보기 > 지도: each map keeps the area it shows.
        Binding(get: { mapMode }, set: { store.setRecallMapMode($0) })
    }
    @ViewBuilder private var mapModeChoices: some View {
        ForEach(ArchiveStore.recallMapModes, id: \.tag) { Text($0.title).tag($0.tag) }
    }
    /// The map choice, in the toolbar beside 경로 다시 찾기, as 보기 > 지도 offers it too.
    private var mapModeControl: some View {
        Picker("지도", selection: mapModeSelection) { mapModeChoices }
            .pickerStyle(.segmented).labelsHidden()
            .help("전체 지도, 하루 지도 또는 둘을 함께 봅니다")
    }
    private func dayNavigator(_ workspace: TripWorkspace, day: TripRecallDay, days: [TripRecallDay]) -> some View {
        RecallDayNavigator(days: days,
            journalDays: store.journalState?.writtenDays(tripID: workspace.revision.trip.id) ?? [],
            selected: day, select: { target in
                // A new day fits when the day map receives its new scope. Only
                // reselecting the visible day needs an explicit fit request.
                selectDay(target, refit: target.id == day.id)
            }, photoCounts: photoCounts(workspace, days: days))
    }
    /// Photos by day from the trip's counts once they are ready, without another pass over the photos.
    private func photoCounts(_ workspace: TripWorkspace, days: [TripRecallDay]) -> [String: Int] {
        guard let statistics = store.tripStatistics(for: workspace) else { return store.recallDayPhotoCounts(workspace, days: days) }
        return Dictionary(statistics.days.map { ($0.id, $0.photoCount) }, uniquingKeysWith: { first, _ in first })
    }
    private func mapPanel(_ workspace: TripWorkspace, day: TripRecallDay, days: [TripRecallDay], overview: Bool, hostsControls: Bool) -> some View {
        RecallTripMapView(workspace: workspace, day: day, days: days, store: store, roadPreviews: roadPreviews, selectDay: { selectDay($0) },
            openCoverage: {},
            overview: overview, showsTitle: false,
            showsDirections: hostsControls,
            presentation: overview ? store.recallOverviewPresentation : store.recallDayPresentation)
            .padding(8)
    }

    /// The day chosen now, else the day the trip was left on, else (a new trip, or a day it no longer has) its first day.
    private func activeDay(in workspace: TripWorkspace, days: [TripRecallDay]) -> TripRecallDay? {
        if let key = selectedDayKey, let day = days.first(where: { $0.id == key || $0.displayDate == key }) { return day }
        return store.recallTripViews.day(of: workspace.revision.trip.id, in: days) ?? days.first
    }

    /// The map asked to show a photo in the itinerary: its day becomes the selected day with the photo
    /// still selected. The itinerary scrolls to the photo's group itself.
    private func showPhotoInItinerary(_ workspace: TripWorkspace, days: [TripRecallDay], current: TripRecallDay) {
        guard let id = store.itineraryPhotoFocus?.photoID,
              let target = store.recallDay(ofPhoto: id, in: workspace, days: days) else { return }
        if target.id != current.id {
            // The photo stays chosen across the day change, so a question about its edit stays too.
            selectDay(target, scroll: false, keeping: id)
            store.selectItineraryPhoto(id, selectDay: nil)
        }
    }

    private func selectDay(_ selected: TripRecallDay, refit: Bool = false, scroll: Bool = true, keeping photo: UUID? = nil) {
        let changed = selectedDayKey != selected.id
        // Timed from here to the day map drawn (`RecallDaySwitchTrace`, log category DaySwitch).
        if changed {
            RecallDaySwitchTrace.shared.begin(dayNumber: selected.number,
                photos: store.tripWorkspace?.photos.count { $0.time.map(selected.contains) == true } ?? 0)
        }
        selectedDayKey = selected.id
        // A new block's photos are chosen on one day: another day chosen lets them go.
        if changed { store.itinerary.newRun.cancel(unlessOn: selected.id) }
        if scroll && (changed || refit) { scrollDayTarget = selected.id; scrollDayRequest = UUID() }
        if let tripID = store.selectedTripID { store.recallTripViews.select(selected, tripID: tripID) }
        if refit { store.recallDayPresentation.requestFit() }
        // The photo information panel stays as the owner left it, like the sidebar.
        store.selectedObservationID = nil; store.selectedTripCandidateID = nil; store.recallTimelineRevealRequest = nil
        if photo == nil || store.selectedPhotoID != photo { store.selectedPhotoID = nil }
        store.itinerary.selectedHop = nil; store.itinerary.namingOther = nil; store.itinerary.editingHopEnd = nil
    }
}

private struct RememberedRoadRequest: Equatable { let scope: RecallRoadPreviewStore.Scope?; let change: Int }
