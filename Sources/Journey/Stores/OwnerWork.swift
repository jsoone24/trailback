import Foundation

/// The one signal background work reads to stay behind what the owner started: a library task, route
/// matching, a trip opening, a hop's mode being saved and its follow-up. Each source reports when it
/// starts and ends (`set(_:active:)` for a flag, `begin`/`end` for overlapping runs); background work
/// waits with `idle(of:)`, which suspends until none of the kinds it yields to runs, without polling.
@MainActor final class OwnerWork {
    enum Kind: Hashable, CaseIterable, Sendable {
        /// A library task run by `ArchiveStore.perform` (`isBusy`).
        case libraryTask
        /// 경로 다시 찾기 or a saved hop's follow-up matching behind the screen (`BackgroundRouteMatching.running`).
        case routeMatching
        /// Matching queued to start once the running one ends (`BackgroundRouteMatching.queued`).
        case queuedMatching
        /// The open trip is still being read or its routes checked (`isOpeningTrip`).
        case tripOpening
        /// A hop's mode is being written (`hopModeSaves`).
        case hopModeSave
        /// A saved hop's road and train follow-up waits to run (`hopModeSaves`).
        case hopFollow
        /// A mode saved from the day map's directions is being written (`AppleRecallDirections.savingHolds`).
        case directionsSave
    }

    /// Names one run begun with `begin`, so overlapping runs of one kind end on their own.
    struct Token: Hashable, Sendable { fileprivate let id = UUID() }

    /// A library task.
    static let task: Set<Kind> = [.libraryTask]
    /// A library task or route matching: what reading scenes and signs yields to.
    static let taskOrMatching: Set<Kind> = [.libraryTask, .routeMatching]
    static let all = Set(Kind.allCases)

    private var runs: [Token: Kind] = [:]
    /// The run each flag source holds while its flag is set.
    private var flags: [Kind: Token] = [:]
    private struct Waiter {
        let kinds: Set<Kind>, background: Bool, order: Int
        let resume: CheckedContinuation<Void, Never>
    }
    private var waiters: [UUID: Waiter] = [:]
    private var waitersAdded = 0
    private var backgroundWakeScheduled = false
    /// How long background work stays asleep after the end that frees it, for the owner's follow-ups
    /// woken by that end to start their work first. Before this signal it polled every few seconds.
    static let backgroundGrace = Duration.milliseconds(150)

    /// Whether any owner work runs.
    var isActive: Bool { !runs.isEmpty }
    /// Whether any work of these kinds runs.
    func isActive(_ kinds: Set<Kind>) -> Bool { runs.values.contains { kinds.contains($0) } }

    @discardableResult func begin(_ kind: Kind) -> Token {
        let token = Token()
        runs[token] = kind
        return token
    }
    func end(_ token: Token) {
        guard runs.removeValue(forKey: token) != nil else { return }
        wakeIdleWaiters()
    }
    /// For a source that is one flag: setting it again changes nothing, so a flag set twice is ended once.
    func set(_ kind: Kind, active: Bool) {
        if active {
            if flags[kind] == nil { flags[kind] = begin(kind) }
        } else if let token = flags.removeValue(forKey: kind) {
            end(token)
        }
    }

    /// Returns once no work of `kinds` runs: true then, false as soon as the task is cancelled. Work
    /// begun between the wake-up and the return is waited for too. `background` work (reading scenes,
    /// signs, landmarks) wakes `backgroundGrace` after the end that frees it, and only if nothing it
    /// yields to began meanwhile: the owner's own follow-ups freed by the same end go first.
    func idle(of kinds: Set<Kind> = OwnerWork.all, background: Bool = false) async -> Bool {
        while isActive(kinds) {
            if Task.isCancelled { return false }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    // Cancelled before it could wait: the handler's wake-up would find nothing to resume.
                    if Task.isCancelled { continuation.resume(); return }
                    waitersAdded += 1
                    waiters[id] = Waiter(kinds: kinds, background: background, order: waitersAdded, resume: continuation)
                }
            } onCancel: {
                Task { @MainActor in self.wake(id) }
            }
        }
        return !Task.isCancelled
    }

    private func wake(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume.resume()
    }
    private func wakeIdleWaiters() {
        let ready = waiters.filter { !isActive($0.value.kinds) }.sorted { $0.value.order < $1.value.order }
        for (id, waiter) in ready where !waiter.background { wake(id) }
        guard !backgroundWakeScheduled, ready.contains(where: { $0.value.background }) else { return }
        backgroundWakeScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: Self.backgroundGrace)
            self.backgroundWakeScheduled = false
            let still = self.waiters.filter { $0.value.background && !self.isActive($0.value.kinds) }.sorted { $0.value.order < $1.value.order }
            for (id, _) in still { self.wake(id) }
        }
    }
}
