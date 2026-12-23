import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
@testable import JourneyCore

struct PhotoDisplayPreviewTests {
    @Test func largePreviewKeepsOriginalBytesAndFallsBackWhenReferencedFileIsMissing() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Preview.jpg"), bytes = try Data(contentsOf: original)
        let library = try LibrarySession.create(at: fixture.library, title: "Generated preview")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let large = try #require(try await library.photoDisplayPreview(photoID: photo.id))
        #expect(!large.isStoredPreview)
        #expect(large.image.width > 640)
        #expect(try Data(contentsOf: original) == bytes)
        let offline = fixture.root.appendingPathComponent("Detached-original.jpg")
        // A moved folder bookmark follows the folder on macOS. Remove the referenced file instead.
        try FileManager.default.moveItem(at: original, to: offline)
        let fallback = try #require(try await library.photoDisplayPreview(photoID: photo.id))
        #expect(fallback.isStoredPreview && fallback.image.width > 0)
        #expect(try Data(contentsOf: offline) == bytes)
    }
    @Test func changedOriginalDoesNotReplaceTheArchivedPreview() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Changed.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Changed source")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let cached = try #require(await library.thumbnailData(for: photo.id))
        try Data("synthetic changed source".utf8).write(to: original)
        let fallback = try #require(try await library.photoDisplayPreview(photoID: photo.id))
        let stored = try #require(CGImageSourceCreateWithData(cached as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(stored, 0, nil) as? [CFString: Any])
        #expect(fallback.isStoredPreview && fallback.image.width == props[kCGImagePropertyPixelWidth] as? Int)
    }
    @Test func viewerAsksForASizeAndGetsTheOriginalUpright() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("Sideways.jpg", orientation: 6)
        let library = try LibrarySession.create(at: fixture.library, title: "Sized preview")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let small = try #require(try await library.photoDisplayPreview(photoID: photo.id, maxPixelSize: 600))
        #expect(!small.isStoredPreview && small.longSide == 600)
        // A bigger ask never goes past the original's own pixels, and the decode applies the EXIF turn.
        let full = try #require(try await library.photoDisplayPreview(photoID: photo.id, maxPixelSize: 6144))
        #expect(full.longSide == 1200 && full.image.height > full.image.width)
    }
    @Test func aDriveThatDoesNotAnswerIsLetGoAndNeverGetsASecondThread() async throws {
        let gate = DispatchSemaphore(value: 0), ran = Counter()
        defer { gate.signal() }
        let volume = "synthetic-\(UUID().uuidString)"
        // The gate opens only after the cancel below, so any answer before then is the timeout.
        let stuck = await DriveProbe.run(volume: volume, timeout: .milliseconds(150)) { _ -> Int? in gate.wait(); return 1 }
        #expect(stuck == nil)
        // Queued behind the stuck job, the next one times out too and, once let go, never runs.
        let behind = await DriveProbe.run(volume: volume, timeout: .milliseconds(150)) { _ -> Int? in ran.add(); return 2 }
        #expect(behind == nil)
        // A week's limit can never be what ends this wait: only the cancel or the drive's answer can.
        let waiting = Task { await DriveProbe.run(volume: volume, timeout: .seconds(7 * 86_400)) { _ -> Int? in ran.add(); return 3 } }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        // The drive answers only after the cancel. The cancel had already ended the wait, so the job is let go
        // and never runs; were the cancel not what ends it, the job would run now and answer 3.
        gate.signal()
        #expect(await waiting.value == nil)
        let after = await DriveProbe.run(volume: volume, timeout: .seconds(5)) { _ -> Int? in 4 }
        #expect(after == 4 && ran.value == 0)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
