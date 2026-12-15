import Foundation

/// Opening the offline road and place stores without waiting on a drive macOS is asking the owner
/// about. A plain `open()` on a removable drive blocks until the owner answers the system prompt, or
/// fails at once when it was answered "no"; neither may hold back a route calculation, a map-data fetch
/// or sign reading. Each open runs on its drive's own queue (`DriveProbe`) and the caller waits for it
/// only a moment: after that the calculation goes on without the store, says so once, and the next run
/// finds the drive answered. Nothing here knows a region, a drive name or a store's contents.
public enum OfflineStoreAccess {
    /// Why a store that should be there could not be read.
    public enum Block: Sendable, Equatable {
        /// macOS has not answered yet (or the drive is not answering).
        case pending
        /// macOS answered that this app may not read the drive.
        case denied
    }

    public struct Resolution<Store: Sendable>: Sendable {
        public var store: Store?
        public var block: Block?
        public init(store: Store?, block: Block? = nil) { self.store = store; self.block = block }
    }

    /// How long a calculation waits on one drive before it goes on without it.
    public static let patience: Duration = .milliseconds(1500)

    /// A launch that goes without the offline road and place stores, as if none were connected: for a
    /// check that must not touch the drive they are on. Named by the launch argument
    /// `-JourneyNoOfflineStores YES`, or `JOURNEY_NO_OFFLINE_STORES=1` in the environment (for JourneyTool,
    /// whose commands count their arguments). Then no store is known: not the one chosen in Settings, not
    /// a registered one, not one on this Mac, and no drive is looked through, so no path of a store is
    /// opened or asked about, and nothing says a drive is waited for. Settings are left as they are.
    public static let withoutStoresArgument = "-JourneyNoOfflineStores", withoutStoresVariable = "JOURNEY_NO_OFFLINE_STORES"
    public static let launchedWithoutStores = goesWithoutStores(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)

    /// Whether the arguments or the environment say to go without the stores: the argument, unless the
    /// word after it is NO, 0 or false, or the variable set to anything but nothing or one of those words.
    public static func goesWithoutStores(arguments: [String], environment: [String: String]) -> Bool {
        let refusals = ["no", "0", "false"]
        if let at = arguments.firstIndex(of: withoutStoresArgument) {
            return !(arguments.indices.contains(at + 1) && refusals.contains(arguments[at + 1].lowercased()))
        }
        let said = (environment[withoutStoresVariable] ?? "").lowercased()
        return !said.isEmpty && !refusals.contains(said)
    }

    /// The one status-line sentence for a block; the owner is never asked anything else.
    public static func line(_ block: Block) -> String {
        switch block {
        case .pending: String(localized: "외장 디스크 읽기 허용을 기다리는 중 · 허용하면 다음 계산부터 씁니다")
        case .denied: String(localized: "외장 디스크 읽기가 허용되지 않았습니다 · 시스템 설정 › 개인정보 보호 및 보안 › 파일 및 폴더에서 Trailback를 켜 주세요")
        }
    }

    /// The queue key of the drive a path is on: `/Volumes/<name>`, else the startup disk, so a drive that
    /// stops answering never holds back a store on this Mac.
    static func drive(of url: URL) -> String {
        let parts = url.standardizedFileURL.pathComponents
        if parts.count > 2, parts[1] == "Volumes" { return "/Volumes/" + parts[2] }
        return "startup"
    }

    private enum Attempt<Store: Sendable>: Sendable {
        case opened(Store), denied, missing
    }

    /// The first of `locations` (in order) that opens. `queues` only keeps tests' drives apart. `locations` is read off the caller's thread too,
    /// since looking through the mounted drives touches them.
    public static func resolve<Store: Sendable>(patience: Duration = OfflineStoreAccess.patience, queues: String = "",
        locations: @escaping @Sendable () -> [URL], open: @escaping @Sendable (URL) throws -> Store) async -> Resolution<Store> {
        await resolve(patience: patience, queues: queues, locations: locations, open: open, observing: nil)
    }

    /// `resolve`, telling `observing` each time it starts waiting on a drive for one location (tests count the waits).
    static func resolve<Store: Sendable>(patience: Duration, queues: String, locations: @escaping @Sendable () -> [URL],
        open: @escaping @Sendable (URL) throws -> Store, observing: (@Sendable (URL) -> Void)?) async -> Resolution<Store> {
        guard let urls = await DriveProbe.run(volume: queues + "locations", timeout: patience, { _ in locations() }) else {
            return Resolution(store: nil, block: Task.isCancelled ? nil : .pending)
        }
        var pending = false, denied = false
        var silent = Set<String>()
        for url in urls {
            if Task.isCancelled { break }
            // A drive that did not answer is not asked again for its other stores: the run goes on at once.
            if silent.contains(drive(of: url)) { continue }
            observing?(url)
            let attempt = await DriveProbe.run(volume: queues + drive(of: url), timeout: patience) { abandoned -> Attempt<Store> in
                if abandoned() { return .missing }
                // The plain open is the call macOS holds back; it says why a file cannot be read.
                let descriptor = Darwin.open(url.path, O_RDONLY)
                guard descriptor >= 0 else { return errno == EPERM || errno == EACCES ? .denied : .missing }
                Darwin.close(descriptor)
                do { return .opened(try open(url)) } catch {
                    return Self.isPermission(error) ? .denied : .missing
                }
            }
            switch attempt {
            case .opened(let store)?: return Resolution(store: store)
            case .denied?: denied = true
            case .missing?: break
            case nil: pending = true; silent.insert(drive(of: url))
            }
        }
        return Resolution(store: nil, block: pending ? .pending : denied ? .denied : nil)
    }

    /// Asks again after each of `delays`, for as long as the drive still has not answered (`probe` says
    /// `.pending`), and runs `answered` once it has: store opened, refused, or simply not there. A drive that
    /// is only slow, or an owner who answers the macOS prompt later, then does not leave idle readers
    /// waiting for the next time the trip is opened. Cancel the returned task to stop asking.
    public static func whenAnswered<Store: Sendable>(after delays: [Duration],
        probe: @escaping @Sendable () async -> Resolution<Store>, then answered: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task {
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                if await probe().block != .pending {
                    guard !Task.isCancelled else { return }
                    await answered()
                    return
                }
            }
        }
    }

    static func isPermission(_ error: Error) -> Bool {
        (error as? OfflineRoadStore.Unavailable) == .permission || (error as? OfflinePlaceStore.Unavailable) == .permission
    }
}
