import Testing
import Foundation
@testable import JourneyCore

struct StablePhotoArrivalTests {
    actor Once {
        var used = false
        func take() -> Bool { if used { return false }; used = true; return true }
    }

    @Test func changingFileDefersWhileStableNeighborImportsAndRetryCompletes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Stable arrivals")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let changing = try fixture.photo("changing.jpg")
        _ = try fixture.photo("stable.jpg")
        let data = try Data(contentsOf: changing) + Data("trailer".utf8)
        let once = Once()
        let report = try await library.readPhotoArrivals(sourceID: source, approvedRoot: fixture.source, scope: .paths(["changing.jpg", "stable.jpg"])) { progress in
            if case .reading(completed: 0, total: _) = progress, await once.take() {
                do {
                    try data.write(to: changing)
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: changing.path)
                } catch { Issue.record("Could not mutate generated arrival at the observation boundary.") }
            }
        }
        #expect(report.imported == 1 && report.deferred == 1 && report.failed == 0)
        #expect(report.retryPaths.map(\.relativePath) == ["changing.jpg"])
        #expect(report.retryPaths.first?.reason == .deferred && !report.requiresRescan)
        #expect(try await library.snapshot().photos.map(\.relativePath) == ["stable.jpg"])
        let retry = try await library.readPhotoArrivals(sourceID: source, approvedRoot: fixture.source, scope: .paths(["changing.jpg"]))
        #expect(retry.imported == 1 && retry.retryPaths.isEmpty && !retry.requiresRescan)
        #expect(try await library.snapshot().photos.first(where: { $0.relativePath == "changing.jpg" })?.contentDigest == FileDigest.sha256(data))
    }

    @Test func catchupRetainsTypedDeferredAndFailedPathsWithoutHidingOverflow() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Catch-up")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let paused = try fixture.photo("paused.jpg")
        try Data(contentsOf: paused).dropLast(2).write(to: paused)
        for index in 0..<513 {
            let file = fixture.source.appendingPathComponent("bad-\(index).jpg")
            try Data("broken".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: file.path)
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: paused.path)
        let report = try await library.readPhotoArrivals(sourceID: source, approvedRoot: fixture.source, scope: .catchUp)
        #expect(report.imported == 0 && report.deferred == 1 && report.failed == 513)
        #expect(report.retryPaths.count == 512 && report.requiresRescan)
        #expect(report.retryPaths.allSatisfy { $0.reason == .failed }) // Sorted broken files fill the bounded list first.
        #expect(try await library.snapshot().photos.isEmpty)
    }

    @Test func wrongApprovedRootAndRelinkDuringObservationCannotImportOldFolder() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let existing = try fixture.photo("existing.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Approved root")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let snapshot = try await library.snapshot()
        let source = try #require(snapshot.sources.first?.id)
        _ = try fixture.photo("old-root-new.jpg")
        let replacement = fixture.root.appendingPathComponent("Replacement")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: existing, to: replacement.appendingPathComponent("existing.jpg"))
        await #expect(throws: (any Error).self) {
            try await library.readPhotoArrivals(sourceID: source, approvedRoot: replacement, scope: .catchUp)
        }
        let once = Once()
        await #expect(throws: (any Error).self) {
            try await library.readPhotoArrivals(sourceID: source, approvedRoot: fixture.source, scope: .paths(["old-root-new.jpg"])) { progress in
                if case .reading(completed: 0, total: _) = progress, await once.take() {
                    do { _ = try await library.relink(sourceID: source, to: replacement) }
                    catch { Issue.record("Generated verified-copy relink failed.") }
                }
            }
        }
        let after = try await library.snapshot()
        #expect(after.photos.map(\.id) == snapshot.photos.map(\.id))
        let resolved = after.sources.first.map { URL(fileURLWithPath: $0.resolvedPath).standardizedFileURL.resolvingSymlinksInPath().path }
        let registered = after.sources.first?.record.originalPath
        let expected = replacement.standardizedFileURL.resolvingSymlinksInPath().path
        #expect(registered == expected)
        #expect(resolved == expected)
    }

    @Test func aSymlinkSwappedDuringObservationIsNotImportedUnderItsTargetsIdentity() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Path stability")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let switched = try fixture.photo("switched.jpg")
        let target = try fixture.photo("target.jpg")
        let once = Once()
        let report = try await library.readPhotoArrivals(sourceID: source, approvedRoot: fixture.source, scope: .paths(["switched.jpg", "target.jpg"])) { progress in
            if case .reading(completed: 0, total: _) = progress, await once.take() {
                do {
                    try FileManager.default.removeItem(at: switched) // Generated file only.
                    try FileManager.default.createSymbolicLink(at: switched, withDestinationURL: target)
                } catch { Issue.record("Could not replace generated candidate with a symbolic link.") }
            }
        }
        #expect(report.imported == 1 && report.failed == 1 && report.unchanged == 0)
        #expect(report.retryPaths.map(\.relativePath) == ["switched.jpg"])
        #expect(try await library.snapshot().photos.map(\.relativePath) == ["target.jpg"])
    }

    @Test func cancellingTheObservationWaitRetainsQueuedWorkWithoutSavingAPhoto() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Cancel wait")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        _ = try fixture.photo("pending.jpg")
        let queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["pending.jpg"])
        let task = Task {
            try await library.readPhotoArrivals(sourceID: source, approvedRoot: fixture.source, scope: .paths(["pending.jpg"])) { progress in
                if case .reading(completed: 0, total: _) = progress { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await library.snapshot().photos.isEmpty)
        #expect(try await library.photoArrivalQueue(sourceID: source) == queue)
    }

    /// Arrival files are fingerprinted a run at a time on every core: the paths and fingerprints are those
    /// the one-at-a-time loop finds, a later candidate of the same path winning, outside files left out.
    @Test func arrivalFilesObservedInPartsAreThoseObservedOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        var candidates: [URL] = []
        for index in 0..<300 {
            let file = fixture.source.appendingPathComponent("arrival-\(index).jpg")
            if index % 7 != 0 { try Data("synthetic \(index)".utf8).write(to: file) }
            candidates.append(file)
        }
        candidates += [fixture.root.appendingPathComponent("outside.jpg"), candidates[12], fixture.source.appendingPathComponent("sub/../arrival-3.jpg")]
        let root = fixture.source, prefix = root.standardizedFileURL.path + "/"
        var serial: [String: FileFingerprint] = [:]
        for file in candidates { if let (path, fingerprint) = LibrarySession.arrivalFingerprint(file, prefix: prefix, root: root) { serial[path] = fingerprint } }
        let parallel = try await LibrarySession.observeArrivalFilesInParts(candidates, prefix: prefix, root: root, width: 4, accessValidation: nil)
        #expect(parallel == serial && serial.count == 300 - 43)
        let refused = PhotoArrivalAccessValidation { throw LibraryError.sourceRelink("moved") }
        await #expect(throws: LibraryError.self) {
            try await LibrarySession.observeArrivalFilesInParts(candidates, prefix: prefix, root: root, width: 4, accessValidation: refused)
        }
    }
}
