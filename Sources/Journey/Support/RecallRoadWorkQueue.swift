import Foundation

/// The map and an interactive lookup share one library actor. Changing task
/// priority alone cannot preempt synchronous routing already running on it.
@MainActor
final class RecallRoadWorkQueue {
    private var background: Task<Void, Never>?
    private var backgroundID: UUID?
    private var readers = 0

    func map(_ work: @escaping @MainActor () async -> Void) async {
        guard readers == 0, !Task.isCancelled else { return }
        background?.cancel()
        let id = UUID()
        let task = Task { if !Task.isCancelled { await work() } }
        backgroundID = id; background = task
        defer { if backgroundID == id { backgroundID = nil; background = nil } }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func interactive<T>(_ work: @MainActor () async throws -> T, resume: @MainActor () -> Void) async rethrows -> T {
        readers += 1
        background?.cancel()
        defer {
            readers -= 1
            if readers == 0 { resume() }
        }
        return try await work()
    }
}
