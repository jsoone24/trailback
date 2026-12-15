import AppKit

@MainActor final class PhotoPreviewAnchorView: NSView {
    var attached: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {attached?()}
    }
}
