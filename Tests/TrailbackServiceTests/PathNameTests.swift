import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// Folder and file names the way people really keep them: Korean in both Unicode forms, emoji, spaces, a path over 260
/// characters (the old Windows limit). Each photo must be found once, with its own name.
struct PathNameTests {
    @Test func odd_names_and_long_paths_import_once_each() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-names-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A folder chain of ~290 characters: 5 levels of 50 characters, with Korean in the middle.
        var folder = root
        // The test program has no longPathAware manifest, so on Windows its own createDirectory stops at 260 characters; trailbackd.exe
        // (windows-app/scripts/trailbackd.manifest) is not held to that, and its long-path import is checked by hand.
        #if os(Windows)
        let levels = 2
        #else
        let levels = 5
        #endif
        for level in 0..<levels { folder = folder.appendingPathComponent(String(repeating: level == 2 ? "여행사진" : "folder", count: level == 2 ? 12 : 8).prefix(50) + "", isDirectory: true) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if !os(Windows)
        #expect(folder.path.count > 260, "\(folder.path.count)")
        #endif
        let nfc = "교토 여행 🏯 사진 01.jpg"
        let nfd = nfc.decomposedStringWithCanonicalMapping.replacingOccurrences(of: "01", with: "02")
        // A double quote cannot be in a Windows file name.
        #if os(Windows)
        let odd = "a'bc&d#e%f.jpg"
        #else
        let odd = "a'b\"c&d#e%f.jpg"
        #endif
        let names = [nfc, nfd, "IMG 3 (복사본).JPG", "ＡＢＣ.jpeg", odd]
        for (index, name) in names.enumerated() {
            let file = folder.appendingPathComponent(name)
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 %02d:00:00", 9 + index), offset: "+09:00", latitude: 35.0 + Double(index) * 0.002, longitude: 135.76).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        }
        let library = try LibrarySession.create(at: root.appendingPathComponent("Names.trailback"), title: "Names")
        let report = try await library.reference(folder: root)
        #expect(report.imported == names.count && report.withCoordinates == names.count, "\(report)")
        // A second scan finds nothing new.
        let again = try await library.reference(folder: root)
        #expect(again.imported == 0, "\(again)")
        let snapshot = try await library.snapshot()
        let found = Set(snapshot.photos.map { $0.filename.precomposedStringWithCanonicalMapping })
        for name in names { #expect(found.contains(name.precomposedStringWithCanonicalMapping), "\(name) is not in \(found)") }
    }

    /// A drive root ends in a slash already (`X:/`): the front of the paths below it must not become `X://`.
    @Test func aRootFolderIsTheFrontOfItsFiles() {
        #expect(SafePath.prefix(of: URL(fileURLWithPath: "/", isDirectory: true)) == "/")
        #expect(SafePath.prefix(of: URL(fileURLWithPath: "/a/b", isDirectory: true)) == "/a/b/")
        #expect(SafePath.isSameOrInside(URL(fileURLWithPath: "/a/b/c.jpg"), of: URL(fileURLWithPath: "/", isDirectory: true)))
        #expect(SafePath.isSameOrInside(URL(fileURLWithPath: "/a/b"), of: URL(fileURLWithPath: "/a/b/", isDirectory: true)))
        #expect(!SafePath.isSameOrInside(URL(fileURLWithPath: "/a/bc"), of: URL(fileURLWithPath: "/a/b", isDirectory: true)))
    }
}
