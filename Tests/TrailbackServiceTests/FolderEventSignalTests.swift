import Foundation
import Testing
@testable import TrailbackService

#if os(Linux)
/// The folder watcher's inotify signal: quiet when nothing happens, loud for a new file, a new folder and a file inside it.
@Suite struct FolderEventSignalTests {
    @Test func tellsOfChangesUnderTheFolderOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("signal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let signal = try #require(FolderEventSignal.make(root: root))
        #expect(signal.takeChanged())          // the first look is always made
        #expect(!signal.takeChanged())         // nothing happened
        try Data("x".utf8).write(to: root.appendingPathComponent("a/one.jpg"))
        #expect(signal.takeChanged())
        #expect(!signal.takeChanged())
        let fresh = root.appendingPathComponent("b/c")
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        #expect(signal.takeChanged())          // a new folder tree
        Thread.sleep(forTimeInterval: 0.1)
        _ = signal.takeChanged()
        try Data("y".utf8).write(to: fresh.appendingPathComponent("two.jpg"))
        #expect(signal.takeChanged())          // a file in a folder that did not exist when the watch began
        try FileManager.default.removeItem(at: root.appendingPathComponent("a/one.jpg"))
        #expect(signal.takeChanged())
    }
}
#endif
