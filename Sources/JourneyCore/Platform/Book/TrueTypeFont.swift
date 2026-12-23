import Foundation

/// A TrueType (glyf) font read just enough to set text in a PDF where CoreText is missing:
/// character to glyph, advance widths, vertical metrics, and a subset of the font that keeps
/// only the glyphs a document used (glyph IDs unchanged, so text can use Identity-H).
final class TrueTypeFont {
    enum Failure: Error { case unreadable }

    let data: [UInt8]
    let postScriptName: String
    let unitsPerEm: Int
    let ascender: Int
    let descender: Int
    let lineGap: Int
    let boundingBox: (Int, Int, Int, Int)
    let capHeight: Int
    let glyphCount: Int
    private let tables: [String: (offset: Int, length: Int)]
    private let advances: [UInt16]
    private let longLocaOffsets: Bool
    private var cmap: [UInt32: UInt16] = [:]
    let kerning: GlyphKerning

    convenience init(url: URL) throws {
        guard let bytes = try? [UInt8](Data(contentsOf: url)) else { throw Failure.unreadable }
        try self.init(bytes: bytes)
    }

    init(bytes: [UInt8]) throws {
        data = bytes
        func u16(_ at: Int) -> Int { at + 1 < bytes.count ? Int(bytes[at]) << 8 | Int(bytes[at + 1]) : 0 }
        func i16(_ at: Int) -> Int { Int(Int16(bitPattern: UInt16(u16(at)))) }
        func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
        guard bytes.count > 12, u32(0) == 0x0001_0000 || u32(0) == 0x7472_7565 else { throw Failure.unreadable }
        var found: [String: (Int, Int)] = [:]
        for index in 0..<u16(4) {
            let record = 12 + 16 * index
            guard record + 16 <= bytes.count else { throw Failure.unreadable }
            let tag = String(decoding: bytes[record..<(record + 4)], as: UTF8.self)
            let offset = u32(record + 8), length = u32(record + 12)
            guard offset >= 0, length >= 0, offset + length <= bytes.count else { throw Failure.unreadable }
            found[tag] = (offset, length)
        }
        tables = found
        guard let head = found["head"], let hhea = found["hhea"], let maxp = found["maxp"], let hmtx = found["hmtx"],
              found["glyf"] != nil, found["loca"] != nil, let cmapTable = found["cmap"] else { throw Failure.unreadable }
        unitsPerEm = max(16, u16(head.0 + 18))
        boundingBox = (i16(head.0 + 36), i16(head.0 + 38), i16(head.0 + 40), i16(head.0 + 42))
        longLocaOffsets = i16(head.0 + 50) == 1
        ascender = i16(hhea.0 + 4)
        descender = i16(hhea.0 + 6)
        lineGap = i16(hhea.0 + 8)
        let metricCount = u16(hhea.0 + 34)
        glyphCount = u16(maxp.0 + 4)
        var widths = [UInt16](repeating: 0, count: glyphCount)
        var last: UInt16 = 0
        for glyph in 0..<glyphCount {
            if glyph < metricCount { last = UInt16(u16(hmtx.0 + 4 * glyph)) }
            widths[glyph] = last
        }
        advances = widths
        if let os2 = found["OS/2"], os2.1 >= 90, u16(os2.0) >= 2 { capHeight = i16(os2.0 + 88) } else { capHeight = ascender }
        var name = "Font"
        if let table = found["name"] {
            let count = u16(table.0 + 2), strings = table.0 + u16(table.0 + 4)
            for index in 0..<count {
                let record = table.0 + 6 + 12 * index
                guard u16(record + 6) == 6 else { continue }
                let platform = u16(record), length = u16(record + 8), offset = strings + u16(record + 10)
                guard offset + length <= bytes.count else { continue }
                let raw = bytes[offset..<(offset + length)]
                name = platform == 1 ? String(decoding: raw, as: UTF8.self)
                    : String(decoding: stride(from: raw.startIndex, to: raw.endIndex - 1, by: 2).map { UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]) }, as: UTF16.self)
                if platform == 3 || platform == 0 { break }
            }
        }
        postScriptName = String(name.unicodeScalars.filter { $0.isASCII && $0.value > 32 && !"[](){}<>/%".unicodeScalars.contains($0) })
        cmap = Self.readCmap(bytes, table: cmapTable.0)
        kerning = GlyphKerning(bytes: bytes, gpos: found["GPOS"]?.0)
    }

    private static func readCmap(_ b: [UInt8], table: Int) -> [UInt32: UInt16] {
        func u16(_ at: Int) -> Int { at + 1 < b.count ? Int(b[at]) << 8 | Int(b[at + 1]) : 0 }
        func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
        var best: (format: Int, offset: Int)?
        for index in 0..<u16(table + 2) {
            let record = table + 4 + 8 * index
            let platform = u16(record), encoding = u16(record + 2), offset = table + u32(record + 4)
            let format = u16(offset)
            let unicode = platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10))
            guard unicode, format == 4 || format == 12 else { continue }
            if best == nil || (format == 12 && best!.format == 4) { best = (format, offset) }
        }
        guard let best else { return [:] }
        var map: [UInt32: UInt16] = [:]
        if best.format == 12 {
            let groups = u32(best.offset + 12)
            for group in 0..<groups {
                let at = best.offset + 16 + 12 * group
                let start = u32(at), end = u32(at + 4), glyph = u32(at + 8)
                guard end >= start, end - start < 0x11_0000 else { continue }
                for code in start...end { map[UInt32(code)] = UInt16(truncatingIfNeeded: glyph + code - start) }
            }
        } else {
            let segments = u16(best.offset + 6) / 2
            let ends = best.offset + 14, starts = ends + 2 * segments + 2, deltas = starts + 2 * segments, ranges = deltas + 2 * segments
            for segment in 0..<segments {
                let start = u16(starts + 2 * segment), end = u16(ends + 2 * segment)
                let delta = u16(deltas + 2 * segment), rangeOffset = u16(ranges + 2 * segment)
                guard start <= end, start != 0xFFFF else { continue }
                for code in start...end {
                    var glyph: Int
                    if rangeOffset == 0 {
                        glyph = (code + delta) & 0xFFFF
                    } else {
                        let at = ranges + 2 * segment + rangeOffset + 2 * (code - start)
                        glyph = u16(at)
                        if glyph != 0 { glyph = (glyph + delta) & 0xFFFF }
                    }
                    if glyph != 0 { map[UInt32(code)] = UInt16(glyph) }
                }
            }
        }
        return map
    }

    func glyph(for scalar: Unicode.Scalar) -> UInt16 { cmap[scalar.value] ?? 0 }

    /// Advance in font units.
    func advance(_ glyph: UInt16) -> Int { Int(glyph) < advances.count ? Int(advances[Int(glyph)]) : 0 }

    /// How much closer `right` sits after `left`, in font units (GPOS kerning; 0 for none).
    func kern(_ left: UInt16, _ right: UInt16) -> Int { kerning.pair(left, right) }

    /// Advance of `glyph` at `size` points.
    func width(_ glyph: UInt16, size: CGFloat) -> CGFloat { CGFloat(advance(glyph)) * size / CGFloat(unitsPerEm) }

    // MARK: Subset

    /// The font with only `used` glyphs (and .notdef and composite parts) left in `glyf`; every
    /// glyph keeps its ID. Tables a PDF reader does not need for embedded TrueType are left out.
    func subset(_ used: Set<UInt16>) -> [UInt8] {
        guard let glyf = tables["glyf"], let loca = tables["loca"] else { return data }
        func u16(_ at: Int) -> Int { Int(data[at]) << 8 | Int(data[at + 1]) }
        func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
        func location(_ glyph: Int) -> Int { longLocaOffsets ? u32(loca.offset + 4 * glyph) : 2 * u16(loca.offset + 2 * glyph) }
        func range(_ glyph: Int) -> Range<Int> {
            guard glyph >= 0, glyph < glyphCount else { return 0..<0 }
            let start = location(glyph), end = location(glyph + 1)
            guard start <= end, glyf.offset + end <= glyf.offset + glyf.length else { return 0..<0 }
            return (glyf.offset + start)..<(glyf.offset + end)
        }
        var keep = used.union([0])
        var pending = Array(keep)
        while let glyph = pending.popLast() {
            let bytes = range(Int(glyph))
            guard bytes.count >= 10, Int16(bitPattern: UInt16(u16(bytes.lowerBound))) < 0 else { continue }
            var at = bytes.lowerBound + 10
            while at + 4 <= bytes.upperBound {
                let flags = u16(at), component = UInt16(u16(at + 2))
                if keep.insert(component).inserted { pending.append(component) }
                at += 4 + (flags & 0x0001 != 0 ? 4 : 2)
                if flags & 0x0008 != 0 { at += 2 } else if flags & 0x0040 != 0 { at += 4 } else if flags & 0x0080 != 0 { at += 8 }
                if flags & 0x0020 == 0 { break }
            }
        }
        var newGlyf: [UInt8] = [], newLoca: [UInt8] = []
        func putLoca(_ value: Int) {
            newLoca += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }
        for glyph in 0..<glyphCount {
            putLoca(newGlyf.count)
            if keep.contains(UInt16(glyph)) {
                newGlyf += data[range(glyph)]
                while newGlyf.count % 4 != 0 { newGlyf.append(0) }
            }
        }
        putLoca(newGlyf.count)
        var output: [(String, [UInt8])] = []
        for tag in ["OS/2", "cmap", "cvt ", "fpgm", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "name", "prep"] {
            switch tag {
            case "glyf": output.append((tag, newGlyf))
            case "loca": output.append((tag, newLoca))
            case "head":
                guard let head = tables["head"] else { continue }
                var bytes = Array(data[head.offset..<(head.offset + head.length)])
                bytes[8] = 0; bytes[9] = 0; bytes[10] = 0; bytes[11] = 0   // checkSumAdjustment
                bytes[50] = 0; bytes[51] = 1                             // long loca
                output.append((tag, bytes))
            default:
                guard let table = tables[tag] else { continue }
                output.append((tag, Array(data[table.offset..<(table.offset + table.length)])))
            }
        }
        return Self.assemble(output)
    }

    private static func assemble(_ tables: [(String, [UInt8])]) -> [UInt8] {
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func checksum(_ bytes: [UInt8]) -> Int {
            var sum: UInt32 = 0
            var index = 0
            while index < bytes.count {
                var word: UInt32 = 0
                for k in 0..<4 { word = word << 8 | UInt32(index + k < bytes.count ? bytes[index + k] : 0) }
                sum = sum &+ word
                index += 4
            }
            return Int(sum)
        }
        let count = tables.count
        var power = 1, log = 0
        while power * 2 <= count { power *= 2; log += 1 }
        var header = be32(0x0001_0000) + be16(count) + be16(power * 16) + be16(log) + be16(count * 16 - power * 16)
        var body: [UInt8] = []
        var offset = 12 + 16 * count
        for (tag, bytes) in tables {
            header += Array(tag.utf8) + be32(checksum(bytes)) + be32(offset) + be32(bytes.count)
            var padded = bytes
            while padded.count % 4 != 0 { padded.append(0) }
            body += padded
            offset += padded.count
        }
        return header + body
    }
}
