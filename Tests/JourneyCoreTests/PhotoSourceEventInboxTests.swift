#if os(macOS)
import Testing
import Foundation
@testable import JourneyCore

struct PhotoSourceEventInboxTests {
    @Test func burstsRetainPathsAndRecoveryFlagsWithOneBoundedWakeChannel() async throws {
        let source = UUID(), inbox = PhotoSourceEventInbox(sourceID: UUID())
        let scoped = PhotoSourceEventInbox(sourceID: source)
        for index in 0..<512 {
            #expect(scoped.offer(batch(source, ["\(index).jpg"], id: UInt64(index + 1))))
        }
        #expect(scoped.offer(batch(source, ["overflow.jpg"], id: 999, root: true, history: true)))
        var iterator = scoped.notifications.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        let merged = try #require(scoped.take())
        #expect(merged.relativePaths.count == 512 && Set(merged.relativePaths).count == 512)
        #expect(merged.requiresRescan && merged.rootChanged && merged.historyDone)
        #expect(merged.throughEventID == nil) // Truncated paths cannot imply a complete receipt.
        #expect(scoped.take() == nil)
        #expect(!inbox.offer(merged)) // Another source cannot feed this stream.
        scoped.finish(); inbox.finish()
    }

    @Test func concurrentProducersPreserveEveryPathAndControlSignal() async throws {
        let source = UUID()
        let scoped = PhotoSourceEventInbox(sourceID: source)
        await withTaskGroup(of: Bool.self) { group in
            for index in 0..<64 {
                let event = batch(source, ["\(index).jpg"], id: UInt64(index + 1), rescan: index == 6, root: index == 7, history: index == 9)
                group.addTask { scoped.offer(event) }
            }
            for await accepted in group { #expect(accepted) }
        }
        let merged = try #require(scoped.take())
        #expect(Set(merged.relativePaths) == Set((0..<64).map { "\($0).jpg" }))
        #expect(merged.requiresRescan && merged.rootChanged && merged.historyDone && merged.throughEventID == 64)
        #expect(scoped.offer(batch(source, ["next.jpg"], id: nil)))
        #expect(scoped.offer(batch(source, ["next.jpg"], id: 100)))
        #expect(scoped.take()?.throughEventID == nil)
        scoped.finish()
    }

    @Test func finishIsIdempotentAndNeverRetainsLateEvents() async throws {
        let source = UUID()
        let scoped = PhotoSourceEventInbox(sourceID: source)
        #expect(scoped.offer(batch(source, ["pending.jpg"], id: 1)))
        scoped.finish(); scoped.finish()
        #expect(scoped.take() == nil)
        #expect(!scoped.offer(batch(source, ["late.jpg"], id: 2)))
        var wakes = 0
        for await _ in scoped.notifications { wakes += 1 }
        #expect(wakes <= 1)
    }

    @Test func actualNativeEventCanBeRetainedThroughInboxAndDurableReopenWithoutImport() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Event intake")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let inbox = PhotoSourceEventInbox(sourceID: source)
        let stream = try await library.watchPhotoSource(sourceID: source, approvedRoot: fixture.source) { inbox.offer($0) }
        defer { stream.stop(); inbox.finish() }
        _ = try fixture.photo("arrived.jpg")
        let received = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in inbox.notifications {
                    try Task.checkCancellation()
                    if let event = inbox.take() {
                        _ = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: event.relativePaths,
                            requiresRescan: event.requiresRescan, rootChanged: event.rootChanged)
                        if event.relativePaths.contains("arrived.jpg") { return true }
                    }
                }
                return false
            }
            group.addTask { try await Task.sleep(for: .seconds(4)); return false }
            let result = try await group.next() ?? false
            group.cancelAll()
            return result
        }
        #expect(received)
        let retained = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(retained.pending.map(\.relativePath).contains("arrived.jpg"))
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.photoArrivalQueue(sourceID: source) == retained)
        #expect(try await reopened.snapshot().photos.isEmpty)
    }

    private func batch(_ source: UUID, _ paths: [String], id: UInt64?, rescan: Bool = false, root: Bool = false, history: Bool = false) -> PhotoSourceEventBatch {
        PhotoSourceEventBatch(sourceID: source, relativePaths: paths, throughEventID: id,
            requiresRescan: rescan, rootChanged: root, historyDone: history)
    }
}
#endif
