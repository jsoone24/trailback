import Foundation
import Testing
@testable import JourneyCore

struct CachedClockReferenceHintTests {
    @Test func identicalPreviewsKeepDifferentTimesAndWorkWithOriginalsOffline() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let targetURL = try f.photo("Missing.jpg",includeMetadata:false)
        _ = try f.photo("Reference-A.jpg")
        _ = try f.photo("Reference-B.jpg")
        _ = try f.photo("Different-preview.jpg",orientation:6)
        _ = try f.photo("Another-unknown.jpg",includeMetadata:false)
        let library = try LibrarySession.create(at:f.library,title:"Generated cache hints")
        _ = try await library.reference(folder:f.source)
        let snapshot = try await library.snapshot(), target = try #require(snapshot.photos.first { $0.filename == "Missing.jpg" })
        let references = snapshot.photos.filter { $0.id != target.id }
        _ = try await library.correctClock(photoIDs:[references.first { $0.filename == "Reference-B.jpg" }!.id],parameters:ClockParameters(offsetSeconds:120),reason:"Authored conflicting reference time")
        let originalSHA = try FileDigest.sha256(of:targetURL)
        let offline = f.root.appendingPathComponent("Offline-originals")
        try FileManager.default.createDirectory(at:offline,withIntermediateDirectories:false)
        for file in try FileManager.default.contentsOfDirectory(at:f.source,includingPropertiesForKeys:nil) {
            try FileManager.default.moveItem(at:file,to:offline.appendingPathComponent(file.lastPathComponent))
        }
        let hints = try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:Set(references.map(\.id)),timeZoneID:"Asia/Seoul")
        #expect(hints.method == "cached-preview-byte-equality-v1")
        #expect(hints.photoIDs == Set(references.filter { $0.filename.hasPrefix("Reference-") }.map(\.id)) && hints.distinctTimeCount == 2)
        #expect(hints.comparedCount == 3 && hints.unavailableCount == 0 && hints.unknownTimeCount == 1)
        #expect(hints.targetPreviewSHA256.count == 64)
        #expect(try FileDigest.sha256(of:offline.appendingPathComponent("Missing.jpg")) == originalSHA)
        #expect(try await library.aiPhotoSnapshot().jobs.isEmpty)
        let after = try await library.snapshot()
        #expect(after.temporal.clockRevisions.count == 1 && after.temporal.locationRevisions.isEmpty)
        #expect(after.photos == snapshot.photos)
        #expect(after.unavailablePhotoIDs == Set(snapshot.photos.map(\.id)))
    }
    @Test func unavailableAndInvalidCachesCannotBecomePhotoMatches() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("Target.jpg",includeMetadata:false)
        for name in ["A.jpg","B.jpg","C.jpg","D.jpg","E.jpg"] { _ = try f.photo(name) }
        let library = try LibrarySession.create(at:f.library,title:"Generated unavailable previews")
        _ = try await library.reference(folder:f.source)
        let snapshot = try await library.snapshot(), target = try #require(snapshot.photos.first { $0.filename == "Target.jpg" })
        let refs = snapshot.photos.filter { $0.id != target.id }
        func cache(_ name:String) throws -> URL {
            let p = try #require(snapshot.photos.first { $0.filename == name })
            return f.library.appendingPathComponent("Thumbnails/\(p.id.uuidString).jpg")
        }
        try FileManager.default.removeItem(at:cache("B.jpg"))
        try FileManager.default.removeItem(at:cache("C.jpg"))
        try FileManager.default.createSymbolicLink(at:cache("C.jpg"),withDestinationURL:cache("A.jpg"))
        try Data(repeating:0,count:2_097_153).write(to:cache("D.jpg"))
        try Data("invalid cached JPEG".utf8).write(to:cache("E.jpg"))
        let hints = try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:Set(refs.map(\.id)),timeZoneID:"UTC")
        #expect(hints.comparedCount == 1 && hints.unavailableCount == 4 && hints.photoIDs.count == 1)
        #expect(hints.photoIDs == [snapshot.photos.first { $0.filename == "A.jpg" }!.id])
        let targetCache = try cache("Target.jpg"), original = try Data(contentsOf:targetCache)
        try Data("invalid cached JPEG".utf8).write(to:targetCache)
        await #expect(throws:(any Error).self) { try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:Set(refs.map(\.id)),timeZoneID:"UTC") }
        try Data(contentsOf:f.source.appendingPathComponent("Target.jpg")).write(to:targetCache)
        await #expect(throws:(any Error).self) { try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:Set(refs.map(\.id)),timeZoneID:"UTC") }
        try original.write(to:targetCache)
        await #expect(throws:(any Error).self) { try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:[UUID()],timeZoneID:"UTC") }
        await #expect(throws:(any Error).self) { try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:[target.id],timeZoneID:"UTC") }
        let empty = try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:[],timeZoneID:"UTC")
        #expect(empty.photoIDs.isEmpty && empty.comparedCount == 0)
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:Set(refs.map(\.id)),timeZoneID:"UTC")
        }
        await #expect(throws:CancellationError.self) { try await canceled.value }
        let after = try await library.snapshot()
        #expect(after.temporal.clockRevisions.isEmpty && after.temporal.locationRevisions.isEmpty && after.photos == snapshot.photos)
    }

    @Test func aRedirectedPreviewDirectoryIsNotReadAsACache() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("Target.jpg",includeMetadata:false); _ = try f.photo("Reference.jpg")
        let library = try LibrarySession.create(at:f.library,title:"Generated directory boundary")
        _ = try await library.reference(folder:f.source)
        let state = try await library.snapshot(), target = try #require(state.photos.first { $0.filename == "Target.jpg" })
        let reference = try #require(state.photos.first { $0.filename == "Reference.jpg" })
        let normal = try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC")
        #expect(normal.photoIDs == [reference.id])
        let cache = f.library.appendingPathComponent("Thumbnails"), backup = f.root.appendingPathComponent("Cache-backup")
        try FileManager.default.moveItem(at:cache,to:backup)
        try FileManager.default.createSymbolicLink(at:cache,withDestinationURL:backup)
        await #expect(throws:(any Error).self) { try await library.cachedClockReferenceHints(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC") }
        let after = try await library.snapshot()
        #expect(after.photos == state.photos && after.temporal.clockRevisions.isEmpty && after.temporal.locationRevisions.isEmpty)
    }

}
