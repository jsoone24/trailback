import Foundation
import JourneyCore
import OSLog

/// Times one day switch on the trip screen, from the click on a day to a drawn day map: each stage the
/// main actor runs (the maps' content, the camera, the marks' request), the work done away from it
/// (the day's links, the marks' layout) and when each arrives, how long the main thread was held, and
/// what the day map hands MapKit. Each stage is a signpost interval and the switch ends with one log
/// line (subsystem com.trailback.app, category DaySwitch), so the installed app can be measured:
///
///     defaults write com.trailback.app recall.trace.daySwitch -bool true
///     log stream --predicate 'subsystem == "com.trailback.app" AND category == "DaySwitch"'
///
/// Off unless that default is set: a traced switch reads more than an untraced one (the map's values
/// are timed one by one, and what it draws is counted against what it drew before), so the shipped
/// app never pays for it. Outside a switch a stage costs one check; nothing is kept.
@MainActor final class RecallDaySwitchTrace {
    static let shared = RecallDaySwitchTrace()
    nonisolated static let subsystem = AppIdentity.logSubsystem
    nonisolated static let category = "DaySwitch"
    private let signposter = OSSignposter(subsystem: subsystem, category: category)
    private let log = Logger(subsystem: subsystem, category: category)
    /// A switch not drawn by then is logged as it stands.
    static let limit: Duration = .seconds(10)

    /// What a map hands MapKit after the switch.
    struct Counts: Equatable, Sendable {
        /// The trip's lines (`RecallMapLineContent`), with their satellite edges.
        var lines = 0
        /// Every point of those lines.
        var vertices = 0
        /// Other lines: trial roads, a train window, a route file, the hovered run, a glow.
        var otherLines = 0
        /// Arrowheads, each its own overlay.
        var polygons = 0
        /// Photo dots, each a circle overlay (`RecallMapPhotoDotContent`).
        var photoDots = 0
        var photoGroups = 0
        var modeIcons = 0
        var hopBadges = 0
        var airStops = 0
        var places = 0
        /// Everything else drawn as a SwiftUI view on the map (labels, ticks, chosen points).
        var otherAnnotations = 0
        /// Lines whose id the map did not draw before the switch, and lines drawn before under the same
        /// id with other points or another look: MapKit makes each of them anew.
        var newLines = 0
        var changedLines = 0
        var annotations: Int { photoGroups + modeIcons + hopBadges + airStops + places + otherAnnotations }
    }

    /// One switch, while it runs.
    struct Switch {
        let id: Int
        let dayNumber: Int
        let photos: Int
        let started: ContinuousClock.Instant
        let interval: OSSignpostIntervalState
        /// Stage durations in milliseconds, in the order they first ran.
        var stages: [(name: String, ms: Double)] = []
        /// When each event first happened, in milliseconds after the click.
        var events: [(name: String, ms: Double)] = []
        var counts: [String: Counts] = [:]
        /// The lines each map draws now, by id.
        var lines: [String: [String: RecallMapLineContent.Line]] = [:]
        var linksReady = false
        var marksShown = false
        /// The main thread: when it first went idle, its longest busy stretch and its busy time in all.
        var firstIdle: Double?
        var longestBusy = 0.0
        var busy = 0.0
    }
    private(set) var active: Switch?
    private var next = 0
    private var observer: CFRunLoopObserver?
    private var wokeAt: ContinuousClock.Instant?
    private var timeout: Task<Void, Never>?
    /// The lines each map drew last, by id, to count those MapKit makes anew.
    private var drawnLines: [String: [String: RecallMapLineContent.Line]] = [:]
    private let clock = ContinuousClock()

    var isActive: Bool { active != nil }
    /// Whether switches are traced at all: the `recall.trace.daySwitch` default.
    private let enabled: () -> Bool
    init(enabled: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: "recall.trace.daySwitch") }) { self.enabled = enabled }

    /// A day was chosen (the strip, the keyboard, the itinerary, the map). A switch still running is
    /// logged as superseded.
    func begin(dayNumber: Int, photos: Int) {
        if active != nil { finish(reason: "superseded") }
        guard enabled() else { drawnLines.removeAll(); return }
        next += 1
        active = Switch(id: next, dayNumber: dayNumber, photos: photos, started: clock.now,
            interval: signposter.beginInterval("day switch", id: signposter.makeSignpostID(), "day \(dayNumber)"))
        wokeAt = clock.now
        watchMainThread()
        timeout?.cancel()
        let id = next
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.limit)
            guard let self, !Task.isCancelled, self.active?.id == id else { return }
            self.finish(reason: "timed out")
        }
    }

    /// Runs one stage of the switch on the main actor, as a signpost interval; its time is added to the
    /// stage's. Outside a switch it only runs `body`.
    func measure<Value>(_ name: @autoclosure () -> String, _ body: () throws -> Value) rethrows -> Value {
        guard active != nil else { return try body() }
        let stage = name()
        let state = signposter.beginInterval("stage", id: signposter.makeSignpostID(), "\(stage)")
        let start = clock.now
        defer {
            signposter.endInterval("stage", state)
            add(stage, clock.now - start)
        }
        return try body()
    }

    /// Time a stage took elsewhere (away from the main actor, or waited out).
    func add(_ stage: String, _ duration: Duration) {
        guard active != nil else { return }
        let ms = Self.milliseconds(duration)
        if let index = active?.stages.firstIndex(where: { $0.name == stage }) { active?.stages[index].ms += ms }
        else { active?.stages.append((stage, ms)) }
    }

    /// Something the switch waits for happened (its first time counts).
    func note(_ event: String) {
        guard let started = active?.started, active?.events.contains(where: { $0.name == event }) == false else { return }
        signposter.emitEvent("event", "\(event)")
        active?.events.append((event, Self.milliseconds(clock.now - started)))
    }

    /// The day map's own links for the new day are there (not those of the day before).
    func linksReady() {
        guard let active, !active.linksReady else { return }
        self.active?.linksReady = true
        note("links drawn")
        finishIfDrawn()
    }

    /// The day map's photo groups and arrows for the new day are shown.
    func marksShown() {
        guard let active, !active.marksShown else { return }
        self.active?.marksShown = true
        note("marks shown")
        finishIfDrawn()
    }

    /// Whether `map` should report what it draws: during a switch, and once before the first, so the
    /// first switch knows what was drawn before it. After a switch the lines it ended with stand.
    func wantsCount(_ map: String) -> Bool { active != nil || (drawnLines[map] == nil && enabled()) }

    /// What `map` ("day map", "trip map") hands MapKit now, with its `lines`.
    func count(_ map: String, _ counts: Counts, lines: [RecallMapLineContent.Line]) {
        let byID = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard active != nil else { drawnLines[map] = byID; return }
        var counts = counts
        let before = drawnLines[map] ?? [:]
        for line in lines {
            guard let old = before[line.id] else { counts.newLines += 1; continue }
            if old.color != line.color || old.style != line.style || old.cased != line.cased || !RecallMapLineContent.same(old.points, line.points) {
                counts.changedLines += 1
            }
        }
        active?.counts[map] = counts
        active?.lines[map] = byID
    }

    private func finishIfDrawn() {
        guard let active, active.linksReady, active.marksShown else { return }
        // Logged once the main thread is free again, so its busy time includes drawing the day.
        let id = active.id
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.active?.id == id else { return }
                self.finish(reason: "drawn")
            }
        }
    }

    private func finish(reason: String) {
        guard let done = active else { return }
        active = nil
        timeout?.cancel(); timeout = nil
        stopWatching()
        let total = Self.milliseconds(clock.now - done.started)
        signposter.endInterval("day switch", done.interval, "\(reason)")
        for (map, lines) in done.lines { drawnLines[map] = lines }
        log.notice("\(Self.line(done, reason: reason, total: total), privacy: .public)")
    }

    /// "day 4 · 512 photos · drawn in 812 ms · main thread busy 640 ms (longest 410 ms, first idle 415 ms) · stages …"
    static func line(_ done: Switch, reason: String, total: Double) -> String {
        func f(_ value: Double) -> String { String(format: "%.1f", value) }
        var parts = ["day \(done.dayNumber)", "\(done.photos) photos", "\(reason) in \(f(total)) ms",
            "main busy \(f(done.busy)) ms (longest \(f(done.longestBusy)) ms, first idle \(done.firstIdle.map(f) ?? "-") ms)"]
        parts.append("stages " + done.stages.map { "\($0.name)=\(f($0.ms))" }.joined(separator: ", "))
        parts.append("at " + done.events.map { "\($0.name)=\(f($0.ms))" }.joined(separator: ", "))
        for (map, c) in done.counts.sorted(by: { $0.key < $1.key }) {
            parts.append("\(map): lines \(c.lines) (new \(c.newLines), changed \(c.changedLines)), vertices \(c.vertices), other lines \(c.otherLines), polygons \(c.polygons), dots \(c.photoDots), annotations \(c.annotations) (groups \(c.photoGroups), icons \(c.modeIcons), hops \(c.hopBadges), air \(c.airStops), places \(c.places), other \(c.otherAnnotations))")
        }
        return parts.joined(separator: " · ")
    }

    nonisolated static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// Notes when the main run loop wakes and when it is about to sleep: the stretches between are the
    /// main thread's busy time. The observer runs after every other one, so drawing is included.
    private func watchMainThread() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated { self?.mainThread(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    private func mainThread(_ activity: CFRunLoopActivity) {
        guard let started = active?.started else { return }
        let now = clock.now
        if activity == .afterWaiting { wokeAt = now; return }
        guard let woke = wokeAt else { return }
        wokeAt = nil
        let stretch = Self.milliseconds(now - max(woke, started))
        active?.busy += stretch
        if stretch > active?.longestBusy ?? 0 { active?.longestBusy = stretch }
        if active?.firstIdle == nil { active?.firstIdle = Self.milliseconds(now - started) }
    }

    private func stopWatching() {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
        wokeAt = nil
    }
}
