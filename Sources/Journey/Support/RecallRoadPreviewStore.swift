import SwiftUI
import JourneyCore

/// Whether either class of retryable interval intersects a trip day, including intervals
/// that started on an earlier day. Prefix maxima also handle nested intervals.
struct RecallRoadOverviewIndex {
    private struct Entries {
        let rows: [(start: Date, furthestEnd: Date)]
        init(_ intervals: [(Date, Date)]) {
            var latest = Date.distantPast
            rows = intervals.sorted { $0.0 < $1.0 }.map { start, end in
                latest = max(latest, end)
                return (start, latest)
            }
        }
        func intersects(_ day: TripRecallDay) -> Bool {
            var lo = 0, hi = rows.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if rows[mid].start < day.interval.end { lo = mid + 1 } else { hi = mid }
            }
            guard lo > 0 else { return false }
            let last = rows[lo - 1]
            return last.start >= day.interval.start || last.furthestEnd > day.interval.start
        }
    }
    private let fresh, retry: Entries
    init(records: [RecallRouteCoverage]) {
        let eligible = records.filter { $0.canRetryRetainedRoad && (!$0.availableDatasetIDs.isEmpty || $0.canPreviewPartialExtract) }
        fresh = Entries(eligible.filter { $0.state == .notCalculated }.map { ($0.start, $0.end) })
        retry = Entries(eligible.filter { $0.state != .notCalculated }.map { ($0.start, $0.end) })
    }
    func priority(_ day: TripRecallDay) -> Int? {
        fresh.intersects(day) ? 0 : retry.intersects(day) ? 1 : nil
    }
}

/// One lookup for both map panes. Nothing is written until the user chooses Save in the review sheet.
@MainActor @Observable
final class RecallRoadPreviewStore {
    struct Scope: Equatable {
        let session: ObjectIdentifier
        let trip: UUID
        let revision: UUID
        let analysis: UUID
        let generation: UInt64


    }
    struct Request: Equatable { let scope: Scope?; let day: TripRecallDay; let overviewDays: [TripRecallDay]; let change: UInt64 }
    enum Result { case loading, ready(RecallDayRoadPreview?), failure(String) }

    private(set) var change: UInt64 = 0
    private(set) var scope: Scope?
    private var days: [String: Result] = [:]
    private var hidden = Set<String>()
    private var explicitlyRequested = Set<String>()
    private var drawn: [String: [RecallDayRoadPreview.Line]] = [:]
    private var spanning: [String: [RecallDayRoadPreview.Line]] = [:]
    private var drawnTrialCounts: [String: Int] = [:]
    private var dayDisplayModes: [String: RoadMode] = [:]
    func displayMode(for day: String) -> RoadMode? { dayDisplayModes[day] }
    func display(_ mode: RoadMode?, for day: String) { dayDisplayModes[day] = mode }
    private var order: [String] = []
    private var completed = Set<String>()
    private var cursors: [String: RecallDayRoadPreview.Cursor] = [:]
    private var scheduled = Set<String>()
    private var inventoryVersions: [String: RetainedRoadDayInventory.Version] = [:]
    private var testedByDay: [String: [UUID: Set<RoadMode>]] = [:]
    private var unreadableByDay: [String: Int] = [:]
    private var priorityDay: (scope: Scope, day: TripRecallDay)?
    private var activeDayID: String?

    enum Inspection: Equatable {
        case unavailable, hidden, waiting, scheduled, queued, checking(Int), interrupted(Int), failed(String), finished(Int, Int)
    }
    func inspection(_ day: TripRecallDay, in current: Scope?) -> Inspection {
        guard let current else { return .unavailable }
        guard scope == current else { return .unavailable }
        if hidden.contains(day.id) { return .hidden }
        if case .failure(let message) = days[day.id] { return .failed(message) }
        let attempts = drawnTrialCounts[day.id, default: 0]
        if completed.contains(day.id) { return .finished(attempts, unreadableByDay[day.id, default: 0]) }
        if activeDayID == day.id { return .checking(attempts) }
        if priorityDay?.day.id == day.id { return .queued }
        if scheduled.contains(day.id) { return .scheduled }
        return attempts == 0 ? .waiting : .interrupted(attempts)
    }
    func prioritize(_ day: TripRecallDay, in current: Scope?) {
        guard let current, current == scope, !completed.contains(day.id), activeDayID != day.id else { return }
        if case .failure = days[day.id] { days[day.id] = nil }
        hidden.remove(day.id); explicitlyRequested.insert(day.id)
        priorityDay = (current, day)
        change &+= 1
    }
    func tests(in current: Scope?, day: String?) -> [UUID: Set<RoadMode>] {
        guard current != nil, current == scope else { return [:] }
        if let day { return testedByDay[day] ?? [:] }
        return testedByDay.values.reduce(into: [:]) { merged, next in
            merged.merge(next) { $0.union($1) }
        }
    }
    private var overviewIndex: RecallRoadOverviewIndex?
    private(set) var overviewScanning = false
    private var loadingID: UUID?
    func result(on day: String, in current: Scope?) -> Result? {
        guard current != nil, scope == current, !hidden.contains(day) else { return nil }
        if case .ready(nil) = days[day], !explicitlyRequested.contains(day) { return nil }
        return days[day]
    }
    func lines(in current: Scope?, including included: Set<String>?, overview: [TripRecallDay]? = nil) -> [RecallDayRoadPreview.Line] {
        guard current != nil, current == scope else { return [] }
        let days = included?.sorted() ?? drawn.keys.sorted()
        let local = days.flatMap { day -> [RecallDayRoadPreview.Line] in
            let candidates = drawn[day] ?? []
            guard let mode = dayDisplayModes[day] else { return candidates }
            return candidates.filter { $0.mode == mode }
        }
        guard let overview else { return local }
        let candidates = days.flatMap { spanning[$0] ?? [] }
        guard !candidates.isEmpty else { return local }
        let across = Dictionary(grouping: candidates, by: \.mode).flatMap { mode, lines in
            let active = overview.filter { day in
                !hidden.contains(day.id) && (dayDisplayModes[day.id] == nil || dayDisplayModes[day.id] == mode)
            }
            let scope = RecallMapDayScope(days: active, included: included)
            return lines.filter { scope.covers(start: $0.start, end: $0.end) }
        }.sorted { ($0.mode.rawValue, $0.start, $0.id.movement.uuidString) < ($1.mode.rawValue, $1.start, $1.id.movement.uuidString) }
        guard !across.isEmpty else { return local }
        let whole = Set(across.map(\.id))
        return across + local.filter { !whole.contains(.init(movement: $0.id.movement, mode: $0.mode)) }
    }
    func setVisible(_ visible: Bool, day: String) {
        if visible { hidden.remove(day); explicitlyRequested.insert(day) } else { hidden.insert(day); explicitlyRequested.remove(day) }
        completed.remove(day); cursors[day] = nil; inventoryVersions[day] = nil; scheduled.remove(day)
        testedByDay[day] = nil; unreadableByDay[day] = nil
        if priorityDay?.day.id == day { priorityDay = nil }
        drawnTrialCounts[day] = nil
        drawn[day] = nil; spanning[day] = nil
        days[day] = nil; order.removeAll { $0 == day }
        change &+= 1
    }
    private let workQueue = RecallRoadWorkQueue()

    func withInteractiveRead<T>(_ work: @MainActor () async throws -> T) async rethrows -> T {
        try await workQueue.interactive(work, resume: { self.change &+= 1 })
    }

    func load(_ request: Request, session: LibrarySession?) async {
        guard request.change == change else { return }
        await workQueue.map { await self.loadMap(request, session: session) }
    }

    private func loadMap(_ request: Request, session: LibrarySession?) async {
        guard !Task.isCancelled, request.change == change else { return }
        if scope != request.scope {
            priorityDay = nil; testedByDay.removeAll(); unreadableByDay.removeAll(); activeDayID = nil
            scope = request.scope; cursors.removeAll(); inventoryVersions.removeAll(); dayDisplayModes.removeAll(); days.removeAll(); order.removeAll(); hidden.removeAll(); drawn.removeAll(); drawnTrialCounts.removeAll(); explicitlyRequested.removeAll(); completed.removeAll(); overviewIndex = nil; spanning.removeAll()
        }
        let taskID = UUID()
        loadingID = taskID
        activeDayID = nil
        overviewScanning = false; scheduled.removeAll()
        guard let scope = request.scope, let session, ObjectIdentifier(session) == scope.session else { return }
        func valid() -> Bool { !Task.isCancelled && loadingID == taskID && self.scope == scope && change == request.change }
        if let priority = priorityDay, priority.scope == scope {
            await loadDay(priority.day, request: request, scope: scope, session: session, token: taskID)
            guard valid() else { return }
            priorityDay = nil
        }
        let otherDays = request.overviewDays.filter { $0.id != request.day.id && !hidden.contains($0.id) && !completed.contains($0.id) }
        let shareMap = !otherDays.isEmpty
        let selectedVisible = !hidden.contains(request.day.id)
        if selectedVisible {
            await loadDay(request.day, request: request, scope: scope, session: session, token: taskID, firstPageOnly: shareMap)
        }
        guard valid(), shareMap else { return }
        overviewScanning = true
        defer { if loadingID == taskID { overviewScanning = false; scheduled.removeAll() } }
        if overviewIndex == nil {
            // Inventory once per analysis, then inspect only days which actually have a retryable interval.
            // Include all trip days in this lookup: subsequent filter changes reuse the same verified snapshot.
            do {
                // Passing an explicit analysis ID opens a historical snapshot, even for the latest ID.
                let coverage = try await session.recallRouteCoverage(tripID: scope.trip)
                guard valid(), coverage.tripRevisionID == scope.revision, coverage.analysisID == scope.analysis else { return }
                overviewIndex = RecallRoadOverviewIndex(records: coverage.records)
            } catch {
                if valid(), selectedVisible {
                    await loadDay(request.day, request: request, scope: scope, session: session, token: taskID)
                }
                return
            }
        }
        let queue = otherDays.compactMap { day -> (TripRecallDay, Int)? in
            overviewIndex?.priority(day).map { (day, $0) }
        }.sorted { ($0.1, $0.0.number) < ($1.1, $1.0.number) }
        scheduled = Set(queue.map { $0.0.id })
        if selectedVisible, !completed.contains(request.day.id) { scheduled.insert(request.day.id) }
        // Paint each included date before any one date exhausts all its alternatives.
        for (day, _) in queue where drawnTrialCounts[day.id, default: 0] == 0 {
            guard valid() else { return }
            await loadDay(day, request: request, scope: scope, session: session, token: taskID, firstPageOnly: true)
        }
        let finish = (selectedVisible ? [request.day] : []) + queue.map { $0.0 }
        for day in finish where !completed.contains(day.id) {
            guard valid() else { return }
            await loadDay(day, request: request, scope: scope, session: session, token: taskID)
        }
    }
    private func loadDay(_ day: TripRecallDay, request: Request, scope: Scope, session: LibrarySession, token: UUID,
                         firstPageOnly: Bool = false) async {
        let key = day.id
        var preview: RecallDayRoadPreview?
        switch days[key] {
        case .ready(let cached):
            guard let cached, cached.hasMore else { return }
            preview = cached
        case .failure: return
        case .loading, nil: break
        }
        activeDayID = key
        defer { if loadingID == token { activeDayID = nil } }
        func isCurrent() -> Bool { !Task.isCancelled && loadingID == token && self.scope == scope && change == request.change }
        func publish(_ preview: RecallDayRoadPreview?) {
            days[key] = .ready(preview)
            if preview?.hasMore == true { completed.remove(key) } else { completed.insert(key); scheduled.remove(key) }
            // Reopening an evicted day must not erase its map while earlier pages replay.
            // Count trials, not lines: one complete path can replace several clipped lines.
            if preview?.hasMore != true || (preview?.tried ?? 0) >= (drawnTrialCounts[key] ?? 0) {
                drawn[key] = preview?.lines
                spanning[key] = preview?.spanning
                testedByDay[key] = preview?.testedModes
                unreadableByDay[key] = preview?.unavailableSources
                drawnTrialCounts[key] = preview?.tried
            }
            order.removeAll { $0 == key }; order.append(key)
            if order.count > 8, let evicted = order.first(where: { $0 != request.day.id && $0 != key }) {
                if case .ready(let value) = days[evicted] { cursors[evicted] = value?.cursor }
                days.removeValue(forKey: evicted); order.removeAll { $0 == evicted }
            }
        }
        do {
            // Debounce a newly selected date, not each day of a background sweep.
            if day.id == request.day.id, preview == nil, cursors[key] == nil { try await Task.sleep(for: .milliseconds(120)) }
            guard isCurrent() else { return }
            if preview == nil {
                days[key] = .loading
                let inventory = try await session.prepareDayRetainedRoadInventory(tripID: scope.trip,
                    expectedRevisionID: scope.revision, analysisID: scope.analysis, day: day)
                guard isCurrent() else { return }
                let records = inventory.records
                if let cursor = cursors.removeValue(forKey: key) {
                    if let version = inventory.version, version == inventoryVersions[key] {
                        preview = RecallDayRoadPreview(records: records, cursor: cursor, lines: drawn[key] ?? [],
                            spanning: spanning[key] ?? [], tried: drawnTrialCounts[key] ?? 0,
                            testedModes: testedByDay[key] ?? [:], unavailableSources: unreadableByDay[key] ?? 0)
                    }
                    if preview == nil { drawnTrialCounts[key] = nil }
                }
                inventoryVersions[key] = inventory.version
                if preview == nil, !records.isEmpty { preview = RecallDayRoadPreview(records: records) }
                publish(preview)
            }
            // Publish each verified page, with the first preview still usable while the rest calculate.
            // A canceled day resumes from its next offset, not from its first movement.
            while var current = preview, let offset = current.nextOffset {
                if firstPageOnly && current.tried > 0 { return }
                await Task.yield()
                guard isCurrent() else { return }
                let page = try await session.previewRetainedRoadAlternatives(tripID: scope.trip,
                    analysisID: scope.analysis, movementIDs: current.nextIDs, offset: offset, limit: current.lines.isEmpty ? 8 : (day.id == request.day.id ? 48 : 16))
                guard isCurrent() else { return }
                current.append(page, day: day)
                preview = current
                publish(current)
                if firstPageOnly { return }
            }
        } catch is CancellationError {
            if self.scope == scope, case .loading = days[key], loadingID == token { days[key] = nil }
        } catch {
            guard isCurrent() else { return }
            // Preserve successful earlier pages if a later page cannot be read.
            days[key] = .failure(error.localizedDescription)
        }
    }
}

extension RecallRoadPreviewStore.Scope {
    @MainActor init?(store: ArchiveStore, workspace: TripWorkspace) {
        guard let session = store.session, let analysis = workspace.analysis,
              !workspace.isHistorical, !workspace.isAnalysisStale, store.recallOpening == nil,
              store.recallMapState?.tripRevisionID == workspace.revision.id,
              store.recallMapState?.analysisID == analysis.id else { return nil }
        self.session = ObjectIdentifier(session)
        trip = workspace.revision.trip.id
        revision = workspace.revision.id
        self.analysis = analysis.id
        generation = store.recallMapGeneration
    }
}
