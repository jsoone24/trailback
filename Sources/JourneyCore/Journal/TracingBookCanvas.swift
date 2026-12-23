import Foundation

/// Wraps the canvas a book is drawn on and writes down what was placed where, so the same book made on two systems
/// can be compared page by page (a comparison of the platforms' layouts). Only used when TRAILBACK_BOOK_TRACE names a file; the pages
/// themselves are drawn by the wrapped canvas exactly as before.
final class TracingBookCanvas: BookCanvas {
    private let inner: any BookCanvas
    private let path: String
    private var page = 0
    private var events: [[String: Any]] = []

    init(_ inner: any BookCanvas, path: String) { self.inner = inner; self.path = path }

    static var tracePath: String? {
        guard let path = ProcessInfo.processInfo.environment["TRAILBACK_BOOK_TRACE"], !path.isEmpty else { return nil }
        return path
    }

    private func r(_ value: CGFloat) -> Double { (Double(value) * 10).rounded() / 10 }
    private func box(_ rect: CGRect) -> [Double] { [r(rect.minX), r(rect.minY), r(rect.width), r(rect.height)] }
    private func note(_ op: String, _ fields: [String: Any]) {
        var event = fields
        event["op"] = op; event["page"] = page
        events.append(event)
    }

    var byteCount: Int { inner.byteCount }
    func beginPage() { page += 1; inner.beginPage() }
    func endPage() { inner.endPage() }
    func close() -> Data {
        let data = inner.close()
        if let json = try? JSONSerialization.data(withJSONObject: ["pages": page, "events": events], options: [.sortedKeys]) {
            try? json.write(to: URL(fileURLWithPath: path))
        }
        return data
    }

    func fill(_ rect: CGRect, _ ink: BookInk) { note("fill", ["box": box(rect)]); inner.fill(rect, ink) }
    func draw(_ image: BookImage, in rect: CGRect) {
        note("image", ["box": box(rect), "pixels": [image.width, image.height]]); inner.draw(image, in: rect)
    }
    func saveState() { inner.saveState() }
    func restoreState() { inner.restoreState() }
    func clip(to rect: CGRect) { note("clip", ["box": box(rect)]); inner.clip(to: rect) }
    func setLineCap(round: Bool) { inner.setLineCap(round: round) }
    func setLineJoin(round: Bool) { inner.setLineJoin(round: round) }
    func stroke(_ points: [CGPoint], ink: BookInk, width: CGFloat, dash: [CGFloat]) { inner.stroke(points, ink: ink, width: width, dash: dash) }
    func fillEllipse(in rect: CGRect, _ ink: BookInk) { inner.fillEllipse(in: rect, ink) }
    func stroke(_ rect: CGRect, ink: BookInk, width: CGFloat) { note("frame", ["box": box(rect)]); inner.stroke(rect, ink: ink, width: width) }
    func suggestedHeight(_ value: String, _ style: BookTextStyle, width: CGFloat) -> CGFloat {
        inner.suggestedHeight(value, style, width: width)
    }

    private struct Traced: BookTextFrame {
        let wrapped: any BookTextFrame
        let record: () -> Void
        var visibleLength: Int { wrapped.visibleLength }
        var usedHeight: CGFloat { wrapped.usedHeight }
        var lineLengths: [Int] { wrapped.lineLengths }
        func draw() { record(); wrapped.draw() }
    }

    func frame(_ value: String, _ style: BookTextStyle, from offset: Int, in rect: CGRect) -> any BookTextFrame {
        let made = inner.frame(value, style, from: offset, in: rect)
        let units = Array(value.utf16)
        let end = min(units.count, offset + made.visibleLength)
        let shown = offset < end ? String(decoding: units[offset..<end], as: UTF16.self) : ""
        let fields: [String: Any] = ["box": box(rect), "text": shown, "size": r(style.size), "strong": style.strong,
                                     "units": made.visibleLength, "used": r(made.usedHeight), "lines": made.lineLengths]
        return Traced(wrapped: made) { [unowned self] in self.note("text", fields) }
    }

    func drawLine(_ value: String, _ style: BookTextStyle, at origin: CGPoint) -> CGFloat {
        let width = inner.drawLine(value, style, at: origin)
        note("line", ["text": value, "at": [r(origin.x), r(origin.y)], "width": r(width), "size": r(style.size), "strong": style.strong])
        return width
    }
}
