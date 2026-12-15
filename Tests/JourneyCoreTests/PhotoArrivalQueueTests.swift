import Testing
import Foundation
@testable import JourneyCore

struct PhotoArrivalQueueTests {
    let time = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func newerEventSurvivesOldCompletionAndQueueSurvivesReopenAndBackup() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Queue")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        #expect(try await library.photoArrivalQueue(sourceID: source) == nil)
        let first = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg", "a.jpg"], now: time)
        #expect(first.pending.count == 1)
        let old = try #require(first.pending.first)
        let newTime = time.addingTimeInterval(5)
        let newer = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg", "b.jpg"], now: newTime)
        let current = try #require(newer.pending.first(where: { $0.relativePath == "a.jpg" }))
        #expect(current.request.generation != old.request.generation)
        #expect(current.request.retryAfter == newTime.addingTimeInterval(15))
        #expect(try await !library.settlePhotoArrival(sourceID: source, relativePath: "a.jpg", generation: old.request.generation, retry: false, now: newTime))
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.photoArrivalQueue(sourceID: source) == newer)
        let backup = fixture.root.appendingPathComponent("Backup.journeylibrary")
        try await reopened.backup(to: backup)
        #expect(try await LibrarySession.open(at: backup).photoArrivalQueue(sourceID: source) == newer)
        #expect(try await reopened.settlePhotoArrival(sourceID: source, relativePath: "a.jpg", generation: current.request.generation, retry: false, now: newTime))
        #expect(try await reopened.photoArrivalQueue(sourceID: source)?.pending.map(\.relativePath) == ["b.jpg"])
        #expect(try await reopened.snapshot().photos.isEmpty) // Queue operations do not import or enable watching.
    }

    @Test func overflowAndNewCatchupRequestsCannotBeAcknowledgedByOldWork() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Overflow")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let paths = (0..<512).map { "\($0).jpg" }
        let full = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: paths, now: time)
        #expect(full.pending.count == 512 && full.catchUp == nil)
        let overflow = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["overflow.jpg"], now: time)
        #expect(overflow.pending == full.pending)
        let old = try #require(overflow.catchUp)
        let later = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: [], requiresRescan: true, rootChanged: true, now: time)
        #expect(later.rootChanged && later.catchUp?.generation != old.generation)
        #expect(try await !library.settlePhotoArrival(sourceID: source, relativePath: nil, generation: old.generation, retry: false, now: time))
        let current = try #require(later.catchUp)
        #expect(try await !library.settlePhotoArrival(sourceID: source, relativePath: nil, generation: current.generation, retry: false, now: time))
        #expect(try await library.photoArrivalQueue(sourceID: source) == later)
        await #expect(throws: (any Error).self) {
            try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: paths + ["too-many.jpg"], now: time)
        }
        #expect(try await library.photoArrivalQueue(sourceID: source) == later)
    }

    @Test func retriesAndRestartRecoveryRemainPendingWhileSourceIsOffline() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Recovery")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let original = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["paused.jpg"], now: time)
        let token = try #require(original.pending.first?.request.generation)
        try FileManager.default.removeItem(at: fixture.source) // Exclusively generated empty folder.
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.settlePhotoArrival(sourceID: source, relativePath: "paused.jpg", generation: token, retry: true, now: time))
        let retried = try #require(try await reopened.photoArrivalQueue(sourceID: source)?.pending.first)
        #expect(retried.request.attempts == 1 && retried.request.retryAfter > time)
        let restartTime = time.addingTimeInterval(-3600) // A wall-clock rollback cannot make old work immediately ready.
        let recovery = try await reopened.preparePhotoArrivalRecovery(sourceID: source, now: restartTime)
        let pending = try #require(recovery.pending.first)
        #expect(pending.request.generation != token && pending.request.retryAfter == restartTime.addingTimeInterval(15))
        #expect(recovery.catchUp != nil)
        #expect(try await !reopened.settlePhotoArrival(sourceID: source, relativePath: "paused.jpg", generation: token, retry: false, now: restartTime))
        #expect(!FileManager.default.fileExists(atPath: fixture.source.path))
        #expect(try await reopened.snapshot().photos.isEmpty)
    }

    @Test func unsafeInputsAndRelinkNeverApplyOldQueueToAnotherSource() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("existing.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Bindings")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let saved = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], now: time)
        for path in ["../outside.jpg", "/outside.jpg", "a//b.jpg", "a/./b.jpg", "nul\0.jpg", String(repeating: "a", count: 4097)] {
            await #expect(throws: (any Error).self) {
                try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: [path], now: time)
            }
        }
        for seconds in [Double.nan, Double.infinity, -Double.infinity] {
            await #expect(throws: (any Error).self) {
                try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], now: Date(timeIntervalSince1970: seconds))
            }
        }
        await #expect(throws: (any Error).self) { try await library.enqueuePhotoArrivals(sourceID: UUID(), relativePaths: ["a.jpg"], now: time) }
        #expect(try await library.photoArrivalQueue(sourceID: source) == saved)
        let replacement = fixture.root.appendingPathComponent("Replacement")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: original, to: replacement.appendingPathComponent("existing.jpg"))
        _ = try await library.relink(sourceID: source, to: replacement)
        await #expect(throws: (any Error).self) { try await library.photoArrivalQueue(sourceID: source) }
        await #expect(throws: (any Error).self) { try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["new.jpg"], now: time) }
        // Fresh explicit recovery replaces the obsolete binding and requires a full catch-up.
        let reset = try await library.preparePhotoArrivalRecovery(sourceID: source, now: time)
        #expect(reset.pending.isEmpty && reset.catchUp != nil && !reset.rootChanged)
        let old = try #require(saved.pending.first)
        #expect(try await !library.settlePhotoArrival(sourceID: source, relativePath: "a.jpg", generation: old.request.generation, retry: false, now: time))
    }

    @Test func independentConnectionsCoalesceWithoutLostUpdatesAndCancelledWorkStaysPending() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Connections")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let other = try LibrarySession.open(at: fixture.library)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                let session = index.isMultiple(of: 2) ? library : other
                group.addTask { _ = try await session.enqueuePhotoArrivals(sourceID: source, relativePaths: ["\(index).jpg"], now: time) }
            }
            try await group.waitForAll()
        }
        let saved = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(Set(saved.pending.map(\.relativePath)) == Set((0..<24).map { "\($0).jpg" }))
        let first = try #require(saved.pending.first)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await other.settlePhotoArrival(sourceID: source, relativePath: first.relativePath,
                generation: first.request.generation, retry: false, now: time)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await library.photoArrivalQueue(sourceID: source) == saved)
    }

    @Test func aNewPathRestartsOutstandingCatchupQuietTimeAndInvalidatesOldCompletion() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Catch-up quiet")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let first = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: [], requiresRescan: true, now: time)
        let old = try #require(first.catchUp)
        let later = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["new.jpg"], now: time.addingTimeInterval(10))
        #expect(later.catchUp?.generation != old.generation)
        #expect(later.catchUp?.retryAfter == time.addingTimeInterval(25))
        #expect(try await !library.settlePhotoArrival(sourceID: source, relativePath: nil, generation: old.generation, retry: false, now: time.addingTimeInterval(30)))
        #expect(try await library.photoArrivalQueue(sourceID: source) == later)
    }

    @Test func lateCompletionFromAFailedAttemptCannotEraseItsRetry() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Retry generation")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], now: time)
        let original = try #require(queue.pending.first?.request)
        #expect(try await library.settlePhotoArrival(sourceID: source, relativePath: "a.jpg", generation: original.generation, retry: true, now: time))
        let retried = try #require(try await library.photoArrivalQueue(sourceID: source))
        let next = try #require(retried.pending.first?.request)
        #expect(next.generation != original.generation)
        #expect(try await !library.settlePhotoArrival(sourceID: source, relativePath: "a.jpg", generation: original.generation, retry: false, now: time))
        #expect(try await library.photoArrivalQueue(sourceID: source) == retried)
    }
}
