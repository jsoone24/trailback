import AppKit

extension ArchiveStore {
    var hasUnsavedEdits: Bool { hasUnsavedJournalEdits || hasUnsavedPlannerEdits || bookHasUnsavedEdits || bookIsSaving || routeDrawing.hasUnsavedChanges }
    /// A day record with writing that can be saved is saved first, as quitting does, and `retry` then
    /// asks again; true while that runs. A record that cannot be saved stays with `protectLibraryEdits`.
    func savingJournalFirst(then retry: @escaping @MainActor () -> Void) -> Bool {
        guard hasUnsavedJournalEdits, let draft = journalRecoveryDraft, !draft.hasInvalidNotebookEdits, !journalSavesWait,
              !routeDrawing.hasUnsavedChanges, !bookEditorOpen, !hasUnsavedPlannerEdits else { return false }
        status = String(localized: "기록을 저장하는 중…")
        saveJournalEditor()
        Task { @MainActor [weak self] in
            while let self, self.journalSaving || self.isBusy { try? await Task.sleep(for: .milliseconds(50)) }
            // A save that failed keeps the record open with its error, where it is written.
            guard let self, self.journalRecoveryDraft === draft, !draft.isDirty else { return }
            retry()
        }
        return true
    }
    func protectLibraryEdits() -> Bool {
        if routeDrawing.hasUnsavedChanges {
            status = String(localized: "다른 보관함을 열거나 닫기 전에 지도에서 그리던 경로를 저장하거나 취소해주세요.")
            return true
        }
        if bookEditorOpen {
            bookProtectionNotice = String(localized: "다른 보관함을 열거나 닫기 전에 책 만들기를 닫아주세요.")
            return true
        }
        if protectJournalEdits() { return true }
        if hasUnsavedPlannerEdits, let draft = plannerRecoveryDraft {
            plannerEditorDraft = draft; plannerError = String(localized: "다른 보관함을 열거나 닫기 전에 작성 중인 일정을 저장하거나 변경 내용을 버리고 닫으세요.")
            return true
        }
        return false
    }
    /// ⌘Q while photos are being imported or the library backed up: a standard alert asks first.
    /// 멈추고 종료 stops the work, waits for it to clean up after itself and quits; 계속 keeps it going.
    /// Finding routes is not asked about: it may be cut off and found again later.
    /// With the window already closed, 계속 lets the work finish and then quits, so Journey is not
    /// left running without a window.
    func askBeforeQuittingCopy() {
        guard !quitsAfterCopyStops else { return }
        guard let work = copyingWork else { NSApp.terminate(nil); return }
        let windowClosed = !NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = work.quitTitle
        alert.informativeText = work.quitMessage + (windowClosed ? String(localized: " 계속하면 끝난 뒤 Trailback를 종료합니다.") : "")
        let stop = alert.addButton(withTitle: String(localized: "멈추고 종료"))
        stop.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "계속")).keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else {
            if windowClosed { quitsWhenCopyEnds = true }
            return
        }
        status = String(localized: "멈추는 중입니다 · 끝나면 Trailback를 종료합니다")
        quitsAfterCopyStops = true
        Task {
            await cancelAndWait()
            // Quitting may still stop for an unsaved edit; a later copy then asks again.
            quitsAfterCopyStops = false
            NSApp.terminate(nil)
        }
    }

    func requestQuit() {
        // An import or a backup asks first; after 멈추고 종료 the quit comes back here for the editors.
        if copyingWork != nil { askBeforeQuittingCopy(); return }
        if bookEditorOpen { bookWantsToQuit = true; bookCloseRequested = true }
        else if plannerEditorDraft != nil || hasUnsavedPlannerEdits { requestPlannerClose(quit: true) }
        else if journalEditorDraft != nil || hasUnsavedJournalEdits { requestJournalClose(quit: true) }
        else if routeDrawing.hasUnsavedChanges { status = String(localized: "지도에서 그리던 경로를 저장하거나 취소한 뒤 종료해주세요.") }
        else { NSApp.terminate(nil) }
    }
}

/// Work that copies files and would be cut off in the middle by a quit, so Journey asks before quitting.
enum CopyingWork: Equatable {
    case importing, rescanning, backup

    /// The title of the alert and the start of the status line when the work fails.
    var failureTitle: String {
        switch self {
        case .importing: String(localized: "사진을 가져오지 못했습니다")
        case .rescanning: String(localized: "새 사진을 가져오지 못했습니다")
        case .backup: String(localized: "백업하지 못했습니다")
        }
    }
    var quitTitle: String {
        switch self {
        case .importing, .rescanning: String(localized: "사진을 가져오는 중입니다")
        case .backup: String(localized: "보관함을 백업하는 중입니다")
        }
    }
    var quitMessage: String {
        switch self {
        case .importing, .rescanning: String(localized: "멈추면 이미 가져온 사진은 보관함에 남습니다. 나머지는 ‘새 사진 가져오기’로 가져올 수 있습니다.")
        case .backup: String(localized: "멈추면 만들던 백업은 남지 않습니다. 보관함은 그대로입니다.")
        }
    }
}
