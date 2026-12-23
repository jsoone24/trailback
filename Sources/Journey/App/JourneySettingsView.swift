import SwiftUI
import JourneyCore

/// Journey 설정: what the map background sends, which local model reads photos, and the data
/// kept on this Mac to do it.
///
/// The map areas kept for the trips (OpenStreetMap areas, taken from the 오프라인 지도 store, the hosted road pack or the public server) live in the open library and come back with the next 경로 다시 찾기,
/// so only the automatically fetched ones can be removed here, all at once; the pieces of the hosted pack kept on this Mac go with them. The 임시 파일 are plain speed-ups.
struct JourneySettingsView: View {
    let store: ArchiveStore
    @State private var areas: [RetainedNetworkSummary] = []
    @State private var loading = false
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var confirmsDeleteAll = false
    @State private var message = ""
    /// The last failure, in Korean with its technical text behind a disclosure.
    @State private var failure: OwnerErrorText?
    @State private var roadAccessBytes: Int64 = 0

    private var session: LibrarySession? { store.session }
    /// The automatic pipeline and these deletions both write to the library; one at a time.
    private var libraryIsWorking: Bool { store.isBusy || store.isRefiningRoute }
    private var automatic: [RetainedNetworkSummary] { areas.filter(\.isAutomatic) }
    private var totals: OfflineMapTotals { OfflineMapTotals(areas) }

    @AppStorage(LocalAIFeature.sceneReading.defaultsKey) private var readsScenes = LocalAIFeature.sceneReading.isOnByDefault
    /// Scene requests whose answer was lost or unreadable; they are not sent again on their own.
    @State private var unansweredScenes = 0
    @AppStorage(LocalPhotoPlaceJudge.chosenModelKey) private var chosenModel = ""
    /// Image-reading models in this Mac's Ollama; nil when Ollama did not answer.
    @State private var visionModels: [String]?
    /// The offline map chosen here; empty for the first one that opens.
    @AppStorage(OfflineRoadStore.locationKey) private var offlineStorePath = ""
    /// One switch for everything fetched for an area the offline map lacks: off, neither the hosted road
    /// pack nor the public server is asked.
    @AppStorage(OfflineRoadStore.publicServerKey) private var fetchesFromInternet = true
    @State private var offlineSummary = String(localized: "확인 중…")
    @State private var offlineStores: [OfflineStoreChoice] = []
    @AppStorage(OfflinePlaceStore.locationKey) private var placeStorePath = ""
    @State private var placeSummary = String(localized: "확인 중…")
    /// Settings shows the day map's choice and sets both maps' (`RecallMapPresentation.photoDisplay`).
    private var photoDisplay: Binding<RecallMapPhotoDisplay> {
        Binding(get: { store.recallDayPresentation.photoDisplay }, set: { display in
            store.recallDayPresentation.photoDisplay = display
            store.recallOverviewPresentation.photoDisplay = display
        })
    }
    var body: some View {
        Form {
            Section {
                // The same choice as 지도 표시 ▸ 사진 표시, for the day map and the whole-trip map at once.
                Picker("사진 표시", selection: photoDisplay) {
                    ForEach(RecallMapPhotoDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help("지도에 일정의 사진 묶음을 어떻게 보일지 고릅니다. 지도 위 지도 표시 메뉴의 사진 표시와 같은 설정입니다.")
            } header: { Text("지도") } footer: {
                Text("경로는 이 Mac에 있는 OpenStreetMap 지도 자료로 계산하며, 이동 좌표를 Apple에 보내지 않습니다. 지도 배경은 Apple 지도에서 받으므로 보고 있는 지역이 Apple에 전해질 수 있습니다.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("사진 장면 읽기", isOn: $readsScenes)
                    .onChange(of: readsScenes) { if readsScenes { store.resumeBackgroundSceneReading() } else { store.stopBackgroundSceneReading() } }
                // While it is off nothing asks this Mac's Ollama anything, not even which models it has.
                if readsScenes {
                    Picker("사진 읽기 모델", selection: $chosenModel) {
                        Text("\(LocalPhotoPlaceJudge.defaultModel) (기본)").tag("")
                        ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: chosenModel) { store.startBackgroundSceneReading() }
                    if let modelNotice {
                        Label(modelNotice, systemImage: "exclamationmark.triangle")
                            .font(ArchiveFont.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    if unansweredScenes > 0 {
                        LabeledContent("결과 미확인 \(unansweredScenes)장") {
                            Button("다시 읽기") { Task { await rereadUnansweredScenes() } }.disabled(libraryIsWorking)
                                .help("응답을 받지 못했거나 읽을 수 없던 사진만 다시 보냅니다. 자동으로는 다시 보내지 않습니다.")
                        }
                    }
                }
            } header: { Text("이 Mac의 AI (고급)") } footer: {
                Text("이 Mac의 Ollama 이미지 모델이 사진마다 기차 안·공항·거리 같은 장면을 한 번 읽어 보관함에 남기고, 명소로 짐작한 곳이 사진에 보이는지, 위치가 튄 사진이 같은 곳에서 찍은 것인지도 확인합니다(사진 특징은 Apple Vision으로 이 Mac에서 계산하고, 끄면 머문 곳은 위치로만 나눕니다). 위치 기록이 없는 사진은 사진 속 글자(간판·역 이름)도 이 Mac에서 읽고, 그 글자를 같은 모델에 보내 장소 이름을 고르게 합니다. 물을 때는 앱이 계산한 시각·해 높이·위치와 장소 이름·앞뒤 이동 속도·앞뒤 사진 가운데 그 질문에 맞는 것을 함께 보내고, 모델은 앱이 낸 선택지 가운데서만 고릅니다. 읽어 둔 결과는 꺼도 보관함에 남아 계속 쓰입니다. 사진과 글자는 이 Mac을 떠나지 않으며, 켜려면 Ollama와 \(LocalPhotoPlaceJudge.defaultModel) 같은 모델이 있어야 합니다.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
                    .help("경로 다시 찾기 때 이동 중인 사진을 먼저 읽습니다. 앱이 쉬는 동안에도 읽게 하려면 여행 도구 막대의 '쉴 때 사진 읽기'를 켭니다. 메모리가 부족하면 자동 읽기는 잠시 쉽니다.")
            }

            Section {
                LabeledContent("오프라인 지도", value: offlineSummary)
                if offlineStores.count > 1 {
                    Picker("위치", selection: $offlineStorePath) {
                        Text("자동").tag("")
                        ForEach(offlineStores) { Text($0.label).tag($0.path) }
                    }
                }
                LabeledContent("장소·노선 자료", value: placeSummary)
                Toggle("오프라인 지도에 없으면 인터넷에서 받기", isOn: $fetchesFromInternet)
                if session == nil {
                    Text("보관함을 열면 저장한 지도를 볼 수 있습니다.").foregroundStyle(ArchiveTheme.supportingText)
                } else if loading && areas.isEmpty {
                    ProgressView().controlSize(.small)
                } else if areas.isEmpty {
                    Text("저장한 지도가 없습니다. 여행에서 경로 다시 찾기를 하면 필요한 지역을 받습니다.")
                        .foregroundStyle(ArchiveTheme.supportingText)
                } else {
                    let totals = totals
                    if totals.automatic.count > 0 {
                        LabeledContent("자동으로 받은 지역") {
                            HStack {
                                Text(OfflineMapTotals.line(totals.automatic, unit: "곳")).monospacedDigit()
                                    .foregroundStyle(ArchiveTheme.supportingText)
                                Button("모두 지우기…", role: .destructive) { confirmsDeleteAll = true }
                                    .disabled(libraryIsWorking)
                            }
                        }
                    }
                    if totals.imported.count > 0 {
                        LabeledContent("직접 가져온 파일") {
                            Text(OfflineMapTotals.line(totals.imported, unit: "개")).monospacedDigit()
                                .foregroundStyle(ArchiveTheme.supportingText)
                        }
                        .help("직접 가져온 파일은 여기서 지우지 않습니다.")
                    }
                    DisclosureGroup("파일 보기") {
                        ForEach(areas) { area in row(area) }
                    }
                }
                if !message.isEmpty {
                    Text(message).font(ArchiveFont.caption).fixedSize(horizontal: false, vertical: true)
                }
                if let failure { OwnerErrorView(text: failure).font(ArchiveFont.caption) }
            } header: { Text("오프라인 지도 (OpenStreetMap)") } footer: {
                Text(Self.internetNote)
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
            }

            Section {
                LabeledContent("경로 계산 임시 파일") {
                    HStack {
                        Text(OfflineMapTotals.megabytes(roadAccessBytes)).foregroundStyle(ArchiveTheme.supportingText)
                        Button(String(localized: "settings.clear", defaultValue: "지우기")) {
                            do { try JourneyLocalCaches.clear(JourneyLocalCaches.roadAccessDirectory); message = ""; failure = nil }
                            catch { message = ""; failure = OwnerErrorText(error) }
                            Task { await measureCaches() }
                        }.disabled(roadAccessBytes == 0)
                    }
                }
            } header: { Text("임시 파일") } footer: {
                Text("경로 계산 임시 파일은 큰 지역의 지도를 빨리 다시 열려고 이 Mac에 둔 것입니다. 지우면 필요할 때 다시 만듭니다. 사진 묶음과 하루의 지역 이름은 다시 계산할 때 이 Mac의 장소·노선 자료나 인터넷에서 받은 장소 묶음(OpenStreetMap)에서 붙입니다.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .font(ArchiveFont.body)
        .frame(width: 560)
        .frame(minHeight: 420)
        .task(id: session.map(ObjectIdentifier.init)) {
            await reload(); await measureCaches()
            unansweredScenes = Set(((try? await session?.aiRequestOutcomes(feature: .sceneReading)) ?? []).map(\.photoID)).count
        }
        // The window keeps its lists while closed: a route search meanwhile may have fetched or used areas,
        // so they are read again each time the window comes to the front.
        .onChange(of: controlActiveState) { _, state in
            guard state == .key else { return }
            Task { await reload(); await measureCaches() }
        }
        .task(id: readsScenes) { visionModels = readsScenes ? try? await LocalPhotoPlaceJudge.installedVisionModels() : nil }
        .task(id: offlineStorePath) { await loadOfflineStores() }
        .task(id: placeStorePath) { await loadPlaceStores() }
        .alert("자동으로 받은 지역 지도를 모두 지울까요?", isPresented: $confirmsDeleteAll) {
            Button("모두 지우기", role: .destructive) {
                Task {
                    await deleteAllAutomatic()
                    // The pieces of the hosted road pack and place pack kept on this Mac go too: they are fetched again when needed.
                    await Task.detached(priority: .utility) { HostedRoadPackCache.clear(); HostedPlacePackClient.clearKept() }.value
                }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(OfflineMapTotals.line(totals.automatic, unit: "곳")). 확인·저장한 경로가 쓰는 지역과 직접 가져온 파일은 남깁니다. 다음에 경로를 찾을 때 필요한 지역을 다시 받습니다.")
        }
    }

    /// What the switch above fetches and from where. The hosted road pack is named only when this build
    /// has one to fetch from; without one the public server, asked about each time, is all there is.
    /// The hosted place pack is named the same way, only when there is one.
    private static var internetNote: String {
        guard let host = HostedPlacePackClient.hosted?.base.host else { return roadNote }
        return roadNote + " " + String(localized: "인터넷에서 받기를 켜 두면 장소·노선 자료가 없을 때 장소 이름·명소·공항도 \(host)에 올려 둔 장소 묶음에서 필요한 조각만 묻지 않고 받아 이 Mac의 임시 저장소에 128MB까지 둡니다. 이때도 사진·시각·이름은 보내지 않지만, 받는 조각으로 여행한 곳 주변과 이 Mac의 IP 주소가 서버에 알려질 수 있습니다. 기차·버스 노선 이름은 장소·노선 자료가 있어야 찾습니다.")
    }
    private static var roadNote: String {
        guard let host = HostedRoadPackClient.hosted?.base.host else {
            return String(localized: "경로를 찾을 때 필요한 지역의 도로·철도·페리 지도를 먼저 오프라인 지도에서 꺼내 이 보관함에 둡니다. 오프라인 지도에 없는 지역은 인터넷에서 받기를 켠 경우에만, 물어본 뒤 OpenStreetMap 공개 서버에서 받습니다. 사진은 보내지 않지만 받는 범위로 여행한 곳 주변이 서버에 알려질 수 있습니다. 받아 둔 지역은 오프라인 지도 없이도 보이고, 지워도 다음에 다시 받습니다.")
        }
        return String(localized: "경로를 찾을 때 필요한 지역의 도로·철도·페리 지도를 먼저 오프라인 지도에서 꺼내 이 보관함에 둡니다. 오프라인 지도에 없는 지역은 인터넷에서 받기를 켠 경우에만 받습니다. 미리 만들어 \(host)에 올려 둔 도로 묶음에서 필요한 조각을 묻지 않고 받고, 묶음으로 채우지 못한 지역은 여행 메뉴의 지도 받기…에서 물어본 뒤에만 OpenStreetMap 공개 서버에서 받습니다. 사진·시각·이름은 보내지 않지만, 받는 조각으로 여행한 곳 주변과 이 Mac의 IP 주소가 서버에 알려질 수 있습니다. 끄면 인터넷에서 아무것도 받지 않고, 지도가 없는 구간은 사진 순서대로 곧게 이어 그립니다. 받은 조각은 이 Mac의 임시 저장소에 512MB까지 두고, 받아 둔 지역은 오프라인 지도 없이도 보이며 지워도 다음에 다시 받습니다.")
    }

    /// Other installed models, plus a past pick that is no longer installed so the picker can show it.
    private var modelChoices: [String] {
        var names = (visionModels ?? []).filter { $0 != LocalPhotoPlaceJudge.defaultModel }
        if !chosenModel.isEmpty, !names.contains(chosenModel) { names.append(chosenModel) }
        return names
    }
    /// What happens when the chosen model cannot be used: nothing is read, and another model is never
    /// picked on the owner's behalf.
    private var modelNotice: String? { LocalAISettingsText.modelNotice(installed: visionModels, chosen: chosenModel) }

    /// One kept file, read-only: the areas are cleared together above.
    private func row(_ area: RetainedNetworkSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(area.title).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                Text(area.importedAt, format: .dateTime.year().month().day())
                Text("· \(OfflineMapTotals.megabytes(area.bytes)) · \(area.isAutomatic ? String(localized: "자동으로 받음") : String(localized: "직접 가져옴"))")
            }.font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reload() async {
        guard let session else { areas = []; return }
        loading = true
        defer { loading = false }
        do {
            let listed = try await session.retainedNetworkSummaries()
            guard store.session === session else { return }
            areas = listed
        } catch { message = ""; failure = OwnerErrorText(error) }
    }

    private func delete(_ targets: [RetainedNetworkSummary]) async {
        guard let session, !targets.isEmpty else { return }
        var removed = 0, kept: [OwnerErrorText] = []
        for area in targets {
            do { try await session.deleteAutomaticNetwork(datasetID: area.id); removed += 1 }
            catch { kept.append(OwnerErrorText(error)) }
        }
        message = removed > 0 ? String(localized: "\(String(describing: removed))곳의 지도를 지웠습니다.") : ""
        if kept.count > 1 { message += (message.isEmpty ? "" : " ") + String(localized: "\(String(describing: kept.count))개는 남겼습니다.") }
        failure = kept.first
        await reload()
    }

    /// Every automatic area that nothing reviewed or saved uses, in one pass over the library.
    private func deleteAllAutomatic() async {
        guard let session else { return }
        do {
            let done = try await session.deleteAutomaticNetworks()
            message = done.deleted > 0 ? String(localized: "\(String(describing: done.deleted))곳의 지도를 지웠습니다.") : ""
            if done.kept > 0 { message += (message.isEmpty ? "" : " ") + String(localized: "\(String(describing: done.kept))개는 남겼습니다.") }
            failure = nil
        } catch { message = ""; failure = OwnerErrorText(error) }
        await reload()
    }

    private func rereadUnansweredScenes() async {
        guard let session else { return }
        do { _ = try await session.forgetAIRequestOutcomes(feature: .sceneReading); unansweredScenes = 0; failure = nil; store.startBackgroundSceneReading() }
        catch { failure = OwnerErrorText(error) }
    }

    /// Which offline map is in use, read off the main thread: opening one reads its drive (the core's `OfflineMapSettings`).
    private func loadOfflineStores() async {
        let chosen = offlineStorePath
        let (summary, choices) = await Task.detached(priority: .utility) { () -> (String, [OfflineStoreChoice]) in
            let found = OfflineMapSettings.roadSummary(chosen: chosen)
            return (found.summary, found.choices.map { OfflineStoreChoice(path: $0.path, label: $0.label) })
        }.value
        offlineSummary = summary
        offlineStores = choices
    }

    /// Which place store is in use, read off the main thread like the offline map.
    private func loadPlaceStores() async {
        let chosen = placeStorePath
        placeSummary = await Task.detached(priority: .utility) { OfflineMapSettings.placeSummary(chosen: chosen) }.value
    }

    private func measureCaches() async {
        let directory = JourneyLocalCaches.roadAccessDirectory
        roadAccessBytes = await Task.detached(priority: .utility) { JourneyLocalCaches.size(of: directory) }.value
    }
}

/// A known offline map, named by where it is: "외장 디스크 › osm", or "이 Mac".
private struct OfflineStoreChoice: Identifiable, Sendable {
    let path: String, label: String
    var id: String { path }
}
