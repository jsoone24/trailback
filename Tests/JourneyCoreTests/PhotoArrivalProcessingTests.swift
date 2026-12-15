import Testing
import Foundation
@testable import JourneyCore

struct PhotoArrivalProcessingTests {
    actor Once {
        var used = false
        func take() -> Bool { if used { return false }; used = true; return true }
    }

    @Test func catchupRetainsIncompleteRetryBeforeAcknowledgementAndCompletedRetrySurvivesReopen() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Processor")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        _ = try fixture.photo("ready.jpg")
        let paused = try fixture.photo("paused.jpg")
        let complete = try Data(contentsOf: paused)
        try complete.dropLast(2).write(to: paused)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: paused.path)
        let queue = try await library.preparePhotoArrivalRecovery(sourceID: source, now: Date(timeIntervalSinceNow: -60))
        let work = PhotoArrivalWork(sourceID: source, paths: [], catchUp: queue.catchUp)
        let result = try await library.processPhotoArrivalWork(work, approvedRoot: fixture.source)
        let report = try #require(result)
        #expect(report.imported == 1 && report.deferred == 1 && report.failed == 0)
        let retained = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(retained.catchUp == nil && retained.pending.map(\.relativePath) == ["paused.jpg"])
        #expect(retained.pending.first?.request.attempts == 1)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.photoArrivalQueue(sourceID: source) == retained)
        try complete.write(to: paused)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: paused.path)
        let updated = try await reopened.enqueuePhotoArrivals(sourceID: source, relativePaths: ["paused.jpg"], now: Date(timeIntervalSinceNow: -60))
        let next = PhotoArrivalWork(sourceID: source, paths: updated.pending, catchUp: nil)
        #expect(try await reopened.processPhotoArrivalWork(next, approvedRoot: fixture.source)?.imported == 1)
        #expect(try await reopened.photoArrivalQueue(sourceID: source)?.pending.isEmpty == true)
        #expect(try await reopened.snapshot().photos.count == 2)
        #expect(try await reopened.snapshot().photos.first(where: { $0.relativePath == "paused.jpg" })?.contentDigest == FileDigest.sha256(complete))
    }

    @Test func newEventBeforeOrDuringObservationSupersedesWorkWithoutAcknowledgingIt() async throws {
        for catchup in [false, true] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let library = try LibrarySession.create(at: fixture.library, title: "Superseded")
            _ = try await library.reference(folder: fixture.source, minimumAge: 0)
            let source = try #require(try await library.snapshot().sources.first?.id)
            _ = try fixture.photo("a.jpg")
            let queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], requiresRescan: catchup, now: Date(timeIntervalSinceNow: -60))
            let old = PhotoArrivalWork(sourceID: source, paths: catchup ? [] : queue.pending, catchUp: catchup ? queue.catchUp : nil)
            let once = Once()
            let report = try await library.processPhotoArrivalWork(old, approvedRoot: fixture.source) { progress in
                if case .reading(completed: 0, total: _) = progress, await once.take() {
                    do { _ = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"]) }
                    catch { Issue.record("Could not enqueue generated newer event.") }
                }
            }
            #expect(report == nil)
            let retained = try #require(try await library.photoArrivalQueue(sourceID: source))
            #expect(retained.pending.first?.request.generation != queue.pending.first?.request.generation)
            #expect(try await library.processPhotoArrivalWork(old, approvedRoot: fixture.source) == nil)
            #expect(try await library.snapshot().photos.isEmpty)
        }
    }

    @Test func cancelledOrWrongRootProcessingKeepsPendingWork() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Protected processing")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        _ = try fixture.photo("a.jpg")
        let queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], now: Date(timeIntervalSinceNow: -60))
        let work = PhotoArrivalWork(sourceID: source, paths: queue.pending, catchUp: nil)
        await #expect(throws: (any Error).self) { try await library.processPhotoArrivalWork(work, approvedRoot: fixture.root) }
        let cancelled = Task {
            try await library.processPhotoArrivalWork(work, approvedRoot: fixture.source) { progress in
                if case .reading(completed: 0, total: _) = progress { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await library.photoArrivalQueue(sourceID: source) == queue)
        #expect(try await library.snapshot().photos.isEmpty)
    }

    @Test func fullCatchupRetryOverflowRemainsBoundedAndUnacknowledged() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Retry overflow")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        for index in 0..<513 {
            let file = fixture.source.appendingPathComponent("\(index).jpg")
            try Data("broken".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: file.path)
        }
        let queue = try await library.preparePhotoArrivalRecovery(sourceID: source, now: Date(timeIntervalSinceNow: -60))
        let work = PhotoArrivalWork(sourceID: source, paths: [], catchUp: queue.catchUp)
        #expect(try await library.processPhotoArrivalWork(work, approvedRoot: fixture.source)?.requiresRescan == true)
        let retained = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(retained.pending.count == 512 && retained.catchUp?.attempts == 1)
        #expect(retained.catchUp?.generation != queue.catchUp?.generation)
        #expect(try await library.snapshot().photos.isEmpty)
    }

    @Test func supersededPartialCatchupRetainsCommittedPhotosAndNewWorkCanFinish() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Partial catch-up")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        for index in 0..<9 { _ = try fixture.photo("\(index).jpg") }
        let queue = try await library.preparePhotoArrivalRecovery(sourceID: source, now: Date(timeIntervalSinceNow: -60))
        let once = Once()
        let result = try await library.processPhotoArrivalWork(PhotoArrivalWork(sourceID: source, paths: [], catchUp: queue.catchUp), approvedRoot: fixture.source) { progress in
            if case .reading(let completed, let total) = progress, completed > 0, completed < total, await once.take() {
                do { _ = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["8.jpg"], now: Date(timeIntervalSinceNow: -60)) }
                catch { Issue.record("Could not retain generated newer catch-up event.") }
            }
        }
        #expect(result == nil)
        let partial = try await library.snapshot().photos
        #expect(!partial.isEmpty && partial.count < 9)
        let retained = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(retained.catchUp != nil && retained.catchUp?.generation != queue.catchUp?.generation)
        let finished = try await library.processPhotoArrivalWork(PhotoArrivalWork(sourceID: source, paths: [], catchUp: retained.catchUp), approvedRoot: fixture.source)
        #expect(finished != nil)
        let all = try await library.snapshot().photos
        #expect(all.count == 9 && Set(partial.map(\.id)).isSubset(of: Set(all.map(\.id))))
        #expect(try await library.photoArrivalQueue(sourceID: source)?.pending.isEmpty == true)
        #expect(try await library.photoArrivalQueue(sourceID: source)?.catchUp == nil)
    }

    @Test func queueWriteFailureCannotAcknowledgeWorkAndARepeatedPassRecovers() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Persistence failure")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        _ = try fixture.photo("ready.jpg")
        let paused = try fixture.photo("paused.jpg")
        try Data(contentsOf: paused).dropLast(2).write(to: paused)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: paused.path)
        let queue = try await library.preparePhotoArrivalRecovery(sourceID: source, now: Date(timeIntervalSinceNow: -60))
        let work = PhotoArrivalWork(sourceID: source, paths: [], catchUp: queue.catchUp)
        let injection = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try injection.execute("CREATE TRIGGER reject_queue_update BEFORE UPDATE ON entities WHEN NEW.kind='photoArrivalQueue' BEGIN SELECT RAISE(ABORT,'simulated queue write failure'); END")
        await #expect(throws: (any Error).self) { try await library.processPhotoArrivalWork(work, approvedRoot: fixture.source) }
        #expect(try await library.photoArrivalQueue(sourceID: source) == queue)
        #expect(try await library.snapshot().photos.map(\.relativePath) == ["ready.jpg"])
        try injection.execute("DROP TRIGGER reject_queue_update")
        let recovered = try await library.processPhotoArrivalWork(work, approvedRoot: fixture.source)
        #expect(recovered?.unchanged == 1 && recovered?.deferred == 1)
        let retained = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(retained.catchUp == nil && retained.pending.map(\.relativePath) == ["paused.jpg"])
    }
}
