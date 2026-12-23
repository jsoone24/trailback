import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum KnowledgeImportFormat: String, Codable, Sendable { case urlList, netscapeHTML }

public struct KnowledgeImport: Identifiable, Codable, Sendable {
    public let id: UUID
    public let rawSourceID: UUID
    public let filename: String
    public let format: KnowledgeImportFormat
    public let contentDigest: String
    public let byteCount: Int
    public let itemIDs: [UUID]
    public let duplicateCount: Int
    public let createdAt: Date
}

enum KnowledgeLinkImport {
    struct Entry { let title: String; let url: String }
    static let maximumBytes = 4 * 1024 * 1024
    static func parse(_ data: Data, format: KnowledgeImportFormat) throws -> (entries: [Entry], duplicates: Int) {
        guard !data.isEmpty, data.count <= maximumBytes, var text = String(data: data, encoding: .utf8) else { throw KnowledgeError.invalid(String(localized: "가져올 파일은 4MiB 이하의 UTF-8 텍스트여야 합니다.")) }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var values: [Entry] = []
        switch format {
        case .urlList:
            for line in text.components(separatedBy: .newlines) {
                let row = line.trimmingCharacters(in: .whitespaces)
                if row.isEmpty || row.hasPrefix("#") { continue }
                let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count <= 2 else { throw KnowledgeError.invalid(String(localized: "한 줄에는 링크 하나 또는 ‘제목, 탭, 링크’를 입력하세요.")) }
                let url = String(fields.last!).trimmingCharacters(in: .whitespaces)
                let title = fields.count == 2 ? String(fields[0]).trimmingCharacters(in: .whitespaces) : url
                values.append(Entry(title: title.isEmpty ? url : title, url: url))
                guard values.count <= 1000 else { throw KnowledgeError.invalid(String(localized: "한 번에 링크 1,000개까지 가져올 수 있습니다.")) }
            }
        case .netscapeHTML:
            // Only the inert Netscape bookmark declaration is accepted; no DTD/entity expansion.
            let declaration = try NSRegularExpression(pattern: #"<!DOCTYPE\s+NETSCAPE-Bookmark-file-1\s*>"#, options: .caseInsensitive)
            let range = NSRange(text.startIndex..., in: text)
            guard declaration.numberOfMatches(in: text, range: range) == 1 else { throw KnowledgeError.invalid(String(localized: "브라우저에서 내보낸 Netscape 형식의 북마크 HTML을 선택하세요.")) }
            let clean = declaration.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            guard clean.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil, clean.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { throw KnowledgeError.invalid(String(localized: "외부 문서나 엔터티를 포함한 북마크는 가져올 수 없습니다.")) }
            let document = try XMLDocument(data: Data(clean.utf8), options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
            let anchors = try document.nodes(forXPath: "//*[local-name()='a' or local-name()='A']")
            guard anchors.count <= 1000 else { throw KnowledgeError.invalid(String(localized: "한 번에 링크 1,000개까지 가져올 수 있습니다.")) }
            for node in anchors {
                guard let element = node as? XMLElement, let url = element.attributes?.first(where: { $0.name?.lowercased() == "href" })?.stringValue else { throw KnowledgeError.invalid(String(localized: "출처 링크가 없는 북마크가 있습니다.")) }
                let title = (element.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                values.append(Entry(title: title.isEmpty ? url : title, url: url))
            }
        }
        guard !values.isEmpty else { throw KnowledgeError.invalid(String(localized: "가져올 링크를 찾지 못했습니다.")) }
        var seen = Set<String>(), entries: [Entry] = []
        for value in values {
            _ = try KnowledgeURL.validate(value.url)
            guard value.title.utf8.count <= 1600 else { throw KnowledgeError.invalid(String(localized: "북마크 제목이 너무 깁니다.")) }
            if seen.insert(value.url).inserted { entries.append(value) }
        }
        return (entries, values.count - entries.count)
    }
}
