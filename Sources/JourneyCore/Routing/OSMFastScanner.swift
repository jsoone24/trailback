import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Reads ordinary OSM XML bytes straight into an `OSMReader`, without the objects `XMLParser` makes for
/// every element and attribute (the part of a road area's parse that took nearly all of its time).
///
/// It reads only what it is sure `XMLParser` reads the same way: UTF-8 bytes, one root element, elements
/// whose attributes are quoted and not repeated, the five named references and numeric references to
/// characters XML allows, and text between elements that is blank. At the first thing else (a comment,
/// CDATA, a DTD, a different encoding, a control character, an unknown reference, a mismatched end tag, a
/// rule of the file the reader broke) it returns false, and the caller reads the whole file again with
/// `XMLParser`, which also makes every error message.
enum OSMFastScanner {
    static func scan(_ data: Data, into reader: OSMReader) -> Bool {
        data.withUnsafeBytes { raw in
            var scanner = Scanner(bytes: raw.bindMemory(to: UInt8.self), reader: reader)
            return scanner.run()
        }
    }

    /// Reads the file in pieces side by side, each into its own reader, and puts the readers together in
    /// file order; nil when it cannot (a small file, a piece it does not read, an ID or a count the whole
    /// file would refuse), and the caller then reads the file one piece as before. Pieces start at a `<node`,
    /// `<way` or `<relation` tag and each must end with only the root element open, so together they make
    /// exactly the calls one reader would get from the whole file.
    static func scanParts(_ data: Data, includeTransportWays: Bool, width: Int) -> OSMReader? {
        let pieces = min(width * 4, data.count / (1 << 20))
        guard width > 1, pieces >= 2 else { return nil }
        return data.withUnsafeBytes { raw -> OSMReader? in
            let whole = raw.bindMemory(to: UInt8.self)
            guard let base = whole.baseAddress else { return nil }
            let count = whole.count
            let names: [[UInt8]] = [Array("node".utf8), Array("way".utf8), Array("relation".utf8)]
            func startsElement(at index: Int) -> Bool {
                guard whole[index] == 0x3C else { return false }
                for name in names where index + 1 + name.count < count
                    && memcmp(base + index + 1, name, name.count) == 0 {
                    let after = whole[index + 1 + name.count]
                    if after == 0x20 || after == 0x0A || after == 0x09 || after == 0x0D || after == 0x3E || after == 0x2F { return true }
                }
                return false
            }
            var cuts = [0]
            for piece in 1..<pieces {
                var at = max(piece * count / pieces, cuts[cuts.count - 1] + 1)
                while at < count, !startsElement(at: at) {
                    guard let next = memchr(base + at + 1, 0x3C, count - at - 1) else { at = count; break }
                    at = base.distance(to: next.assumingMemoryBound(to: UInt8.self))
                }
                guard at < count else { break }
                cuts.append(at)
            }
            guard cuts.count >= 2 else { return nil }
            let ranges = cuts.indices.map { cuts[$0]..<($0 + 1 < cuts.count ? cuts[$0 + 1] : count) }
            guard let readers = try? ParallelWork.orderedMap(Array(ranges.indices), width: width, observesTask: false, { index -> OSMReader? in
                let reader = OSMReader(includeTransportWays: includeTransportWays, insideRoot: index > 0)
                var scanner = Scanner(bytes: UnsafeBufferPointer(rebasing: whole[ranges[index]]), reader: reader)
                let part: Scanner.Part = index == 0 ? .first : index == ranges.count - 1 ? .last : .middle
                return scanner.run(part) ? reader : nil
            }) else { return nil }
            var parts: [OSMReader] = []
            for reader in readers { guard let reader else { return nil }; parts.append(reader) }
            return OSMReader.joined(parts, includeTransportWays: includeTransportWays)
        }
    }

    private struct Attribute {
        let name: Range<Int>
        let value: Range<Int>
        /// The value with its references replaced, when it had any.
        let decoded: String?
    }

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        let reader: OSMReader
        var position = 0
        var attributes: [Attribute] = []
        var open: [Range<Int>] = []

        /// The XML declarations `XMLParser` reads as UTF-8, version 1.0, spelled with one kind of quote and single spaces.
        /// Keywords and `yes`/`no` are case-sensitive in libxml2; only the encoding name may differ in case.
        static let readableDeclarations: Set<String> = {
            var all = Set<String>()
            for quote in ["\"", "'"] {
                for encoding in ["", " encoding=\(quote)utf-8\(quote)", " encoding=\(quote)UTF-8\(quote)"] {
                    for standalone in ["", " standalone=\(quote)yes\(quote)", " standalone=\(quote)no\(quote)"] {
                        all.insert("xml version=\(quote)1.0\(quote)\(encoding)\(standalone)")
                    }
                }
            }
            return all
        }()

        /// libxml2 refuses names over 50,000 bytes, values near 10 MB and deep nesting; the scanner stays well inside
        /// (real OSM nests three levels with short names) and leaves anything larger to `XMLParser`.
        static let longestName = 10_000, longestValue = 1_000_000, deepest = 64

        init(bytes: UnsafeBufferPointer<UInt8>, reader: OSMReader) { self.bytes = bytes; self.reader = reader }

        private func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x09 || byte == 0x0D }
        private mutating func skipSpaces() -> Bool {
            let start = position
            while position < bytes.count, isSpace(bytes[position]) { position += 1 }
            return position > start
        }
        private func text(_ range: Range<Int>) -> String {
            String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
        }

        /// A name of ASCII letters, digits and `_:.-`, starting with a letter, `_` or `:`.
        private mutating func scanName() -> Range<Int>? {
            let start = position
            guard position < bytes.count else { return nil }
            let first = bytes[position]
            guard (first >= 0x61 && first <= 0x7A) || (first >= 0x41 && first <= 0x5A) || first == 0x5F || first == 0x3A else { return nil }
            position += 1
            while position < bytes.count {
                let byte = bytes[position]
                guard (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x30 && byte <= 0x39)
                    || byte == 0x5F || byte == 0x3A || byte == 0x2E || byte == 0x2D else { break }
                position += 1
            }
            guard position - start <= Self.longestName else { return nil }
            return start..<position
        }

        private func same(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
            a.count == b.count && memcmp(bytes.baseAddress! + a.lowerBound, bytes.baseAddress! + b.lowerBound, a.count) == 0
        }

        /// Which piece of the file the bytes are: all of it; its start, which must end with only the root
        /// element open; a middle piece inside the root; or the end, which closes the root.
        enum Part { case whole, first, middle, last }

        mutating func run(_ part: Part = .whole) -> Bool {
            let count = bytes.count
            guard count > 0, let base = bytes.baseAddress else { return false }
            if count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { position = 3 }
            let first = position
            // In a middle or last piece the root element opened before the bytes start.
            var rootOpen = part == .middle || part == .last
            var rootSeen = rootOpen
            while position < count {
                let byte = bytes[position]
                if byte != 0x3C {
                    // Text between elements. Outside the root only blank text is allowed. Inside an element the reader
                    // ignores text (Overpass writes a `<note>`), so it is skipped if `XMLParser` would take it as is:
                    // no reference, no control character, no `]]>`, no U+FFFE or U+FFFF.
                    if isSpace(byte) { position += 1; continue }
                    guard !open.isEmpty || rootOpen else { return false }
                    while position < count, bytes[position] != 0x3C {
                        let x = bytes[position]
                        if x == 0x26 || (x < 0x20 && !isSpace(x)) { return false }
                        if x == 0x5D, position + 2 < count, bytes[position + 1] == 0x5D, bytes[position + 2] == 0x3E { return false }
                        if x == 0xEF, position + 2 < count, bytes[position + 1] == 0xBF, bytes[position + 2] == 0xBE || bytes[position + 2] == 0xBF { return false }
                        position += 1
                    }
                    continue
                }
                let opening = position
                position += 1
                guard position < count else { return false }
                switch bytes[position] {
                case 0x2F:
                    position += 1
                    guard let name = scanName() else { return false }
                    if open.isEmpty {
                        guard rootOpen, name.count == 3, memcmp(base + name.lowerBound, "osm", 3) == 0 else { return false }
                        rootOpen = false
                    } else {
                        guard let expected = open.popLast(), same(name, expected) else { return false }
                    }
                    _ = skipSpaces()
                    guard position < count, bytes[position] == 0x3E else { return false }
                    position += 1
                    reader.end(text(name))
                    if reader.stopped { return false }
                case 0x3F:
                    // Only the XML declaration at the very start, and only one `XMLParser` reads as UTF-8, version 1.
                    guard opening == first, !rootSeen else { return false }
                    var end = position + 1
                    while end + 1 < count, !(bytes[end] == 0x3F && bytes[end + 1] == 0x3E) { end += 1 }
                    guard end + 1 < count else { return false }
                    guard Self.readableDeclarations.contains(text((position + 1)..<end)) else { return false }
                    position = end + 2
                case 0x21:
                    return false
                default:
                    guard let name = scanName() else { return false }
                    if open.isEmpty, !rootOpen { guard !rootSeen else { return false }; rootSeen = true }
                    attributes.removeAll(keepingCapacity: true)
                    var selfClosing = false
                    while true {
                        let spaced = skipSpaces()
                        guard position < count else { return false }
                        if bytes[position] == 0x3E { position += 1; break }
                        if bytes[position] == 0x2F {
                            guard position + 1 < count, bytes[position + 1] == 0x3E else { return false }
                            position += 2; selfClosing = true; break
                        }
                        guard spaced, let attributeName = scanName() else { return false }
                        _ = skipSpaces()
                        guard position < count, bytes[position] == 0x3D else { return false }
                        position += 1
                        _ = skipSpaces()
                        guard position < count, bytes[position] == 0x22 || bytes[position] == 0x27 else { return false }
                        let quote = bytes[position]
                        position += 1
                        let start = position
                        var special = false
                        while position < count, bytes[position] != quote {
                            let x = bytes[position]
                            if x < 0x20 || x == 0x3C { return false }
                            if x == 0x26 || x == 0xEF { special = true }
                            position += 1
                        }
                        guard position < count else { return false }
                        let value = start..<position
                        guard value.count <= Self.longestValue else { return false }
                        position += 1
                        var decoded: String?
                        if special { guard let replaced = decode(value) else { return false }; decoded = replaced }
                        if attributes.contains(where: { same($0.name, attributeName) }) { return false }
                        attributes.append(Attribute(name: attributeName, value: value, decoded: decoded))
                    }
                    let found = attributes
                    reader.begin(text(name)) { key in
                        for attribute in found where attribute.name.count == key.utf8.count
                            && key.utf8.withContiguousStorageIfAvailable({ memcmp($0.baseAddress!, base + attribute.name.lowerBound, $0.count) == 0 }) == true {
                            return attribute.decoded ?? String(decoding: UnsafeBufferPointer(rebasing: self.bytes[attribute.value]), as: UTF8.self)
                        }
                        return nil
                    }
                    if reader.stopped { return false }
                    if selfClosing { reader.end(text(name)); if reader.stopped { return false } } else {
                        open.append(name)
                        if open.count + (rootOpen ? 1 : 0) > Self.deepest { return false }
                    }
                }
            }
            guard reader.failure == nil else { return false }
            switch part {
            case .whole: return open.isEmpty && rootSeen && reader.validRoot
            case .first: return open.count == 1 && reader.validRoot
            case .middle: return open.isEmpty && rootOpen
            case .last: return open.isEmpty && !rootOpen
            }
        }

        /// The value with its references replaced; nil for a reference `XMLParser` would not take (an unknown
        /// name, a number that is not an XML character) or a character XML does not allow.
        private func decode(_ range: Range<Int>) -> String? {
            var out: [UInt8] = []
            out.reserveCapacity(range.count)
            var at = range.lowerBound
            while at < range.upperBound {
                let byte = bytes[at]
                if byte == 0x26 {
                    var end = at + 1
                    while end < range.upperBound, bytes[end] != 0x3B, end - at <= 10 { end += 1 }
                    guard end < range.upperBound, bytes[end] == 0x3B, end > at + 1 else { return nil }
                    let name = Array(bytes[(at + 1)..<end])
                    switch name {
                    case Array("amp".utf8): out.append(0x26)
                    case Array("lt".utf8): out.append(0x3C)
                    case Array("gt".utf8): out.append(0x3E)
                    case Array("quot".utf8): out.append(0x22)
                    case Array("apos".utf8): out.append(0x27)
                    default:
                        guard name.first == 0x23, name.count >= 2 else { return nil }
                        let hex = name[1] == 0x78
                        let digits = name.dropFirst(hex ? 2 : 1)
                        guard !digits.isEmpty else { return nil }
                        var scalar: UInt32 = 0
                        for digit in digits {
                            let value: UInt32
                            switch digit {
                            case 0x30...0x39: value = UInt32(digit - 0x30)
                            case 0x61...0x66 where hex: value = UInt32(digit - 0x61 + 10)
                            case 0x41...0x46 where hex: value = UInt32(digit - 0x41 + 10)
                            default: return nil
                            }
                            scalar = scalar * (hex ? 16 : 10) + value
                            if scalar > 0x10FFFF { return nil }
                        }
                        let allowed = scalar == 0x9 || scalar == 0xA || scalar == 0xD || (0x20...0xD7FF).contains(scalar)
                            || (0xE000...0xFFFD).contains(scalar) || (0x10000...0x10FFFF).contains(scalar)
                        guard allowed, scalar != 0xFEFF, let character = Unicode.Scalar(scalar) else { return nil }
                        out.append(contentsOf: Array(String(Character(character)).utf8))
                    }
                    at = end + 1
                } else {
                    if byte == 0xEF, at + 2 < range.upperBound, bytes[at + 1] == 0xBF, bytes[at + 2] == 0xBE || bytes[at + 2] == 0xBF { return nil }
                    // Foundation drops a leading U+FEFF from an attribute value; the scanner does not imitate that.
                    if byte == 0xEF, at + 2 < range.upperBound, bytes[at + 1] == 0xBB, bytes[at + 2] == 0xBF { return nil }
                    out.append(byte)
                    at += 1
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
