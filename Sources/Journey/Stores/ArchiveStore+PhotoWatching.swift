import AppKit

extension ArchiveStore {
    var hasPhotoWatchForegroundPriority: Bool {
        if isBusy || hasUnsavedEdits || bookEditorOpen { return true }
        if NSApp.modalWindow != nil { return true }
        return NSApp.windows.contains { $0.isVisible && $0.sheetParent != nil }
    }
}
