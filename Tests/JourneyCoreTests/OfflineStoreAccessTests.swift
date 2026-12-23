import Foundation
import Testing
@testable import JourneyCore

/// The offline stores sit on a drive macOS may be asking the owner about: a store that does not answer
/// or is refused never holds back the calculation that asked, which goes on after a moment and says why.
/// Synthetic files and gates only; nothing here touches a real drive.
@Suite struct OfflineStoreAccessTests {
    private func file(mode: Int = 0o644) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("store-access-" + UUID().uuidString)
        try Data("x".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    @Test func aReadableStoreOpensAndNothingIsSaid() async throws {
        let url = try file(); defer { try? FileManager.default.removeItem(at: url) }
        let found = await OfflineStoreAccess.resolve(queues: UUID().uuidString, locations: { [url] }, open: { _ in 7 })
        #expect(found.store == 7 && found.block == nil)
    }

    @Test func aStoreThatIsNotThereIsNotABlock() async throws {
        let gone = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-" + UUID().uuidString)
        let found = await OfflineStoreAccess.resolve(queues: UUID().uuidString, locations: { [gone] }, open: { _ in 7 })
        #expect(found.store == nil && found.block == nil)
    }

    @Test(.enabled(if: getuid() != 0, "root ignores file modes")) func aRefusedDriveIsDeniedAndTheNextLocationIsStillTried() async throws {
        let refused = try file(mode: 0); defer { try? FileManager.default.removeItem(at: refused) }
        let good = try file(); defer { try? FileManager.default.removeItem(at: good) }
        let queues = UUID().uuidString
        let only = await OfflineStoreAccess.resolve(queues: queues, locations: { [refused] }, open: { _ in 7 })
        #expect(only.store == nil && only.block == .denied)
        let both = await OfflineStoreAccess.resolve(queues: queues, locations: { [refused, good] }, open: { _ in 7 })
        #expect(both.store == 7 && both.block == nil)
    }

    @Test func aStoreTheOpenerRefusesWithPermissionIsDenied() async throws {
        let url = try file(); defer { try? FileManager.default.removeItem(at: url) }
        let found = await OfflineStoreAccess.resolve(queues: UUID().uuidString, locations: { [url] },
                                                     open: { _ -> Int in throw OfflineRoadStore.Unavailable.permission })
        #expect(found.store == nil && found.block == .denied)
    }

    @Test func aDriveThatDoesNotAnswerLetsTheRunGoOnAfterTheLimitAndTheNextRunFindsTheStore() async throws {
        let url = try file(); defer { try? FileManager.default.removeItem(at: url) }
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let queues = UUID().uuidString
        let stuck = await OfflineStoreAccess.resolve(patience: .milliseconds(150), queues: queues, locations: { [url] }, open: { _ -> Int in gate.wait(); return 7 })
        // The gate stays shut until below, so returning at all means the run did not wait on the drive
        // (a hang would stall the test itself); no wall-clock bound, which a loaded machine would break.
        #expect(stuck.store == nil && stuck.block == .pending)
        // Asked again while the first is still held: it does not wait on a second thread either.
        let again = await OfflineStoreAccess.resolve(patience: .milliseconds(150), queues: queues, locations: { [url] }, open: { _ in 8 })
        #expect(again.store == nil && again.block == .pending)
        // The owner answers; the next run opens the store.
        gate.signal()
        let next = await OfflineStoreAccess.resolve(patience: .seconds(5), queues: queues, locations: { [url] }, open: { _ in 9 })
        #expect(next.store == 9 && next.block == nil)
    }

    @Test func aSilentDriveIsNotAskedAgainForItsOtherStores() async throws {
        let first = try file(), second = try file()
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let waits = Counter()
        let found = await OfflineStoreAccess.resolve(patience: .milliseconds(150), queues: UUID().uuidString,
                                                     locations: { [first, second] }, open: { _ -> Int in gate.wait(); return 1 },
                                                     observing: { _ in waits.bump() })
        #expect(found.store == nil && found.block == .pending)
        // One wait, not two: the second store sits on the drive that just did not answer, so it is never waited on (counted, not timed).
        #expect(waits.value == 1)
    }

    @Test func aRunCancelledWhileTheDriveIsSilentStopsWaitingAtOnce() async throws {
        let url = try file(); defer { try? FileManager.default.removeItem(at: url) }
        // The patience is a week, so it can never be what ends a wait here: only the cancel or the drive's answer can.
        let patience: Duration = .seconds(7 * 86_400)
        // A run that is waiting on the drive: `reached` says the open has been entered and is being held at the gate.
        func waitingRun(_ gate: DispatchSemaphore) async throws -> Task<OfflineStoreAccess.Resolution<Int>, Never> {
            let (reached, reaching) = AsyncStream<Void>.makeStream()
            let run = Task {
                let found = await OfflineStoreAccess.resolve(patience: patience, queues: UUID().uuidString, locations: { [url] },
                                                             open: { _ -> Int in reaching.yield(); gate.wait(); return 7 })
                reaching.finish()
                return found
            }
            var reachedTheDrive = false
            for await _ in reached { reachedTheDrive = true; break }
            try #require(reachedTheDrive)
            return run
        }
        // The drive answers only after the cancel: the answer comes too late to be taken, because the cancel
        // had already ended the wait. Were the cancel not what ends it, the run would come back with the store.
        let late = DispatchSemaphore(value: 0)
        let answeredLate = try await waitingRun(late)
        answeredLate.cancel()
        late.signal()
        try #require(await answeredLate.value.store == nil)
        // The drive never answers while the run is awaited: coming back at all means the cancel alone ended the wait.
        let silent = DispatchSemaphore(value: 0)
        defer { silent.signal() }
        let neverAnswered = try await waitingRun(silent)
        neverAnswered.cancel()
        #expect(await neverAnswered.value.store == nil)
    }

    @Test func aDriveOnlyHoldsBackItself() {
        #expect(OfflineStoreAccess.drive(of: URL(fileURLWithPath: "/Volumes/disk-a/osm/places.sqlite")) == "/Volumes/disk-a")
        #expect(OfflineStoreAccess.drive(of: URL(fileURLWithPath: "/Users/someone/Library/roads.sqlite")) == "startup")
    }

    @Test(.enabled(if: getuid() != 0, "root ignores file modes")) func theMapSourceStartsAtOnceWithTheReasonWhenItsStoreIsRefused() async throws {
        let refused = try file(mode: 0); defer { try? FileManager.default.removeItem(at: refused) }
        let suite = "store-access-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(refused.path, forKey: OfflineRoadStore.locationKey)
        defaults.set(false, forKey: OfflineRoadStore.publicServerKey)
        let source = await OpenStreetMapAreaSource.currentWithin(queues: suite, defaults)
        #expect(source.store == nil && source.block == .denied && !source.allowsPublicServer)
    }

    @Test func theMapSourceWithNoStoreKnownHasNoBlock() async throws {
        let suite = "store-access-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = await OpenStreetMapAreaSource.currentWithin(queues: suite, defaults)
        // A store of this Mac may exist on a development machine; either way nothing blocks.
        #expect(source.block == nil && source.allowsPublicServer)
    }

    /// A launch told to go without the stores knows none: the one chosen in Settings is not asked about,
    /// so there is neither a store nor a reason for its absence, and Settings stay as they were.
    @Test(.enabled(if: getuid() != 0, "root ignores file modes")) func aLaunchWithoutTheStoresHasNoStoreAndNoBlockAndLeavesSettingsAlone() async throws {
        let refused = try file(mode: 0); defer { try? FileManager.default.removeItem(at: refused) }
        let suite = "store-access-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(refused.path, forKey: OfflineRoadStore.locationKey)
        OfflineRoadStore.register(refused, in: defaults)
        defaults.set(refused.path, forKey: OfflinePlaceStore.locationKey)
        // Registered too, so that no drive is looked through for a place store.
        OfflinePlaceStore.register(refused, in: defaults)
        // Launched as usual, the chosen store is asked about, and macOS's refusal is the reason given.
        let usual = await OpenStreetMapAreaSource.currentWithin(queues: suite, defaults, hosted: nil, withoutStores: false)
        #expect(usual.store == nil && usual.block == .denied)
        #expect(OfflineRoadStore.orderedLocations(defaults, withoutStores: false).first == refused)
        // Without the stores: none known, none asked about, nothing blocks, and fetching is as Settings have it.
        let without = await OpenStreetMapAreaSource.currentWithin(queues: suite, defaults, hosted: nil, withoutStores: true)
        #expect(without.store == nil && without.block == nil && without.allowsPublicServer && without.pack == nil)
        #expect(!without.holdingPublicServerWhileBlocked().answersWithoutPublicServer && without.asksBeforeSending)
        let direct = OpenStreetMapAreaSource.current(defaults, hosted: nil, withoutStores: true)
        #expect(direct.store == nil && direct.block == nil)
        #expect(OfflineRoadStore.knownLocations(defaults, withoutStores: true).isEmpty && OfflineRoadStore.orderedLocations(defaults, withoutStores: true).isEmpty)
        #expect(OfflinePlaceStore.knownLocations(defaults, withoutStores: true).isEmpty)
        let places = OfflinePlaceStore.resolveReporting(defaults, withoutStores: true)
        #expect(places.store == nil && !places.denied)
        // The same place store, asked about as usual, is refused.
        #expect(OfflinePlaceStore.resolveReporting(defaults, withoutStores: false).denied)
        #expect(defaults.string(forKey: OfflineRoadStore.locationKey) == refused.path && defaults.string(forKey: OfflinePlaceStore.locationKey) == refused.path)
        #expect(defaults.stringArray(forKey: OfflineRoadStore.registryKey) == [refused.path])

        // How a launch says it: the argument (unless NO, 0 or false follows it), or the variable set to
        // anything but nothing or one of those words, so a variable set to NO does not turn the stores off.
        let argument = OfflineStoreAccess.withoutStoresArgument, variable = OfflineStoreAccess.withoutStoresVariable
        #expect(OfflineStoreAccess.goesWithoutStores(arguments: ["Journey", argument, "YES"], environment: [:]))
        #expect(OfflineStoreAccess.goesWithoutStores(arguments: ["Journey", argument], environment: [:]))
        #expect(OfflineStoreAccess.goesWithoutStores(arguments: ["Journey", argument, "-AppleLanguages", "(en)"], environment: [variable: "0"]))
        #expect(!OfflineStoreAccess.goesWithoutStores(arguments: ["Journey", argument, "NO"], environment: [variable: "1"]))
        #expect(OfflineStoreAccess.goesWithoutStores(arguments: ["JourneyTool"], environment: [variable: "1"]))
        #expect(!OfflineStoreAccess.goesWithoutStores(arguments: ["JourneyTool"], environment: [variable: "0"]))
        #expect(!OfflineStoreAccess.goesWithoutStores(arguments: ["JourneyTool"], environment: [variable: ""]))
        for word in ["NO", "no", "false", "False"] {
            #expect(!OfflineStoreAccess.goesWithoutStores(arguments: ["JourneyTool"], environment: [variable: word]), "\(word)")
            #expect(!OfflineStoreAccess.goesWithoutStores(arguments: ["Journey", argument, word], environment: [:]), "\(word)")
        }
        #expect(OfflineStoreAccess.goesWithoutStores(arguments: ["JourneyTool"], environment: [variable: "YES"]))
        #expect(!OfflineStoreAccess.goesWithoutStores(arguments: ["Journey", "YES"], environment: ["HOME": "/nowhere"]))
        // A test run is launched as usual.
        #expect(!OfflineStoreAccess.launchedWithoutStores)
    }

    @Test func thePlaceOpenerSaysPendingWhileOpeningAndDeniedWhenRefused() async throws {
        let gate = DispatchSemaphore(value: 0)
        let slow = OfflinePlaceStoreOpener { gate.wait(); return nil }
        defer { gate.signal() }
        let held = await slow.access(within: .milliseconds(100))
        #expect(held.store == nil && held.block == .pending)

        let refusing = OfflinePlaceStoreOpener.reporting { (nil, true) }
        let refused = await refusing.access(within: .seconds(5))
        #expect(refused.store == nil && refused.block == .denied)

        let absent = OfflinePlaceStoreOpener { nil }
        let none = await absent.access(within: .seconds(5))
        #expect(none.store == nil && none.block == nil)
    }

    @Test func theSearchSaysRefusedWhenTheStoreWasRefusedAndMissingOtherwise() async throws {
        let denied = OfflinePlaceSearchSource(store: { nil }, block: { .denied })
        #expect(try await denied.candidates(for: PlaceSearchQuery("palace")).notes == [.placeStoreDenied])
        let missing = OfflinePlaceSearchSource(store: { nil }, block: { nil })
        #expect(try await missing.candidates(for: PlaceSearchQuery("palace")).notes == [.placeStoreMissing])
    }

    @Test func theStatusLineNamesEachBlockOnce() {
        #expect(OfflineStoreAccess.line(.pending).contains("기다리는 중"))
        #expect(OfflineStoreAccess.line(.denied).contains("시스템 설정"))
    }
}

/// The public server is never asked for a calculation the owner did not ask it for while the offline map's
/// drive is pending or refused; and idle readers are asked to start again once the drive has answered.
@Suite struct OfflineStoreBlockFollowUpTests {
    @Test func aBlockedMapHoldsThePublicServerAndAFreeOneLeavesItAlone() {
        let allowed = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true)
        #expect(allowed.holdingPublicServerWhileBlocked().allowsPublicServer)
        for block in [OfflineStoreAccess.Block.pending, .denied] {
            var blocked = allowed; blocked.block = block
            #expect(!blocked.holdingPublicServerWhileBlocked().allowsPublicServer)
            #expect(blocked.holdingPublicServerWhileBlocked().block == block)
        }
        var off = allowed; off.allowsPublicServer = false
        #expect(!off.holdingPublicServerWhileBlocked().allowsPublicServer)
    }

    @Test func onlyAMissingDriveWithThePublicServerAllowedAsksAndOnlyAgreementSends() {
        let missing = OpenStreetMapAreaSource(store: nil, allowsPublicServer: true)
        #expect(missing.asksBeforeSending)
        #expect(missing.forRun(ownerAgreedToSend: true).allowsPublicServer)
        #expect(!missing.forRun(ownerAgreedToSend: false).allowsPublicServer)
        var off = missing; off.allowsPublicServer = false
        #expect(!off.asksBeforeSending && !off.forRun(ownerAgreedToSend: true).allowsPublicServer)
        var pending = missing; pending.block = .pending
        #expect(!pending.asksBeforeSending)
    }

    @Test func theDriveIsAskedAgainUntilItAnswersAndTheReadersStartOnce() async {
        let asks = Counter(), started = Counter()
        let task = OfflineStoreAccess.whenAnswered(after: Array(repeating: .milliseconds(20), count: 5), probe: { () async -> OfflineStoreAccess.Resolution<Int> in
            asks.bump()
            return asks.value < 3 ? .init(store: nil, block: .pending) : .init(store: 1)
        }, then: { started.bump() })
        await task.value
        #expect(asks.value == 3 && started.value == 1)
    }

    @Test func aDriveThatIsRefusedOrNotThereAlsoEndsTheWaitingSoReadersGoOnWithoutIt() async {
        for block in [OfflineStoreAccess.Block.denied, nil] {
            let started = Counter()
            await OfflineStoreAccess.whenAnswered(after: [.milliseconds(10), .milliseconds(10)],
                probe: { () async -> OfflineStoreAccess.Resolution<Int> in .init(store: nil, block: block) }, then: { started.bump() }).value
            #expect(started.value == 1)
        }
    }

    @Test func aDriveThatNeverAnswersIsAskedOnlyAsOftenAsTheDelaysAndStartsNothing() async {
        let asks = Counter(), started = Counter()
        await OfflineStoreAccess.whenAnswered(after: [.milliseconds(10), .milliseconds(10), .milliseconds(10)],
            probe: { () async -> OfflineStoreAccess.Resolution<Int> in asks.bump(); return .init(store: nil, block: .pending) }, then: { started.bump() }).value
        #expect(asks.value == 3 && started.value == 0)
    }

    @Test func cancellingStopsTheAsking() async {
        let asks = Counter()
        let task = OfflineStoreAccess.whenAnswered(after: [.seconds(30)],
            probe: { () async -> OfflineStoreAccess.Resolution<Int> in asks.bump(); return .init(store: 1) }, then: { asks.bump() })
        task.cancel()
        await task.value
        #expect(asks.value == 0)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
