import Foundation

/// Inline Markdown the way `AttributedString(markdown:)` reads a memo line with
/// `.inlineOnlyPreservingWhitespace`: emphasis, strong, strikethrough, code spans,
/// links, images (as links), autolinks, escapes and entities; every space and line
/// break is kept as typed. Used where Apple's Markdown parser is missing (Windows,
/// Linux); the Mac keeps Apple's. Built on every platform so the Mac tests can
/// hold the two side by side.
enum InlineMarkdown {
    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let emphasized = Style(rawValue: 1 << 0)
        static let stronglyEmphasized = Style(rawValue: 1 << 1)
        static let code = Style(rawValue: 1 << 2)
        static let strikethrough = Style(rawValue: 1 << 3)
    }

    /// One stretch of text with the same look and link.
    struct Run: Equatable, Sendable {
        var text: String
        var style: Style
        var link: String?
        var isImage: Bool
    }

    static func runs(_ source: String) -> [Run] {
        var parser = Parser(Array(source))
        let nodes = parser.inlines(0, parser.chars.count)
        var runs: [Run] = []
        flatten(nodes, style: [], link: nil, image: false, into: &runs)
        return runs
    }

    // MARK: - Tree

    indirect enum Node {
        case text(String)
        case code(String)
        case styled(Style, [Node])
        case link(String, image: Bool, [Node])
    }

    /// Walks the tree the way Apple's conversion does: entering a style adds it and leaving removes
    /// it, even when an outer node of the same style is still open. So "*a *b* c*" reads as
    /// "a b" emphasized and " c" plain, exactly as `AttributedString(markdown:)` gives it.
    static func flatten(_ nodes: [Node], style: Style, link: String?, image: Bool, into runs: inout [Run]) {
        var current = style
        walk(nodes, style: &current, link: link, image: image, into: &runs)
    }

    static func walk(_ nodes: [Node], style: inout Style, link: String?, image: Bool, into runs: inout [Run]) {
        for node in nodes {
            switch node {
            case .text(let text): append(text, style, link, image, &runs)
            case .code(let text): append(text, style.union(.code), link, image, &runs)
            case .styled(let added, let children):
                style.formUnion(added)
                walk(children, style: &style, link: link, image: image, into: &runs)
                style.subtract(added)
            case .link(let target, let isImage, let children):
                // A link inside an image's text keeps the image's target, as Apple's does.
                // An empty target ("[a]()") gives no URL, so the words stay plain.
                walk(children, style: &style, link: link ?? (target.isEmpty ? nil : target), image: image || isImage, into: &runs)
            }
        }
    }

    static func append(_ text: String, _ style: Style, _ link: String?, _ image: Bool, _ runs: inout [Run]) {
        guard !text.isEmpty else { return }
        if var last = runs.last, last.style == style, last.link == link, last.isImage == image {
            last.text += text
            runs[runs.count - 1] = last
        } else {
            runs.append(Run(text: text, style: style, link: link, isImage: image))
        }
    }

    // MARK: - Parser

    final class Delimiter {
        let character: Character
        var count: Int
        let originalCount: Int
        let canOpen: Bool
        let canClose: Bool
        init(_ character: Character, _ count: Int, canOpen: Bool, canClose: Bool) {
            self.character = character
            self.count = count
            self.originalCount = count
            self.canOpen = canOpen
            self.canClose = canClose
        }
    }

    enum Item {
        case node(Node)
        case delimiter(Delimiter)
    }

    struct Parser {
        let chars: [Character]
        /// Inside a link's text, where GFM does not look for bare URLs.
        var inLink = false
        init(_ chars: [Character]) { self.chars = chars }

        static func isPunctuation(_ c: Character) -> Bool {
            guard let scalar = c.unicodeScalars.first else { return false }
            if scalar.isASCII { return c.isPunctuation || c.isSymbol }
            switch scalar.properties.generalCategory {
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation,
                 .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: return true
            default: return false
            }
        }

        static func isWhitespace(_ c: Character?) -> Bool {
            guard let c else { return true }
            return c.isWhitespace
        }

        static func isASCIIPunctuation(_ c: Character) -> Bool {
            guard c.isASCII, let value = c.asciiValue else { return false }
            return (33...47).contains(value) || (58...64).contains(value) || (91...96).contains(value) || (123...126).contains(value)
        }

        /// Inline content of chars[start..<end].
        mutating func inlines(_ start: Int, _ end: Int) -> [Node] {
            var items: [Item] = []
            var text = ""
            func flushText() {
                if !text.isEmpty { items.append(.node(.text(text))); text = "" }
            }
            var index = start
            while index < end {
                let c = chars[index]
                switch c {
                case "\\":
                    if index + 1 < end, Self.isASCIIPunctuation(chars[index + 1]) {
                        text.append(chars[index + 1]); index += 2
                    } else if index + 1 < end, chars[index + 1] == "\n" {
                        text.append("\n"); index += 2
                    } else {
                        text.append(c); index += 1
                    }
                case "`":
                    if let (content, next) = codeSpan(at: index, end) {
                        flushText(); items.append(.node(.code(content))); index = next
                    } else {
                        let run = runLength(at: index, of: "`", end)
                        text += String(repeating: "`", count: run); index += run
                    }
                case "&":
                    if let (value, next) = entity(at: index, end) { text += value; index = next } else { text.append(c); index += 1 }
                case "<":
                    if let (target, label, next) = autolink(at: index, end) {
                        flushText(); items.append(.node(.link(target, image: false, [.text(label)]))); index = next
                    } else {
                        text.append(c); index += 1
                    }
                case "!" where index + 1 < end && chars[index + 1] == "[":
                    if let (target, textEnd, next) = link(openingAt: index + 1, end) {
                        flushText()
                        let outer = inLink
                        inLink = true
                        let children = inlines(index + 2, textEnd)
                        inLink = outer
                        items.append(.node(.link(target, image: true, children))); index = next
                    } else {
                        text.append(c); index += 1
                    }
                case "[":
                    if let (target, textEnd, next) = link(openingAt: index, end) {
                        let outer = inLink
                        inLink = true
                        let children = inlines(index + 1, textEnd)
                        inLink = outer
                        if Self.containsLink(children) {
                            // A link cannot hold another link: the outer brackets stay as text.
                            text.append(c); index += 1
                        } else {
                            flushText(); items.append(.node(.link(target, image: false, children))); index = next
                        }
                    } else {
                        text.append(c); index += 1
                    }
                case "*", "_", "~":
                    let run = runLength(at: index, of: c, end)
                    let before: Character? = index > 0 ? chars[index - 1] : nil
                    let after: Character? = index + run < chars.count ? chars[index + run] : nil
                    let leftFlanking = !Self.isWhitespace(after)
                        && (!(after.map(Self.isPunctuation) ?? false) || Self.isWhitespace(before) || (before.map(Self.isPunctuation) ?? false))
                    let rightFlanking = !Self.isWhitespace(before)
                        && (!(before.map(Self.isPunctuation) ?? false) || Self.isWhitespace(after) || (after.map(Self.isPunctuation) ?? false))
                    var canOpen = leftFlanking, canClose = rightFlanking
                    if c == "_" {
                        canOpen = leftFlanking && (!rightFlanking || (before.map(Self.isPunctuation) ?? false))
                        canClose = rightFlanking && (!leftFlanking || (after.map(Self.isPunctuation) ?? false))
                    }
                    if c == "~" && run > 2 {
                        text += String(repeating: "~", count: run)
                    } else {
                        flushText()
                        items.append(.delimiter(Delimiter(c, run, canOpen: canOpen, canClose: canClose)))
                    }
                    index += run
                case "h", "w", "f" where !inLink:
                    if let (target, length) = bareURL(at: index, end) {
                        flushText()
                        items.append(.node(.link(target, image: false, [.text(String(chars[index..<(index + length)]))])))
                        index += length
                    } else {
                        text.append(c); index += 1
                    }
                case "@" where !inLink:
                    if let (local, length) = bareEmail(at: index, end, before: text) {
                        text.removeLast(local.count)
                        flushText()
                        let address = local + String(chars[index..<(index + length)])
                        items.append(.node(.link("mailto:" + InlineMarkdown.normalizeURL(address), image: false, [.text(address)])))
                        index += length
                    } else {
                        text.append(c); index += 1
                    }
                default:
                    text.append(c); index += 1
                }
            }
            flushText()
            return Self.resolveEmphasis(items)
        }

        static func containsLink(_ nodes: [Node]) -> Bool {
            nodes.contains { node in
                switch node {
                case .link(_, let image, let children): return !image || containsLink(children)
                case .styled(_, let children): return containsLink(children)
                default: return false
                }
            }
        }

        func runLength(at index: Int, of c: Character, _ end: Int) -> Int {
            var run = 0
            while index + run < end && chars[index + run] == c { run += 1 }
            return run
        }

        /// A backtick string and its matching closer of the same length.
        func codeSpan(at index: Int, _ end: Int) -> (String, Int)? {
            let run = runLength(at: index, of: "`", end)
            var probe = index + run
            while probe < end {
                if chars[probe] == "`" {
                    let closing = runLength(at: probe, of: "`", end)
                    if closing == run {
                        var content = Array(chars[(index + run)..<probe])
                        if content.count >= 2, content.first == " " || content.first == "\n", content.last == " " || content.last == "\n",
                           !content.allSatisfy({ $0 == " " || $0 == "\n" }) {
                            content.removeFirst(); content.removeLast()
                        }
                        return (String(content), probe + closing)
                    }
                    probe += closing
                } else {
                    probe += 1
                }
            }
            return nil
        }

        func entity(at index: Int, _ end: Int) -> (String, Int)? {
            var probe = index + 1
            var name = ""
            while probe < end, probe - index <= 33, chars[probe] != ";" { name.append(chars[probe]); probe += 1 }
            guard probe < end, chars[probe] == ";", !name.isEmpty else { return nil }
            if name.hasPrefix("#") {
                let body = name.dropFirst()
                let value: UInt32?
                if body.first == "x" || body.first == "X" {
                    let hex = body.dropFirst()
                    value = (1...6).contains(hex.count) ? UInt32(hex, radix: 16) : nil
                } else {
                    value = (1...7).contains(body.count) ? UInt32(body) : nil
                }
                guard let value else { return nil }
                let scalar = value == 0 ? Unicode.Scalar(0xFFFD) : Unicode.Scalar(value) ?? Unicode.Scalar(0xFFFD)
                return (String(Character(scalar!)), probe + 1)
            }
            guard let value = InlineMarkdown.namedEntities[name] else { return nil }
            return (value, probe + 1)
        }

        /// `<scheme:...>` or `<name@host>`.
        func autolink(at index: Int, _ end: Int) -> (String, String, Int)? {
            var probe = index + 1
            var body = ""
            while probe < end, chars[probe] != ">" {
                let c = chars[probe]
                if c == "<" || c.isWhitespace || (c.asciiValue.map { $0 < 0x20 } ?? false) { return nil }
                body.append(c); probe += 1
            }
            guard probe < end else { return nil }
            if let colon = body.firstIndex(of: ":") {
                let scheme = body[..<colon]
                guard (2...32).contains(scheme.count), let first = scheme.first, first.isASCII, first.isLetter,
                      scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }) else { return nil }
                return (InlineMarkdown.normalizeURL(body), body, probe + 1)
            }
            let parts = body.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
                  parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".!#$%&'*+/=?^_`{|}~-".contains($0)) }),
                  parts[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                      (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                          && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                  }) else { return nil }
            return ("mailto:" + body, body, probe + 1)
        }

        // MARK: GFM bare links (cmark-gfm's autolink extension)

        static func isAutolinkBoundary(_ c: Character?) -> Bool {
            guard let c else { return true }
            return c.isWhitespace || "*_~(".contains(c)
        }

        /// `www.`, `http://`, `https://` or `ftp://` and a domain: the target and how many characters.
        func bareURL(at index: Int, _ end: Int) -> (String, Int)? {
            guard Self.isAutolinkBoundary(index > 0 ? chars[index - 1] : nil) else { return nil }
            func starts(_ prefix: String) -> Bool {
                let p = Array(prefix)
                return index + p.count <= end && Array(chars[index..<(index + p.count)]) == p
            }
            var domainStart: Int, allowShort: Bool, scheme = ""
            if starts("www.") { domainStart = index; allowShort = false; scheme = "http://" }
            else if starts("http://") { domainStart = index + 7; allowShort = true }
            else if starts("https://") { domainStart = index + 8; allowShort = true }
            else if starts("ftp://") { domainStart = index + 6; allowShort = true }
            else { return nil }
            guard let domainLength = domain(at: domainStart, end, allowShort: allowShort) else { return nil }
            var linkEnd = domainStart + domainLength
            while linkEnd < end, !chars[linkEnd].isWhitespace, chars[linkEnd] != "<" { linkEnd += 1 }
            linkEnd = trimmedAutolinkEnd(from: index, to: linkEnd)
            guard linkEnd > domainStart else { return nil }
            let label = String(chars[index..<linkEnd])
            return (InlineMarkdown.normalizeURL(scheme + label), linkEnd - index)
        }

        /// cmark-gfm's check_domain: host characters and dots, no underscore in the last two labels.
        func domain(at start: Int, _ end: Int, allowShort: Bool) -> Int? {
            var underscoresBefore = 0, underscores = 0, periods = 0
            var index = start + 1
            guard start < end else { return nil }
            while index < end - 1 {
                let c = chars[index]
                if c == "\\" && index < end - 2 { index += 2; continue }
                if c == "_" { underscores += 1 }
                else if c == "." { underscoresBefore = underscores; underscores = 0; periods += 1 }
                else if c.isWhitespace || Self.isPunctuation(c), c != "-" { break }
                index += 1
            }
            if (underscoresBefore > 0 || underscores > 0) && periods <= 10 { return nil }
            let length = index - start
            if allowShort { return length > 0 ? length : nil }
            return periods > 0 ? length : nil
        }

        /// cmark-gfm's autolink_delim: drop trailing punctuation, an unmatched ")" and an entity.
        func trimmedAutolinkEnd(from start: Int, to end: Int) -> Int {
            var linkEnd = end
            while linkEnd > start {
                let last = chars[linkEnd - 1]
                if "?!.,:*_~'\"".contains(last) {
                    linkEnd -= 1
                } else if last == ";" {
                    var probe = linkEnd - 2
                    while probe > start, chars[probe].isASCII, chars[probe].isLetter { probe -= 1 }
                    if probe < linkEnd - 2, chars[probe] == "&" { linkEnd = probe } else { linkEnd -= 1 }
                } else if last == ")" {
                    let span = chars[start..<linkEnd]
                    let opening = span.filter { $0 == "(" }.count, closing = span.filter { $0 == ")" }.count
                    if closing <= opening { break }
                    linkEnd -= 1
                } else {
                    break
                }
            }
            return linkEnd
        }

        /// `name@host.tld`: the local part (taken back from the text before) and the length from "@".
        func bareEmail(at index: Int, _ end: Int, before text: String) -> (String, Int)? {
            func isLocal(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || ".+-_".contains(c)) }
            let local = String(text.reversed().prefix(while: isLocal).reversed())
            guard !local.isEmpty else { return nil }
            var length = 0, ats = 0, periods = 0
            while index + length < end {
                let c = chars[index + length]
                if c.isASCII && (c.isLetter || c.isNumber) { length += 1; continue }
                if c == "@" { ats += 1 }
                else if c == ".", index + length + 1 < end, chars[index + length + 1].isASCII,
                        chars[index + length + 1].isLetter || chars[index + length + 1].isNumber { periods += 1 }
                else if c == "-" || c == "_" {}
                else { break }
                length += 1
            }
            guard length >= 2, ats == 1, periods > 0 else { return nil }
            let last = chars[index + length - 1]
            guard (last.isASCII && last.isLetter) || last == "." else { return nil }
            let trimmed = trimmedAutolinkEnd(from: index, to: index + length) - index
            guard trimmed >= 2 else { return nil }
            return (local, trimmed)
        }

        /// `[text](destination "title")`: the target, where the text ends, and where the link ends.
        func link(openingAt open: Int, _ end: Int) -> (String, Int, Int)? {
            // Find the matching "]", skipping escapes, code spans and autolinks.
            var depth = 0, probe = open + 1, close: Int?
            while probe < end {
                let c = chars[probe]
                if c == "\\", probe + 1 < end { probe += 2; continue }
                if c == "`" {
                    if let (_, next) = codeSpan(at: probe, end) { probe = next; continue }
                    probe += runLength(at: probe, of: "`", end); continue
                }
                if c == "<", let (_, _, next) = autolink(at: probe, end) { probe = next; continue }
                if c == "[" { depth += 1 }
                if c == "]" {
                    if depth == 0 { close = probe; break }
                    depth -= 1
                }
                probe += 1
            }
            guard let close, close + 1 < end, chars[close + 1] == "(" else { return nil }
            var index = close + 2
            func skipSpace() {
                var newlines = 0
                while index < end, chars[index] == " " || chars[index] == "\t" || (chars[index] == "\n" && newlines == 0) {
                    if chars[index] == "\n" { newlines += 1 }
                    index += 1
                }
            }
            skipSpace()
            var destination = ""
            if index < end, chars[index] == "<" {
                index += 1
                while index < end, chars[index] != ">" {
                    if chars[index] == "\n" || chars[index] == "<" { return nil }
                    if chars[index] == "\\", index + 1 < end, Self.isASCIIPunctuation(chars[index + 1]) { destination.append(chars[index + 1]); index += 2; continue }
                    destination.append(chars[index]); index += 1
                }
                guard index < end else { return nil }
                index += 1
            } else {
                var parens = 0
                while index < end {
                    let c = chars[index]
                    if c.isWhitespace || (c.asciiValue.map { $0 < 0x20 || $0 == 0x7F } ?? false) { break }
                    if c == "\\", index + 1 < end, Self.isASCIIPunctuation(chars[index + 1]) { destination.append(chars[index + 1]); index += 2; continue }
                    if c == "&", let (value, next) = entity(at: index, end) { destination += value; index = next; continue }
                    if c == "(" { parens += 1 }
                    if c == ")" {
                        if parens == 0 { break }
                        parens -= 1
                    }
                    destination.append(c); index += 1
                }
                guard parens == 0 else { return nil }
            }
            let beforeTitle = index
            skipSpace()
            if index < end, index > beforeTitle, let opener = Optional(chars[index]), opener == "\"" || opener == "'" || opener == "(" {
                let closer: Character = opener == "(" ? ")" : opener
                index += 1
                while index < end, chars[index] != closer {
                    if chars[index] == "\\", index + 1 < end { index += 2; continue }
                    if opener == "(" && chars[index] == "(" { return nil }
                    index += 1
                }
                guard index < end else { return nil }
                index += 1
                skipSpace()
            }
            guard index < end, chars[index] == ")" else { return nil }
            return (InlineMarkdown.normalizeURL(destination), close, index + 1)
        }

        /// CommonMark's "process emphasis" over one run of inlines.
        static func resolveEmphasis(_ input: [Item]) -> [Node] {
            var items = input
            var closerIndex = 0
            while closerIndex < items.count {
                guard case .delimiter(let closer) = items[closerIndex], closer.canClose, closer.count > 0 else {
                    closerIndex += 1; continue
                }
                var openerIndex: Int?
                var probe = closerIndex - 1
                while probe >= 0 {
                    if case .delimiter(let opener) = items[probe], opener.character == closer.character, opener.canOpen, opener.count > 0 {
                        if closer.character == "~" {
                            if opener.count == closer.count { openerIndex = probe; break }
                        } else {
                            let oddMatch = (opener.canClose || closer.canOpen)
                                && (opener.originalCount + closer.originalCount) % 3 == 0
                                && !(opener.originalCount % 3 == 0 && closer.originalCount % 3 == 0)
                            if !oddMatch { openerIndex = probe; break }
                        }
                    }
                    probe -= 1
                }
                guard let openerIndex, case .delimiter(let opener) = items[openerIndex] else {
                    closerIndex += 1; continue
                }
                let style: Style, used: Int
                if closer.character == "~" {
                    style = .strikethrough; used = closer.count
                } else {
                    used = closer.count >= 2 && opener.count >= 2 ? 2 : 1
                    style = used == 2 ? .stronglyEmphasized : .emphasized
                }
                opener.count -= used
                closer.count -= used
                let inner = Array(items[(openerIndex + 1)..<closerIndex]).map(Self.literal)
                items.replaceSubrange((openerIndex + 1)..<closerIndex, with: [.node(.styled(style, inner))])
                closerIndex = openerIndex + 2
                if opener.count == 0 { items.remove(at: openerIndex); closerIndex -= 1 }
                if closer.count == 0 { items.remove(at: closerIndex) }
            }
            return items.map(Self.literal)
        }

        static func literal(_ item: Item) -> Node {
            switch item {
            case .node(let node): return node
            case .delimiter(let delimiter): return .text(String(repeating: delimiter.character, count: delimiter.count))
            }
        }
    }

    /// cmark's href escaping: keep URL-safe ASCII and `%`, percent-encode the rest as UTF-8.
    static func normalizeURL(_ raw: String) -> String {
        let safe = Set("!#$%&'()*+,-./:;=?@[]_~".unicodeScalars).union(Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".unicodeScalars))
        var result = ""
        for byte in raw.utf8 {
            let scalar = Unicode.Scalar(byte)
            if byte < 0x80, safe.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "middot": "·", "bull": "•",
        "deg": "°", "times": "×", "divide": "÷", "plusmn": "±", "euro": "€", "yen": "¥", "pound": "£",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "laquo": "«", "raquo": "»",
        "sect": "§", "para": "¶", "frac12": "½", "frac14": "¼", "frac34": "¾", "micro": "µ",
    ]
}
