import Foundation
import Testing
@testable import JourneyCore

/// Windows empties its temporary folder, so the app's caches live in the user's local app data there.
struct KeptCachesTests {
    @Test func earlierCachesMoveOnceAndNewOnesStay() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("kept-caches-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let local = root.appendingPathComponent("Local", isDirectory: true)
        let temporary = root.appendingPathComponent("Temp/\(AppIdentity.bundleID)", isDirectory: true)
        func leave(_ text: String) throws {
            let folder = temporary.appendingPathComponent("RoadAccess", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent("a.json"))
        }

        try leave("first")
        let kept = AppIdentity.keptCaches(localAppData: local, temporary: temporary)
        let moved = kept.appendingPathComponent("RoadAccess/a.json")
        #expect(kept.path.hasPrefix(local.path))
        #expect(try String(contentsOf: moved, encoding: .utf8) == "first")
        #expect(!files.fileExists(atPath: temporary.path))

        // A later temporary folder never replaces what is kept.
        try leave("second")
        #expect(AppIdentity.keptCaches(localAppData: local, temporary: temporary) == kept)
        #expect(try String(contentsOf: moved, encoding: .utf8) == "first")
    }

    @Test func nothingToMoveLeavesNothingBehind() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kept-caches-\(UUID().uuidString)", isDirectory: true)
        let kept = AppIdentity.keptCaches(localAppData: root, temporary: root.appendingPathComponent("absent"))
        #expect(kept.lastPathComponent == "Caches")
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
