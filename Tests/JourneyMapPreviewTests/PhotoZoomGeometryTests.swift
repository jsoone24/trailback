#if canImport(AppKit)
import AppKit
#endif
import Testing
@testable import Journey

struct PhotoZoomGeometryTests {
    @Test func documentTakesTheLoadedShapeAtTheOriginalsPixelsAndSwapsOnAQuarterTurn() {
        let loaded = CGSize(width: 2048, height: 1365)
        #expect(PhotoZoomGeometry.documentSize(image: loaded, originalLongSide: 6000, quarterTurns: 0) == CGSize(width: 6000, height: 3999))
        #expect(PhotoZoomGeometry.documentSize(image: loaded, originalLongSide: 6000, quarterTurns: 1) == CGSize(width: 3999, height: 6000))
        #expect(PhotoZoomGeometry.documentSize(image: loaded, originalLongSide: 6000, quarterTurns: 2) == CGSize(width: 6000, height: 3999))
        // Unknown original size: the loaded pixels are the document.
        #expect(PhotoZoomGeometry.documentSize(image: loaded, originalLongSide: 0, quarterTurns: 3) == CGSize(width: 1365, height: 2048))
        #expect(PhotoZoomGeometry.documentSize(image: .zero, originalLongSide: 6000, quarterTurns: 0) == .zero)
    }

    @Test func fitStepsAndReadoutCountOriginalPixelsPerScreenPixel() {
        let fit = PhotoZoomGeometry.fitMagnification(document: CGSize(width: 6000, height: 4000), viewport: CGSize(width: 900, height: 700))
        #expect(abs(fit - 0.15) < 0.0001)
        #expect(abs(PhotoZoomGeometry.percent(magnification: fit, backingScale: 2) - 30) < 0.01)
        let range = PhotoZoomGeometry.range(fit: fit, backingScale: 2)
        #expect(range.upperBound == 4)
        let inOnce = PhotoZoomGeometry.stepped(fit, zoomIn: true, range: range)
        #expect(abs(inOnce - fit * 1.5) < 0.0001)
        #expect(PhotoZoomGeometry.stepped(inOnce, zoomIn: false, range: range) == fit)
        // Never smaller than fit, never past 800%.
        #expect(PhotoZoomGeometry.stepped(fit, zoomIn: false, range: range) == fit)
        #expect(PhotoZoomGeometry.stepped(3.9, zoomIn: true, range: range) == 4)
        // The readout toggles fit and 100%; a photo already larger than its pixels doubles instead.
        #expect(PhotoZoomGeometry.toggled(fit, range: range, backingScale: 2) == 0.5)
        #expect(PhotoZoomGeometry.toggled(0.5, range: range, backingScale: 2) == fit)
        let small = PhotoZoomGeometry.range(fit: 0.8, backingScale: 2)
        #expect(PhotoZoomGeometry.toggled(0.8, range: small, backingScale: 2) == 1.6)
    }

    @Test func aPhotoSmallerThanTheWindowStaysCentredAndALargerOneStaysInside() {
        let document = CGSize(width: 400, height: 1000)
        let bounds = PhotoZoomGeometry.clampedBounds(CGRect(x: 50, y: -80, width: 600, height: 300), document: document)
        #expect(bounds.origin.x == -100)
        #expect(bounds.origin.y == 0)
        #expect(PhotoZoomGeometry.clampedBounds(CGRect(x: 0, y: 900, width: 600, height: 300), document: document).origin.y == 700)
        #expect(PhotoZoomGeometry.clampedBounds(CGRect(x: 0, y: 300, width: 600, height: 300), document: document).origin.y == 300)
    }

    @Test func turnsWrapAndKeepTheSameDetailInTheMiddle() {
        #expect(PhotoZoomGeometry.turned(0, by: -1) == 3)
        #expect(PhotoZoomGeometry.turned(3, by: 1) == 0)
        // Top-left turned right lands top-right; turned left, bottom-left.
        #expect(PhotoZoomGeometry.turnedFraction(CGPoint(x: 0, y: 1), by: 1) == CGPoint(x: 1, y: 1))
        #expect(PhotoZoomGeometry.turnedFraction(CGPoint(x: 0, y: 1), by: -1) == CGPoint(x: 0, y: 0))
        let point = CGPoint(x: 0.25, y: 0.75)
        #expect(PhotoZoomGeometry.turnedFraction(PhotoZoomGeometry.turnedFraction(point, by: 1), by: -1) == point)
        #expect(PhotoZoomGeometry.turnedFraction(point, by: 4) == point)
    }

    @Test func sharperReadAsksOnlyForPixelsThatExistAndAreShown() {
        // 2048 loaded of a 6000-pixel original at 30%: 1800 shown, enough.
        #expect(PhotoZoomGeometry.sharperLongSide(percent: 30, documentLongSide: 6000, loadedLongSide: 2048, limit: 6144) == nil)
        #expect(PhotoZoomGeometry.sharperLongSide(percent: 45, documentLongSide: 6000, loadedLongSide: 2048, limit: 6144) == 6000)
        #expect(PhotoZoomGeometry.sharperLongSide(percent: 45, documentLongSide: 9000, loadedLongSide: 2048, limit: 6144) == 6144)
        #expect(PhotoZoomGeometry.sharperLongSide(percent: 400, documentLongSide: 9000, loadedLongSide: 6144, limit: 6144) == nil)
        #expect(PhotoZoomGeometry.sharperLongSide(percent: 400, documentLongSide: 1600, loadedLongSide: 1600, limit: 6144) == nil)
        #expect(PhotoZoomGeometry.sameShape(CGSize(width: 2048, height: 1365), CGSize(width: 6144, height: 4096)))
        #expect(!PhotoZoomGeometry.sameShape(CGSize(width: 2048, height: 1365), CGSize(width: 1365, height: 2048)))
    }

    @Test func keysFollowPreviewAndLeaveTheMenusShiftedCommandsAlone() {
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> PhotoZoomKey? {
            PhotoZoomKey.action(characters: characters, keyCode: code, modifiers: flags)
        }
        #expect(key("=", 24, .command) == .zoomIn)
        #expect(key("+", 24, [.command, .shift]) == .zoomIn)
        #expect(key("-", 27, .command) == .zoomOut)
        #expect(key("0", 29, .command) == .reset)
        #expect(key("l", 37, .command) == .rotateLeft)
        #expect(key("r", 15, .command) == .rotateRight)
        #expect(key("r", 15, [.command, .shift]) == nil)
        #expect(key("l", 37, [.command, .shift]) == nil)
        #expect(key("0", 29, [.command, .control]) == nil)
        #expect(key(" ", 49, []) == .close)
        #expect(key("\u{1b}", 53, []) == .close)
        #expect(key("r", 15, []) == nil)
        // A Korean input source types Hangul; the key's place still counts.
        #expect(key("ㄱ", 15, .command) == .rotateRight)
        #expect(key("ㅣ", 37, .command) == .rotateLeft)
    }
}
