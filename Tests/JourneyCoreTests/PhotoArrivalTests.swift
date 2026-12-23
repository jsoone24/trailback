import Testing
import Foundation
@testable import JourneyCore

struct PhotoArrivalTests {
    @Test func changingSourceWhileBatchIsSuspendedDoesNotIngestFromTheOldRoot() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let seed = try fixture.photo("seed.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Source changed")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let replacement = fixture.root.appendingPathComponent("Replacement")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: seed, to: replacement.appendingPathComponent("seed.jpg"))
        _ = try fixture.photo("old-root-only.jpg")
        await #expect(throws: (any Error).self) {
            try await library.importNewFiles(sourceID: source, relativePaths: ["old-root-only.jpg"], minimumAge: 0) { update in
                if case .reading(let count, _) = update, count == 0 {
                    do { _ = try await library.relink(sourceID: source, to: replacement) }
                    catch { Issue.record("Synthetic relink unexpectedly failed: \(error)") }
                }
            }
        }
        let after = try await library.snapshot()
        #expect(after.sources.first?.record.originalPath == replacement.path)
        #expect(after.photos.map(\.relativePath) == ["seed.jpg"])
        #expect(after.unavailablePhotoIDs.isEmpty)
    }

    @Test func requestedArrivalsPreserveIdentityWithoutScanningUnrelatedFiles() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("existing.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Arrivals")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let baseline = try await library.snapshot()
        let source = try #require(baseline.sources.first?.id)
        let original = try fixture.photo("new.jpg")
        let digest = try FileDigest.sha256(of: original)
        _ = try fixture.photo("unrequested.jpg")
        try Data("broken and unrequested".utf8).write(to: fixture.source.appendingPathComponent("broken.jpg"))
        let report = try await library.importNewFiles(sourceID: source, relativePaths: ["new.jpg", "new.jpg"], minimumAge: 0)
        #expect(report.imported == 1 && report.failed == 0 && report.unchanged == 0)
        let after = try await library.snapshot()
        #expect(after.photos.count == 2)
        #expect(after.photos.contains(baseline.photos[0]))
        let added = try #require(after.photos.first { $0.relativePath == "new.jpg" })
        #expect(added.contentDigest == digest)
        #expect(await library.thumbnailData(for: added.id) != nil)
        let repeated = try await library.importNewFiles(sourceID: source, relativePaths: ["new.jpg"], minimumAge: 0)
        #expect(repeated.unchanged == 1 && repeated.imported == 0)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.snapshot().photos == after.photos)
        #expect(try FileDigest.sha256(of: original) == digest)
    }

    @Test func arrivalsExcludeHiddenPackagesSymlinksAndRootEscapes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Boundaries")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let valid = try fixture.photo("valid.jpg")
        let outside = fixture.root.appendingPathComponent("Outside.jpg")
        try FileManager.default.copyItem(at: valid, to: outside)
        try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("linked.jpg"), withDestinationURL: outside)
        _ = try fixture.photo(".hidden.jpg")
        _ = try fixture.photo(".hidden/photo.jpg")
        #if canImport(Darwin)
        var hidden = try fixture.photo("finder-hidden.jpg")
        var values = URLResourceValues(); values.isHidden = true; try hidden.setResourceValues(values)
        #expect(try hidden.resourceValues(forKeys: [.isHiddenKey]).isHidden == true)
        #else
        // No Finder hidden flag off macOS; a missing file stands in for it and fails like one.
        #endif
        _ = try fixture.photo("Example.app/Contents/Resources/photo.jpg")
        #expect(try fixture.source.appendingPathComponent("Example.app").resourceValues(forKeys: [.isPackageKey]).isPackage == true)
        _ = try fixture.photo("Nested.journeylibrary/cache.jpg")
        _ = try fixture.photo("Nested.trailback/cache.jpg")
        try Data("unsupported".utf8).write(to: fixture.source.appendingPathComponent("clip.mov"))
        let report = try await library.importNewFiles(sourceID: source, relativePaths: [
            "valid.jpg", "../Outside.jpg", outside.path, "linked.jpg", ".hidden.jpg", ".hidden/photo.jpg",
            "finder-hidden.jpg", "Example.app/Contents/Resources/photo.jpg", "Nested.journeylibrary/cache.jpg", "Nested.trailback/cache.jpg", "clip.mov"
        ], minimumAge: 0)
        #expect(report.imported == 1 && report.failed == 3 && report.unsupported == 1)
        #expect(try await library.snapshot().photos.map(\.relativePath) == ["valid.jpg"])
        #expect(try FileDigest.sha256(of: outside) == FileDigest.sha256(of: valid))
    }

    @Test func recentArrivalsDeferAndChangedSavedOriginalsKeepTheirRecords() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Stable exports")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let file = try fixture.photo("exporting.jpg")
        let deferred = try await library.importNewFiles(sourceID: source, relativePaths: ["exporting.jpg"], minimumAge: 86_400)
        #expect(deferred.deferred == 1 && deferred.imported == 0)
        #expect(try await library.snapshot().photos.isEmpty)
        #expect(try await library.importNewFiles(sourceID: source, relativePaths: ["exporting.jpg"], minimumAge: 0).imported == 1)
        let original = try #require(try await library.snapshot().photos.first)
        let preview = await library.thumbnailData(for: original.id)
        try Data("replacement".utf8).write(to: file)
        let changed = try await library.importNewFiles(sourceID: source, relativePaths: ["exporting.jpg"], minimumAge: 0)
        #expect(changed.changed == 1 && changed.imported == 0)
        #expect(try await library.snapshot().photos == [original])
        #expect(await library.thumbnailData(for: original.id) == preview)
    }

    actor StartBarrier {
        private var arrivals = 0
        func arrive() async {
            arrivals += 1
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while arrivals < 2 && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
            if arrivals < 2 { Issue.record("Both synthetic batches must reach the reading boundary.") }
        }
    }
    @Test func unknownOrDisconnectedSourceCannotCreatePhotos() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Disconnected arrivals")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.source.path).isEmpty)
        try FileManager.default.removeItem(at: fixture.source)
        await #expect(throws: (any Error).self) { try await library.importNewFiles(sourceID: source, relativePaths: ["absent.jpg"]) }
        await #expect(throws: (any Error).self) { try await library.importNewFiles(sourceID: UUID(), relativePaths: ["absent.jpg"]) }
        #expect(try await library.snapshot().photos.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.source.path))
    }
    @Test func overlappingConcurrentBatchesAreIdempotentAndBatchBoundsPrecedeMutation() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Concurrent arrivals")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        await #expect(throws: (any Error).self) {
            try await library.importNewFiles(sourceID: source, relativePaths: Array(repeating: "photo.jpg", count: 513))
        }
        #expect(try await library.snapshot().photos.isEmpty)
        var paths: [String] = []
        for index in 0..<12 { let name = "photo-\(index).jpg"; _ = try fixture.photo(name); paths.append(name) }
        let batch = paths, barrier = StartBarrier()
        let run: @Sendable () async throws -> ImportReport = {
            try await library.importNewFiles(sourceID: source, relativePaths: batch, minimumAge: 0) { update in
                if case .reading(let count, _) = update, count == 0 { await barrier.arrive() }
            }
        }
        async let first = run(); async let second = run()
        let reports = try await [first, second]
        #expect(reports.reduce(0) { $0 + $1.failed } == 0)
        #expect(reports.reduce(0) { $0 + $1.imported } == 12)
        #expect(reports.reduce(0) { $0 + $1.unchanged } == 12)
        let photos = try await library.snapshot().photos
        #expect(photos.count == 12 && Set(photos.map(\.id)).count == 12)
        await #expect(throws: (any Error).self) { try await library.importNewFiles(sourceID: UUID(), relativePaths: []) }
    }

    /// A batch of 64 or more paths is looked up on every core: each path's outcome, failures included,
    /// is the one-at-a-time one, with one worker or four, and the import counts them as before.
    @Test func arrivalPathsLookedUpSideBySideMatchOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Arrival lookups")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        var paths: [String] = []
        for index in 0..<90 {
            let name = String(format: "day-%d/photo-%02d.jpg", index % 3, index)
            if index % 5 != 0 { _ = try fixture.photo(name) }
            paths.append(name)
        }
        _ = try fixture.photo(".hidden/photo.jpg")
        _ = try fixture.photo("Example.app/Contents/Resources/photo.jpg")
        try Data("unsupported".utf8).write(to: fixture.source.appendingPathComponent("clip.mov"))
        paths += ["../Outside.jpg", ".hidden/photo.jpg", "Example.app/Contents/Resources/photo.jpg", "clip.mov", "day-1"]
        func outcomes(_ width: Int) throws -> [String] {
            try LibrarySession.arrivalCandidates(paths, root: fixture.source, library: fixture.library, width: width, accessValidation: nil).map { result in
                switch result {
                case .success(let url): url?.path ?? "none"
                case .failure(let error): String(reflecting: error)
                }
            }
        }
        let plain = try outcomes(1)
        #expect(plain.filter { $0 == "none" }.count >= 18)
        #expect(try outcomes(4) == plain)
        let report = try await library.importNewFiles(sourceID: source, relativePaths: paths, minimumAge: 0)
        #expect(report.imported == 72 && report.unsupported == 1)
        #expect(try await library.snapshot().photos.count == 72)
    }
}
