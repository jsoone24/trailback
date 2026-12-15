import Foundation

/// The route matching that runs behind the screen (경로 다시 찾기, a saved hop's road and train
/// follow-up): its one running task, the token naming it, and the runs queued to start after it. It
/// reports both to the owner-work signal, so background reading stays behind matching and its queue.
@MainActor final class BackgroundRouteMatching {
    /// The run going now; nil once it ended or was stopped.
    var running: Task<Void, Never>? {
        didSet { ownerWork?.set(.routeMatching, active: running != nil) }
    }
    /// Runs waiting to start once `running` ends (`waitBehind`).
    var queued = 0 {
        didSet { ownerWork?.set(.queuedMatching, active: queued > 0) }
    }
    /// Names the run `running` holds, so only that run clears it when it ends: a cancelled run can end
    /// after the next one started.
    private(set) var token = UUID()
    /// The signal the runs report to; set by the store.
    var ownerWork: OwnerWork?

    /// Stops the run going now and starts the one `make` builds with its token.
    func start(_ make: (UUID) -> Task<Void, Never>) {
        running?.cancel()
        let token = UUID()
        self.token = token
        running = make(token)
    }
    /// Whether the run named by `token` is still the current one.
    func isCurrent(_ token: UUID) -> Bool { self.token == token }
    /// Stops the run going now: false when none ran.
    @discardableResult func cancel() -> Bool {
        guard let running else { return false }
        running.cancel(); self.running = nil
        return true
    }
    /// Waits, counted as queued, for `first` to end and then for any run started after it. Waiting does
    /// not cancel them.
    func waitBehind(_ first: Task<Void, Never>) async {
        queued += 1
        defer { queued -= 1 }
        await first.value
        while let next = running { await next.value }
    }
}
