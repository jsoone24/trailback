import Foundation

/// A small PDF 1.4 writer for the book where Core Graphics' PDF context is missing: pages of
/// paths, rectangles, JPEG pictures and text in embedded TrueType fonts (Identity-H, subset to
/// the glyphs used, with a ToUnicode map so the text can be searched and copied).
final class PDFWriter {
    final class Font {
        let font: TrueTypeFont
        let resource: String
        var used: [UInt16: Unicode.Scalar] = [:]
        init(_ font: TrueTypeFont, resource: String) { self.font = font; self.resource = resource }
    }

    struct Picture {
        let width: Int
        let height: Int
        /// Baseline JPEG data (3 components).
        let jpeg: Data
    }

    private var objects: [Int: [UInt8]] = [:]
    private var nextObject = 1
    private var pageObjects: [Int] = []
    private var content: [UInt8] = []
    private var pictures: [(object: Int, name: String)] = []
    private var pagePictures: [String: Int] = [:]
    private var alphaStates: [String: Int] = [:]
    private var pageAlphas: Set<String> = []
    private var fontsUsedOnPage: Set<String> = []
    private let fonts: [Font]
    private let title: String
    private var finished = false
    private let pagesObject: Int
    private var bytesSoFar = 0

    let width: CGFloat
    let height: CGFloat

    init(width: CGFloat, height: CGFloat, title: String, fonts: [TrueTypeFont]) {
        self.width = width
        self.height = height
        self.title = title
        self.fonts = fonts.enumerated().map { Font($1, resource: "F\($0 + 1)") }
        pagesObject = 1
        nextObject = 2
    }

    /// About how large the file is so far, for the book's size limit.
    var byteCount: Int { bytesSoFar + content.count }

    func font(_ index: Int) -> Font { fonts[index] }

    private func reserve() -> Int { defer { nextObject += 1 }; return nextObject }

    private func store(_ object: Int, _ bytes: [UInt8]) {
        objects[object] = bytes
        bytesSoFar += bytes.count + 20
    }

    private static func number(_ value: CGFloat) -> String {
        let v = Double(value)
        if v == v.rounded() && abs(v) < 1e9 { return String(Int(v)) }
        var text = String(format: "%.3f", v)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    private func emit(_ line: String) { content += Array(line.utf8); content.append(0x0A) }

    // MARK: Pages

    func beginPage() {
        content = []
        pagePictures = [:]
        pageAlphas = []
        fontsUsedOnPage = []
    }

    func endPage() {
        let stream = reserve(), page = reserve()
        store(stream, Array("<< /Length \(content.count) >>\nstream\n".utf8) + content + Array("\nendstream".utf8))
        var resources = "<< /ProcSet [/PDF /Text /ImageC]"
        if !fontsUsedOnPage.isEmpty {
            resources += " /Font << " + fontsUsedOnPage.sorted().map { "/\($0) \(fontObject($0)) 0 R" }.joined(separator: " ") + " >>"
        }
        if !pagePictures.isEmpty {
            resources += " /XObject << " + pagePictures.sorted { $0.key < $1.key }.map { "/\($0.key) \($0.value) 0 R" }.joined(separator: " ") + " >>"
        }
        if !pageAlphas.isEmpty {
            resources += " /ExtGState << " + pageAlphas.sorted().map { "/\($0) \(alphaStates[$0]!) 0 R" }.joined(separator: " ") + " >>"
        }
        resources += " >>"
        store(page, Array("<< /Type /Page /Parent \(pagesObject) 0 R /MediaBox [0 0 \(Self.number(width)) \(Self.number(height))] /Resources \(resources) /Contents \(stream) 0 R >>".utf8))
        pageObjects.append(page)
        content = []
    }

    // Font objects are numbered when first used and written at the end, once their glyphs are known.
    private var fontObjects: [String: Int] = [:]
    private func fontObject(_ resource: String) -> Int {
        if let object = fontObjects[resource] { return object }
        let object = reserve()
        fontObjects[resource] = object
        return object
    }

    // MARK: Drawing

    enum Ink {
        case gray(CGFloat, alpha: CGFloat)
        case rgb(CGFloat, CGFloat, CGFloat, alpha: CGFloat)
        var alpha: CGFloat {
            switch self { case .gray(_, let a), .rgb(_, _, _, let a): return a }
        }
    }

    private func setAlpha(_ alpha: CGFloat) {
        let key = "A" + Self.number(alpha * 1000)
        if alphaStates[key] == nil {
            let object = reserve()
            store(object, Array("<< /Type /ExtGState /ca \(Self.number(alpha)) /CA \(Self.number(alpha)) >>".utf8))
            alphaStates[key] = object
        }
        pageAlphas.insert(key)
        emit("/\(key) gs")
    }

    func setFill(_ ink: Ink) {
        setAlpha(ink.alpha)
        switch ink {
        case .gray(let g, _): emit("\(Self.number(g)) g")
        case .rgb(let r, let g, let b, _): emit("\(Self.number(r)) \(Self.number(g)) \(Self.number(b)) rg")
        }
    }

    func setStroke(_ ink: Ink) {
        setAlpha(ink.alpha)
        switch ink {
        case .gray(let g, _): emit("\(Self.number(g)) G")
        case .rgb(let r, let g, let b, _): emit("\(Self.number(r)) \(Self.number(g)) \(Self.number(b)) RG")
        }
    }

    func saveState() { emit("q") }
    func restoreState() { emit("Q") }

    func clip(_ rect: CGRect) { emit("\(rectangle(rect)) re W n") }

    private func rectangle(_ rect: CGRect) -> String {
        "\(Self.number(rect.minX)) \(Self.number(rect.minY)) \(Self.number(rect.width)) \(Self.number(rect.height))"
    }

    func fill(_ rect: CGRect) { emit("\(rectangle(rect)) re f") }

    func stroke(_ rect: CGRect) { emit("\(rectangle(rect)) re S") }

    func setLineWidth(_ width: CGFloat) { emit("\(Self.number(width)) w") }
    func setLineCap(round: Bool) { emit(round ? "1 J" : "0 J") }
    func setLineJoin(round: Bool) { emit(round ? "1 j" : "0 j") }
    func setDash(_ lengths: [CGFloat]) { emit("[\(lengths.map(Self.number).joined(separator: " "))] 0 d") }

    func strokePolyline(_ points: [CGPoint]) {
        guard let first = points.first else { return }
        var path = "\(Self.number(first.x)) \(Self.number(first.y)) m"
        for point in points.dropFirst() { path += "\n\(Self.number(point.x)) \(Self.number(point.y)) l" }
        emit(path + "\nS")
    }

    func fillEllipse(_ rect: CGRect) {
        let k: CGFloat = 0.552_284_75
        let cx = rect.midX, cy = rect.midY, rx = rect.width / 2, ry = rect.height / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> String { "\(Self.number(x)) \(Self.number(y))" }
        emit("""
        \(p(cx + rx, cy)) m
        \(p(cx + rx, cy + ry * k)) \(p(cx + rx * k, cy + ry)) \(p(cx, cy + ry)) c
        \(p(cx - rx * k, cy + ry)) \(p(cx - rx, cy + ry * k)) \(p(cx - rx, cy)) c
        \(p(cx - rx, cy - ry * k)) \(p(cx - rx * k, cy - ry)) \(p(cx, cy - ry)) c
        \(p(cx + rx * k, cy - ry)) \(p(cx + rx, cy - ry * k)) \(p(cx + rx, cy)) c
        f
        """)
    }

    /// Adds a picture to the file once; draw it with `draw(_:in:)` as often as needed.
    func add(_ picture: Picture) -> Int {
        let object = reserve()
        var bytes = Array("<< /Type /XObject /Subtype /Image /Width \(picture.width) /Height \(picture.height) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(picture.jpeg.count) >>\nstream\n".utf8)
        bytes += picture.jpeg
        bytes += Array("\nendstream".utf8)
        store(object, bytes)
        pictures.append((object, "Im\(object)"))
        return object
    }

    func draw(picture object: Int, in rect: CGRect) {
        let name = "Im\(object)"
        pagePictures[name] = object
        emit("q \(Self.number(rect.width)) 0 0 \(Self.number(rect.height)) \(Self.number(rect.minX)) \(Self.number(rect.minY)) cm /\(name) Do Q")
    }

    /// Glyphs already laid out, drawn from a baseline origin.
    func showGlyphs(_ glyphs: [PlacedGlyph], font index: Int, size: CGFloat, at origin: CGPoint, ink: Ink) {
        guard !glyphs.isEmpty else { return }
        let font = fonts[index]
        fontsUsedOnPage.insert(font.resource)
        _ = fontObject(font.resource)
        var hex = ""
        var kerned = false
        var array = ""
        for item in glyphs {
            if font.used[item.glyph] == nil { font.used[item.glyph] = item.scalar }
            if item.kern != 0, !hex.isEmpty {
                // A pair the font closes up: text space moves back by that much (thousandths of the text size).
                array += "<\(hex)> \(Self.number(-CGFloat(item.kern) * 1000 / CGFloat(font.font.unitsPerEm))) "
                hex = ""; kerned = true
            }
            hex += String(format: "%04X", item.glyph)
        }
        setFill(ink)
        let shown = kerned ? "[\(array)<\(hex)>] TJ" : "<\(hex)> Tj"
        emit("BT /\(font.resource) \(Self.number(size)) Tf 1 0 0 1 \(Self.number(origin.x)) \(Self.number(origin.y)) Tm \(shown) ET")
    }

    // MARK: Finish

    func finish() -> Data {
        guard !finished else { return Data() }
        finished = true
        for font in fonts {
            guard let object = fontObjects[font.resource] else { continue }
            writeFont(font, object: object)
        }
        store(pagesObject, Array("<< /Type /Pages /Kids [\(pageObjects.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pageObjects.count) >>".utf8))
        let catalog = reserve(), info = reserve()
        store(catalog, Array("<< /Type /Catalog /Pages \(pagesObject) 0 R >>".utf8))
        store(info, Array("<< /Title \(Self.textString(title)) /Creator (Trailback) /Producer (Trailback) >>".utf8))
        var output = Array("%PDF-1.4\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        var offsets = [Int](repeating: 0, count: nextObject)
        for object in 1..<nextObject {
            guard let bytes = objects[object] else { continue }
            offsets[object] = output.count
            output += Array("\(object) 0 obj\n".utf8) + bytes + Array("\nendobj\n".utf8)
        }
        let xref = output.count
        var table = "xref\n0 \(nextObject)\n0000000000 65535 f \n"
        for object in 1..<nextObject {
            table += objects[object] == nil ? "0000000000 65535 f \n" : String(format: "%010d 00000 n \n", offsets[object])
        }
        output += Array(table.utf8)
        output += Array("trailer\n<< /Size \(nextObject) /Root \(catalog) 0 R /Info \(info) 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return Data(output)
    }

    /// A PDF text string: UTF-16BE with a byte-order mark, as hex.
    private static func textString(_ value: String) -> String {
        "<FEFF" + value.utf16.map { String(format: "%04X", $0) }.joined() + ">"
    }

    private func writeFont(_ font: Font, object: Int) {
        let ttf = font.font
        let scale = 1000 / Double(ttf.unitsPerEm)
        func em(_ value: Int) -> Int { Int((Double(value) * scale).rounded()) }
        let subsetTag = "TRLBK" + String(UnicodeScalar(UInt8(65 + object % 26)))
        let name = "\(subsetTag)+\(ttf.postScriptName)"
        let file = reserve(), descriptor = reserve(), cid = reserve(), unicode = reserve()
        let bytes = ttf.subset(Set(font.used.keys))
        store(file, Array("<< /Length \(bytes.count) /Length1 \(bytes.count) >>\nstream\n".utf8) + bytes + Array("\nendstream".utf8))
        let box = ttf.boundingBox
        store(descriptor, Array("<< /Type /FontDescriptor /FontName /\(name) /Flags 32 /FontBBox [\(em(box.0)) \(em(box.1)) \(em(box.2)) \(em(box.3))] /ItalicAngle 0 /Ascent \(em(ttf.ascender)) /Descent \(em(ttf.descender)) /CapHeight \(em(ttf.capHeight)) /StemV 80 /FontFile2 \(file) 0 R >>".utf8))
        let widths = font.used.keys.sorted().map { "\($0) [\(em(ttf.advance($0)))]" }.joined(separator: " ")
        store(cid, Array("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /\(name) /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor \(descriptor) 0 R /W [\(widths)] /DW 1000 /CIDToGIDMap /Identity >>".utf8))
        var cmap = """
        /CIDInit /ProcSet findresource begin
        12 dict begin
        begincmap
        /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
        /CMapName /Adobe-Identity-UCS def
        /CMapType 2 def
        1 begincodespacerange
        <0000> <FFFF>
        endcodespacerange

        """
        let pairs = font.used.sorted { $0.key < $1.key }
        var start = 0
        while start < pairs.count {
            let chunk = pairs[start..<min(pairs.count, start + 100)]
            cmap += "\(chunk.count) beginbfchar\n"
            for (glyph, scalar) in chunk {
                let units = String(Character(scalar)).utf16.map { String(format: "%04X", $0) }.joined()
                cmap += String(format: "<%04X>", glyph) + " <\(units)>\n"
            }
            cmap += "endbfchar\n"
            start += 100
        }
        cmap += "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend"
        let cmapBytes = Array(cmap.utf8)
        store(unicode, Array("<< /Length \(cmapBytes.count) >>\nstream\n".utf8) + cmapBytes + Array("\nendstream".utf8))
        store(object, Array("<< /Type /Font /Subtype /Type0 /BaseFont /\(name) /Encoding /Identity-H /DescendantFonts [\(cid) 0 R] /ToUnicode \(unicode) 0 R >>".utf8))
    }
}
