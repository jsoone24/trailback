#if os(macOS)
import Testing
import Foundation
@testable import JourneyCore

struct PhotoSourceWatchApprovalTests {
    @Test func localApprovalRoundTripsAndNativeWatchUsesItsHeldReadAccess() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Local approval")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let approval = try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library,
            sourceID: source, root: fixture.source)
        let saved = try JSONDecoder().decode(PhotoSourceWatchApproval.self, from: JSONEncoder().encode(approval))
        #expect(saved == approval)
        let access = try saved.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source)
        let stream = try await library.watchPhotoSource(sourceID: source, approvedRoot: access.url) { _ in }
        stream.stop()
        withExtendedLifetime(access) {}
        #expect(try await library.photoArrivalQueue(sourceID: source) == nil)
        #expect(try await library.snapshot().photos.isEmpty)
    }

    @Test func copiedLibraryOrAnotherSourceCannotReuseApproval() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Scope")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let approval = try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library,
            sourceID: source, root: fixture.source)
        let copy = fixture.root.appendingPathComponent("Copied.journeylibrary")
        try await library.backup(to: copy)
        #expect(throws: (any Error).self) { try approval.access(libraryID: library.manifest.id, libraryURL: copy, sourceID: source) }
        #expect(throws: (any Error).self) { try approval.access(libraryID: UUID(), libraryURL: fixture.library, sourceID: source) }
        #expect(throws: (any Error).self) { try approval.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: UUID()) }
        #expect(try await LibrarySession.open(at: copy).photoArrivalQueue(sourceID: source) == nil)
    }

    @Test func folderRenameFollowsTheApprovedIdentityWhileReplacementIsRefused() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Identity")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let approval = try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library,
            sourceID: source, root: fixture.source)
        let moved = fixture.root.appendingPathComponent("Moved")
        try FileManager.default.moveItem(at: fixture.source, to: moved)
        let access = try approval.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source)
        #expect(access.url.standardizedFileURL.resolvingSymlinksInPath() == moved.standardizedFileURL.resolvingSymlinksInPath())
        withExtendedLifetime(access) {}
        try FileManager.default.createDirectory(at: fixture.source, withIntermediateDirectories: false)
        // Native bookmark resolution can prefer the reoccupied old pathname. Either retain the actual
        // approved identity or refuse ambiguity; it must never grant the replacement directory.
        do {
            let reoccupied = try approval.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source)
            #expect(reoccupied.url.standardizedFileURL.resolvingSymlinksInPath() == moved.standardizedFileURL.resolvingSymlinksInPath())
        } catch LibraryError.sourceRelink { }
        try FileManager.default.removeItem(at: moved) // Exclusively generated empty root.
        #expect(throws: (any Error).self) { try approval.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source) }
    }

    @Test func libraryDescendantsCannotBeApprovedAsPhotoRoots() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Bounds")
        #expect(throws: (any Error).self) {
            try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library,
                sourceID: UUID(), root: fixture.library)
        }
        #expect(throws: (any Error).self) {
            try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library,
                sourceID: UUID(), root: fixture.library.appendingPathComponent("Thumbnails"))
        }
        let remote = try #require(URL(string: "https://example.invalid/photos"))
        #expect(throws: (any Error).self) {
            try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: UUID(), root: remote)
        }
        #expect(throws: (any Error).self) {
            try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: remote, sourceID: UUID(), root: fixture.source)
        }
    }
}
#endif
