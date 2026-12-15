import SwiftUI
import JourneyCore

struct SidebarView: View {
    @Bindable var store: ArchiveStore
    private static let tripTag = "trip:"
    // Each group remembers whether it is open; every group folds with the same leading chevron.
    // 모든 사진 is one row and stands above them, unfolded.
    @AppStorage("sidebar.trips.expanded") private var showsTrips = true
    @AppStorage("sidebar.sources.expanded") private var showsSources = true
    /// Trips share the "trips" screen. The sidebar shows which one is open and switches between them.
    private var selection: Binding<String?> {
        Binding(get: {
            if store.navigation == "trips", let id = store.selectedTripID ?? store.trips.first?.trip.id, !store.trips.isEmpty {
                return Self.tripTag + id.uuidString
            }
            return store.navigation
        }, set: { next in
            guard let next else { return }
            if next.hasPrefix(Self.tripTag), let id = UUID(uuidString: String(next.dropFirst(Self.tripTag.count))) {
                if store.selectedTripID != id { store.selectedTripID = id; store.selectedTripAnalysisID = nil }
                store.navigation = "trips"
            } else {
                store.navigation = next
            }
        })
    }
    var body: some View {
        // The record tools and the day-record list are gone from the sidebar: each trip day already shows
        // and edits its own record. Their screens stay reachable from the trip where they still apply.
        List(selection: selection) {
            // The count 모든 사진's own header gives with no search or dates chosen, RAW+JPEG once.
            let photoCount = store.libraryPhotoCount
            Label("모든 사진", systemImage: "photo.on.rectangle")
                .badge(photoCount > 0 ? Text(TripStatistics.grouped(photoCount)) : nil).tag("all")
            Section {
                if showsTrips { trips }
            } header: { SidebarGroupHeader(title: String(localized: "sidebar.trips", defaultValue: "여행"), isExpanded: $showsTrips) }
            .collapsible(false)
            Section {
                if showsSources { sources }
            } header: { SidebarGroupHeader(title: String(localized: "사진 폴더"), isExpanded: $showsSources) }
            .collapsible(false)
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder private var trips: some View {
        if store.trips.isEmpty {
            Label(String(localized: "sidebar.trips", defaultValue: "여행"), systemImage: "map").tag("trips")
        } else {
            // Every trip in the library is one click away; newest first.
            ForEach(store.trips.sorted { $0.trip.start > $1.trip.start }) { revision in
                Label {
                    HStack(spacing: 4) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(revision.trip.title).lineLimit(1)
                            Text(tripLine(revision.trip)).font(ArchiveFont.caption).monospacedDigit()
                                .foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
                        }
                        // The trip 경로 다시 찾기 is still working on, whichever screen is shown.
                        if refining(revision) {
                            Spacer(minLength: 0)
                            ProgressView().controlSize(.mini).help("경로 찾는 중")
                                .accessibilityLabel("경로 찾는 중")
                        }
                    }
                } icon: { Image(systemName: "map") }
                    .tag(Self.tripTag + revision.trip.id.uuidString)
                    .contextMenu {
                        // The 여행 menu's items that need nothing chosen inside the trip; each opens the trip first.
                        if refining(revision) {
                            Button("경로 찾기 멈추기", action: store.cancelRouteRefinement)
                        } else {
                            Button("경로 다시 찾기") { store.analyzeTrip(revision.trip.id) }
                                .disabled(store.isBusy || store.isRefiningRoute)
                        }
                        Button("이름·기간 편집…") { store.editTrip(revision) }
                        Divider()
                        Button("여행 삭제…", role: .destructive) { store.requestRemoval(.trip(revision.trip.id)) }
                    }
            }
        }
        Button("새 여행…", systemImage: "plus") { store.navigation = "trips"; store.editTrip() }
            .buttonStyle(.plain).foregroundStyle(ArchiveTheme.supportingText)
    }

    private func refining(_ revision: TripRevision) -> Bool {
        store.isRefiningRoute && store.refiningTripID == revision.trip.id
    }

    /// "3.2–3.11 · 10일 · 1,200장", with the dates read as the trip editor and the window read them.
    private func tripLine(_ trip: TravelTrip) -> String {
        let zones = store.periodZones(for: trip) ?? (trip.timeZoneID, trip.timeZoneID)
        var parts = [RecallText.shortPeriod(trip.start, startZone: zones.start, trip.end, endZone: zones.end)]
        if let days = TripStatistics.dayCount(start: trip.start, startZoneID: zones.start, end: trip.end, endZoneID: zones.end) { parts.append(AppLanguage.days(days)) }
        parts.append(AppLanguage.photos(TripStatistics.grouped(trip.photoIDs.count)))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var sources: some View {
        ForEach(store.snapshot?.sources ?? []) { source in
            HStack {
                Label(source.record.name, systemImage: source.isAvailable ? "externaldrive" : "exclamationmark.triangle")
                Spacer(minLength: 4)
                if store.photoWatching.status(source.id).phase != .off {
                    Image(systemName: store.photoWatching.status(source.id).phase == .needsFolder ? "exclamationmark.triangle" : "folder.badge.plus")
                        .foregroundStyle(ArchiveTheme.supportingText).accessibilityHidden(true)
                }
            }
                .tag("source:" + source.id.uuidString)
                .help(source.isAvailable ? source.resolvedPath : String(localized: "폴더 연결 끊김: \(String(describing: source.resolvedPath))"))
                .accessibilityLabel("\(source.record.name), \(source.isAvailable ? String(localized: "연결됨") : String(localized: "연결 끊김")), \(store.photoWatching.status(source.id).label)")
                .contextMenu {
                    // Checking every folder's connection is 파일 > 폴더 상태 새로고침 (⌘R).
                    Button("새 사진 가져오기", action: { store.rescan(source) }).disabled(!source.isAvailable)
                    Button("폴더 다시 연결…", action: { store.relink(source) })
                    Divider()
                    let watch = store.photoWatching.status(source.id)
                    if watch.phase == .off {
                        Button("자동 추가 켜기…") { store.photoWatching.enable(source) }.disabled(!source.isAvailable)
                    } else {
                        if watch.phase == .needsFolder { Button("다시 허용…") { store.photoWatching.enable(source) } }
                        Button("자동 추가 끄기") { store.photoWatching.disable(source.id) }
                    }
                    if watch.hasReport { Button("마지막 확인 결과 보기") { store.photoWatching.showReport(source.id) } }
                    Divider()
                    Button("보관함에서 폴더 빼기…", role: .destructive) { store.requestRemoval(.folder(source.id)) }
                }
        }
        Button("사진 폴더 추가…", systemImage: "plus", action: store.referencePhotos)
            .buttonStyle(.plain).foregroundStyle(ArchiveTheme.supportingText)
    }
}

/// One fold control for every sidebar group: a chevron before the title that is always shown (the
/// system's own section toggle appears only on hover, at the trailing edge) and turns when it opens.
private struct SidebarGroupHeader: View {
    let title: String
    @Binding var isExpanded: Bool
    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isExpanded ? String(localized: "\(String(describing: title)) 접기") : String(localized: "\(String(describing: title)) 펼치기"))
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? String(localized: "펼침") : String(localized: "접힘"))
        .accessibilityHint("눌러서 접거나 펼칩니다")
    }
}
