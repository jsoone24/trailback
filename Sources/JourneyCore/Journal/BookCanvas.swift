import Foundation
#if canImport(CoreText)
import CoreGraphics
import CoreText
#endif

/// The drawing the book renderer does, so its layout is one piece of code on every platform.
/// On the Mac each call is the Core Graphics / CoreText call the renderer always made, into a
/// CGPDFContext. Elsewhere `PortableBookCanvas` writes the same pages with `PDFWriter` and lays
/// text out with the embedded TrueType fonts.
enum BookInk {
    /// Device gray, as `CGColor(gray:alpha:)`.
    case gray(CGFloat, alpha: CGFloat)
    /// sRGB, as `CGColor(srgbRed:green:blue:alpha:)`.
    case srgb(CGFloat, CGFloat, CGFloat, alpha: CGFloat)
}

struct BookTextStyle {
    let size: CGFloat
    let strong: Bool
    /// Extra space between lines (CoreText's line spacing adjustment).
    let spacing: CGFloat
}

/// Text laid out into a rectangle from some offset of a string.
protocol BookTextFrame {
    /// How many UTF-16 units of the string, from the offset, fit in the rectangle.
    var visibleLength: Int { get }
    /// The height those units need.
    var usedHeight: CGFloat { get }
    /// How many UTF-16 units each line took (for the layout trace).
    var lineLengths: [Int] { get }
    func draw()
}

#if canImport(CoreText)
typealias BookImage = CGImage
#else
/// A picture ready for the page: JPEG data and its pixel size. Written into the PDF once.
final class BookImage {
    let width: Int
    let height: Int
    let jpeg: Data
    var object: Int?
    init(width: Int, height: Int, jpeg: Data) { self.width = width; self.height = height; self.jpeg = jpeg }
}
#endif

protocol BookCanvas: AnyObject {
    /// About how many bytes the document has so far.
    var byteCount: Int { get }
    func beginPage()
    func endPage()
    func close() -> Data
    func fill(_ rect: CGRect, _ ink: BookInk)
    func draw(_ image: BookImage, in rect: CGRect)
    func saveState()
    func restoreState()
    func clip(to rect: CGRect)
    func setLineCap(round: Bool)
    func setLineJoin(round: Bool)
    func stroke(_ points: [CGPoint], ink: BookInk, width: CGFloat, dash: [CGFloat])
    func fillEllipse(in rect: CGRect, _ ink: BookInk)
    func stroke(_ rect: CGRect, ink: BookInk, width: CGFloat)
    /// CoreText's suggested frame height for the whole string at `width` (not rounded).
    func suggestedHeight(_ value: String, _ style: BookTextStyle, width: CGFloat) -> CGFloat
    func frame(_ value: String, _ style: BookTextStyle, from offset: Int, in rect: CGRect) -> any BookTextFrame
    /// Draws one line from a baseline origin and returns its width.
    func drawLine(_ value: String, _ style: BookTextStyle, at origin: CGPoint) -> CGFloat
}

#if canImport(CoreText)
/// The renderer's Core Graphics PDF context and CoreText text, as it always drew them.
final class CoreGraphicsBookCanvas: BookCanvas {
    private let bytes = NSMutableData()
    private let context: CGContext
    private let regular: CGFont
    private let bold: CGFont

    init?(width: CGFloat, height: CGFloat, title: String, regular: CGFont, bold: CGFont) {
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData) else { return nil }
        var media = CGRect(x: 0, y: 0, width: width, height: height)
        guard let pdf = CGContext(consumer: consumer, mediaBox: &media, [
            kCGPDFContextTitle: title, kCGPDFContextCreator: "Trailback"
        ] as CFDictionary) else { return nil }
        context = pdf
        self.regular = regular
        self.bold = bold
    }

    var byteCount: Int { bytes.length }
    func beginPage() { context.beginPDFPage(nil) }
    func endPage() { context.endPDFPage() }
    func close() -> Data { context.closePDF(); return bytes as Data }

    private func color(_ ink: BookInk) -> CGColor {
        switch ink {
        case .gray(let gray, let alpha): return CGColor(gray: gray, alpha: alpha)
        case .srgb(let red, let green, let blue, let alpha): return CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }
    }

    func fill(_ rect: CGRect, _ ink: BookInk) { context.setFillColor(color(ink)); context.fill(rect) }
    func draw(_ image: CGImage, in rect: CGRect) { context.interpolationQuality = .high; context.draw(image, in: rect) }
    func saveState() { context.saveGState() }
    func restoreState() { context.restoreGState() }
    func clip(to rect: CGRect) { context.clip(to: rect) }
    func setLineCap(round: Bool) { context.setLineCap(round ? .round : .butt) }
    func setLineJoin(round: Bool) { context.setLineJoin(round ? .round : .miter) }

    func stroke(_ points: [CGPoint], ink: BookInk, width: CGFloat, dash: [CGFloat]) {
        guard let first = points.first else { return }
        context.beginPath(); context.move(to: first)
        for point in points.dropFirst() { context.addLine(to: point) }
        context.setStrokeColor(color(ink))
        context.setLineWidth(width)
        context.setLineDash(phase: 0, lengths: dash)
        context.strokePath()
    }

    func fillEllipse(in rect: CGRect, _ ink: BookInk) { context.setFillColor(color(ink)); context.fillEllipse(in: rect) }

    func stroke(_ rect: CGRect, ink: BookInk, width: CGFloat) {
        context.setStrokeColor(color(ink)); context.setLineWidth(width); context.stroke(rect)
    }

    private func attributed(_ value: String, _ style: BookTextStyle) -> NSAttributedString {
        let font = CTFontCreateWithGraphicsFont(style.strong ? bold : regular, style.size, nil, nil)
        var gap = style.spacing
        let paragraph = withUnsafePointer(to: &gap) {
            var setting = CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: $0)
            return CTParagraphStyleCreate(&setting, 1)
        }
        return NSAttributedString(string: value, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph
        ])
    }

    func suggestedHeight(_ value: String, _ style: BookTextStyle, width: CGFloat) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed(value, style))
        return CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil,
            CGSize(width: width, height: .greatestFiniteMagnitude), nil).height
    }

    private struct Frame: BookTextFrame {
        let context: CGContext
        let frame: CTFrame
        let visibleLength: Int
        let usedHeight: CGFloat
        var lineLengths: [Int] {
            ((CTFrameGetLines(frame) as? [CTLine]) ?? []).map { CTLineGetStringRange($0).length }
        }
        func draw() { context.textMatrix = .identity; CTFrameDraw(frame, context) }
    }

    func frame(_ value: String, _ style: BookTextStyle, from offset: Int, in rect: CGRect) -> any BookTextFrame {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed(value, style))
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        var fit = CFRange()
        let used = visible.length > 0 ? CTFramesetterSuggestFrameSizeWithConstraints(framesetter, visible, nil,
            CGSize(width: rect.width, height: .greatestFiniteMagnitude), &fit).height : 0
        return Frame(context: context, frame: frame, visibleLength: visible.length, usedHeight: used)
    }

    func drawLine(_ value: String, _ style: BookTextStyle, at origin: CGPoint) -> CGFloat {
        let line = CTLineCreateWithAttributedString(attributed(value, style))
        context.textMatrix = .identity; context.textPosition = origin
        CTLineDraw(line, context)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}
#else
/// The book's pages written with `PDFWriter`, text set in the book's TrueType fonts.
final class PortableBookCanvas: BookCanvas {
    private let writer: PDFWriter
    private let regular: TrueTypeFont
    private let bold: TrueTypeFont
    private static let textInk = PDFWriter.Ink.gray(0.1, alpha: 1)

    init(width: CGFloat, height: CGFloat, title: String, regular: TrueTypeFont, bold: TrueTypeFont) {
        writer = PDFWriter(width: width, height: height, title: title, fonts: [regular, bold])
        self.regular = regular
        self.bold = bold
    }

    var byteCount: Int { writer.byteCount }
    func beginPage() { writer.beginPage() }
    func endPage() { writer.endPage() }
    func close() -> Data { writer.finish() }

    private func ink(_ ink: BookInk) -> PDFWriter.Ink {
        switch ink {
        case .gray(let gray, let alpha): return .gray(gray, alpha: alpha)
        case .srgb(let red, let green, let blue, let alpha): return .rgb(red, green, blue, alpha: alpha)
        }
    }

    func fill(_ rect: CGRect, _ ink: BookInk) { writer.setFill(self.ink(ink)); writer.fill(rect) }

    func draw(_ image: BookImage, in rect: CGRect) {
        let object = image.object ?? writer.add(PDFWriter.Picture(width: image.width, height: image.height, jpeg: image.jpeg))
        image.object = object
        writer.draw(picture: object, in: rect)
    }

    func saveState() { writer.saveState() }
    func restoreState() { writer.restoreState() }
    func clip(to rect: CGRect) { writer.clip(rect) }
    func setLineCap(round: Bool) { writer.setLineCap(round: round) }
    func setLineJoin(round: Bool) { writer.setLineJoin(round: round) }

    func stroke(_ points: [CGPoint], ink: BookInk, width: CGFloat, dash: [CGFloat]) {
        writer.setStroke(self.ink(ink)); writer.setLineWidth(width); writer.setDash(dash); writer.strokePolyline(points)
    }

    func fillEllipse(in rect: CGRect, _ ink: BookInk) { writer.setFill(self.ink(ink)); writer.fillEllipse(rect) }

    func stroke(_ rect: CGRect, ink: BookInk, width: CGFloat) {
        writer.setStroke(self.ink(ink)); writer.setLineWidth(width); writer.setDash([]); writer.stroke(rect)
    }

    private func font(_ style: BookTextStyle) -> (TrueTypeFont, Int) { style.strong ? (bold, 1) : (regular, 0) }

    func suggestedHeight(_ value: String, _ style: BookTextStyle, width: CGFloat) -> CGFloat {
        let (font, _) = font(style)
        let lines = BookTextLayout.lines(value, from: 0, font: font, size: style.size, width: width)
        return BookTextLayout.height(lines: lines.count, font: font, style: style)
    }

    private struct Frame: BookTextFrame {
        let paint: () -> Void
        let visibleLength: Int
        let usedHeight: CGFloat
        let lineLengths: [Int]
        func draw() { paint() }
    }

    func frame(_ value: String, _ style: BookTextStyle, from offset: Int, in rect: CGRect) -> any BookTextFrame {
        let (font, index) = font(style)
        let lines = BookTextLayout.lines(value, from: offset, font: font, size: style.size, width: rect.width)
        var count = 0
        while count < lines.count && BookTextLayout.height(lines: count + 1, font: font, style: style) <= rect.height + 0.001 { count += 1 }
        let shown = Array(lines.prefix(count))
        let ascent = BookTextLayout.ascent(font: font, size: style.size)
        let advance = BookTextLayout.lineStep(font: font, size: style.size, spacing: style.spacing)
        let writer = self.writer
        return Frame(paint: {
            for (number, line) in shown.enumerated() {
                let baseline = rect.maxY - ascent - CGFloat(number) * advance
                writer.showGlyphs(line.glyphs, font: index, size: style.size, at: CGPoint(x: rect.minX, y: baseline), ink: Self.textInk)
            }
        }, visibleLength: shown.reduce(0) { $0 + $1.length }, usedHeight: BookTextLayout.height(lines: count, font: font, style: style),
                     lineLengths: shown.map(\.length))
    }

    func drawLine(_ value: String, _ style: BookTextStyle, at origin: CGPoint) -> CGFloat {
        let (font, index) = font(style)
        let line = BookTextLayout.line(value, font: font, size: style.size)
        writer.showGlyphs(line.glyphs, font: index, size: style.size, at: origin, ink: Self.textInk)
        return line.width
    }
}

/// Line breaking for the portable canvas: paragraphs at line breaks, wrapped at spaces (and
/// between Chinese or Japanese characters, as CoreText does); a word longer than the line is cut.
enum BookTextLayout {
    struct Line {
        /// UTF-16 units of the string this line takes, its spaces and line break included.
        let length: Int
        let glyphs: [PlacedGlyph]
        let width: CGFloat
    }

    /// CoreText's line is a whole number of points: ascent rounded, descent rounded up (Pretendard: 9 pt 12, 12 pt 14, 14 pt 17, 30 pt 37; measured on a Mac).
    static func ascent(font: TrueTypeFont, size: CGFloat) -> CGFloat {
        (CGFloat(font.ascender) * size / CGFloat(font.unitsPerEm)).rounded()
    }

    static func lineHeight(font: TrueTypeFont, size: CGFloat) -> CGFloat {
        let descent = (CGFloat(-font.descender) * size / CGFloat(font.unitsPerEm)).rounded(.up)
        let leading = (CGFloat(max(0, font.lineGap)) * size / CGFloat(font.unitsPerEm)).rounded(.up)
        return ascent(font: font, size: size) + descent + leading
    }

    /// The distance from one baseline to the next as CoreText sets it: the rounded ascent and descent (not the line's rounded
    /// height) plus the line spacing. For 9 pt Pretendard that is 9 + 2 + 4 = 15, where one line alone takes 12.
    static func lineStep(font: TrueTypeFont, size: CGFloat, spacing: CGFloat) -> CGFloat {
        let descent = (CGFloat(-font.descender) * size / CGFloat(font.unitsPerEm)).rounded()
        let leading = (CGFloat(max(0, font.lineGap)) * size / CGFloat(font.unitsPerEm)).rounded(.up)
        return ascent(font: font, size: size) + descent + leading + spacing
    }

    /// CoreText's frame height for `lines` lines (measured on the Mac over sizes 8 to 30 and spacings 0 to 8): every line before
    /// the last takes a `lineStep`, the last takes the rounded ascent and the exact descent, and the whole is rounded up.
    static func height(lines: Int, font: TrueTypeFont, style: BookTextStyle) -> CGFloat {
        guard lines > 0 else { return 0 }
        let descent = CGFloat(-font.descender) * style.size / CGFloat(font.unitsPerEm)
        let leading = (CGFloat(max(0, font.lineGap)) * style.size / CGFloat(font.unitsPerEm)).rounded(.up)
        return (CGFloat(lines - 1) * lineStep(font: font, size: style.size, spacing: style.spacing)
                + ascent(font: font, size: style.size) + descent + leading).rounded(.up)
    }

    private static func glyphs(_ character: Character, font: TrueTypeFont, size: CGFloat) -> ([PlacedGlyph], CGFloat) {
        if character == "\t" {
            let space = font.glyph(for: " ")
            return (Array(repeating: (space, " ", 0), count: 4), 4 * font.width(space, size: size))
        }
        var result: [PlacedGlyph] = []
        var width: CGFloat = 0
        for scalar in character.unicodeScalars {
            // Joiners and variation selectors shape the character; they print nothing of their own.
            if scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value) || (0xE0100...0xE01EF).contains(scalar.value) { continue }
            let glyph = font.glyph(for: scalar)
            result.append((glyph, scalar, 0))
            width += font.width(glyph, size: size)
        }
        return (result, width)
    }

    /// Closes up the glyphs of `placed` after `previous` as the font's kerning says; returns the width that changes by.
    static func kerned(_ placed: inout [PlacedGlyph], after previous: UInt16?, font: TrueTypeFont, size: CGFloat) -> CGFloat {
        var before = previous, change: CGFloat = 0
        for index in placed.indices {
            if let before {
                let kern = font.kern(before, placed[index].glyph)
                placed[index].kern = kern
                change += CGFloat(kern) * size / CGFloat(font.unitsPerEm)
            }
            before = placed[index].glyph
        }
        return change
    }

    /// Punctuation that stays with the character before it, and brackets that stay with the one after.
    private static func staysWithPrevious(_ character: Character) -> Bool { ",.;:!?)]}%…、。，．：；！？）］｝」』〉》”’»".contains(character) }
    private static func staysWithNext(_ character: Character) -> Bool { "([{「『〈《“‘«（［｛".contains(character) }
    /// A line may break between two characters where CoreText would: between CJK and Hangul characters, not before closing marks.
    private static func mayBreak(between last: Character, and character: Character) -> Bool {
        (breaksAround(character) || breaksAround(last)) && !staysWithPrevious(character) && !staysWithNext(last)
    }

    private static func breaksAround(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x1100...0x11FF, 0x2E80...0x2FDF, 0x3040...0x30FF, 0x3130...0x318F, 0x3400...0x4DBF, 0xAC00...0xD7AF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }

    static func line(_ value: String, font: TrueTypeFont, size: CGFloat) -> Line {
        var all: [PlacedGlyph] = []
        var width: CGFloat = 0
        for character in value where !character.isNewline {
            var (glyphs, advance) = glyphs(character, font: font, size: size)
            advance += kerned(&glyphs, after: all.last?.glyph, font: font, size: size)
            all += glyphs; width += advance
        }
        return Line(length: value.utf16.count, glyphs: all, width: width)
    }

    static func lines(_ value: String, from offset: Int, font: TrueTypeFont, size: CGFloat, width: CGFloat) -> [Line] {
        let utf16 = value.utf16
        guard offset < utf16.count, let start = utf16.index(utf16.startIndex, offsetBy: offset, limitedBy: utf16.endIndex),
              let from = start.samePosition(in: value) else { return [] }
        struct Piece { let character: Character; let glyphs: [PlacedGlyph]; let width: CGFloat; let units: Int }
        var result: [Line] = []
        var current: [Piece] = []
        var currentWidth: CGFloat = 0
        var lastBreak: Int?   // pieces before this index fit on the line when it breaks here
        var previous: UInt16?   // the glyph before the next piece, for kerning

        func finish(_ pieces: [Piece], newline: Int = 0) {
            var glyphs: [PlacedGlyph] = []
            var drawnWidth: CGFloat = 0
            // Trailing spaces hang past the edge and are not drawn.
            let drawn = pieces.reversed().drop { $0.character.isWhitespace }.reversed()
            for piece in drawn { glyphs += piece.glyphs; drawnWidth += piece.width }
            // A line starts clean: the pair across the break is not closed up.
            if !glyphs.isEmpty, glyphs[0].kern != 0 {
                drawnWidth -= CGFloat(glyphs[0].kern) * size / CGFloat(font.unitsPerEm)
                glyphs[0].kern = 0
            }
            result.append(Line(length: pieces.reduce(newline) { $0 + $1.units }, glyphs: glyphs, width: drawnWidth))
        }

        for character in value[from...] {
            if character.isNewline {
                finish(current, newline: character.utf16.count)
                current = []; currentWidth = 0; lastBreak = nil; previous = nil
                continue
            }
            var (glyphs, advance) = glyphs(character, font: font, size: size)
            advance += kerned(&glyphs, after: previous, font: font, size: size)
            previous = glyphs.last?.glyph ?? previous
            let piece = Piece(character: character, glyphs: glyphs, width: advance, units: character.utf16.count)
            if character.isWhitespace {
                current.append(piece); currentWidth += advance
                lastBreak = current.count
                continue
            }
            if currentWidth + advance > width && !current.isEmpty {
                if let last = current.last, mayBreak(between: last.character, and: character) { lastBreak = current.count }
                let cut = lastBreak ?? current.count
                let head = Array(current[..<cut])
                finish(head)
                current = Array(current[cut...])
                currentWidth = current.reduce(0) { $0 + $1.width }
                lastBreak = nil
            }
            if let last = current.last, mayBreak(between: last.character, and: character) || last.character == "-" {
                lastBreak = current.count
            }
            current.append(piece); currentWidth += advance
        }
        if !current.isEmpty { finish(current) }
        return result
    }
}
#endif
