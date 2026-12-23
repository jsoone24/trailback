import AppKit
import Observation
import QuartzCore
import SwiftUI

/// The enlarged photo's arithmetic, apart from AppKit. The document is the upright photo at its original
/// pixel size, one pixel to one point, so a magnification times the screen's backing scale is the share of
/// original pixels shown per screen pixel.
enum PhotoZoomGeometry {
    static let step: CGFloat = 1.5
    static let maxPercent: CGFloat = 800

    /// The photo's shape as loaded, at the original's long side, turned by quarter turns. The loaded image
    /// sets the shape (it is already upright), so a stored preview and the original line up exactly.
    static func documentSize(image: CGSize, originalLongSide: Int, quarterTurns: Int) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let loadedLong = max(image.width, image.height)
        let scale = max(CGFloat(originalLongSide), loadedLong) / loadedLong
        let upright = CGSize(width: (image.width * scale).rounded(), height: (image.height * scale).rounded())
        return quarterTurns.isMultiple(of: 2) ? upright : CGSize(width: upright.height, height: upright.width)
    }

    /// Two decodes of one photo differ by a pixel of rounding; a sharper one swaps in without moving the view.
    static func sameShape(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        return abs(a.width / a.height - b.width / b.height) <= 0.01 * (b.width / b.height)
    }

    static func fitMagnification(document: CGSize, viewport: CGSize) -> CGFloat {
        guard document.width > 0, document.height > 0, viewport.width > 0, viewport.height > 0 else { return 1 }
        return min(viewport.width / document.width, viewport.height / document.height)
    }

    static func percent(magnification: CGFloat, backingScale: CGFloat) -> CGFloat { magnification * max(backingScale, 1) * 100 }
    static func magnification(percent: CGFloat, backingScale: CGFloat) -> CGFloat { percent / 100 / max(backingScale, 1) }

    /// Never smaller than fit: there is nothing to see around a photo that already fits.
    static func range(fit: CGFloat, backingScale: CGFloat) -> ClosedRange<CGFloat> {
        fit...max(fit, magnification(percent: maxPercent, backingScale: backingScale))
    }

    static func clamped(_ magnification: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(magnification, range.lowerBound), range.upperBound)
    }

    /// One press of +/−: ×1.5, and a step that lands within one percent of fit is fit.
    static func stepped(_ magnification: CGFloat, zoomIn: Bool, range: ClosedRange<CGFloat>) -> CGFloat {
        let next = clamped(zoomIn ? magnification * step : magnification / step, to: range)
        return isFit(next, fit: range.lowerBound) ? range.lowerBound : next
    }

    static func isFit(_ magnification: CGFloat, fit: CGFloat) -> Bool { abs(magnification - fit) <= fit * 0.01 }

    /// The readout and a double-click: from fit to 100% of the original's pixels, or to twice fit when the
    /// photo is shown larger than its pixels already; from any zoom back to fit.
    static func toggled(_ magnification: CGFloat, range: ClosedRange<CGFloat>, backingScale: CGFloat) -> CGFloat {
        let fit = range.lowerBound
        guard isFit(magnification, fit: fit) else { return fit }
        let actual = self.magnification(percent: 100, backingScale: backingScale)
        return clamped(actual > fit * 1.01 ? actual : fit * 2, to: range)
    }

    /// The visible part of the photo: centred on an axis where the photo is smaller than the window, so a
    /// photo at fit never pans, and held inside the photo on an axis where it is larger.
    static func clampedBounds(_ proposed: CGRect, document: CGSize) -> CGRect {
        func axis(_ origin: CGFloat, _ length: CGFloat, _ content: CGFloat) -> CGFloat {
            content <= length ? (content - length) / 2 : min(max(origin, 0), content - length)
        }
        var bounds = proposed
        bounds.origin.x = axis(proposed.origin.x, proposed.width, document.width)
        bounds.origin.y = axis(proposed.origin.y, proposed.height, document.height)
        return bounds
    }

    static func turned(_ quarterTurns: Int, by delta: Int) -> Int { ((quarterTurns + delta) % 4 + 4) % 4 }

    /// Where a point of the photo, as fractions of its width and height (y up), lies after the photo turns
    /// by quarter turns to the right (positive) or left, so a zoomed view stays on the same detail.
    static func turnedFraction(_ point: CGPoint, by delta: Int) -> CGPoint {
        var point = point
        for _ in 0..<((delta % 4 + 4) % 4) { point = CGPoint(x: point.y, y: 1 - point.x) }
        return point
    }

    /// The long side worth reading from the original to stay sharp at this zoom, or nil while the loaded
    /// image already has the pixels shown, or holds every pixel there is to read.
    static func sharperLongSide(percent: CGFloat, documentLongSide: CGFloat, loadedLongSide: Int, limit: Int) -> Int? {
        let target = min(Int(documentLongSide.rounded()), limit)
        guard loadedLongSide < target else { return nil }
        return documentLongSide * percent / 100 > CGFloat(loadedLongSide) * 1.05 ? target : nil
    }
}

/// The viewer's keys, as in Preview: ⌘+ / ⌘= and ⌘− zoom, ⌘L / ⌘R turn, ⌘0 puts the photo back, Space and
/// Esc close. ⇧⌘L and ⇧⌘R stay with the menu's own commands.
enum PhotoZoomKey: Equatable {
    case zoomIn, zoomOut, reset, rotateLeft, rotateRight, close

    static func action(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> PhotoZoomKey? {
        let flags = modifiers.intersection([.command, .shift, .option, .control])
        if flags.isEmpty { return keyCode == 49 || keyCode == 53 ? .close : nil }
        // A non-Latin input source still names the key by where it sits.
        let typed = characters?.lowercased() ?? ""
        let key = typed.unicodeScalars.allSatisfy(\.isASCII) && !typed.isEmpty ? typed
            : [24: "=", 27: "-", 29: "0", 37: "l", 15: "r"][keyCode] ?? ""
        if flags == [.command] || flags == [.command, .shift], key == "=" || key == "+" { return .zoomIn }
        guard flags == [.command] else { return nil }
        switch key {
        case "-": return .zoomOut
        case "0": return .reset
        case "l": return .rotateLeft
        case "r": return .rotateRight
        default: return nil
        }
    }
}

/// What the viewer's header shows and asks. Rotation is the view's alone: never written to the original
/// or the library.
@MainActor @Observable final class PhotoZoomState {
    fileprivate(set) var quarterTurns = 0
    fileprivate(set) var percent: CGFloat = 0
    fileprivate(set) var isFit = true
    fileprivate(set) var canZoomIn = false
    /// True while a pinch is under way: a sharper read waits until it ends.
    fileprivate(set) var isMagnifying = false
    @ObservationIgnored fileprivate weak var surface: PhotoZoomScrollView?
    @ObservationIgnored var onClose: (() -> Void)?

    var canZoomOut: Bool { !isFit }
    var canReset: Bool { !isFit || quarterTurns != 0 }
    var readout: String { isFit ? String(localized: "맞춤") : "\(Int(percent.rounded()))%" }

    func zoomIn() { surface?.step(zoomIn: true) }
    func zoomOut() { surface?.step(zoomIn: false) }
    func toggleActualSize() { surface?.toggle(at: nil) }
    func rotate(by delta: Int) { quarterTurns = PhotoZoomGeometry.turned(quarterTurns, by: delta); surface?.layoutDocument(refit: false, turnedBy: delta) }
    func reset() { quarterTurns = 0; surface?.layoutDocument(refit: true) }

    /// With no photo on screen yet, only closing does anything; the other keys are still kept from the menu.
    fileprivate func perform(_ key: PhotoZoomKey) {
        guard surface != nil || key == .close else { return }
        switch key {
        case .zoomIn: zoomIn()
        case .zoomOut: zoomOut()
        case .reset: reset()
        case .rotateLeft: rotate(by: -1)
        case .rotateRight: rotate(by: 1)
        case .close: onClose?()
        }
    }
}

/// The enlarged photo: pinch, scroll and drag to pan, double-click or smart magnify, ⌥-scroll.
struct PhotoZoomSurface: NSViewRepresentable {
    let image: CGImage
    let originalLongSide: Int
    let state: PhotoZoomState

    func makeNSView(context: Context) -> PhotoZoomScrollView {
        let view = PhotoZoomScrollView(state: state)
        state.surface = view
        return view
    }

    func updateNSView(_ view: PhotoZoomScrollView, context: Context) {
        view.show(image, originalLongSide: originalLongSide)
    }
}

/// The viewer's keys, read before the menu sees them, so ⌘0 and ⌘R act on the photo and not on the map or
/// the folders behind it, whether the viewer is its own panel or lies over a sheet. It stays mounted while
/// the photo loads or cannot be read: then the photo keys do nothing, and Space and Esc still close.
struct PhotoZoomKeys: NSViewRepresentable {
    let state: PhotoZoomState

    func makeNSView(context: Context) -> PhotoZoomKeyView { PhotoZoomKeyView(state: state) }
    func updateNSView(_ view: PhotoZoomKeyView, context: Context) {}
    static func dismantleNSView(_ view: PhotoZoomKeyView, coordinator: ()) { view.stopKeys() }
}

@MainActor final class PhotoZoomKeyView: NSView {
    private let state: PhotoZoomState
    private var keyMonitor: Any?

    init(state: PhotoZoomState) {
        self.state = state
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return stopKeys() }
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let key = PhotoZoomKey.action(characters: event.charactersIgnoringModifiers, keyCode: event.keyCode,
                modifiers: event.modifierFlags)
            let eventWindow = event.window
            // AppKit delivers local monitor callbacks on the main thread.
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let key, let window = self.window, eventWindow === window, window.isKeyWindow else { return false }
                self.state.perform(key)
                return true
            }
            return handled ? nil : event
        }
    }

    func stopKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

@MainActor final class PhotoZoomScrollView: NSScrollView {
    private let state: PhotoZoomState
    private let photo = PhotoZoomDocumentView()
    private var originalLongSide = 0

    init(state: PhotoZoomState) {
        self.state = state
        super.init(frame: .zero)
        contentView = PhotoZoomClipView()
        contentView.postsBoundsChangedNotifications = true
        drawsBackground = false
        hasVerticalScroller = true; hasHorizontalScroller = true; autohidesScrollers = true
        allowsMagnification = true
        documentView = photo
        NotificationCenter.default.addObserver(self, selector: #selector(visibleAreaChanged), name: NSView.boundsDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(magnifyBegan), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(magnifyEnded), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    /// Fit is measured without scroll bars: legacy ones show only while zoomed, and a fit that shrank with
    /// them would no longer be fit once they hide again.
    private var viewport: CGSize {
        NSScrollView.contentSize(forFrameSize: frame.size, horizontalScrollerClass: nil, verticalScrollerClass: nil,
            borderType: borderType, controlSize: .regular, scrollerStyle: scrollerStyle)
    }
    private var fit: CGFloat { PhotoZoomGeometry.fitMagnification(document: photo.frame.size, viewport: viewport) }
    /// NSScrollView raises when the minimum is set above the maximum it still holds (a small photo in a big
    /// window fits at more than the default maximum), so whichever bound moves away from the other goes first.
    private func setMagnificationRange(_ range: ClosedRange<CGFloat>) {
        if range.lowerBound > maxMagnification { maxMagnification = range.upperBound; minMagnification = range.lowerBound }
        else { minMagnification = range.lowerBound; maxMagnification = range.upperBound }
    }
    private var zoomRange: ClosedRange<CGFloat> { PhotoZoomGeometry.range(fit: fit, backingScale: backingScale) }

    /// A sharper image of the same photo swaps in place, at the same zoom and position.
    func show(_ image: CGImage, originalLongSide: Int) {
        guard image !== photo.image || originalLongSide != self.originalLongSide else { return }
        let sameShape = photo.image.map { PhotoZoomGeometry.sameShape(CGSize(width: $0.width, height: $0.height),
            CGSize(width: image.width, height: image.height)) } ?? false
        photo.image = image; self.originalLongSide = originalLongSide
        if !sameShape { layoutDocument(refit: true) }
    }

    /// Sizes the document for the current turn. At fit, or when asked, the photo fits again; otherwise the
    /// zoom is kept and the same detail stays in the middle.
    func layoutDocument(refit: Bool, turnedBy delta: Int = 0) {
        guard let image = photo.image else { return }
        let wasFit = state.isFit, magnification = self.magnification
        let size = PhotoZoomGeometry.documentSize(image: CGSize(width: image.width, height: image.height),
            originalLongSide: originalLongSide, quarterTurns: state.quarterTurns)
        let centre = PhotoZoomGeometry.turnedFraction(CGPoint(x: contentView.bounds.midX / max(photo.frame.width, 1),
            y: contentView.bounds.midY / max(photo.frame.height, 1)), by: delta)
        photo.quarterTurns = state.quarterTurns
        photo.setFrameSize(size)
        let range = zoomRange
        setMagnificationRange(range)
        if refit || wasFit {
            self.magnification = range.lowerBound
        } else {
            self.magnification = PhotoZoomGeometry.clamped(magnification, to: range)
            let visible = contentView.bounds.size
            scrollToVisible(point: NSPoint(x: size.width * centre.x - visible.width / 2, y: size.height * centre.y - visible.height / 2))
        }
        report()
    }

    func step(zoomIn: Bool) {
        let range = zoomRange
        let next = PhotoZoomGeometry.stepped(magnification, zoomIn: zoomIn, range: range)
        setMagnification(next, centeredAt: NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
        report()
    }

    /// Toggles fit and 100%, around a point of the photo or its visible centre.
    func toggle(at point: NSPoint?) {
        let next = PhotoZoomGeometry.toggled(magnification, range: zoomRange, backingScale: backingScale)
        setMagnification(next, centeredAt: point ?? NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
        report()
    }

    override func smartMagnify(with event: NSEvent) {
        toggle(at: photo.convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.option), photo.image != nil else { return super.scrollWheel(with: event) }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        let next = PhotoZoomGeometry.clamped(magnification * exp(delta), to: zoomRange)
        setMagnification(PhotoZoomGeometry.isFit(next, fit: fit) ? fit : next, centeredAt: photo.convert(event.locationInWindow, from: nil))
        report()
    }

    /// The window grew or shrank: a photo at fit keeps fitting, a zoomed one keeps its zoom.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard photo.image != nil else { return }
        let range = zoomRange
        setMagnificationRange(range)
        if state.isFit || magnification < range.lowerBound { magnification = range.lowerBound }
        report()
    }

    fileprivate func scrollToVisible(point: NSPoint) {
        contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: point, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    private func report() {
        let range = zoomRange
        state.percent = PhotoZoomGeometry.percent(magnification: magnification, backingScale: backingScale)
        state.isFit = PhotoZoomGeometry.isFit(magnification, fit: range.lowerBound)
        state.canZoomIn = magnification < range.upperBound * 0.999
    }

    @objc private func visibleAreaChanged(_ notification: Notification) { report() }
    @objc private func magnifyBegan(_ notification: Notification) { state.isMagnifying = true }
    @objc private func magnifyEnded(_ notification: Notification) {
        if PhotoZoomGeometry.isFit(magnification, fit: fit) { magnification = fit }
        state.isMagnifying = false; report()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { report() }
    }
}

/// Keeps a photo smaller than the window in its middle.
private final class PhotoZoomClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        guard let documentView else { return super.constrainBoundsRect(proposedBounds) }
        return PhotoZoomGeometry.clampedBounds(super.constrainBoundsRect(proposedBounds), document: documentView.frame.size)
    }
}

/// Shows the image in a layer, turned by quarter turns; the scroll view's magnification scales it on the GPU.
private final class PhotoZoomDocumentView: NSView {
    private let imageLayer = CALayer()
    private var dragOrigin: NSPoint?
    var image: CGImage? { didSet { placeImage() } }
    var quarterTurns = 0 { didSet { placeImage() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        layer?.addSublayer(imageLayer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); placeImage() }

    private func placeImage() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let turned = !quarterTurns.isMultiple(of: 2)
        imageLayer.contents = image
        imageLayer.bounds = CGRect(x: 0, y: 0, width: turned ? bounds.height : bounds.width, height: turned ? bounds.width : bounds.height)
        imageLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // AppKit's layers are y-up here, so a turn to the right is a negative angle.
        imageLayer.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(quarterTurns) * .pi / 2))
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let scrollView = enclosingScrollView as? PhotoZoomScrollView {
            scrollView.toggle(at: convert(event.locationInWindow, from: nil))
            dragOrigin = nil
        } else {
            dragOrigin = event.locationInWindow
        }
    }

    /// A mouse drag pans a zoomed photo, as a trackpad scroll does.
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragOrigin, let scrollView = enclosingScrollView as? PhotoZoomScrollView else { return }
        let magnification = max(scrollView.magnification, 0.0001), clip = scrollView.contentView.bounds.origin
        scrollView.scrollToVisible(point: NSPoint(x: clip.x - (event.locationInWindow.x - start.x) / magnification,
                                                  y: clip.y - (event.locationInWindow.y - start.y) / magnification))
        dragOrigin = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) { dragOrigin = nil }
}
