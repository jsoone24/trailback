import Foundation
import Testing
@testable import JourneyCore

/// The first launch after the rename. Every domain and folder here is synthetic: the preferences live in a
/// dictionary and the caches under the test's temporary folder, so no real preferences domain is touched.
struct EarlierInstallCarryOverTests {
    private final class Domains {
        var stored: [String: [String: Any]] = [:]
        var writes: [String] = []
        func read(_ name: String) -> [String: Any]? { stored[name] }
        func write(_ values: [String: Any], _ name: String) { stored[name] = values; writes.append(name) }
    }
    private let earlier = "test.synthetic.earlier", current = "test.synthetic.current"

    @Test func earlierPreferencesComeOverWhenTheNewDomainIsEmpty() {
        let domains = Domains()
        domains.stored[earlier] = ["lastLibraryBookmark": Data([1, 2, 3]), "recall.day.fraction": 0.5]
        for emptyNew in [nil, [String: Any]()] as [[String: Any]?] {
            domains.stored[current] = emptyNew
            #expect(EarlierInstallCarryOver.carryPreferences(from: earlier, to: current, read: domains.read, write: domains.write))
            #expect(domains.stored[current]?["lastLibraryBookmark"] as? Data == Data([1, 2, 3]))
            #expect(domains.stored[current]?["recall.day.fraction"] as? Double == 0.5)
        }
        // Copied, never moved: the earlier domain keeps everything and is never written.
        #expect(domains.stored[earlier]?.count == 2)
        #expect(!domains.writes.contains(earlier))
    }

    @Test func aDomainThatHasCarriedOverIsLeftAsItIs() {
        let domains = Domains()
        domains.stored[earlier] = ["recall.day.fraction": 0.5]
        domains.stored[current] = ["recall.day.fraction": 0.3, EarlierInstallCarryOver.preferencesMarker: true]
        #expect(!EarlierInstallCarryOver.carryPreferences(from: earlier, to: current, read: domains.read, write: domains.write))
        #expect(domains.stored[current]?["recall.day.fraction"] as? Double == 0.3)
        #expect(domains.writes.isEmpty)
    }

    /// A launch that quit before the copy (the earlier app was open) still sets defaults of its own, such as
    /// the local AI switches: those do not stop the copy, and the earlier values win over them.
    @Test func valuesWrittenBeforeTheCopyDoNotBlockIt() {
        let domains = Domains()
        domains.stored[earlier] = ["ai.synthetic.switch": true, "recall.day.fraction": 0.5]
        domains.stored[current] = ["ai.synthetic.switch": false, "window.synthetic": "kept"]
        #expect(EarlierInstallCarryOver.carryPreferences(from: earlier, to: current, read: domains.read, write: domains.write))
        #expect(domains.stored[current]?["ai.synthetic.switch"] as? Bool == true)
        #expect(domains.stored[current]?["recall.day.fraction"] as? Double == 0.5)
        #expect(domains.stored[current]?["window.synthetic"] as? String == "kept")
        // Once only: a later change in the new domain stays.
        domains.stored[current]?["recall.day.fraction"] = 0.25
        #expect(!EarlierInstallCarryOver.carryPreferences(from: earlier, to: current, read: domains.read, write: domains.write))
        #expect(domains.stored[current]?["recall.day.fraction"] as? Double == 0.25)
        #expect(domains.writes == [current])
    }

    @Test func withoutAnEarlierDomainNothingIsWritten() {
        let domains = Domains()
        #expect(!EarlierInstallCarryOver.carryPreferences(from: earlier, to: current, read: domains.read, write: domains.write))
        domains.stored[earlier] = [:]
        #expect(!EarlierInstallCarryOver.carryPreferences(from: earlier, to: current, read: domains.read, write: domains.write))
        #expect(domains.writes.isEmpty && domains.stored[current] == nil)
    }

    private func cacheFolders() throws -> (root: URL, earlier: URL, current: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CarryOverTest-\(UUID())")
        let earlier = root.appendingPathComponent("earlier"), current = root.appendingPathComponent("current")
        try FileManager.default.createDirectory(at: earlier.appendingPathComponent("RoadAccess"), withIntermediateDirectories: true)
        try Data("synthetic road access".utf8).write(to: earlier.appendingPathComponent("RoadAccess/a.json"))
        try FileManager.default.createDirectory(at: earlier.appendingPathComponent("com.apple.e5rt.e5bundlecache"), withIntermediateDirectories: true)
        return (root, earlier, current)
    }

    @Test func earlierCachesAreCopied() throws {
        let (root, earlier, current) = try cacheFolders(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(EarlierInstallCarryOver.carryCaches(from: earlier, to: current) == ["RoadAccess"])
        #expect(try String(contentsOf: current.appendingPathComponent("RoadAccess/a.json"), encoding: .utf8) == "synthetic road access")
        // The system's own folder stays behind, and the earlier caches stay where they were.
        #expect(!FileManager.default.fileExists(atPath: current.appendingPathComponent("com.apple.e5rt.e5bundlecache").path))
        #expect(FileManager.default.fileExists(atPath: earlier.appendingPathComponent("RoadAccess/a.json").path))
    }

    @Test func whatTheNewFolderAlreadyHoldsIsKept() throws {
        let (root, earlier, current) = try cacheFolders(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: current.appendingPathComponent("RoadAccess"), withIntermediateDirectories: true)
        try Data("newer".utf8).write(to: current.appendingPathComponent("RoadAccess/b.json"))
        #expect(EarlierInstallCarryOver.carryCaches(from: earlier, to: current).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: current.appendingPathComponent("RoadAccess").path) == ["b.json"])
    }

    @Test func withoutEarlierCachesNothingIsMade() throws {
        let (root, _, current) = try cacheFolders(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(EarlierInstallCarryOver.carryCaches(from: root.appendingPathComponent("absent"), to: current).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: current.path))
    }

    /// While the app from before the rename is still open it may still write its preferences and caches, and
    /// the renamed app quits at once to leave the library to it: nothing is copied then, so the copy is made
    /// on a later launch from what the earlier app finally kept, not from a snapshot taken while it ran.
    /// What that short launch wrote (a default, a Caches folder) does not stop the later copy.
    @Test func theCopyWaitsUntilTheEarlierAppHasQuitAndHappensOnce() throws {
        let (root, earlierCaches, currentCaches) = try cacheFolders(); defer { try? FileManager.default.removeItem(at: root) }
        let domains = Domains()
        domains.stored[AppIdentity.earlierBundleID] = ["recall.day.fraction": 0.5]
        func run(_ identifier: String?, running: Bool) -> Bool {
            EarlierInstallCarryOver.runAtLaunch(bundleIdentifier: identifier, earlierAppIsRunning: { running },
                read: domains.read, write: domains.write, earlierCaches: earlierCaches, currentCaches: currentCaches)
        }
        #expect(!run(AppIdentity.bundleID, running: true))
        #expect(!run(nil, running: false))
        #expect(!run("test.synthetic.other", running: false))
        #expect(domains.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: currentCaches.path))
        // The launch that quit set a default of its own and made its Caches folder.
        domains.stored[AppIdentity.bundleID] = ["ai.synthetic.switch": false]
        try FileManager.default.createDirectory(at: currentCaches, withIntermediateDirectories: true)
        // Once the earlier app has quit, the next launch brings both over.
        #expect(run(AppIdentity.bundleID, running: false))
        #expect(domains.stored[AppIdentity.bundleID]?["recall.day.fraction"] as? Double == 0.5)
        #expect(domains.stored[AppIdentity.bundleID]?["ai.synthetic.switch"] as? Bool == false)
        #expect(FileManager.default.fileExists(atPath: currentCaches.appendingPathComponent("RoadAccess/a.json").path))
        // Only once: what the app later clears never comes back, and changed preferences stay.
        try FileManager.default.removeItem(at: currentCaches.appendingPathComponent("RoadAccess"))
        domains.stored[AppIdentity.bundleID]?["recall.day.fraction"] = 0.25
        let writes = domains.writes.count
        #expect(run(AppIdentity.bundleID, running: false))
        #expect(domains.writes.count == writes)
        #expect(!FileManager.default.fileExists(atPath: currentCaches.appendingPathComponent("RoadAccess").path))
        #expect(domains.stored[AppIdentity.bundleID]?["recall.day.fraction"] as? Double == 0.25)
    }

    /// A Mac that never had the earlier app gets nothing written.
    @Test func withoutAnEarlierInstallTheLaunchWritesNothing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CarryOverTest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let domains = Domains()
        #expect(EarlierInstallCarryOver.runAtLaunch(bundleIdentifier: AppIdentity.bundleID, earlierAppIsRunning: { false },
            read: domains.read, write: domains.write, earlierCaches: root.appendingPathComponent("earlier"),
            currentCaches: root.appendingPathComponent("current")))
        #expect(domains.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    /// The bundle's declarations match `AppIdentity`, and each library extension belongs to one type only:
    /// `.trailback` to the app's own type, `.journeylibrary` to the earlier app's type, which the renamed app
    /// imports (the earlier app, while still installed, exports it). Both open as a library.
    @Test func eachLibraryExtensionIsDeclaredByOneType() throws {
        let plistURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("script/Info.plist")
        let info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        #expect(info["CFBundleIdentifier"] as? String == AppIdentity.bundleID)
        func owners(_ key: String) throws -> [String: [String]] {
            var owners: [String: [String]] = [:]
            for type in (info[key] as? [[String: Any]]) ?? [] {
                let identifier = try #require(type["UTTypeIdentifier"] as? String)
                let extensions = (type["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String] ?? []
                for name in extensions { owners[name, default: []].append(identifier) }
            }
            return owners
        }
        let exported = try owners("UTExportedTypeDeclarations")
        let imported = try owners("UTImportedTypeDeclarations")
        // The app exports only its own types and imports only the earlier app's.
        #expect(exported == [AppIdentity.libraryExtension: ["com.trailback.library"],
                             LibrarySession.tripPackageExtension: ["com.trailback.trip"]])
        #expect(imported == ["journeylibrary": ["com.journey.library"], "journeytrip": ["com.journey.trip"]])
        #expect(Set(exported.keys).union(imported.keys) == AppIdentity.libraryExtensions.union(LibrarySession.tripPackageExtensions))
        let opened = (info["CFBundleDocumentTypes"] as? [[String: Any]])?.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        #expect(Set(opened ?? []) == ["com.trailback.library", "com.journey.library"])
    }

    @Test func librariesOfEitherExtensionAreRecognised() {
        #expect(AppIdentity.isLibraryName("Travel Archive.trailback"))
        #expect(AppIdentity.isLibraryName("Older.journeylibrary"))
        #expect(AppIdentity.isLibraryName("Shouting.TRAILBACK"))
        #expect(!AppIdentity.isLibraryName("Test.journeylibrary-export"))
        #expect(!AppIdentity.isLibraryName("photo.jpg"))
    }

    @Test func aLibraryInsideAPhotoFolderIsNotReadAsPhotos() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("valid.jpg")
        _ = try fixture.photo("Nested.trailback/Thumbnails/preview.jpg")
        _ = try fixture.photo("Older.journeylibrary/Thumbnails/preview.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic nested libraries")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(try await library.snapshot().photos.map(\.relativePath) == ["valid.jpg"])
    }

    /// A bookmark another app made with a security scope does not open by that scope here; the folder is still
    /// found by its plain bookmark and comes back stale for the caller to renew.
#if os(macOS)
    @Test func aBookmarkThatOpensWithoutItsScopeComesBackStale() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookmarkTest-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plain = try root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let resolved = try ScopedAccess.resolve(plain)
        #expect(resolved.url.standardizedFileURL.resolvingSymlinksInPath() == root.standardizedFileURL.resolvingSymlinksInPath())
        #expect(resolved.stale)
        #expect(throws: (any Error).self) { try ScopedAccess.resolve(Data("not a bookmark".utf8)) }
    }
#endif
}
