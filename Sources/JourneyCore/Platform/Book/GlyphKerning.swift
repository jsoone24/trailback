import Foundation

/// A glyph and the pair adjustment (font units) that moves it closer to the glyph before it.
typealias PlacedGlyph = (glyph: UInt16, scalar: Unicode.Scalar, kern: Int)

/// The `kern` feature of a font's GPOS table (pair adjustments, formats 1 and 2), which CoreText applies to every
/// line it sets: a pair of glyphs may sit closer or further apart than their advances say.
final class GlyphKerning: @unchecked Sendable {
    private let bytes: [UInt8]
    /// Per lookup, the absolute offsets of its pair-adjustment subtables.
    private var lookups: [[Int]] = []
    private let lock = NSLock()
    private var known: [UInt32: Int] = [:]

    init(bytes: [UInt8], gpos: Int?) {
        self.bytes = bytes
        guard let gpos else { return }
        let featureList = gpos + u16(gpos + 6), lookupList = gpos + u16(gpos + 8)
        var wanted: [Int] = []
        for index in 0..<u16(featureList) {
            let record = featureList + 2 + 6 * index
            guard String(decoding: bytes[record..<min(record + 4, bytes.count)], as: UTF8.self) == "kern" else { continue }
            let feature = featureList + u16(record + 4)
            for slot in 0..<u16(feature + 2) {
                let lookup = u16(feature + 4 + 2 * slot)
                if !wanted.contains(lookup) { wanted.append(lookup) }
            }
        }
        for lookup in wanted where lookup < u16(lookupList) {
            let at = lookupList + u16(lookupList + 2 + 2 * lookup)
            let type = u16(at)
            var found: [Int] = []
            for slot in 0..<u16(at + 4) {
                var sub = at + u16(at + 6 + 2 * slot)
                if type == 9 {
                    guard u16(sub + 2) == 2 else { continue }
                    sub += u32(sub + 4)
                } else if type != 2 { continue }
                found.append(sub)
            }
            if !found.isEmpty { lookups.append(found) }
        }
    }

    var isEmpty: Bool { lookups.isEmpty }

    private func u16(_ at: Int) -> Int { at >= 0 && at + 1 < bytes.count ? Int(bytes[at]) << 8 | Int(bytes[at + 1]) : 0 }
    private func i16(_ at: Int) -> Int { Int(Int16(bitPattern: UInt16(u16(at)))) }
    private func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }

    /// Index of `glyph` in a coverage table, or nil.
    private func coverage(_ at: Int, _ glyph: Int) -> Int? {
        switch u16(at) {
        case 1:
            var low = 0, high = u16(at + 2) - 1
            while low <= high {
                let mid = (low + high) / 2, value = u16(at + 4 + 2 * mid)
                if value == glyph { return mid }
                if value < glyph { low = mid + 1 } else { high = mid - 1 }
            }
            return nil
        case 2:
            for range in 0..<u16(at + 2) {
                let record = at + 4 + 6 * range
                if glyph >= u16(record), glyph <= u16(record + 2) { return u16(record + 4) + glyph - u16(record) }
            }
            return nil
        default: return nil
        }
    }

    private func glyphClass(_ at: Int, _ glyph: Int) -> Int {
        switch u16(at) {
        case 1:
            let start = u16(at + 2), count = u16(at + 4)
            return glyph >= start && glyph < start + count ? u16(at + 6 + 2 * (glyph - start)) : 0
        case 2:
            for range in 0..<u16(at + 2) {
                let record = at + 4 + 6 * range
                if glyph >= u16(record), glyph <= u16(record + 2) { return u16(record + 4) }
            }
            return 0
        default: return 0
        }
    }

    private static func size(_ format: Int) -> Int { format.nonzeroBitCount * 2 }
    /// The first glyph's advance change (XAdvance, bit 2) in a value record at `at`, in font units.
    private func advance(_ at: Int, format: Int) -> Int { format & 4 == 0 ? 0 : i16(at + (format & 3).nonzeroBitCount * 2) }

    /// The change to the left glyph's advance when `right` follows it, in font units (usually negative).
    func pair(_ left: UInt16, _ right: UInt16) -> Int {
        guard !lookups.isEmpty else { return 0 }
        let key = UInt32(left) << 16 | UInt32(right)
        lock.lock(); defer { lock.unlock() }
        if let value = known[key] { return value }
        var total = 0
        for subtables in lookups {
            for sub in subtables {
                let format = u16(sub), vf1 = u16(sub + 4), vf2 = u16(sub + 6)
                guard let index = coverage(sub + u16(sub + 2), Int(left)) else { continue }
                if format == 1 {
                    let set = sub + u16(sub + 10 + 2 * index)
                    let record = 2 + Self.size(vf1) + Self.size(vf2)
                    var low = 0, high = u16(set) - 1
                    var hit: Int?
                    while low <= high {
                        let mid = (low + high) / 2, at = set + 2 + record * mid, second = u16(at)
                        if second == Int(right) { hit = advance(at + 2, format: vf1); break }
                        if second < Int(right) { low = mid + 1 } else { high = mid - 1 }
                    }
                    if let hit { total += hit; break }
                } else if format == 2 {
                    let first = glyphClass(sub + u16(sub + 8), Int(left)), second = glyphClass(sub + u16(sub + 10), Int(right))
                    let count2 = u16(sub + 14), record = Self.size(vf1) + Self.size(vf2)
                    total += advance(sub + 16 + record * (first * count2 + second), format: vf1)
                    break
                }
            }
        }
        known[key] = total
        return total
    }
}
