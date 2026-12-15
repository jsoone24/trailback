import Testing
@testable import Journey
import Foundation

struct RecallRoadWorkQueueTests {
    @Test @MainActor func reviewCancelsActivePageAndRestartsOnlyAfterLastReaderEvenOnError() async throws {
        let queue = RecallRoadWorkQueue()
        let (started, signal) = AsyncStream<Void>.makeStream()
        var completedPage = false, interrupted = false, restarts = 0
        let page = Task {
            await queue.map {
                signal.yield(()); signal.finish()
                do { try await Task.sleep(for: .seconds(2)); completedPage = true }
                catch is CancellationError { interrupted = true }
                catch { Issue.record("Unexpected error: \(error)") }
            }
        }
        for await _ in started { break }
        enum Expected: Error { case unavailable }
        do {
            try await queue.interactive {
                await page.value
                #expect(interrupted && !completedPage)
                await queue.interactive {
                    await queue.map { Issue.record("Map restarted during nested foreground read") }
                } resume: { restarts += 1 }
                #expect(restarts == 0)
                throw Expected.unavailable
            } resume: { restarts += 1 }
        } catch Expected.unavailable {}
        #expect(restarts == 1)
        await queue.map { completedPage = true }
        #expect(completedPage)
    }
}
