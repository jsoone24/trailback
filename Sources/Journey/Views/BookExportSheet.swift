import SwiftUI
import AppKit
import UniformTypeIdentifiers
import JourneyCore

private struct BookExportSettings: Equatable {
    let title: String
    let layout: BookLayout
    let includesMap: Bool
    let includesRetainedPreviews: Bool
    let chapters: [UUID]
    let captionTexts: [UUID: [UUID: String]]
}

/// What the preview is built from: it is rebuilt once these settle after a change.
private struct BookPreviewKey: Equatable {
    let settings: BookExportSettings
    let loaded: Bool
}

/// What is saved: the composition is saved once it settles after a change, and again when a save
/// that was running finishes behind newer edits.
private struct BookAutosaveKey: Equatable {
    let composition: BookComposition?
    let busy: Bool
}

struct BookExportSheet: View {
    let session: LibrarySession
    let tripID: UUID
    let tripTitle: String
    /// The trip's days as the itinerary shows them. A day with photos but no saved record is still a
    /// chapter, grouped the way the itinerary groups it.
    let days: [TripRecallDay]
    /// The day on screen when the book was opened, offered as "이날만" beside "여행 전체".
    let dayID: String?
    let store: ArchiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var layout = BookLayout.journal
    @State private var includesMap = true
    @State private var includesRetainedPreviews = false
    @State private var journals: JournalSnapshot?
    @State private var order: [UUID] = []
    @State private var selected: Set<UUID> = []
    @State private var result: BookExportResult?
    @State private var pageRequest: BookPDFPreview.PageRequest?
    @State private var renderedSettings: BookExportSettings?
    @State private var rendering = false
    /// The last build stopped or failed: the footer offers to build it again.
    @State private var previewStopped = false
    /// The owner pressed 멈추기, as opposed to a newer build replacing the running one.
    @State private var ownerStopped = false
    @State private var saving = false
    @State private var error = ""
    /// The untranslated text behind `error`, for its "기술 정보" disclosure, while it is shown.
    @State private var errorDetail: (error: String, technical: String)?
    @State private var notice = ""
    /// The PDF just saved, for the notice's 열기 link.
    @State private var savedPDF: URL?
    @State private var noticeSettings: BookExportSettings?
    @State private var operation: Task<Void, Never>?
    @State private var compositionRevisionID: UUID?
    @State private var savedComposition: BookComposition?
    @State private var compositionLoaded = false
    @State private var compositionSaving = false
    @State private var closesAfterSave = false
    /// The last save failed: closing then offers to leave the edits behind instead of trying forever.
    @State private var saveFailed = false
    /// What the failed save tried to store: autosave waits for a new edit before trying again.
    @State private var failedComposition: BookComposition?
    @State private var confirmsClose = false
    @State private var compositionOperation: Task<Void, Never>?
    @State private var captionTexts: [UUID: [UUID: String]] = [:]
    /// The book day for `dayID`, when it is one of the trip's book days.
    @State private var offeredDay: UUID?
    /// The book's map pictures, kept while the sheet is open: a second preview asks for none again.
    @State private var mapPictures = BookMapSnapshots()

    init(session: LibrarySession, tripID: UUID, tripTitle: String, days: [TripRecallDay], dayID: String?, store: ArchiveStore) {
        self.session = session; self.tripID = tripID; self.tripTitle = tripTitle; self.days = days; self.dayID = dayID; self.store = store
        _title = State(initialValue: tripTitle)
    }
    private var settings: BookExportSettings {
        BookExportSettings(title: title, layout: layout, includesMap: includesMap,
            includesRetainedPreviews: includesRetainedPreviews, chapters: order.filter { selected.contains($0) }, captionTexts: captionTexts)
    }
    private var captions: [BookPhotoCaption]? {
        do {
            var values: [BookPhotoCaption] = []
            for (journal, photos) in captionTexts {
                for (photo, text) in photos where !text.isEmpty { values.append(try BookPhotoCaption(journalID: journal, photoID: photo, text: text)) }
            }
            return values.sorted { $0.id < $1.id }
        } catch { return nil }
    }
    private var composition: BookComposition? {
        guard let captions else { return nil }
        return try? BookComposition(title: title, layout: layout, includesMap: includesMap, orderedJournalIDs: order, selectedJournalIDs: selected, captions: captions)
    }
    private var hasCompositionEdits: Bool { compositionLoaded && composition != savedComposition }
    private var canRender: Bool {
        compositionLoaded && composition != nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !selected.isEmpty && !rendering && !saving
    }
    /// Saving happens by itself, so the header only says when it is under way or done.
    private var saveState: String? {
        guard compositionLoaded, composition != nil else { return nil }
        if saveFailed && composition == failedComposition { return String(localized: "저장하지 못함") }
        if compositionSaving { return String(localized: "저장 중…") }
        // Nothing while a save waits for the edits to settle, so the header does not flicker.
        return (!hasCompositionEdits && compositionRevisionID != nil) ? String(localized: "저장됨") : nil
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        Text("책 만들기").font(ArchiveFont.title3)
                        if let saveState {
                            Text(saveState).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                        }
                    }
                    Text(tripTitle).font(ArchiveFont.caption).lineLimit(1)
                }
                Spacer()
                Button("닫기", action: requestClose).keyboardShortcut(.cancelAction).disabled(saving)
            }.padding(20)
            Divider()
            HSplitView {
                ScrollView { controls.padding(20) }.frame(minWidth: 280, idealWidth: 300, maxWidth: 360)
                preview.padding(20).frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer.padding(20)
        }
        .frame(minWidth: 780, idealWidth: 960, maxWidth: .infinity, minHeight: 540, idealHeight: 700, maxHeight: .infinity)
        .font(ArchiveFont.body)
        .task {
            store.bookEditorOpen = true; store.bookProtectionNotice = ""
            do {
                let snapshot = try await session.bookJournals(tripID: tripID, days: days)
                let saved = try await session.bookCompositionHistory(tripID: tripID).last
                guard !Task.isCancelled else { return }
                journals = snapshot
                let available = snapshot.days.filter { $0.tripID == tripID }.sorted { $0.chronologicalStart < $1.chronologicalStart }.map(\.id)
                if let saved { applyComposition(saved, available: available) }
                else { order = available; selected = Set(order.prefix(180)) }
                offeredDay = dayID.flatMap { snapshot.bookJournalID(tripID: tripID, day: $0) }.flatMap { available.contains($0) ? $0 : nil }
                savedComposition = composition; compositionLoaded = true
                store.bookHasUnsavedEdits = false
            } catch { fail(String(localized: "책을 불러오지 못했습니다"), error) }
        }
        // The preview follows the settings: a change rebuilds it once the edits settle.
        .task(id: BookPreviewKey(settings: settings, loaded: compositionLoaded)) {
            guard compositionLoaded, renderedSettings != settings else { return }
            if result != nil { try? await Task.sleep(for: .milliseconds(700)) }
            guard !Task.isCancelled else { return }
            await refreshPreview()
        }
        // The composition saves itself once the edits settle; closing and quitting save at once.
        // After a failed save it waits for a new edit instead of retrying the same one.
        .task(id: BookAutosaveKey(composition: composition, busy: compositionSaving || saving)) {
            guard hasCompositionEdits, composition != nil, composition != failedComposition, !compositionSaving, !saving else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            saveComposition()
        }
        .onChange(of: composition) { store.bookHasUnsavedEdits = hasCompositionEdits }
        .onChange(of: settings) { if noticeSettings != settings { clearNotice() } }
        .onChange(of: store.bookProtectionNotice) { if !store.bookProtectionNotice.isEmpty { error = store.bookProtectionNotice } }
        .onChange(of: store.bookCloseRequested) {
            if store.bookCloseRequested { store.bookCloseRequested = false; requestClose() }
        }
        .interactiveDismissDisabled()
        .confirmationDialog("저장하지 못한 편집이 있습니다", isPresented: $confirmsClose) {
            Button("버리고 닫기", role: .destructive) { finishClose() }
            Button("계속 편집", role: .cancel) { store.bookWantsToQuit = false }
        } message: {
            Text(composition == nil
                ? String(localized: "책 제목·사진 설명의 길이나 고른 날 수가 한도를 넘었습니다. 일기와 저장한 PDF는 그대로입니다.")
                : String(localized: "책 편집 내용을 저장하지 못했습니다. 일기와 저장한 PDF는 그대로입니다."))
        }
        .onDisappear {
            operation?.cancel(); compositionOperation?.cancel()
            let quit = store.bookWantsToQuit
            store.bookEditorOpen = false; store.bookHasUnsavedEdits = false; store.bookIsSaving = false
            store.bookCloseRequested = false; store.bookWantsToQuit = false; store.bookProtectionNotice = ""
            if quit { NSApp.terminate(nil) }
        }
    }
    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let result {
                Text("A4 · \(result.pageCount)쪽").font(ArchiveFont.headline)
                BookPDFPreview(result: result, pageRequest: pageRequest)
                if !result.warnings.isEmpty { issues(result) }
            } else if !compositionLoaded && error.isEmpty {
                // The day list on the left names what is loading.
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rendering || (canRender && error.isEmpty && notice.isEmpty) {
                // Also in the moment before a build starts, so the pane does not flash an empty state.
                ProgressView("미리보기 만드는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if compositionLoaded && selected.isEmpty {
                emptyPreview(String(localized: "넣을 날을 고르세요"), String(localized: "넣을 날을 고르면 미리보기가 나타납니다."))
            } else {
                // After 멈추기 or a failure the footer offers to build the preview again.
                emptyPreview(String(localized: "미리보기가 없습니다"), String(localized: "아래 안내를 확인한 뒤 다시 만들어 보세요."))
            }
        }
    }
    /// The empty preview pane. Not a `ContentUnavailableView` with a styled label: in this split pane
    /// that one sent SwiftUI's preferences into an endless cycle, which froze the app as soon as
    /// anything (such as an accessibility client) asked what was under the pointer.
    private func emptyPreview(_ title: String, _ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "book.pages").font(.system(size: 40)).foregroundStyle(ArchiveTheme.supportingText)
                .accessibilityHidden(true)
            Text(title).font(ArchiveFont.title3)
            Text(message).font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func issues(_ result: BookExportResult) -> some View {
        DisclosureGroup("확인할 쪽 \(result.warnings.count)개") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(result.issues) { issue in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text("\(issue.chapterDay) · \(issue.filename)").font(ArchiveFont.headline)
                                Spacer(minLength: 0)
                                Button("\(issue.pageNumber)쪽 보기") {
                                    pageRequest = BookPDFPreview.PageRequest(pdfSHA256: result.sha256, pageNumber: issue.pageNumber)
                                }
                                .fixedSize()
                                .accessibilityLabel("\(issue.filename), \(issue.chapterDay), \(issue.pageNumber)쪽 보기")
                            }
                            Text(issue.message)
                            Text(issue.recovery).foregroundStyle(ArchiveTheme.supportingText)
                        }
                    }
                }
            }
            .frame(maxHeight: 140)
        }.font(ArchiveFont.caption)
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !rendering {
                Group {
                    if compositionLoaded && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text("미리보기를 만들려면 책 제목을 입력하세요.") }
                    else if compositionLoaded && composition == nil { Text("제목·사진 설명의 길이와 고른 날 수를 확인하고 분량을 줄여주세요.") }
                    else if compositionLoaded && selected.isEmpty { Text("넣을 날을 하나 이상 고르세요.") }
                    else if !error.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(error, systemImage: "exclamationmark.triangle").lineLimit(3).textSelection(.enabled).help(error)
                            if let detail = errorDetail, detail.error == error {
                                DisclosureGroup("기술 정보") { Text(detail.technical).font(ArchiveFont.caption).textSelection(.enabled) }
                                    .font(ArchiveFont.caption)
                            }
                        }
                    }
                    else if !notice.isEmpty {
                        HStack(spacing: 8) {
                            Text(notice).textSelection(.enabled)
                            if let savedPDF {
                                Button("열기") { NSWorkspace.shared.open(savedPDF) }
                                    .buttonStyle(.link)
                                    .help("저장한 PDF를 기본 앱으로 엽니다")
                            }
                        }
                    }
                }
                .font(ArchiveFont.callout).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 14) {
                if rendering {
                    ProgressView().controlSize(.small)
                    Text("책을 만드는 중…").font(ArchiveFont.callout)
                    Button("멈추기") { ownerStopped = true; operation?.cancel() }
                }
                // After 멈추기 or a failed build, also while an older preview is still on screen.
                if !rendering && previewStopped && canRender { Button("미리보기 만들기", action: render) }
                Spacer()
                Button(saving ? String(localized: "저장 중…") : String(localized: "PDF로 저장…"), action: save)
                    .buttonStyle(.borderedProminent).disabled(result == nil || renderedSettings != settings || rendering || saving)
                    .fixedSize()
            }
        }
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("책 제목").font(ArchiveFont.headline)
                TextField("책 제목", text: $title).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("모양").font(ArchiveFont.headline)
                Picker("모양", selection: $layout) { Text("글과 사진").tag(BookLayout.journal); Text("사진 중심").tag(BookLayout.photobook) }.pickerStyle(.segmented).labelsHidden()
                Toggle("지도 포함", isOn: $includesMap)
                Text("여행 전체와 하루마다 경로를 그린 지도를 넣습니다.").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                Text("사진이 많은 날은 \(BookChapter.photoLimit)장을 고르게 담습니다.").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                Toggle("원본이 없으면 저해상도 미리보기 사용", isOn: $includesRetainedPreviews)
                    .help("이번 PDF에만 적용합니다. 미리보기로 넣은 사진은 '확인할 쪽'에 나옵니다.")
            }
            Divider()
            HStack { Text("넣을 날").font(ArchiveFont.headline); Spacer(); Text("\(selected.count)개 선택").font(ArchiveFont.caption) }
            if let offeredDay {
                HStack(spacing: 8) {
                    Button("이날만") { selected = [offeredDay] }
                        .help("지금 보던 날만 넣습니다")
                    Button("여행 전체") { selected = Set(order.prefix(180)) }
                        .help("사진이 있는 날을 모두 넣습니다")
                }
                .controlSize(.small)
            }
            if let journals {
                if order.isEmpty {
                    Text("이 여행에는 아직 사진이 있는 날이 없습니다. 여행에 사진을 추가하면 날마다 일정 순서대로 담깁니다.").font(ArchiveFont.callout)
                }
                ForEach(Array(order.enumerated()), id: \.element) { index, id in
                    if let day = journals.days.first(where: { $0.id == id }), let revision = journals.revision(for: id) {
                        BookChapterChoice(day: day, revision: revision, store: store,
                            chosen: Binding(get: { selected.contains(id) }, set: { if $0 { selected.insert(id) } else { selected.remove(id) } }),
                            previous: index > 0 ? { order.swapAt(index, index - 1) } : nil,
                            next: index + 1 < order.count ? { order.swapAt(index, index + 1) } : nil,
                            captionTexts: captionTexts[id] ?? [:],
                            updateCaption: { photo, text in captionTexts[id, default: [:]][photo] = text })
                    }
                }
            } else if error.isEmpty { ProgressView("여행의 날 불러오는 중…") }
            Text("사진이 있는 날을 일정 순서대로 넣고, 쓴 글이 있으면 함께 넣습니다. 고른 날과 순서는 바로 저장됩니다.")
                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
        }.disabled(!compositionLoaded || saving)
    }
    private func clearNotice() { notice = ""; savedPDF = nil }
    private func requestClose() {
        guard !saving else { error = String(localized: "PDF 저장이 끝난 뒤 다시 닫아주세요."); store.bookWantsToQuit = false; return }
        operation?.cancel()
        if !hasCompositionEdits { finishClose() }
        else if composition == nil || (saveFailed && composition == failedComposition) { confirmsClose = true }
        else { closesAfterSave = true; saveComposition() }
    }
    private func finishClose() { store.bookHasUnsavedEdits = false; dismiss() }
    private func applyComposition(_ revision: BookCompositionRevision, available: [UUID]) {
        let value = revision.composition
        title = value.title; layout = value.layout; includesMap = value.includesMap
        // Days that were drafts when this was saved and have a record now keep their place and captions.
        let carried = journals?.bookCarryOver(value, tripID: tripID)
            ?? (ordered: value.orderedJournalIDs, selected: value.selectedJournalIDs, captions: [])
        let retained = carried.ordered.filter { available.contains($0) }
        // A day the saved order has never seen (new photos, or a day that has just got a record) is
        // placed among the retained days by date and left unchosen: a saved book reopens as saved.
        let added = available.filter { !retained.contains($0) }
        let start = { (id: UUID) in journals?.days.first { $0.id == id }?.chronologicalStart ?? .distantFuture }
        var merged = retained
        for id in added {
            merged.insert(id, at: merged.firstIndex { start($0) > start(id) } ?? merged.endIndex)
        }
        order = merged
        selected = carried.selected.intersection(available)
        compositionRevisionID = revision.id
        captionTexts = [:]
        for caption in carried.captions { captionTexts[caption.journalID, default: [:]][caption.photoID] = caption.text }
    }

    /// Saves the composition as a new revision. Runs by itself after edits; closing waits for it and
    /// saves again if the owner kept editing while it ran.
    private func saveComposition() {
        guard compositionLoaded, let request = composition, !compositionSaving, !saving else { return }
        compositionSaving = true; store.bookIsSaving = true
        let expected = compositionRevisionID
        compositionOperation = Task { @MainActor in
            var saved = false
            do {
                let revision = try await session.saveBookComposition(tripID: tripID, expectedRevisionID: expected, composition: request, days: days)
                compositionRevisionID = revision.id; savedComposition = request; store.bookHasUnsavedEdits = hasCompositionEdits
                saved = true; saveFailed = false; failedComposition = nil
            } catch {
                closesAfterSave = false; saveFailed = true; failedComposition = request
                fail(String(localized: "책 편집 내용을 저장하지 못했습니다"), error); store.bookWantsToQuit = false
            }
            compositionSaving = false; store.bookIsSaving = saving; compositionOperation = nil
            guard saved, closesAfterSave else { return }
            if hasCompositionEdits { saveComposition() } else { finishClose() }
        }
    }
    /// Rebuilds the preview for the current settings, stopping a build for older ones first.
    private func refreshPreview() async {
        if rendering, let running = operation { running.cancel(); await running.value }
        guard !Task.isCancelled, canRender else { return }
        render()
    }
    private func render() {
        guard canRender, let captionRequest = captions else { return }
        guard let font = Bundle.module.url(forResource: "Pretendard-Regular", withExtension: "otf", subdirectory: "Fonts") else {
            error = String(localized: "책 글꼴을 찾지 못했습니다. Trailback를 다시 설치하세요."); return
        }
        let request = settings
        rendering = true; previewStopped = false; ownerStopped = false; renderedSettings = nil; error = ""; clearNotice()
        operation = Task { @MainActor in
            defer { rendering = false; operation = nil }
            do {
                let book = try await session.prepareBook(tripID: tripID, journalIDs: request.chapters, title: request.title, layout: request.layout, includesMap: request.includesMap, captions: captionRequest, days: days, map: store.recallMapState)
                let maps = await mapPictures.backgrounds(for: book)
                try Task.checkCancellation()
                let pdf = try await session.renderBook(book, fontDirectory: font.deletingLastPathComponent(),
                    includesRetainedPreviews: request.includesRetainedPreviews, maps: maps)
                try Task.checkCancellation()
                result = pdf; renderedSettings = request
            } catch is CancellationError {
                // A build replaced by a newer one says nothing; only the owner's 멈추기 is reported.
                guard ownerStopped else { return }
                previewStopped = true; noticeSettings = settings; notice = String(localized: "미리보기 만들기를 멈췄습니다. 파일은 저장하지 않았습니다.")
            } catch { previewStopped = true; fail(String(localized: "미리보기를 만들지 못했습니다"), error) }
        }
    }
    private func save() {
        guard let result, renderedSettings == settings, !rendering, !saving else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "PDF로 저장"); panel.allowedContentTypes = [.pdf]
        let safeName = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r"))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        panel.nameFieldStringValue = BookExportResult.freeFileName(safeName.isEmpty ? "Trailback-book" : String(safeName.prefix(100)), in: panel.directoryURL)
        panel.canCreateDirectories = true
        panel.message = String(localized: "미리보기와 같은 책을 PDF로 저장합니다.")
        Task {
            guard let target = await FilePanel.url(from: panel), renderedSettings == settings, !rendering, !saving else { return }
            let library = session
            saving = true; store.bookIsSaving = true; error = ""; clearNotice()
            operation = Task { @MainActor in
                defer { saving = false; store.bookIsSaving = compositionSaving; operation = nil }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        let access = target.startAccessingSecurityScopedResource()
                        defer { if access { target.stopAccessingSecurityScopedResource() } }
                        try library.validateExternalExportDestination(target)
                        try result.writeNew(to: target)
                    }.value
                    noticeSettings = settings
                    notice = String(localized: "저장했습니다 · \(String(describing: target.lastPathComponent))")
                    savedPDF = target
                } catch { fail(String(localized: "PDF를 저장하지 못했습니다"), error) }
            }
        }
    }
    /// A failure in Korean with what to do next; the system's own text waits behind a disclosure.
    private func fail(_ what: String, _ failure: any Error) {
        let text = OwnerErrorText(failure)
        error = [what + " · " + text.message, text.suggestion].filter { !$0.isEmpty }.joined(separator: " ")
        errorDetail = text.technical.map { (error, $0) }
    }
}

private struct BookChapterChoice: View {
    let day: JournalDay
    let revision: JournalRevision
    let store: ArchiveStore
    @Binding var chosen: Bool
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let captionTexts: [UUID: String]
    let updateCaption: (UUID, String) -> Void
    @State private var image: NSImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $chosen) { Text(day.displayDate).font(ArchiveFont.headline) }
            if let image { Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 86).frame(maxWidth: .infinity).accessibilityHidden(true) }
            if let title = BookChapter.title(revision.title, tripTitle: revision.sources.tripTitle, day: day) {
                Text(title).font(ArchiveFont.callout).lineLimit(2)
            }
            HStack {
                Text(revision.photoIDs.count > BookChapter.photoLimit ? String(localized: "사진 \(String(describing: revision.photoIDs.count))장 중 \(String(describing: BookChapter.photoLimit))장") : AppLanguage.photos(revision.photoIDs.count, prefixed: true)).font(ArchiveFont.caption)
                Spacer()
                Button { previous?() } label: { Image(systemName: "arrow.up") }.disabled(previous == nil).accessibilityLabel("\(day.displayDate) 하루를 앞으로")
                Button { next?() } label: { Image(systemName: "arrow.down") }.disabled(next == nil).accessibilityLabel("\(day.displayDate) 하루를 뒤로")
            }
            if !revision.photoIDs.isEmpty {
                DisclosureGroup("사진 설명 \(revision.photoIDs.count)장") {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        Text("여기 쓴 설명은 책에서 사진 아래에 들어갑니다.")
                            .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                        ForEach(revision.photoIDs, id: \.self) { id in
                            BookPhotoCaptionField(photoID: id, photo: store.photo(id), store: store,
                                text: Binding(get: { captionTexts[id] ?? "" }, set: { updateCaption(id, $0) }))
                        }
                    }.padding(.top, 10)
                }.font(ArchiveFont.callout)
            }
            Divider()
        }.task(id: revision.id) {
            if let id = revision.photoIDs.first, let photo = store.photo(id) { image = await store.thumbnail(photo) }
        }
    }
}
