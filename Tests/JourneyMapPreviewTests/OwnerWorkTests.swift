import Foundation
import Testing
@testable import Journey

/// The one signal background work waits on: it returns at once when nothing runs, waits for the last
/// run of the kinds it yields to, ignores other kinds, and a cancelled wait ends at once.
@MainActor
struct OwnerWorkTests {
    @Test func withNothingRunningTheWaitReturnsAtOnce() async {
        let work = OwnerWork()
        #expect(!work.isActive)
        #expect(await work.idle())
        // Work of a kind the waiter does not yield to does not hold it.
        work.set(.routeMatching, active: true)
        #expect(await work.idle(of: OwnerWork.task))
        #expect(work.isActive && !work.isActive(OwnerWork.task))
    }

    @Test func theWaitEndsOnlyWhenTheLastRunEnds() async throws {
        let work = OwnerWork()
        let first = work.begin(.libraryTask), second = work.begin(.hopModeSave)
        var finished = false
        let waiting = Task { @MainActor in
            let idle = await work.idle()
            finished = true
            return idle
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!finished)
        work.end(first)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!finished)
        // Ending a run twice changes nothing.
        work.end(first)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!finished)
        work.end(second)
        #expect(await waiting.value)
        #expect(finished && !work.isActive)
    }

    @Test func aFlagSetTwiceEndsWithOneClear() async {
        let work = OwnerWork()
        work.set(.libraryTask, active: true)
        work.set(.libraryTask, active: true)
        #expect(work.isActive(OwnerWork.task))
        work.set(.libraryTask, active: false)
        #expect(!work.isActive)
        #expect(await work.idle())
    }

    @Test func workBegunBeforeTheWaiterWakesIsWaitedForToo() async throws {
        let work = OwnerWork()
        work.set(.libraryTask, active: true)
        var finished = false
        let waiting = Task { @MainActor in
            _ = await work.idle(of: OwnerWork.taskOrMatching)
            finished = true
        }
        try await Task.sleep(for: .milliseconds(30))
        // The task ends and matching starts in the same turn: the waiter keeps waiting.
        work.set(.libraryTask, active: false)
        work.set(.routeMatching, active: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!finished)
        work.set(.routeMatching, active: false)
        await waiting.value
        #expect(finished)
    }

    @Test func aCancelledWaitEndsAtOnce() async throws {
        let work = OwnerWork()
        work.set(.libraryTask, active: true)
        let waiting = Task { @MainActor in await work.idle() }
        try await Task.sleep(for: .milliseconds(30))
        waiting.cancel()
        // The work never ends here, so the wait coming back at all, and with false, is the cancel's doing; no stopwatch is needed.
        #expect(await waiting.value == false)
        #expect(work.isActive)
    }

    @Test func aWaitCancelledBeforeItStartsEndsAtOnce() async {
        let work = OwnerWork()
        work.set(.libraryTask, active: true)
        let waiting = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await work.idle()
        }
        #expect(await waiting.value == false)
    }

    @Test func theOwnersFollowUpsWakeBeforeBackgroundReading() async throws {
        let work = OwnerWork()
        work.set(.libraryTask, active: true)
        var woke: [String] = []
        let reader = Task { @MainActor in
            _ = await work.idle(of: OwnerWork.taskOrMatching, background: true); woke.append("reader")
        }
        try await Task.sleep(for: .milliseconds(20))
        let followUp = Task { @MainActor in
            // The follow-up starts the owner's next task as soon as it wakes.
            _ = await work.idle(of: OwnerWork.task); woke.append("follow-up"); work.set(.libraryTask, active: true)
        }
        try await Task.sleep(for: .milliseconds(20))
        work.set(.libraryTask, active: false)
        await followUp.value
        try await Task.sleep(for: OwnerWork.backgroundGrace * 2)
        // The reader saw the follow-up's task and keeps waiting for it.
        #expect(woke == ["follow-up"])
        work.set(.libraryTask, active: false)
        await reader.value
        #expect(woke == ["follow-up", "reader"])
    }

    @Test func leavingATripStopsItsMatchingButHoldsReadersUntilItEnds() async throws {
        let store = ArchiveStore()
        let gate = AsyncStream<Void>.makeStream()
        store.backgroundMatching.running = Task { for await _ in gate.stream {} }
        let running = try #require(store.backgroundMatching.running)
        store.resetTripSelection()
        #expect(running.isCancelled)
        #expect(store.backgroundMatching.running != nil && store.ownerWork.isActive([.routeMatching]))
        store.backgroundMatching.running = nil
        gate.continuation.finish()
    }

    @Test func theStoreReportsItsFlagsToTheSignal() {
        let store = ArchiveStore()
        #expect(!store.ownerWork.isActive)
        store.isBusy = true
        #expect(store.ownerWork.isActive(OwnerWork.task))
        store.isBusy = false
        let hop = UUID()
        let token = store.hopModeSaves.begin(movementID: hop, mode: .walking)
        #expect(store.ownerWork.isActive([.hopModeSave]))
        store.hopModeSaves.end(movementID: hop, token: token)
        store.backgroundMatching.running = Task {}
        #expect(store.ownerWork.isActive([.routeMatching]))
        store.backgroundMatching.running = nil
        store.recallOpening = .opening
        #expect(store.ownerWork.isActive([.tripOpening]))
        let hold = store.appleRecallDirections.holdWhileSaving(.walking, requestID: "request")
        #expect(store.ownerWork.isActive([.directionsSave]))
        store.appleRecallDirections.savingFailed(hold)
        store.recallOpening = .failed("x")
        #expect(!store.ownerWork.isActive)
    }
}

/// A hop's saved mode shows until its own save ends, and the follow-up of a trip takes along hops saved
/// while it waits; both hold background work back while they last.
@MainActor
struct HopModeSavesTests {
    @Test func anEarlierSaveEndingDoesNotLetALaterOneGo() {
        let work = OwnerWork(), saves = HopModeSaves()
        saves.ownerWork = work
        let hop = UUID()
        let first = saves.begin(movementID: hop, mode: .walking)
        let second = saves.begin(movementID: hop, mode: nil)
        saves.end(movementID: hop, token: first)
        #expect(saves.saving(hop) == HopModeSaves.Saving(mode: nil, token: second))
        #expect(work.isActive([.hopModeSave]))
        saves.end(movementID: hop, token: second)
        #expect(saves.saving(hop) == nil && !work.isActive)
    }

    @Test func aWaitingFollowUpTakesLaterHopsAlong() {
        let work = OwnerWork(), saves = HopModeSaves()
        saves.ownerWork = work
        let trip = UUID(), (a, b) = (UUID(), UUID())
        #expect(saves.queueFollow(tripID: trip, movementID: a, road: .walking))
        #expect(!saves.queueFollow(tripID: trip, movementID: b, road: nil))
        #expect(work.isActive([.hopFollow]))
        let follow = saves.takeFollow(tripID: trip)
        #expect(follow?.moves == [a, b] && follow?.roads.map(\.0) == [a])
        #expect(!work.isActive && saves.takeFollow(tripID: trip) == nil)
        // Cleared with the trip: nothing waits and nothing holds background work back.
        _ = saves.begin(movementID: a, mode: .road)
        _ = saves.queueFollow(tripID: trip, movementID: a, road: .road)
        saves.clear()
        #expect(saves.saving(a) == nil && !work.isActive)
    }
}

/// The matching behind the screen: a new run stops the one before and only the current run is named
/// current; a queued run waits for the run before it and any started meanwhile, holding background work back.
@MainActor
struct BackgroundRouteMatchingTests {
    @Test func aNewRunStopsTheOneBeforeAndTakesItsName() {
        let matching = BackgroundRouteMatching(), work = OwnerWork()
        matching.ownerWork = work
        var first: UUID?, second: UUID?
        matching.start { token in first = token; return Task { try? await Task.sleep(for: .seconds(30)) } }
        let firstRun = matching.running
        matching.start { token in second = token; return Task {} }
        #expect(firstRun?.isCancelled == true)
        #expect(matching.isCurrent(second!) && !matching.isCurrent(first!))
        #expect(work.isActive([.routeMatching]))
        #expect(matching.cancel() && matching.running == nil && !matching.cancel())
        #expect(!work.isActive)
    }

    @Test func aQueuedRunWaitsBehindEveryRunStartedBeforeIt() async throws {
        let matching = BackgroundRouteMatching(), work = OwnerWork()
        matching.ownerWork = work
        let gate = AsyncStream<Void>.makeStream()
        matching.start { _ in Task { for await _ in gate.stream {} } }
        let first = try #require(matching.running)
        var done = false
        let queued = Task { @MainActor in await matching.waitBehind(first); done = true }
        try await Task.sleep(for: .milliseconds(30))
        #expect(matching.queued == 1 && work.isActive([.queuedMatching]))
        // A run started meanwhile goes first too.
        let second = AsyncStream<Void>.makeStream()
        matching.start { _ in Task { for await _ in second.stream {} } }
        gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!done)
        second.continuation.finish()
        matching.running = nil
        await queued.value
        #expect(done && matching.queued == 0 && !work.isActive)
    }
}
