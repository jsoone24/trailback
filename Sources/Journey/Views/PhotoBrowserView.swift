import SwiftUI
import JourneyCore

struct PhotoBrowserView: View {
    let store: ArchiveStore
    @FocusState private var gridHasFocus: Bool
    @State private var columnCount = 1
    private let columns = [GridItem(.adaptive(minimum: 156, maximum: 260), spacing: 12, alignment: .top)]

    var body: some View {
        let visibleDays = store.visibleDays
        VStack(alignment: .leading, spacing: 0) {
            header.layoutPriority(1)
            Divider()
            if store.photos.isEmpty {
                ContentUnavailableView {
                    Label("사진으로 여행을 시작하세요", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("사진이 있는 폴더를 추가하세요. 원본은 그대로 두고, 사진 정보와 작은 미리보기만 보관합니다.")
                } actions: { Button("사진 폴더 추가…", action: store.referencePhotos) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.visiblePhotos.isEmpty {
                if !store.search.isEmpty {
                    ContentUnavailableView.search(text: store.search).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("선택한 기간에 사진이 없습니다", systemImage: "calendar",
                        description: Text("다른 날짜를 고르거나 ‘전체’로 돌아가세요.")).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 28) {
                            ForEach(visibleDays) { day in
                                VStack(alignment: .leading, spacing: 12) {
                                    if visibleDays.count > 1 {
                                        HStack {
                                            Text(day.title).font(ArchiveFont.title2)
                                            Spacer()
                                            Text(ArchiveText.photoCount(day.photos.count)).font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                                        }
                                    }
                                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                                        ForEach(day.photos) { photo in
                                            PhotoTileView(photo: photo, store: store, browsesLibrary: true) {
                                                store.selectedPhotoID = photo.id
                                                gridHasFocus = true
                                            }.id(photo.id)
                                        }
                                    }
                                }
                            }
                        }
                        .onGeometryChange(for: Int.self) { geometry in
                            max(1, Int((geometry.size.width + 12) / (156 + 12)))
                        } action: { columnCount = $0 }
                        .padding(24)
                    }
                    .focusable()
                    .focused($gridHasFocus)
                    .focusEffectDisabled()
                    .onKeyPress(.leftArrow) { store.moveSelection(-1); return .handled }
                    .onKeyPress(.space) {
                        guard let photo = store.selectedPhoto else { return .ignored }
                        store.photoPreviewPhoto = photo; return .handled
                    }
                    .onKeyPress(.rightArrow) { store.moveSelection(1); return .handled }
                    .onKeyPress(.upArrow) { moveRow(-1, days: visibleDays); return .handled }
                    .onKeyPress(.downArrow) { moveRow(1, days: visibleDays); return .handled }
                    .onChange(of: store.selectedPhotoID) {
                        if let id = store.selectedPhotoID { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.title).font(ArchiveFont.title).lineLimit(2)
                let summary = store.browseSummary
                Text(summary.line)
                    .font(ArchiveFont.callout).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText)
                    .help(summary.help)
                originalsNotice
                if store.photoContentIndex.count > 0 || store.photoContentIndex.historyUnavailable || store.photoContentIndex.excludedDescriptionCount > 0 {
                    PhotoContentSearchNotice(index: store.photoContentIndex)
                }
            }
            Spacer(minLength: 0)
            if store.importSelection != nil {
                Button("가져오기 필터 해제", systemImage: "xmark.circle", action: store.clearImportSelection)
            }
            if gridHasFocus, store.selectedPhotoID != nil {
                Label("사진 이동", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                    .accessibilityLabel("방향키로 사진 이동")
            }
            if let source = store.snapshot?.sources.first(where: { "source:" + $0.id.uuidString == store.navigation }) {
                PhotoSourceControls(source: source, store: store)
            }
        }
        if store.navigation == "all" { PhotoDateControls(store: store) }
        }
        .padding(24)
    }

    /// One line per folder that is not connected, with its fix, and the count of photos whose original
    /// changed. A folder's own screen says this in its header controls instead.
    @ViewBuilder private var originalsNotice: some View {
        if let snapshot = store.snapshot, !(store.navigation ?? "").hasPrefix("source:") {
            ForEach(snapshot.sources.filter { !$0.isAvailable }) { source in
                HStack(spacing: 4) {
                    Label("\(source.record.name) 연결 끊김 · 미리보기로 표시", systemImage: "exclamationmark.triangle")
                    Text("·")
                    Button("폴더 다시 연결…") { store.relink(source) }.buttonStyle(.link)
                }
                .font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                .help(source.resolvedPath)
            }
            if !snapshot.changedPhotoIDs.isEmpty {
                Text("원본이 바뀐 사진 \(TripStatistics.grouped(snapshot.changedPhotoIDs.count))장 · 사진 정보에서 확인")
                    .font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
            }
        }
    }

    private func moveRow(_ direction: Int, days: [PhotoDay]) {
        let photos = days.flatMap(\.photos)
        let current = store.selectedPhotoID.flatMap { id in photos.firstIndex { $0.id == id } }
        if let target = PhotoGridNavigation.targetIndex(from: current, movingRows: direction,
                                                       sectionCounts: days.map { $0.photos.count }, columns: columnCount) {
            store.selectedPhotoID = photos[target].id
        }
    }
}
