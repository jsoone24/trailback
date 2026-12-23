import Foundation
import Testing
@testable import JourneyCore

#if !canImport(Darwin)
struct SourceLocatorTests {
    /// Two drives; the answers a test gives in place of the system's.
    private func volumes(_ mounts: [(String, String)], at: [String: (String, String)]) -> VolumeInfo {
        VolumeInfo(identity: { path in
            guard let hit = at[path] else { return nil }
            return (hit.0, "1", mounts.first { $0.0 == hit.0 }?.1 ?? "/")
        }, mounted: { mounts.map { (volume: $0.0, root: $0.1) } }, pathByID: { _, _ in nil })
    }

    @Test func aFolderOnAnotherMountPointIsFollowed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loc-\(UUID().uuidString)")
        let now = root.appendingPathComponent("e/Trips/Japan")
        try FileManager.default.createDirectory(at: now, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let was = root.appendingPathComponent("d").path + "/Trips/Japan"
        let locator = SourceLocator(path: was, volume: "uuid:A", fileID: "1", relative: "Trips/Japan")
        let info = volumes([("uuid:A", root.appendingPathComponent("e").path)], at: [:])
        let found = locator.resolve(volumes: info)
        #expect(found.path == now.path)
        #expect(found.stale)
    }

    @Test func aPathOnTheSameVolumeStaysPut() {
        let locator = SourceLocator(path: "/tmp", volume: "uuid:A", fileID: "1", relative: "x")
        let info = volumes([("uuid:A", "/")], at: ["/tmp": ("uuid:A", "/")])
        let found = locator.resolve(volumes: info)
        #expect(found.path == "/tmp")
        #expect(!found.stale)
    }

    @Test func aDifferentDriveAtTheOldPathIsNotTaken() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loc-\(UUID().uuidString)")
        let now = root.appendingPathComponent("e/Trips")
        try FileManager.default.createDirectory(at: now, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // The old path is a folder, but on another drive now.
        let locator = SourceLocator(path: "/tmp", volume: "uuid:A", fileID: "1", relative: "Trips")
        let info = volumes([("uuid:A", root.appendingPathComponent("e").path)], at: ["/tmp": ("uuid:B", "/")])
        #expect(locator.resolve(volumes: info).path == now.path)
    }

    @Test func aMissingVolumeKeepsThePathForRelinking() {
        let locator = SourceLocator(path: "/nowhere/a", volume: "uuid:A", fileID: "1", relative: "a")
        let found = locator.resolve(volumes: volumes([], at: [:]))
        #expect(found.path == "/nowhere/a")
        #expect(!found.stale)
    }

    @Test func theOlderPlainPathStillReads() throws {
        let plain = Data("/tmp/x".utf8)
        #expect(SourceLocator.decode(plain) == nil)
        #expect(try ScopedAccess.resolve(plain).url.path == "/tmp/x")
        let made = try ScopedAccess.bookmark(URL(fileURLWithPath: "/tmp"), readOnly: true)
        #expect(SourceLocator.decode(made)?.path == "/tmp")
        #expect(try ScopedAccess.resolve(made).url.path == "/tmp")
    }

    @Test func mountInfoReadsEscapedPaths() {
        let text = """
        36 25 8:17 / /media/someone/My\\040Disk rw,nosuid - exfat /dev/sdb1 rw
        25 1 8:2 / / rw - ext4 /dev/sda2 rw
        """
        let entries = PlatformVolumes.parseMountInfo(text)
        #expect(entries.count == 2)
        #expect(entries[0].mountPoint == "/media/someone/My Disk")
        #expect(entries[0].device == "8:17")
        #expect(entries[0].source == "/dev/sdb1")
        #expect(PlatformVolumes.relative("/media/someone/My Disk/Trips/a", under: entries[0].mountPoint) == "Trips/a")
        #expect(PlatformVolumes.relative("/media/someone/My Diskette", under: entries[0].mountPoint) == nil)
    }
}
#endif

#if os(Linux)
struct SourceLocatorNearbyTests {
    @Test func aFolderMovedNearbyIsFoundByInode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("near-\(UUID().uuidString)")
        let was = root.appendingPathComponent("Trips/Japan")
        try FileManager.default.createDirectory(at: was, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let locator = SourceLocator.capture(was)
        let moved = root.appendingPathComponent("Archive/2026/Japan")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: was, to: moved)
        let found = locator.resolve()
        #expect(found.path == moved.path)
        #expect(found.stale)
    }
}
#endif
