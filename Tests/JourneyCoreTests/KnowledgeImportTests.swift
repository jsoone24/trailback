import Foundation
import Testing
@testable import JourneyCore

struct KnowledgeImportTests {
    let html = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE><H1>Bookmarks</H1><DL><p>
    <DT><H3>여행 조사</H3><DL><p>
    <DT><A HREF="https://example.org/museum?a=1&amp;b=2">전시 &amp; 산책</A>
    <DT><A HREF="https://example.org/train">철도 시간표</A>
    </DL><p></DL><p>
    """
    @Test func selectedFileIsReadOnlyAndRetainedSourceSurvivesDisconnection() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Selected file")
        let input = fixture.root.appendingPathComponent("bookmarks.html"), bytes = Data(html.utf8)
        try bytes.write(to: input)
        let record = try await session.importKnowledgeFile(at: input)
        #expect(try Data(contentsOf: input) == bytes)
        let alias = fixture.root.appendingPathComponent("alias.html")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: input)
        await #expect(throws: (any Error).self) { try await session.importKnowledgeFile(at: alias) }
        let unsupported = fixture.root.appendingPathComponent("bookmarks.bin"); try bytes.write(to: unsupported)
        await #expect(throws: (any Error).self) { try await session.importKnowledgeFile(at: unsupported) }
        try FileManager.default.removeItem(at: input)
        #expect(try await session.knowledgeImportRaw(importID: record.id) == bytes)
    }
    @Test func urlListRetainsExactBytesDeduplicatesAndReopensIdempotently() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Imported research")
        let bytes = Data("\u{feff}# Authored synthetic source\r\n박물관\thttps://example.org/museum\r\nhttps://example.org/train\r\n같은 링크\thttps://example.org/museum\r\n".utf8)
        let record = try await session.importKnowledgeLinks(data: bytes, filename: "합성 링크.txt", format: .urlList)
        #expect(record.itemIDs.count == 2 && record.duplicateCount == 1)
        #expect(try await session.knowledgeImportRaw(importID: record.id) == bytes)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.importKnowledgeLinks(data: bytes, filename: "다시 가져옴.txt", format: .urlList).id == record.id)
        let state = try await reopened.knowledgeSnapshot()
        #expect(state.captures.count == 2 && state.items().allSatisfy { $0.revision.classification == .researched && $0.revision.tripID == nil })
        #expect(state.items(search: "박물관").count == 1)
        let folder = fixture.root.appendingPathComponent("Export"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let output = try await reopened.exportKnowledgeImport(importID: record.id, to: folder)
        #expect(try Data(contentsOf: output) == bytes)
        await #expect(throws: (any Error).self) { try await reopened.exportKnowledgeImport(importID: record.id, to: folder) }
    }
    @Test func htmlBookmarkEntitiesAreDecodedWhileSourceBytesRemainUnchanged() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Bookmarks")
        let record = try await session.importKnowledgeLinks(data: Data(html.utf8), filename: "bookmarks.html", format: .netscapeHTML)
        let items = try await session.knowledgeSnapshot().items()
        #expect(items.count == 2)
        #expect(items.contains { $0.capture.originalTitle == "전시 & 산책" && $0.capture.sourceURL == "https://example.org/museum?a=1&b=2" })
        #expect(try await session.knowledgeImportRaw(importID: record.id) == Data(html.utf8))
        #expect(try await session.temporalSnapshot().points.isEmpty)
    }
#if !os(Windows)
    @Test func externalEntitiesUnsafeLinksInvalidEncodingAndLimitsRejectBeforeCapture() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Import rejection")
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(Data("private fixture".utf8)))
        let endpoint = try await server.start(); defer { server.stop() }
        let dangerous = "<!DOCTYPE NETSCAPE-Bookmark-file-1 [<!ENTITY secret SYSTEM '\(endpoint)/entity'>]><DL><DT><A HREF='https://example.org'>&secret;</A></DL>"
        await #expect(throws: (any Error).self) { try await session.importKnowledgeLinks(data: Data(dangerous.utf8), filename: "unsafe.html", format: .netscapeHTML) }
        await #expect(throws: (any Error).self) { try await session.importKnowledgeLinks(data: Data(html.replacingOccurrences(of: "https://example.org/train", with: "javascript:alert(1)").utf8), filename: "unsafe.html", format: .netscapeHTML) }
        for data in [Data([0xff]), Data("https://example.org\nnot a URL".utf8), Data(repeating: 65, count: 4 * 1024 * 1024 + 1), Data(Array(repeating: "https://example.org", count: 1001).joined(separator: "\n").utf8)] {
            await #expect(throws: (any Error).self) { try await session.importKnowledgeLinks(data: data, filename: "invalid.txt", format: .urlList) }
        }
        #expect(server.paths.isEmpty)
        #expect(try await session.knowledgeSnapshot().captures.isEmpty)
        #expect(try await session.knowledgeImports().isEmpty)
    }
#endif
    @Test func failedBatchRollsBackAndRetainedRawTamperingIsDetected() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let session = try LibrarySession.create(at: fixture.library, title: "Atomic batch")
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER knowledge_import_fail BEFORE INSERT ON entities WHEN NEW.kind='knowledgeImport' BEGIN SELECT RAISE(ABORT,'authored failure'); END")
        let bytes = Data("https://example.org/museum".utf8)
        await #expect(throws: (any Error).self) { try await session.importKnowledgeLinks(data: bytes, filename: "fixture.txt", format: .urlList) }
        #expect(try await session.knowledgeSnapshot().captures.isEmpty)
        #expect(try db.rows("SELECT source_id FROM evidence_raw").isEmpty)
        try db.execute("DROP TRIGGER knowledge_import_fail")
        let record = try await session.importKnowledgeLinks(data: bytes, filename: "fixture.txt", format: .urlList)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed".utf8)), .text(record.rawSourceID.uuidString)])
        await #expect(throws: (any Error).self) { try await session.knowledgeImportRaw(importID: record.id) }
        await #expect(throws: (any Error).self) { try await session.importKnowledgeLinks(data: bytes, filename: "fixture.txt", format: .urlList) }
    }
}
