import AppKit

/// A key preview panel with keyboard dismissal; the presenter handles outside clicks.
@MainActor final class TransientPhotoPreviewPanel: NSPanel {
    var dismissPreview: (() -> Void)?
    override var canBecomeKey: Bool {true}
    override var canBecomeMain: Bool {false}
    override func keyDown(with event: NSEvent) {
        if event.keyCode==49 || event.keyCode==53 {dismissPreview?();return}
        super.keyDown(with:event)
    }
    override func cancelOperation(_ sender: Any?) {dismissPreview?()}
}
