import Foundation
import Testing
@testable import JourneyCore

/// A folder with a dot in its name is an ordinary folder, and an app or Photos library is left closed,
/// on every system (swift-corelibs calls any dotted folder a package and walks into real ones).
struct FolderPackagesTests {
    @Test func dottedFoldersAreWalkedAndPackagesAreNot() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for path in ["Trip 2024.06/a.jpg", "day.1/b.jpg", "Some.app/c.jpg", "Old.photoslibrary/originals/d.jpg"] {
            let url = fixture.source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let walked = try #require(try LibrarySession.scanEvents(fixture.source, library: fixture.library, splitting: false, cancel: nil, accessValidation: nil)).events
        let names = walked.compactMap { event -> String? in if case .file(let url, _) = event { url.lastPathComponent } else { nil } }
        #expect(Set(names) == ["a.jpg", "b.jpg"])
        #expect(LibrarySession.splitFolderCount(fixture.source, enough: 10) == 2)
        #expect(try LibrarySession.arrivalCandidate("Trip 2024.06/a.jpg", root: fixture.source, library: fixture.library) != nil)
        #expect(try LibrarySession.arrivalCandidate("Some.app/c.jpg", root: fixture.source, library: fixture.library) == nil)
    }
}
