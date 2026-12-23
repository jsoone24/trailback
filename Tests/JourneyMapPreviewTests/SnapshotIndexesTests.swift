#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import Journey
@testable import JourneyCore

/// A snapshot read behind the screen with its indexes gives the store the same capture dates and
/// photos as one assigned directly, also after a clock correction, and a snapshot other than the one
/// read never takes the indexes worked out for it. Synthetic photos only.
@Suite(.serialized) @MainActor struct SnapshotIndexesTests {
    private func photo(_ folder: URL, _ name: String, time: String) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: time],
                                         kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }
    private func same(_ first: ArchiveStore, _ second: ArchiveStore) -> Bool {
        first.photosByID == second.photosByID && first.photos.allSatisfy {
            first.photoCaptureDisplayIndex.value(for: $0.id) == second.photoCaptureDisplayIndex.value(for: $0.id)
        }
    }

    @Test func aSnapshotReadBehindTheScreenMatchesOneAssignedDirectly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-snapshot-indexes-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 23:30:00")
        try photo(folder, "B.jpg", time: "2026:06:15 08:00:00")
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "색인")
        _ = try await session.reference(folder: folder, minimumAge: 0)

        let direct = ArchiveStore(), read = ArchiveStore()
        read.session = session
        direct.snapshot = try await session.snapshot()
        try await read.reloadSnapshot(session)
        #expect(direct.photos.count == 2 && same(direct, read))

        // The first photo's clock read in UTC+9: both stores show the corrected time.
        let first = try #require(direct.photos.first { $0.filename == "A.jpg" })
        let before = try #require(direct.photoCaptureDisplayIndex.value(for: first.id))
        try await session.correctClock(photoIDs: [first.id], parameters: ClockParameters(timeZoneID: "Asia/Seoul"), reason: "Synthetic zone")
        direct.snapshot = try await session.snapshot()
        try await read.reloadSnapshot(session)
        #expect(same(direct, read) && direct.photoCaptureDisplayIndex.value(for: first.id) != before)

        // Indexes read for one snapshot are not given to another assigned instead.
        let stale = try await read.prepareSnapshot(session)
        try await session.correctClock(photoIDs: [first.id], parameters: nil, reason: "Synthetic restore")
        read.snapshot = try await session.snapshot()
        direct.snapshot = try await session.snapshot()
        #expect(same(direct, read) && read.photoCaptureDisplayIndex.value(for: first.id) == before)
        // Read before the snapshot assigned since, it does not go back over it.
        #expect(!read.install(stale))
        #expect(same(direct, read) && read.photoCaptureDisplayIndex.value(for: first.id) == before)
        read.snapshot = stale.snapshot
        direct.snapshot = stale.snapshot
        #expect(same(direct, read))
    }

    /// Two reads that overlap: the one started later stays on screen whichever ends last, with its own
    /// indexes, and a read of a library no longer open never shows.
    @Test func anOlderReadNeverReplacesANewerOne() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-snapshot-order-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos"), more = root.appendingPathComponent("More")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: more, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try photo(folder, "A.jpg", time: "2026:06:14 23:30:00")
        try photo(folder, "B.jpg", time: "2026:06:15 08:00:00")
        try photo(more, "C.jpg", time: "2026:06:16 09:00:00")
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "순서")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let store = ArchiveStore(), direct = ArchiveStore()
        store.session = session

        let older = try await store.prepareSnapshot(session)
        _ = try await session.reference(folder: more, minimumAge: 0)
        let newer = try await store.prepareSnapshot(session)
        #expect(older.snapshot.photos.count == 2 && newer.snapshot.photos.count == 3)
        // The newer read ends first; the older one, ending after it, is let go.
        #expect(store.install(newer))
        #expect(!store.install(older))
        direct.snapshot = newer.snapshot
        #expect(store.photos.count == 3 && store.photosByID.count == 3 && same(store, direct))

        // In the usual order both show in turn and the newer stays.
        let first = try await store.prepareSnapshot(session), second = try await store.prepareSnapshot(session)
        #expect(store.install(first) && store.install(second))
        #expect(store.snapshot?.photos.count == 3 && same(store, direct))

        // A read started before the library closed does not bring it back.
        let beforeClosing = try await store.prepareSnapshot(session)
        store.snapshot = nil
        #expect(!store.install(beforeClosing) && store.snapshot == nil && store.photosByID.isEmpty)

        // Nor does a read of another library than the one open.
        let other = try LibrarySession.create(at: root.appendingPathComponent("Other.journeylibrary"), title: "다른")
        let elsewhere = try await store.prepareSnapshot(other)
        #expect(!store.install(elsewhere) && store.snapshot == nil)
        try await store.reloadSnapshot(session)
        #expect(store.photos.count == 3 && same(store, direct))
    }
}

/// The browsing order of many photos sorted in runs side by side and merged is the order one sort of
/// them gives, ties (the same key and path in two sources) included. Synthetic records only.
struct BrowsingOrderTests {
    @Test func photosSortedInRunsSideBySideKeepTheOneSortOrder() {
        var generator = SystemRandomNumberGenerator()
        let kept: [(key: String, photo: PhotoRecord)] = (0..<20_000).map { index in
            let path = "Day\(Int.random(in: 0..<40, using: &generator))/P\(Int.random(in: 0..<300, using: &generator)).jpg"
            let photo = PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: path,
                fingerprint: FileFingerprint(bytes: 1, modified: .distantPast),
                metadata: PhotoMetadata(capturedAt: nil, timezoneOffset: nil, camera: nil, lens: nil, width: 1, height: 1,
                    orientation: 1, latitude: nil, longitude: nil),
                previewIssue: nil, contentDigest: nil)
            return (index % 7 == 0 ? "9999" : "2026-06-\(10 + Int.random(in: 0..<9, using: &generator))", photo)
        }
        let one = PhotoBrowsing.browsingOrder(kept, width: 1).map(\.id)
        let plain = kept.sorted { ($0.key, $0.photo.relativePath) < ($1.key, $1.photo.relativePath) }.map(\.photo.id)
        #expect(one == plain)
        for width in [4, 8] {
            #expect(PhotoBrowsing.browsingOrder(kept, width: width).map(\.id) == one)
            #expect(PhotoBrowsing.browsingOrder(kept, width: width, minimum: 1).map(\.id) == one)
        }
        let few = Array(kept.prefix(3))
        #expect(PhotoBrowsing.browsingOrder(few, width: 8, minimum: 1).map(\.id) == PhotoBrowsing.browsingOrder(few, width: 1).map(\.id))
    }
}
