import Foundation

/// How a memo's Markdown is read for display. The stored text stays exactly as typed.
///
/// Blocks are split here, line by line, and only the text inside each block goes through
/// `AttributedString(markdown:)`: SwiftUI `Text` ignores block intents (headings, lists), and the
/// full CommonMark reading folds a single line break into a space, while people write memos
/// one thought per line. So line breaks stay, and headings, lists and quotes still look like ones.
public enum JournalMarkdown {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case heading(level: Int, text: String)
        /// `marker` is "•", "1." as typed, or "☐"/"☑" for a task; `depth` counts indent steps.
        case listItem(marker: String, depth: Int, text: String)
        case quote(String)
        case code(String)
        case rule
        /// A pasted image on its own line: drawn inline at the memo's width.
        case image(id: String, label: String)
    }

    public static func blocks(_ source: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = [], quote: [String] = [], code: [String]?
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !quote.isEmpty { result.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        for line in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var lines = code {
                if trimmed.hasPrefix("```") { result.append(.code(lines.joined(separator: "\n"))); code = nil }
                else { lines.append(line); code = lines }
                continue
            }
            if trimmed.hasPrefix("```") { flush(); code = []; continue }
            if trimmed.isEmpty { flush(); continue }
            if let image = attachmentImage(trimmed) { flush(); result.append(image); continue }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.count == hashes || trimmed.dropFirst(hashes).first == " " {
                flush()
                var text = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                // "## 제목 ##" closes with hashes; "# C#" does not.
                let closing = text.reversed().prefix { $0 == "#" }.count
                if closing > 0, closing == text.count || text.dropLast(closing).last == " " {
                    text = text.dropLast(closing).trimmingCharacters(in: .whitespaces)
                }
                result.append(.heading(level: hashes, text: text))
                continue
            }
            let compact = trimmed.filter { $0 != " " }
            if compact.count >= 3, let mark = compact.first, "-*_".contains(mark), compact.allSatisfy({ $0 == mark }) {
                flush(); result.append(.rule); continue
            }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
                let body = trimmed.dropFirst()
                quote.append(String(body.first == " " ? body.dropFirst() : body))
                continue
            }
            if let item = listItem(line) { flush(); result.append(item); continue }
            if !quote.isEmpty { flush() }
            paragraph.append(line)
        }
        if let code { result.append(.code(code.joined(separator: "\n"))) }
        flush()
        return result
    }

    /// Bold, italic, code, links and autolinks, keeping every space and line break as typed.
    /// An image inside a sentence becomes a link to the file, since `Text` cannot draw it there.
    public static func inline(_ text: String) -> AttributedString {
        #if !canImport(Darwin)
        // Apple's Markdown parser is missing here; InlineMarkdown reads the same syntax.
        var result = AttributedString()
        for run in InlineMarkdown.runs(text) {
            var piece = AttributedString(run.text)
            if let link = run.link { piece.link = URL(string: link) }
            if !run.style.isEmpty { piece[JournalInlineStyleAttribute.self] = run.style.rawValue }
            result += piece
        }
        return result
        #else
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var parsed = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in parsed.runs { if let image = run.imageURL, run.link == nil { parsed[run.range].link = image } }
        return parsed
        #endif
    }

    /// The words of a block as a printed page shows them: no `#`, `**`, `- [x]` or link targets.
    /// An image has no words; the caller draws it or leaves it out.
    public static func plainText(_ block: Block) -> String? {
        func words(_ text: String) -> String { String(inline(text).characters) }
        switch block {
        case .paragraph(let text), .quote(let text): return words(text)
        case .heading(_, let text): return words(text)
        case .listItem(let marker, let depth, let text): return String(repeating: "    ", count: depth) + marker + " " + words(text)
        case .code(let text): return text
        case .rule: return "—————"
        case .image: return nil
        }
    }

    static func attachmentImage(_ line: String) -> Block? {
        let target = "](\(JournalAttachment.scheme):"
        guard line.hasPrefix("!["), line.hasSuffix(")"), let split = line.range(of: target, options: .backwards) else { return nil }
        let id = String(line[split.upperBound..<line.index(before: line.endIndex)])
        guard JournalAttachment.isValidID(id) else { return nil }
        var label = "", escaped = false
        for character in line[line.index(line.startIndex, offsetBy: 2)..<split.lowerBound] {
            if escaped || character != "\\" { label.append(character); escaped = false } else { escaped = true }
        }
        return .image(id: id, label: label)
    }

    static func listItem(_ line: String) -> Block? {
        var depth = 0, rest = Substring(line)
        while let first = rest.first, first == " " || first == "\t" { depth += first == "\t" ? 2 : 1; rest = rest.dropFirst() }
        var marker: String
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            marker = "•"; rest = rest.dropFirst(2)
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            let after = rest.dropFirst(digits.count)
            guard (1...9).contains(digits.count), let dot = after.first, dot == "." || dot == ")", after.dropFirst().first == " " else { return nil }
            marker = "\(digits)."; rest = after.dropFirst(2)
        }
        if marker == "•", rest.count >= 3, rest.hasPrefix("[ ]") || rest.hasPrefix("[x]") || rest.hasPrefix("[X]"),
           rest.count == 3 || rest.dropFirst(3).first == " " {
            marker = rest.hasPrefix("[ ]") ? "☐" : "☑"; rest = rest.dropFirst(3)
        }
        return .listItem(marker: marker, depth: depth / 2, text: rest.trimmingCharacters(in: .whitespaces))
    }
}

#if !canImport(Darwin)
/// Bold, italic, code and strikethrough off the Mac, where `inlinePresentationIntent` is missing:
/// the raw value of `InlineMarkdown.Style`.
public enum JournalInlineStyleAttribute: AttributedStringKey {
    public typealias Value = Int
    public static let name = "JourneyInlineStyle"
}
#endif
