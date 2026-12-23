import Testing
import Foundation
@testable import JourneyCore

@Suite struct JournalAttachmentTests {
    @Test func storesPastedBytesInsideTheLibraryAndResolvesThem() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Attachments")
        let id = try library.storeJournalAttachment(Data([1, 2, 3]), fileExtension: "PNG")
        #expect(id.hasSuffix(".png") && JournalAttachment.isValidID(id) && JournalAttachment.isImage(id: id))
        let file = try #require(library.journalAttachmentURL(for: id))
        #expect(file.deletingLastPathComponent().standardizedFileURL == f.library.appendingPathComponent("Attachments").standardizedFileURL)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        #expect(JournalAttachment.id(from: try #require(URL(string: "journey-attachment:\(id)"))) == id)
        #expect(JournalAttachment.markdown(id: id, name: "지도 [1].png") == "![지도 \\[1\\].png](journey-attachment:\(id))")
    }

    @Test func copiesAFileWithoutTouchingTheOriginal() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Attachments")
        let original = f.root.appendingPathComponent("티켓.pdf")
        try Data("%PDF-1.4".utf8).write(to: original)
        let id = try library.storeJournalAttachment(copying: original)
        #expect(id.hasSuffix(".pdf") && !JournalAttachment.isImage(id: id))
        #expect(JournalAttachment.markdown(id: id, name: "티켓.pdf") == "[티켓.pdf](journey-attachment:\(id))")
        #expect(try Data(contentsOf: #require(library.journalAttachmentURL(for: id))) == Data("%PDF-1.4".utf8))
        #expect(try Data(contentsOf: original) == Data("%PDF-1.4".utf8))
    }

    @Test func refusesUnsafeKindsOversizeAndForgedIDs() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Attachments")
        #expect(throws: JournalError.self) { try library.storeJournalAttachment(Data([1]), fileExtension: "app") }
        #expect(throws: JournalError.self) { try library.storeJournalAttachment(Data([1]), fileExtension: "") }
        #expect(throws: JournalError.self) { try library.storeJournalAttachment(Data(), fileExtension: "png") }
        #expect(throws: JournalError.self) {
            try library.storeJournalAttachment(Data(count: JournalAttachment.maximumBytes + 1), fileExtension: "pdf")
        }
        let script = f.root.appendingPathComponent("run.sh")
        try Data("echo".utf8).write(to: script)
        #expect(throws: JournalError.self) { try library.storeJournalAttachment(copying: script) }
        let folder = f.root.appendingPathComponent("Old.pages")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try library.storeJournalAttachment(copying: folder) }
        // Nothing was written for any refused item.
        let stored = (try? FileManager.default.contentsOfDirectory(atPath: library.journalAttachmentsDirectory.path)) ?? []
        #expect(stored.isEmpty)
        for forged in ["../Archive.sqlite", "\(UUID().uuidString).sh", "\(UUID().uuidString).png/../x", "\(UUID().uuidString.lowercased()).png"] {
            #expect(!JournalAttachment.isValidID(forged))
            #expect(library.journalAttachmentURL(for: forged) == nil)
        }
        #expect(library.journalAttachmentURL(for: "\(UUID().uuidString).png") == nil)
    }

    @Test func notebookAcceptsAMemoWithAttachmentLinks() throws {
        let id = "\(UUID().uuidString).png"
        let text = "# 첫날\n- **공항** 도착\n\n" + JournalAttachment.markdown(id: id, name: "탑승권.png")
        let notebook = try JournalNotebook(cells: [.init(kind: .note, text: text)])
        #expect(notebook.cells.first?.text == text)
    }
}

@Suite struct JournalMarkdownTests {
    @Test func splitsBlocksAndKeepsLineBreaks() {
        let id = "\(UUID().uuidString).jpg"
        let source = """
        # 공항 ##
        도착해서
        **짐**을 찾았다

        - 버스
          1. 환승
        - [x] 체크인
        > 안내 방송
        ```
        let x = 1
        ```
        ---
        ![게이트 \\[2\\]](journey-attachment:\(id))
        #해시태그는 제목이 아님
        """
        #expect(JournalMarkdown.blocks(source) == [
            .heading(level: 1, text: "공항"),
            .paragraph("도착해서\n**짐**을 찾았다"),
            .listItem(marker: "•", depth: 0, text: "버스"),
            .listItem(marker: "1.", depth: 1, text: "환승"),
            .listItem(marker: "☑", depth: 0, text: "체크인"),
            .quote("안내 방송"),
            .code("let x = 1"),
            .rule,
            .image(id: id, label: "게이트 [2]"),
            .paragraph("#해시태그는 제목이 아님")])
    }

    @Test func plainTextDropsTheSyntaxForPrint() {
        let id = "\(UUID().uuidString).pdf"
        let blocks = JournalMarkdown.blocks("## 둘째 날\n  - [ ] **표** 사기\n[일정표](journey-attachment:\(id))\n---\n![a](journey-attachment:\(id.dropLast(3))png)")
        #expect(blocks.map(JournalMarkdown.plainText) == ["둘째 날", "    ☐ 표 사기", "일정표", "—————", nil])
    }

#if !os(Windows) // AttributedString indexes do not link in the Windows Foundation (BigString)
    @Test func inlineMarkdownKeepsWhitespaceAndLinksAttachments() throws {
        let id = "\(UUID().uuidString).pdf"
        let text = JournalMarkdown.inline("**굵게**\n[표](journey-attachment:\(id)) [웹](https://example.com)")
        #expect(String(text.characters) == "굵게\n표 웹")
        let links = text.runs.compactMap(\.link)
        #expect(links.map(\.absoluteString) == ["journey-attachment:\(id)", "https://example.com"])
        #expect(JournalAttachment.id(from: links[0]) == id)
        #if canImport(Darwin)
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        #else
        #expect(text.runs.contains { $0[JournalInlineStyleAttribute.self] == InlineMarkdown.Style.stronglyEmphasized.rawValue })
        #endif
        // An image that is not on a line of its own still opens its file.
        let inlineImage = JournalMarkdown.inline("사진 ![a](journey-attachment:\(id)) 끝")
        #expect(inlineImage.runs.compactMap(\.link).count == 1)
        #expect(String(JournalMarkdown.inline("[깨진 링크(").characters) == "[깨진 링크(")
    }
#endif
}
