#if os(macOS)
import Testing
import Foundation
#if canImport(CoreServices)
import CoreServices
#endif
@testable import JourneyCore

@Suite(.serialized)
struct PhotoSourceEventTests {
    final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [PhotoSourceEventBatch] = []
        func append(_ value: PhotoSourceEventBatch) { lock.withLock { values.append(value) } }
        func snapshot() -> [PhotoSourceEventBatch] { lock.withLock { values } }
    }
    final class Token: Sendable { let value = 1 }
    final class WeakToken: @unchecked Sendable {
        weak var value: Token?
        init(_ value: Token) { self.value = value }
    }
    private func wait(_ predicate: () -> Bool, seconds: Double = 5) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int64(seconds * 1000)))
        while ContinuousClock.now < deadline {
            if predicate() { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        return predicate()
    }
    private func retainedStream(library: LibrarySession, sourceID: UUID, root: URL, received: Received) async throws -> (PhotoSourceEventStream?, WeakToken) {
        let token = Token()
        let stream = try await library.watchPhotoSource(sourceID: sourceID, approvedRoot: root) { batch in
            received.append(batch); withExtendedLifetime(token) {}
        }
        return (stream, WeakToken(token))
    }

    @Test func decodingIsScopedBoundedAndPreservesRecoverySignals() {
        let id = UUID(), root = URL(fileURLWithPath: "/owned/photos")
        let file = UInt32(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemCreated)
        let batch = PhotoSourceEventStream.decode(sourceID: id, rootPath: root.path,
            paths: ["/owned/photos/a.jpg", "/owned/photos/a.jpg", "/owned/photos-other/out.jpg", "/owned/photos/.hidden.jpg", "/owned/photos/Cache.journeylibrary/a.jpg", "/owned/photos/Cache.trailback/a.jpg", "/owned/photos/../outside.jpg"],
            flags: Array(repeating: file, count: 7), ids: [1,2,3,4,5,6,7])
        #expect(batch.sourceID == id && batch.relativePaths == ["a.jpg"])
        #expect(batch.requiresRescan && batch.throughEventID == 7)
        let dropped = PhotoSourceEventStream.decode(sourceID: id, rootPath: root.path, paths: [root.path],
            flags: [UInt32(kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagHistoryDone)], ids: [9])
        #expect(dropped.requiresRescan && dropped.historyDone && dropped.relativePaths.isEmpty)
        let overflow = PhotoSourceEventStream.decode(sourceID: id, rootPath: root.path,
            paths: (0..<600).map { root.path + "/\($0).jpg" }, flags: Array(repeating: file, count: 600), ids: (1...600).map(UInt64.init))
        #expect(overflow.relativePaths.count == 512 && overflow.requiresRescan)
        let truncated = PhotoSourceEventStream.decode(sourceID: id, rootPath: root.path, paths: [root.path + "/a.jpg"], flags: [file], ids: [10], truncated: true)
        #expect(truncated.requiresRescan && truncated.throughEventID == nil)
    }

    @Test func symbolicLinkNotificationsAreNotPhotoArrivalsAndRootRemovalPauses() {
        let root = URL(fileURLWithPath: "/owned/photos"), id = UUID()
        let link = PhotoSourceEventStream.decode(sourceID: id, rootPath: root.path, paths: [root.path + "/link.jpg"],
            flags: [UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsSymlink)], ids: [1])
        #expect(link.relativePaths.isEmpty)
        let removed = PhotoSourceEventStream.decode(sourceID: id, rootPath: root.path, paths: [root.path],
            flags: [UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemIsDir)], ids: [2])
        #expect(removed.rootChanged && removed.requiresRescan)
    }

    @Test func nativeCreatedFileEventRetainsOnlyTheApprovedSourceAndStops() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Native source events")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let id = try #require(try await library.snapshot().sources.first?.id)
        let received = Received()
        var ownership = try await retainedStream(library: library, sourceID: id, root: fixture.source, received: received)
        defer { ownership.0?.stop() }
        #expect(ownership.0?.sourceID == id)
        _ = try fixture.photo("arrival.jpg")
        #expect(try await wait { received.snapshot().contains { $0.relativePaths.contains("arrival.jpg") } })
        #expect(received.snapshot().allSatisfy { $0.sourceID == id })
        #expect(received.snapshot().contains { ($0.throughEventID ?? 0) > 0 })
        ownership.0?.stop(); ownership.0?.stop()
        let count = received.snapshot().count
        _ = try fixture.photo("after-stop.jpg")
        try await Task.sleep(for: .milliseconds(500))
        #expect(received.snapshot().count == count)
        #expect(try await wait({ ownership.1.value == nil }, seconds: 2))
        ownership.0 = nil
        #expect(try await library.snapshot().photos.isEmpty) // Events alone never import or enqueue AI.
    }

    @Test func nativeRootRenameSignalsPauseAndAnotherRootIsRejected() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Root change")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let id = try #require(try await library.snapshot().sources.first?.id)
        await #expect(throws: (any Error).self) {
            try await library.watchPhotoSource(sourceID: id, approvedRoot: fixture.root) { _ in }
        }
        let received = Received()
        let stream = try await library.watchPhotoSource(sourceID: id, approvedRoot: fixture.source) { received.append($0) }
        defer { stream.stop() }
        let moved = fixture.root.appendingPathComponent("Moved-source")
        try FileManager.default.moveItem(at: fixture.source, to: moved)
        #expect(try await wait { received.snapshot().contains { $0.rootChanged && $0.requiresRescan } })
        stream.stop()
        let resumedEvents = Received()
        let resumed = try await library.watchPhotoSource(sourceID: id, approvedRoot: moved) { resumedEvents.append($0) }
        defer { resumed.stop() }
        try Data("owned event".utf8).write(to: moved.appendingPathComponent("after-rename.txt"))
        #expect(try await wait { resumedEvents.snapshot().contains { $0.relativePaths.contains("after-rename.txt") } })
        #expect(!FileManager.default.fileExists(atPath: fixture.source.path))
        #expect(try await library.snapshot().photos.isEmpty)
    }

    @Test func nativeEventBatchCanDeferAnEmptyExportThenImportItsCompletedImage() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Event to ingestion")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let id = try #require(try await library.snapshot().sources.first?.id), received = Received()
        let stream = try await library.watchPhotoSource(sourceID: id, approvedRoot: fixture.source) { received.append($0) }
        defer { stream.stop() }
        try Data().write(to: fixture.source.appendingPathComponent("exporting.jpg"))
        #expect(try await wait { received.snapshot().contains { $0.relativePaths.contains("exporting.jpg") } })
        let initialPaths = Array(Set(received.snapshot().flatMap(\.relativePaths)))
        let deferred = try await library.importNewFiles(sourceID: id, relativePaths: initialPaths)
        #expect(deferred.deferred == 1 && deferred.imported == 0)
        #expect(try await library.snapshot().photos.isEmpty)
        let before = received.snapshot().count
        let image = try fixture.photo("exporting.jpg") // Generated fixture explicitly has a stable, older mtime.
        #expect(try await wait { received.snapshot().dropFirst(before).contains { $0.relativePaths.contains("exporting.jpg") } })
        let report = try await library.importNewFiles(sourceID: id, relativePaths: ["exporting.jpg"])
        #expect(report.imported == 1 && report.failed == 0)
        let photo = try #require(try await library.snapshot().photos.first)
        #expect(try photo.contentDigest == FileDigest.sha256(of: image))
        #expect(await library.thumbnailData(for: photo.id) != nil)
        #expect(try await library.importNewFiles(sourceID: id, relativePaths: ["exporting.jpg"]).unchanged == 1)
        #expect(try await LibrarySession.open(at: fixture.library).snapshot().photos == [photo])
    }

    @Test func libraryWritesInsideAReferencedParentDoNotFeedTheWatcher() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.source.appendingPathComponent("Archive"), title: "Library self exclusion")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let id = try #require(try await library.snapshot().sources.first?.id), received = Received()
        let stream = try await library.watchPhotoSource(sourceID: id, approvedRoot: fixture.source) { received.append($0) }
        defer { stream.stop() }
        _ = try fixture.photo("Archive/cache.jpg")
        _ = try await library.saveTrip(title: "Generated catalog write", start: Date(timeIntervalSince1970: 0),
            end: Date(timeIntervalSince1970: 100), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        try await Task.sleep(for: .milliseconds(500))
        #expect(received.snapshot().isEmpty)
        _ = try fixture.photo("normal.jpg")
        #expect(try await wait { received.snapshot().contains { $0.relativePaths.contains("normal.jpg") } })
        #expect(received.snapshot().allSatisfy { $0.relativePaths == ["normal.jpg"] && !$0.requiresRescan })
        #expect(try await library.snapshot().photos.isEmpty)
    }
}
#endif
