import AppKit
import Foundation
import JourneyCore
import UniformTypeIdentifiers

extension ArchiveStore {
    /// 여행 보내기: the open trip, with its routes, places and photo readings as worked out here and a
    /// viewing copy of each photo, in one file another Trailback library takes in without working it out again.
    func exportOpenTrip() {
        guard let session, !isBusy, let trip = tripWorkspace?.revision.trip else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "여행 보내기")
        // The panel adds the extension itself.
        panel.nameFieldStringValue = trip.title
        panel.allowedContentTypes = [UTType(filenameExtension: LibrarySession.tripPackageExtension, conformingTo: .data) ?? .data]
        panel.message = String(localized: "경로, 장소, 사진 분석과 보기용 사진(긴 변 \(String(describing: LibrarySession.viewingLongSide))px)을 한 파일에 담습니다. 이 여행에 연결한 위치 기록 파일(GPX·타임라인)은 여행 기간 밖의 기록까지 통째로 들어갑니다. 원본 사진은 들어가지 않습니다.")
        Task {
            guard let destination = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform(activity: String(localized: "여행 파일 만드는 중…"), cancellable: true, blocksWindow: false) {
                let written = try await session.exportTrip(trip.id, to: destination) { done, total in
                    Task { @MainActor in
                        self.progressIsDeterminate = total > 0
                        self.progress = total > 0 ? Double(done) / Double(total) : 0
                        self.activity = String(localized: "보기용 사진 만드는 중 · \(String(describing: done))/\(String(describing: total))장")
                    }
                }
                let size = ByteCountFormatter.string(fromByteCount: written.bytes, countStyle: .file)
                self.status = String(localized: "여행 파일을 만들었습니다: \(String(describing: destination.lastPathComponent)) · \(String(describing: size))")
                if written.photosWithoutOriginal > 0 { self.status += String(localized: " · 원본이 없는 사진 \(String(describing: written.photosWithoutOriginal))장은 작은 미리보기로 넣었습니다") }
            }
        }
    }

    /// 여행 받기: takes a trip file in as it was worked out by its sender, and opens it.
    func importTripFile() {
        guard let session, !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "여행 받기")
        panel.message = String(localized: "다른 Trailback에서 보낸 여행 파일을 이 보관함에 넣습니다. 경로를 다시 계산하지 않고 그대로 보여 줍니다.")
        // Files sent before the rename still have the earlier extension.
        panel.allowedContentTypes = LibrarySession.tripPackageExtensions.map { UTType(filenameExtension: $0, conformingTo: .data) ?? .data }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        Task {
            guard let file = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform(activity: String(localized: "여행 받는 중…"), blocksWindow: false) {
                let summary = try await session.importTrip(from: file)
                // The photo readings that came with it are already in its routes.
                Self.markScenesTakenIn(tripID: summary.tripID, at: Date())
                try await self.reloadSnapshot(session)
                self.navigation = "trips"
                self.selectedTripID = summary.tripID
                self.status = String(localized: "\(String(describing: summary.title)) 여행을 받았습니다 · 사진 \(String(describing: summary.photoCount))장")
            }
        }
    }

    /// Imports a GPX or Timeline file from the trip screen. With a trip open, the file joins that
    /// trip's location records and the trip is shown again, so the track reaches its map and the
    /// next 동선 계산. The owner stays on the trip screen.
    func importTimeEvidenceIntoOpenTrip() {
        guard let session, !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "위치 기록 가져오기")
        panel.message = String(localized: "GPX 또는 Google Timeline JSON을 가져옵니다. 원본 파일과 사진은 바꾸지 않습니다.")
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "gpx") ?? .xml]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        Task {
            guard let file = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            let openTrip = tripWorkspace.flatMap { $0.isHistorical ? nil : $0.revision.trip }
            perform {
                self.activity = String(localized: "위치 기록 읽는 중…")
                let source = try await session.importEvidence(at: file)
                if let trip = openTrip, !trip.evidenceSourceIDs.contains(source.id) {
                    _ = try await session.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end,
                        timeZoneID: trip.timeZoneID, photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs + [source.id])
                }
                try await self.reloadSnapshot(session)
                self.selectedEvidenceID = source.id
                if openTrip != nil {
                    try await self.refreshTripWorkspaceIfLoaded()
                    self.status = String(localized: "위치 기록 \(String(describing: source.pointCount))개를 이 여행에 더했습니다")
                    if let trip = openTrip { self.analyzeTripAfterCurrentWork(tripID: trip.id) }
                } else {
                    self.status = String(localized: "위치 기록 \(String(describing: source.pointCount))개를 보관함에 가져왔습니다 · 여행 편집에서 여행에 더할 수 있습니다")
                }
            }
        }
    }

    /// New photos taken inside the open trip's period join it without a separate review, so a
    /// folder that is still being exported keeps filling the trip on its own. A trip the owner has
    /// left while the photos were read (its screen stays until the work ends) is not joined.
    func joinArrivedPhotosToOpenTrip(_ arrived: Set<UUID>, library: LibrarySession) async throws {
        guard !arrived.isEmpty, session === library, let workspace = tripWorkspace, !workspace.isHistorical,
              selectedTripID == workspace.revision.trip.id else { return }
        let tripID = workspace.revision.trip.id
        guard let saved = try await library.joinArrivedPhotos(arrived, toTrip: tripID),
              session === library, selectedTripID == tripID else { return }
        let joined = Set(saved.trip.photoIDs).intersection(arrived).count
        selectedTripAnalysisID = nil
        try await refreshTripWorkspaceIfLoaded()
        status = String(localized: "새 \(String(describing: AppLanguage.photos(joined, prefixed: true)))을 이 여행에 더했습니다")
    }

    /// What the status line says when an action arrives while other work runs.
    static var busyRetryStatus: String { String(localized: "앞 작업이 끝난 뒤 다시 시도하세요") }
    /// After a panel closes: the owner's choice goes ahead only on the library it was made for, and
    /// only when no other work began while the panel was up. That work keeps going, and the status
    /// line says so, as it does for any action asked for during other work.
    func panelChoiceGoesAhead(madeFor library: LibrarySession?) -> Bool {
        guard session === library else { return false }
        guard !isBusy else { status = Self.busyRetryStatus; return false }
        return true
    }

    /// The untranslated text of the last error, for a report or a search.
    func copyErrorTechnical() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(errorTechnical, forType: .string)
    }
    /// The one action the error alert offers besides closing it.
    func recoverFromError() {
        let recovery = errorRecovery
        // After the alert has left the screen: opening a library runs its own panel.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            switch recovery {
            case .none: break
            case .openAnotherLibrary: self?.openLibrary()
            case .refreshFolders: self?.refresh()
            }
        }
    }
}

/// Open and save panels without a nested modal loop: the menu or button action that asks for a
/// panel returns at once, the panel slides down as a sheet on the window in front, on the screen
/// and Space where that window is, and the caller resumes when the owner chooses or cancels.
/// The one freeze seen with a panel up was a segmented picker changing selection under an
/// accessibility client: AppKit then asks the key window, the panel, for its focused element,
/// and its remote view re-entered SwiftUI's update while waiting. A sheet is key too, so this
/// alone is not known to prevent that freeze; it was not reproduced either way.
@MainActor
enum FilePanel {
    /// One panel at a time: a second request while one is up is dropped, like a cancel.
    private(set) static var isPresenting = false

    /// The chosen file or folder, or nil when the owner cancels.
    static func url(from panel: NSSavePanel) async -> URL? { await urls(from: panel)?.first }

    /// Every chosen file or folder, or nil when the owner cancels.
    static func urls(from panel: NSSavePanel) async -> [URL]? {
        guard !isPresenting else { return nil }
        isPresenting = true
        defer { isPresenting = false }
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            if let host = hostWindow() {
                // Back from the Dock first: a sheet on a window that is not on screen is not seen.
                if host.root.isMiniaturized { host.root.deminiaturize(nil) }
                host.sheet.makeKeyAndOrderFront(nil)
                NSApp.activate()
                panel.beginSheetModal(for: host.sheet) { continuation.resume(returning: $0) }
            } else {
                NSApp.activate()
                panel.begin { continuation.resume(returning: $0) }
            }
        }
        let chosen = (panel as? NSOpenPanel)?.urls ?? panel.url.map { [$0] } ?? []
        return chosenURLs(response, urls: chosen)
    }

    /// What a panel's answer means for the caller: the URLs only when the owner pressed the
    /// panel's default button and something was chosen.
    nonisolated static func chosenURLs(_ response: NSApplication.ModalResponse, urls: [URL]) -> [URL]? {
        response == .OK && !urls.isEmpty ? urls : nil
    }

    /// The sheet that is frontmost on `start`: a sheet shown over a sheet (책 만들기, for one)
    /// carries the panel itself, because a window already showing a sheet would only queue it.
    nonisolated static func frontmostSheet<Window: AnyObject>(from start: Window?, sheet: (Window) -> Window?) -> Window? {
        guard var window = start else { return nil }
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(window)]
        while let next = sheet(window), seen.insert(ObjectIdentifier(next)).inserted { window = next }
        return window
    }

    /// What choosing a panel's window needs to know about one window.
    struct HostTraits {
        /// A floating panel (the photo preview) is no place for a sheet; a sheet is.
        var isFloatingPanel = false
        var isVisible = true
        var isMiniaturized = false
        /// A top-level window that can be the main window: not a sheet, menu or helper window.
        var isMainWindow = true
    }

    /// One window's traits from what AppKit reports. A window in the Dock answers
    /// `canBecomeMain == false` until it is back on screen, so there a titled, top-level window
    /// counts as Journey's window without asking.
    nonisolated static func hostTraits(isPanel: Bool, isSheet: Bool, isVisible: Bool, isMiniaturized: Bool,
                                       canBecomeMain: Bool, hasSheetParent: Bool, isTitled: Bool) -> HostTraits {
        let isTopLevel = !hasSheetParent && (isMiniaturized ? isTitled && !isPanel : canBecomeMain)
        return HostTraits(isFloatingPanel: isPanel && !isSheet, isVisible: isVisible,
                          isMiniaturized: isMiniaturized, isMainWindow: isTopLevel)
    }

    /// The window a panel slides down on: the key or main window, else Journey's window on screen,
    /// else its window in the Dock (brought back before the sheet begins). With the only window in
    /// the Dock, AppKit has no key or main window, yet that window is still where the panel goes.
    nonisolated static func hostRoot<Window>(focused: [Window], windows: [Window], traits: (Window) -> HostTraits) -> Window? {
        focused.first { !traits($0).isFloatingPanel }
            ?? windows.first { let value = traits($0); return value.isVisible && value.isMainWindow && !value.isFloatingPanel }
            ?? windows.first { let value = traits($0); return value.isMiniaturized && value.isMainWindow && !value.isFloatingPanel }
    }

    /// Journey's window that the owner is looking at and the sheet frontmost on it, which carries
    /// the panel; nil when no window is open.
    private static func hostWindow() -> (root: NSWindow, sheet: NSWindow)? {
        let found = hostRoot(focused: [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }, windows: NSApp.windows) { window in
            hostTraits(isPanel: window is NSPanel, isSheet: window.isSheet, isVisible: window.isVisible,
                       isMiniaturized: window.isMiniaturized, canBecomeMain: window.canBecomeMain,
                       hasSheetParent: window.sheetParent != nil, isTitled: window.styleMask.contains(.titled))
        }
        guard let found, let sheet = frontmostSheet(from: found, sheet: { $0.attachedSheet }) else { return nil }
        // The key window can itself be a sheet; the window under it is the one that goes to the Dock.
        var root = found
        while let parent = root.sheetParent { root = parent }
        return (root, sheet)
    }
}
