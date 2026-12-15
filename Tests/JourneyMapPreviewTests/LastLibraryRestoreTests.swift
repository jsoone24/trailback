import Foundation
import JourneyCore
import Testing
@testable import Journey

/// The library opened last that is gone, or no library any more, is forgotten at launch without an alert.
@MainActor
struct LastLibraryRestoreTests {
    @Test func aRememberedLibraryThatIsGoneIsForgottenQuietly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-last-library-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "journey.tests.last-library." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // A folder that is no library, and one that was a library and is gone.
        let notLibrary = root.appendingPathComponent("Photos"), gone = root.appendingPathComponent("Gone.journeylibrary")
        for folder in [notLibrary, gone] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let bookmarks = try [notLibrary, gone].map { try LibraryBookmark.create(for: $0) }
        try FileManager.default.removeItem(at: gone)
        for bookmark in bookmarks + [Data("no bookmark".utf8)] {
            defaults.set(bookmark, forKey: ArchiveStore.bookmarkKey)
            let store = ArchiveStore()
            store.restoreLastLibrary(defaults: defaults)
            #expect(!store.showsError && store.session == nil && store.openingLibraryURL == nil)
            #expect(defaults.data(forKey: ArchiveStore.bookmarkKey) == nil)
            #expect(!store.awaitsLastLibrary)
        }
    }
    @Test func aRememberedLibraryThatCannotBeReadNowIsKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-last-library-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "journey.tests.last-library." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let locked = root.appendingPathComponent("Locked.journeylibrary")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        for name in ["Library.json", "Archive.sqlite"] { FileManager.default.createFile(atPath: locked.appendingPathComponent(name).path, contents: Data()) }
        let bookmark = try LibraryBookmark.create(for: locked)
        // The folder is there but may not be read, as a folder the app has no access to yet.
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        #expect(ArchiveStore.rememberedLibrary(bookmark) == .unreadable)
        defaults.set(bookmark, forKey: ArchiveStore.bookmarkKey)
        let store = ArchiveStore()
        store.restoreLastLibrary(defaults: defaults)
        #expect(!store.showsError && store.session == nil && !store.status.isEmpty)
        #expect(defaults.data(forKey: ArchiveStore.bookmarkKey) == bookmark)
    }
    @Test func aRememberedLibraryThatFailsToOpenSaysSoWithoutAnAlert() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-last-library-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "journey.tests.last-library." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // A library's two files, both damaged.
        let damaged = root.appendingPathComponent("Damaged.journeylibrary")
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        for name in ["Library.json", "Archive.sqlite"] {
            FileManager.default.createFile(atPath: damaged.appendingPathComponent(name).path, contents: Data("not a library".utf8))
        }
        defaults.set(try LibraryBookmark.create(for: damaged), forKey: ArchiveStore.bookmarkKey)
        let store = ArchiveStore()
        store.restoreLastLibrary(defaults: defaults)
        for _ in 0..<500 where store.isBusy || store.openingLibraryURL != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.isBusy && store.session == nil)
        #expect(!store.showsError && store.status.hasPrefix(String(localized: "지난번에 연 보관함을 열지 못했습니다")))
    }
}
